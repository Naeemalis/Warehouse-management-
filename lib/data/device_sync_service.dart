import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';
import 'device_tls_fingerprint.dart';
import 'password_security.dart';
import 'wms_database.dart';

class DeviceSyncService {
  DeviceSyncService._();
  static final DeviceSyncService instance = DeviceSyncService._();
  static const int port = 8787;
  static const _storage = FlutterSecureStorage();
  static const _hostCertificateKey = 'wms_tls_host_certificate_pem_v1';
  static const _hostPrivateKeyKey = 'wms_tls_host_private_key_pem_v1';
  static const _clientFingerprintKey = 'wms_sync_host_fingerprint';
  HttpServer? _server;
  String? _pairingCode;
  int _pairedDevicesThisSession = 0;
  DateTime? _pairingExpiresAt;
  int _failedPairingAttempts = 0;
  final Map<String, List<DateTime>> _employeeLoginFailures = {};
  bool get isHosting => _server != null;

  String _randomHex(int bytes) => List<int>.generate(
    bytes, (_) => Random.secure().nextInt(256),
  ).map((v) => v.toRadixString(16).padLeft(2, '0')).join();

  String _hash(String value) => sha256.convert(utf8.encode(value)).toString();

  /// Creates the host's local TLS identity automatically on first use.
  /// The private key stays in platform secure storage and is never exported.
  Future<void> _ensureHostCertificate() async {
    if (await hasHostCertificate()) return;
    final keyPair = CryptoUtils.generateEcKeyPair();
    final privateKey = keyPair.privateKey as ECPrivateKey;
    final publicKey = keyPair.publicKey as ECPublicKey;
    final csr = X509Utils.generateEccCsrPem(
      {'CN': 'NaeemSoft WMS Local Host'},
      privateKey,
      publicKey,
    );
    final certificatePem = X509Utils.generateSelfSignedCertificate(
      privateKey,
      csr,
      3650,
    );
    final privateKeyPem = CryptoUtils.encodeEcPrivateKeyToPem(privateKey);
    await configureHostCertificate(
      certificatePem: certificatePem,
      privateKeyPem: privateKeyPem,
    );
  }

  HttpClient _newPinnedLocalClient(String expectedFingerprint) {
    final normalizedPin = DeviceTlsFingerprint.normalize(expectedFingerprint);
    final context = SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2;
    return HttpClient(context: context)
      ..connectionTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 4
      ..badCertificateCallback = (certificate, host, peerPort) {
        final now = DateTime.now().toUtc();
        final start = certificate.startValidity.toUtc();
        final end = certificate.endValidity.toUtc();
        if (now.isBefore(start) || now.isAfter(end) ||
            host.isEmpty || peerPort != port) {
          return false;
        }
        return DeviceTlsFingerprint.matchesDer(certificate.der, normalizedPin);
      };
  }

  Future<String> _requiredClientFingerprint() async {
    final saved = await _storage.read(key: _clientFingerprintKey);
    if (saved == null) {
      throw StateError('The host certificate fingerprint is missing. Scan a new trusted host QR code.');
    }
    return DeviceTlsFingerprint.normalize(saved);
  }

  Future<void> _requireHostBackedBusinessRepositories() async {
    throw StateError(
      'TLS pairing is protected, but remote warehouse repositories are not '
      'implemented yet. Client-side catalog and transaction replication are '
      'disabled to prevent creating a separate local warehouse database.',
    );
  }

  /// Validates a local host endpoint. Cleartext HTTP and downgrade are forbidden.
  Future<Uri> _localHostUri(String savedHost) async {
    final uri = Uri.tryParse(savedHost);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
        uri.port != port || uri.userInfo.isNotEmpty ||
        uri.query.isNotEmpty || uri.fragment.isNotEmpty) {
      throw StateError('Host must be a valid https:// endpoint on port $port. HTTP is disabled.');
    }
    return uri;
  }

  Future<bool> hasHostCertificate() async {
    final certificate = await _storage.read(key: _hostCertificateKey);
    final privateKey = await _storage.read(key: _hostPrivateKeyKey);
    return certificate != null && privateKey != null;
  }

  Future<String?> hostCertificateFingerprint() async {
    final certificate = await _storage.read(key: _hostCertificateKey);
    if (certificate == null) return null;
    return DeviceTlsFingerprint.fromCertificatePem(certificate);
  }

  Future<void> _verifyHostTlsPair(
    SecurityContext tlsContext,
    String expectedFingerprint,
  ) async {
    HttpServer? probeServer;
    final normalizedPin = DeviceTlsFingerprint.normalize(expectedFingerprint);
    final clientContext = SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2;
    final client = HttpClient(context: clientContext)
      ..connectionTimeout = const Duration(seconds: 8)
      ..badCertificateCallback = (certificate, host, peerPort) {
        final now = DateTime.now().toUtc();
        return host.isNotEmpty &&
            probeServer != null &&
            peerPort == probeServer.port &&
            !now.isBefore(certificate.startValidity.toUtc()) &&
            !now.isAfter(certificate.endValidity.toUtc()) &&
            DeviceTlsFingerprint.matchesDer(certificate.der, normalizedPin);
      };

    try {
      probeServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        tlsContext,
      );
      probeServer.listen((request) async {
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
      });
      final request = await client.getUrl(
        Uri(
          scheme: 'https',
          host: '127.0.0.1',
          port: probeServer.port,
          path: '/__wms_tls_probe',
        ),
      );
      final response = await request.close();
      await response.drain<void>();
      if (response.statusCode != HttpStatus.noContent) {
        throw StateError('TLS certificate probe returned an unexpected response');
      }
    } on Object catch (error) {
      throw StateError(
        'TLS certificate and private key could not complete a verified local handshake: $error',
      );
    } finally {
      client.close(force: true);
      await probeServer?.close(force: true);
    }
  }

  /// Stores host TLS material in platform secure storage, never in SQLite or backups.
  Future<String> configureHostCertificate({
    required String certificatePem,
    required String privateKeyPem,
  }) async {
    if (certificatePem.length > 16000 || privateKeyPem.length > 16000) {
      throw ArgumentError('Certificate or private-key PEM is unexpectedly large');
    }
    if (!privateKeyPem.contains('-----BEGIN PRIVATE KEY-----') &&
        !privateKeyPem.contains('-----BEGIN RSA PRIVATE KEY-----') &&
        !privateKeyPem.contains('-----BEGIN EC PRIVATE KEY-----')) {
      throw const FormatException('A PEM private key is required');
    }
    final fingerprint = DeviceTlsFingerprint.fromCertificatePem(certificatePem);
    final context = SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2;
    try {
      context.useCertificateChainBytes(utf8.encode(certificatePem));
      context.usePrivateKeyBytes(utf8.encode(privateKeyPem));
    } on TlsException catch (error) {
      throw FormatException('Invalid TLS certificate/private key: ${error.message}');
    } on ArgumentError catch (error) {
      throw FormatException('Invalid TLS certificate/private key: $error');
    }
    await _verifyHostTlsPair(context, fingerprint);
    await _storage.write(key: _hostCertificateKey, value: certificatePem);
    await _storage.write(key: _hostPrivateKeyKey, value: privateKeyPem);
    return fingerprint;
  }

  Future<SecurityContext> _hostSecurityContext() async {
    final certificate = await _storage.read(key: _hostCertificateKey);
    final privateKey = await _storage.read(key: _hostPrivateKeyKey);
    if (certificate == null || privateKey == null) {
      throw StateError('The host TLS identity could not be initialized automatically.');
    }
    final context = SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2;
    try {
      context.useCertificateChainBytes(utf8.encode(certificate));
      context.usePrivateKeyBytes(utf8.encode(privateKey));
    } on TlsException catch (error) {
      throw StateError('Host TLS material is invalid: ${error.message}');
    } on ArgumentError catch (error) {
      throw StateError('Host TLS material is invalid: $error');
    }
    return context;
  }

  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return difference == 0;
  }

  Future<String> startHost() async {
    if (_server != null) return _pairingCode!;
    final savedHost = await _storage.read(key: 'wms_sync_host');
    if (savedHost != null) {
      throw StateError('A paired client phone cannot start the warehouse host service');
    }
    // Provision the local TLS identity automatically; no file import is
    // required from the administrator.
    await _ensureHostCertificate();
    final fingerprint = await hostCertificateFingerprint();
    if (fingerprint == null) {
      throw StateError('The automatically generated host identity is unavailable.');
    }
    final tlsContext = await _hostSecurityContext();
    // Re-validate certificate/key correspondence and local TLS handshake on
    // every host start; do not rely only on the earlier import-time check.
    await _verifyHostTlsPair(tlsContext, fingerprint);
    final code = (Random.secure().nextInt(900000) + 100000).toString();
    await _storage.write(key: 'wms_sync_pairing_code', value: code);
    try {
      final db = await WmsDatabase.instance.database;
      await db.insert(
        'sync_protocol_state',
        {'state_key': 'replica_mode', 'state_value': 'host'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      _server = await HttpServer.bindSecure(
        InternetAddress.anyIPv4,
        port,
        tlsContext,
        shared: false,
      );
    } on Object {
      await _storage.delete(key: 'wms_sync_pairing_code');
      rethrow;
    }
    _server!.listen(_handleRequest, onError: (_) {});
    _pairingCode = code;
    _pairedDevicesThisSession = 0;
    _failedPairingAttempts = 0;
    _pairingExpiresAt = DateTime.now().add(const Duration(minutes: 5));
    return code;
  }

  Future<void> stopHost() async {
    await _server?.close(force: true);
    _server = null;
    _pairingCode = null;
    _pairedDevicesThisSession = 0;
    _failedPairingAttempts = 0;
    _pairingExpiresAt = null;
    await _storage.delete(key: 'wms_sync_pairing_code');
  }

  Future<List<String>> localIpv4Addresses() async {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false, type: InternetAddressType.IPv4,
    );
    final addresses = <String>{};
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        if (!address.isLoopback && address.address != '0.0.0.0') {
          addresses.add(address.address);
        }
      }
    }
    return addresses.toList()..sort();
  }

  Future<void> _reply(HttpRequest request, int status, Map<String, Object?> body) async {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.headers.set('Cache-Control', 'no-store');
    request.response.headers.set('X-Content-Type-Options', 'nosniff');
    request.response.write(jsonEncode(body));
    await request.response.close();
  }

  Future<Map<String, dynamic>> _readBody(HttpRequest request) async {
    if (request.contentLength > 8192) {
      throw const FormatException('Request too large');
    }
    final bytes = await request.fold<List<int>>(<int>[], (buffer, chunk) {
      if (buffer.length + chunk.length > 8192) {
        throw const FormatException('Request too large');
      }
      buffer.addAll(chunk);
      return buffer;
    });
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid request');
    }
    return decoded;
  }

  Future<Map<String,Object?>?> _productWriter(HttpRequest request, Database db) async {
    final device=request.headers.value('x-device-id')??'';
    final auth=request.headers.value(HttpHeaders.authorizationHeader)??'';
    final token=auth.startsWith('Bearer ')?auth.substring(7):'';
    final paired=await db.query('sync_devices',where:'device_id=? AND status=?',whereArgs:[device,'approved'],limit:1);
    if(paired.isEmpty||!_constantTimeEquals(paired.first['token_hash'] as String,_hash(token))) return null;
    final session=request.headers.value('x-employee-session')??'';
    final rows=await db.rawQuery("""
      SELECT u.id,CASE WHEN u.is_primary_admin=1 THEN 1 WHEN up.is_allowed IS NOT NULL THEN up.is_allowed WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed ELSE 0 END allowed
      FROM sync_employee_sessions s JOIN users u ON u.id=s.user_id
      LEFT JOIN user_permissions up ON up.user_id=u.id AND up.permission_key='products.manage'
      LEFT JOIN role_permissions rp ON rp.role_id=u.role_id AND rp.permission_key='products.manage'
      WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>? AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash LIMIT 1
    """,[_hash(session),device,DateTime.now().toUtc().toIso8601String()]);
    if(rows.isEmpty||(rows.first['allowed'] as int? ?? 0)!=1) return null;
    return {'device_id':device,'user_id':rows.first['id']};
  }

Future<Map<String,Object?>?> _documentWriter(
    HttpRequest request, Database db, String permissionKey,
  ) async {
    final device=request.headers.value('x-device-id')??'';
    final authorization=request.headers.value(HttpHeaders.authorizationHeader)??'';
    final bearer=authorization.startsWith('Bearer ')?authorization.substring(7):'';
    final devices=await db.query('sync_devices',
      where:'device_id=? AND status=?',whereArgs:[device,'approved'],limit:1);
    if(devices.isEmpty||!_constantTimeEquals(
      devices.first['token_hash'] as String,_hash(bearer),
    )) return null;
    final employee=request.headers.value('x-employee-session')??'';
    final rows=await db.rawQuery("""
      SELECT u.id,u.is_primary_admin,
        CASE WHEN up.is_allowed IS NOT NULL THEN up.is_allowed
             WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed ELSE 0 END AS allowed
      FROM sync_employee_sessions s
      JOIN users u ON u.id=s.user_id
      LEFT JOIN user_permissions up ON up.user_id=u.id AND up.permission_key=?
      LEFT JOIN role_permissions rp ON rp.role_id=u.role_id AND rp.permission_key=?
      WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>?
        AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash
      LIMIT 1
    """,[permissionKey,permissionKey,_hash(employee),device,
      DateTime.now().toUtc().toIso8601String()]);
    if(rows.isEmpty) return null;
    final row=rows.first;
    if((row['is_primary_admin'] as int? ?? 0)!=1 &&
       (row['allowed'] as int? ?? 0)!=1) return null;
    return {'device_id':device,'user_id':row['id']};
  }

  Future<void> _remoteDocumentDraft(HttpRequest request, Database db) async {
    final body=await _readBody(request);
    final kind=(body['kind']??'').toString();
    if(kind!='receipt'&&kind!='issue') {
      await _reply(request,HttpStatus.badRequest,{'error':'Only receipt and issue drafts are supported'});
      return;
    }
    final permission=kind=='receipt'?'receipt.create':'issue.create';
    final actor=await _documentWriter(request,db,permission);
    if(actor==null) {
      await _reply(request,HttpStatus.forbidden,{'error':'Valid host session and $permission permission required'});
      return;
    }
    final key=request.headers.value('idempotency-key')??'';
    if(key.length<16||key.length>128) {
      await _reply(request,HttpStatus.badRequest,{'error':'Idempotency-Key required'});
      return;
    }
    final partyType=(body['party_type']??'').toString();
    final partyName=(body['party_name']??'').toString().trim();
    final expectedPartyType=kind=='receipt'?'supplier':'customer';
    final rawLines=body['lines'];
    if(partyType!=expectedPartyType||partyName.isEmpty||partyName.length>200||
       rawLines is! List||rawLines.isEmpty||rawLines.length>100) {
      await _reply(request,HttpStatus.badRequest,{'error':'Invalid party or document lines'});
      return;
    }
    final now=DateTime.now().toUtc().toIso8601String();
    final device=actor['device_id'] as String;
    final fingerprint=_hash(jsonEncode({'kind':kind,'body':body}));
    final result=await db.transaction<Map<String,Object?>>((tx) async {
      final replay=await tx.query('sync_request_idempotency',
        where:'device_id=? AND idempotency_key=?',whereArgs:[device,key],limit:1);
      if(replay.isNotEmpty) {
        final previous=replay.first;
        if(previous['actor_user_id']!=actor['user_id']||
           previous['request_fingerprint']!=fingerprint) {
          return <String,Object?>{'_idempotency_conflict':true};
        }
        return Map<String,Object?>.from(
          jsonDecode(previous['response_json'] as String) as Map,
        );
      }
      final partyTable=kind=='receipt'?'suppliers':'customers';
      final parties=await tx.query(partyTable,
        where:'name=? AND is_active=1',whereArgs:[partyName],limit:2);
      if(parties.length!=1) throw StateError(
        parties.isEmpty?'Active $expectedPartyType not found':'Party name is ambiguous; select a unique party',
      );
      final locations=await tx.query('stock_locations',
        columns:['id'],where:'code=? AND is_active=1',
        whereArgs:['COMMERCIAL_MAIN'],limit:1);
      if(locations.isEmpty) throw StateError('Commercial stock location is unavailable');
      final stamp=DateTime.now().microsecondsSinceEpoch;
      final docNo='${kind=='receipt'?'RCV':'ISS'}-$stamp';
      final docId=await tx.insert('documents',{
        'document_no':docNo,'kind':kind,'document_type':'standard',
        'status':'draft','party_type':partyType,'party_id':parties.first['id'],
        'party_name_snapshot':partyName,'stock_location_id':locations.first['id'],
        'notes':(body['notes']??'').toString().trim(),
        'created_by':actor['user_id'],'created_at':now,
      });
      for(final raw in rawLines) {
        if(raw is! Map) throw ArgumentError('Invalid document line');
        final productUid=(raw['product_sync_uid']??'').toString();
        final unitName=(raw['unit_name']??'').toString().trim();
        final quantity=raw['quantity'];
        if(!RegExp(r'^[a-fA-F0-9]{32}
    final actor=await _productWriter(request,db);
    if(actor==null){await _reply(request,HttpStatus.forbidden,{'error':'Valid host session and products.manage permission required'});return;}
    final key=request.headers.value('idempotency-key')??'';
    if(key.length<16||key.length>128){await _reply(request,HttpStatus.badRequest,{'error':'Idempotency-Key required'});return;}
    final device=actor['device_id'];
    final body=action=='deactivate'?<String,dynamic>{}:await _readBody(request);
    final now=DateTime.now().toUtc().toIso8601String();
    final out=await db.transaction<Map<String,Object?>>((tx) async {
      final requestFingerprint = _hash(jsonEncode({
        'action': action,
        'product_sync_uid': uid,
        'body': body,
      }));
      final replay=await tx.query('sync_request_idempotency',where:'device_id=? AND idempotency_key=?',whereArgs:[device,key],limit:1);
      if(replay.isNotEmpty) {
        final previous = replay.first;
        if ((previous['actor_user_id'] as int?) != actor['user_id'] ||
            previous['request_fingerprint'] != requestFingerprint) {
          return <String,Object?>{'_idempotency_conflict': true};
        }
        return Map<String,Object?>.from(jsonDecode(previous['response_json'] as String) as Map);
      }
      final rows=uid==null?<Map<String,Object?>>[]:await tx.query('products',where:'sync_uid=?',whereArgs:[uid],limit:1);
      if(action!='create'&&rows.isEmpty)throw StateError('Product not found');
      int productId;
      if(action=='deactivate'){
        productId=rows.first['id'] as int;
        await tx.update('products',{'is_active':0,'updated_at':now},where:'id=?',whereArgs:[productId]);
      }else{
        final name=(body['name']??'').toString().trim(),base=(body['base_unit_name']??'').toString().trim();
        final mode=(body['tracking_mode']??'count').toString(),code=(body['code']??'').toString().trim(),category=(body['category']??'').toString().trim();
        final purchase=body['purchase_price_minor']??0,issue=body['issue_price_minor']??0,minimum=body['min_stock_base']??0,raw=body['units'];
        if(name.isEmpty||base.isEmpty||!{'count','weight','volume'}.contains(mode)||purchase is! int||purchase<0||issue is! int||issue<0||minimum is! num||!minimum.isFinite||minimum<0||raw is! List||raw.isEmpty||raw.length>80)throw ArgumentError('Invalid product fields');
        final units=<Map<String,Object?>>[];final seen=<String>{};var purchaseUnits=0;
        for(final item in raw){if(item is! Map)throw ArgumentError('Invalid unit');final n=(item['unit_name']??'').toString().trim(),f=item['factor_to_base'],p=item['sale_price_minor']??0;final buy=item['is_purchase_unit']==true;if(n.isEmpty||!seen.add(n.toLowerCase())||f is! num||!f.isFinite||f<=0||p is! int||p<0)throw ArgumentError('Invalid unit');if(buy)purchaseUnits++;units.add({'unit_name':n,'factor_to_base':f.toDouble(),'sale_price_minor':p,'is_purchase_unit':buy});}
        final baseUnit = units.firstWhere(
          (unit) => (unit['unit_name'] as String).toLowerCase() == base.toLowerCase(),
        );
        if (!seen.contains(base.toLowerCase()) ||
            baseUnit['factor_to_base'] != 1.0 ||
            purchaseUnits != 1) {
          throw ArgumentError(
            'Base unit must have conversion factor 1 and exactly one purchase unit is required',
          );
        }
        final stable=uid??_randomHex(16);
        if(action=='create'){
          productId=await tx.insert('products',{'sync_uid':stable,'code':code.isEmpty?null:code,'name':name,'category':category.isEmpty?null:category,'base_unit_name':base,'tracking_mode':mode,'purchase_price_minor':purchase,'issue_price_minor':issue,'min_stock_base':minimum,'is_active':1,'approval_status':'approved','approved_by':actor['user_id'],'approved_at':now,'created_at':now,'updated_at':now});
        }else{
          productId=rows.first['id'] as int;
          await tx.update('products',{'code':code.isEmpty?null:code,'name':name,'category':category.isEmpty?null:category,'base_unit_name':base,'tracking_mode':mode,'purchase_price_minor':purchase,'issue_price_minor':issue,'min_stock_base':minimum,'is_active':1,'approval_status':'approved','approved_by':actor['user_id'],'approved_at':now,'updated_at':now},where:'id=?',whereArgs:[productId]);
          // Preserve existing unit rows and their stable sync_uid values.
          // The UNIQUE(product_id, unit_name) constraint forbids deactivate-and-reinsert
          // when an edited product keeps the same unit names.
          final existingUnits = await tx.query(
            'product_units',
            where: 'product_id=?',
            whereArgs: [productId],
          );
          final incomingNames = units
              .map((unit) => (unit['unit_name'] as String).toLowerCase())
              .toSet();
          for (final existing in existingUnits) {
            final existingName = (existing['unit_name'] as String).toLowerCase();
            if (!incomingNames.contains(existingName)) {
              await tx.update(
                'product_units',
                {'is_active': 0},
                where: 'id=?',
                whereArgs: [existing['id']],
              );
            }
          }
          await tx.delete('product_aliases',where:'product_id=?',whereArgs:[productId]);
        }
        // Release the partial unique purchase-unit index before assigning
        // the incoming purchase unit. This allows changing the purchase unit
        // without depending on the order of units in the request.
        await tx.update(
          'product_units',
          {'is_purchase_unit': 0},
          where: 'product_id=?',
          whereArgs: [productId],
        );
        for (var i = 0; i < units.length; i++) {
          final unit = units[i];
          final existing = action == 'update'
              ? await tx.query(
                  'product_units',
                  where: 'product_id=? AND unit_name=?',
                  whereArgs: [productId, unit['unit_name']],
                  limit: 1,
                )
              : <Map<String, Object?>>[];
          final values = <String, Object?>{
            'factor_to_base': unit['factor_to_base'],
            'sort_order': i,
            'sale_price_minor': unit['sale_price_minor'],
            'is_purchase_unit': unit['is_purchase_unit'] == true ? 1 : 0,
            'is_active': 1,
          };
          if (existing.isEmpty) {
            await tx.insert('product_units', {
              'sync_uid': _randomHex(16),
              'product_id': productId,
              'unit_name': unit['unit_name'],
              ...values,
              'created_at': now,
            });
          } else {
            await tx.update(
              'product_units',
              values,
              where: 'id=?',
              whereArgs: [existing.first['id']],
            );
          }
        }
        final aliases=body['aliases']??[];
        if(aliases is! List||aliases.length>100)throw ArgumentError('Invalid aliases');
        for(final a in aliases){if(a is! String||a.trim().isEmpty||a.trim().length>120)throw ArgumentError('Invalid alias');await tx.insert('product_aliases',{'product_id':productId,'alias':a.trim(),'created_at':now},conflictAlgorithm:ConflictAlgorithm.ignore);}
        await tx.insert('audit_log',{'entity_type':'product','entity_id':productId,'action':action=='create'?'remote_created':'remote_updated','actor_id':actor['user_id'],'details':jsonEncode({'device_id':device,'product_sync_uid':stable,'before_digest':rows.isEmpty?null:_hash(jsonEncode(rows.first)),'after_digest':_hash(jsonEncode(body))}),'created_at':now});
        final result={'status':action=='create'?'created':'updated','product_sync_uid':stable};
        await tx.insert('sync_request_idempotency',{'device_id':device,'idempotency_key':key,'actor_user_id':actor['user_id'],'request_fingerprint':requestFingerprint,'response_json':jsonEncode(result),'created_at':now});
        return result;
      }
      await tx.insert('audit_log',{'entity_type':'product','entity_id':productId,'action':'remote_deactivated','actor_id':actor['user_id'],'details':jsonEncode({'device_id':device,'product_sync_uid':uid,'before_digest':_hash(jsonEncode(rows.first))}),'created_at':now});
      final result={'status':'deactivated','product_sync_uid':uid};
      await tx.insert('sync_request_idempotency',{'device_id':device,'idempotency_key':key,'actor_user_id':actor['user_id'],'request_fingerprint':requestFingerprint,'response_json':jsonEncode(result),'created_at':now});
      return result;
    });
    if (out['_idempotency_conflict'] == true) {
      await _reply(request, HttpStatus.conflict, {
        'error': 'Idempotency key was already used for a different actor or request',
      });
      return;
    }
    await _reply(request,HttpStatus.ok,out);
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (request.method == 'GET' && request.uri.path == '/v1/health') {
        await _reply(request, HttpStatus.ok, {
          'service': 'NaeemSoft-WMS local device gateway',
          'protocol': 1, 'status': 'online',
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/register') {
        final body = await _readBody(request);
        final suppliedCode = (body['pairing_code'] ?? '').toString();
        final expectedCode = await _storage.read(key: 'wms_sync_pairing_code');
        final deviceId = (body['device_id'] ?? '').toString().trim();
        final label = (body['device_label'] ?? '').toString().trim();
        final role = (body['device_role'] ?? '').toString();
        if (expectedCode == null || _pairingExpiresAt == null ||
            DateTime.now().isAfter(_pairingExpiresAt!) || _failedPairingAttempts >= 10 ||
            suppliedCode.length != 6 ||
            !_constantTimeEquals(_hash(suppliedCode), _hash(expectedCode))) {
          _failedPairingAttempts++;
          await _reply(request, HttpStatus.unauthorized, {'error': 'Invalid or expired pairing code'});
          return;
        }
        if (deviceId.length < 16 || deviceId.length > 96 || label.isEmpty ||
            label.length > 80 || !{'cashier','inventory'}.contains(role)) {
          await _reply(request, HttpStatus.badRequest, {'error': 'Invalid device registration details'});
          return;
        }
        if (_pairedDevicesThisSession >= 2) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Pairing session has reached its two-device limit'});
          return;
        }
        final db = await WmsDatabase.instance.database;
        final token = _randomHex(32);
        final now = DateTime.now().toUtc().toIso8601String();
        await db.insert('sync_devices', {
          'device_id': deviceId, 'device_label': label,
          'device_role': role, 'token_hash': _hash(token),
          'status': 'pending', 'created_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.abort);
        _pairedDevicesThisSession++;
        if (_pairedDevicesThisSession >= 2) {
          await _storage.delete(key: 'wms_sync_pairing_code');
        }
        await _reply(request, HttpStatus.ok, {
          'status': 'pending', 'device_id': deviceId,
          'device_token': token,
          'message': 'Waiting for administrator approval',
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/device-status') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final rows = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (rows.isEmpty || !_constantTimeEquals(
          rows.first['token_hash'] as String, _hash(bearer),
        )) {
          await _reply(request, HttpStatus.unauthorized, {'error': 'Device authentication failed'});
          return;
        }
        final row = rows.first;
        if (row['status'] == 'revoked') {
          await _reply(request, HttpStatus.forbidden, {'status': 'revoked'});
          return;
        }
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'status': row['status'], 'device_role': row['device_role'],
          'server': 'NaeemSoft-WMS', 'protocol': 1,
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/employee-login') {
        final body = await _readBody(request);
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'An approved paired device is required'});
          return;
        }

        final now = DateTime.now().toUtc();
        final failures = (_employeeLoginFailures[deviceId] ?? <DateTime>[])
          .where((time) => now.difference(time) < const Duration(minutes: 10))
          .toList();
        if (failures.length >= 5) {
          _employeeLoginFailures[deviceId] = failures;
          await _reply(request, HttpStatus.tooManyRequests,
            {'error': 'Too many sign-in attempts. Wait ten minutes and retry.'});
          return;
        }

        final username = (body['username'] ?? '').toString().trim();
        final password = (body['password'] ?? '').toString();
        if (username.isEmpty || username.length > 120 ||
            password.isEmpty || password.length > 1024) {
          await _reply(request, HttpStatus.badRequest,
            {'error': 'Invalid sign-in details'});
          return;
        }
        final users = await db.query('users',
          where: 'username=? AND is_active=1',
          whereArgs: [username], limit: 1);
        if (users.isEmpty) {
          failures.add(now);
          _employeeLoginFailures[deviceId] = failures;
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'Invalid username or password, or account disabled'});
          return;
        }
        final employee = users.first;
        final passwordHash = employee['password_hash'] as String? ?? '';
        final passwordSalt = employee['password_salt'] as String? ?? '';
        final validPassword = await PasswordSecurity.verify(
          password: password, storedHash: passwordHash,
          storedSalt: passwordSalt,
        );
        if (!validPassword) {
          failures.add(now);
          _employeeLoginFailures[deviceId] = failures;
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'Invalid username or password, or account disabled'});
          return;
        }

        // Do not create or restore a local user session on the client.
        // The host issues a random, expiring session and stores only its hash.
        final sessionToken = _randomHex(32);
        final sessionExpiry = now.add(const Duration(hours: 12));
        await db.insert('sync_employee_sessions', {
          'token_hash': _hash(sessionToken),
          'device_id': deviceId,
          'user_id': employee['id'],
          'password_hash_snapshot': passwordHash,
          'created_at': now.toIso8601String(),
          'expires_at': sessionExpiry.toIso8601String(),
        });
        _employeeLoginFailures.remove(deviceId);
        await db.update('sync_devices', {
          'last_seen_at': now.toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'status': 'authenticated',
          'session_token': sessionToken,
          'expires_at': sessionExpiry.toIso8601String(),
          'employee': {
            'id': employee['id'],
            'username': employee['username'],
            'full_name': employee['full_name'],
            'role_id': employee['role_id'],
            'department_id': employee['department_id'],
          },
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/employee-session') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeAuthorization =
            request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final sessions = await db.rawQuery("""
          SELECT s.expires_at,u.id,u.username,u.full_name,u.role_id,u.department_id
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [_hash(employeeAuthorization), deviceId, DateTime.now().toUtc().toIso8601String()]);
        if (sessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'status': 'session_expired'});
          return;
        }
        await _reply(request, HttpStatus.ok, {
          'status': 'authenticated',
          'expires_at': sessions.first['expires_at'],
          'employee': {
            'id': sessions.first['id'],
            'username': sessions.first['username'],
            'full_name': sessions.first['full_name'],
            'role_id': sessions.first['role_id'],
            'department_id': sessions.first['department_id'],
          },
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/employee-logout') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeAuthorization =
            request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        await db.delete('sync_employee_sessions',
          where: 'token_hash=? AND device_id=?',
          whereArgs: [_hash(employeeAuthorization), deviceId]);
        await _reply(request, HttpStatus.ok, {'status': 'signed_out'});
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/runtime/bootstrap') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeToken = request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final sessions = await db.rawQuery("""
          SELECT u.id,u.username,u.full_name,u.role_id,u.department_id,
                 u.is_primary_admin,r.name AS role_name,s.expires_at
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          LEFT JOIN roles r ON r.id=u.role_id
          WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>?
            AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (sessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final employee = sessions.first;
        final permissionRows = await db.rawQuery("""
          SELECT p.permission_key,
            CASE
              WHEN up.is_allowed IS NOT NULL THEN up.is_allowed
              WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed
              ELSE 0
            END AS is_allowed
          FROM permissions p
          LEFT JOIN user_permissions up
            ON up.user_id=? AND up.permission_key=p.permission_key
          LEFT JOIN role_permissions rp
            ON rp.role_id=? AND rp.permission_key=p.permission_key
          ORDER BY p.module,p.permission_key
        """, [employee['id'], employee['role_id']]);
        final settingsRows = await db.query('app_settings',
          where: """setting_key IN (
            'company_name','company_phone','company_email','company_country',
            'company_city','company_area','company_address','company_website',
            'company_registration','currency','currency_country',
            'currency_minor_digits','language'
          )""");
        final settings = <String,String>{
          for (final row in settingsRows)
            row['setting_key'] as String: row['setting_value'] as String,
        };
        final countRows = await db.rawQuery("""
          SELECT
            (SELECT COUNT(*) FROM products
              WHERE is_active=1 AND approval_status='approved') AS active_products,
            (SELECT COUNT(*) FROM products
              WHERE approval_status='pending') AS pending_products,
            (SELECT COUNT(*) FROM documents
              WHERE status='pending_approval') AS pending_documents,
            (SELECT COUNT(*) FROM suppliers WHERE is_active=1) AS active_suppliers,
            (SELECT COUNT(*) FROM customers WHERE is_active=1) AS active_customers,
            (SELECT COUNT(*) FROM documents
              WHERE status='approved') AS approved_documents
        """);
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'employee': {
            'username': employee['username'],
            'full_name': employee['full_name'],
            'role_name': employee['role_name'],
            'is_primary_admin': employee['is_primary_admin'] == 1,
            'expires_at': employee['expires_at'],
          },
          'permissions': {
            for (final row in permissionRows)
              row['permission_key'] as String: row['is_allowed'] == 1,
          },
          'settings': settings,
          'counters': countRows.first,
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/catalog/snapshot') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (devices.isEmpty || devices.first['status'] != 'approved' ||
            !_constantTimeEquals(devices.first['token_hash'] as String, _hash(bearer))) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
          return;
        }
        final employeeSessionToken =
            request.headers.value('x-employee-session') ?? '';
        final employeeSessions = await db.rawQuery("""
          SELECT s.token_hash
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeSessionToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (employeeSessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        // Expose stable cross-device identities only. Host-local SQLite
        // integer IDs and approval actor IDs must never leave the host.
        final products = await db.query(
          'products',
          columns: [
            'sync_uid',
            'code',
            'name',
            'category',
            'base_unit_name',
            'tracking_mode',
            'purchase_price_minor',
            'issue_price_minor',
            'min_stock_base',
            'is_active',
            'approval_status',
            'approved_at',
            'created_at',
            'updated_at',
          ],
          where: "is_active=1 AND approval_status='approved'",
          orderBy: 'sync_uid',
        );
        final units = await db.rawQuery("""
          SELECT u.sync_uid,p.sync_uid AS product_sync_uid,
                 u.unit_name,u.factor_to_base,u.sort_order,u.sale_price_minor,
                 u.is_purchase_unit,u.is_active,u.created_at
          FROM product_units u JOIN products p ON p.id=u.product_id
          WHERE p.is_active=1 AND p.approval_status='approved' AND u.is_active=1
          ORDER BY p.sync_uid,u.sort_order,u.id
        """);
        final aliases = await db.rawQuery("""
          SELECT a.alias,p.sync_uid AS product_sync_uid
          FROM product_aliases a JOIN products p ON p.id=a.product_id
          WHERE p.is_active=1 AND p.approval_status='approved'
          ORDER BY p.sync_uid,a.alias
        """);
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'products': products,
          'units': units,
          'aliases': aliases,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/documents/snapshot') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeToken = request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final actors = await db.rawQuery("""
          SELECT u.id,u.role_id
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>?
            AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (actors.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final actor = actors.first;
        final permissionRows = await db.rawQuery("""
          SELECT CASE
            WHEN up.is_allowed IS NOT NULL THEN up.is_allowed
            WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed
            ELSE 0
          END AS allowed
          FROM users u
          LEFT JOIN user_permissions up
            ON up.user_id=u.id AND up.permission_key='documents.view'
          LEFT JOIN role_permissions rp
            ON rp.role_id=u.role_id AND rp.permission_key='documents.view'
          WHERE u.id=? AND u.is_active=1
          LIMIT 1
        """, [actor['id']]);
        if (permissionRows.isEmpty ||
            (permissionRows.first['allowed'] as int? ?? 0) != 1) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'documents.view permission required'});
          return;
        }
        final requestedLimit =
            int.tryParse(request.uri.queryParameters['limit'] ?? '') ?? 100;
        final limit = requestedLimit.clamp(1, 200).toInt();
        final documents = await db.query('documents',
          columns: [
            'id','document_no','kind','document_type','status','party_type',
            'party_name_snapshot','notes','created_at',
            'submitted_at','approved_at','rejection_reason','delivery_status',
            'delivered_at','recipient_name','recipient_signature_note',
          ],
          orderBy: 'created_at DESC,id DESC', limit: limit);
        final ids = documents.map((row) => row['id'] as int).toList();
        final linesByDocument = <int,List<Map<String,Object?>>>{};
        final historyByDocument = <int,List<Map<String,Object?>>>{};
        if (ids.isNotEmpty) {
          final placeholders = List.filled(ids.length, '?').join(',');
          final lines = await db.rawQuery("""
            SELECT l.document_id,p.sync_uid AS product_sync_uid,
              l.product_name_snapshot,l.unit_name_snapshot,l.entered_quantity,
              l.factor_to_base_snapshot,l.base_quantity,l.unit_price_minor,
              l.packaging_note
            FROM document_lines l
            JOIN products p ON p.id=l.product_id
            WHERE l.document_id IN ($placeholders)
            ORDER BY l.document_id,l.id
          """, ids);
          for (final line in lines) {
            final documentId = line['document_id'] as int;
            linesByDocument.putIfAbsent(documentId, () => []).add(
              Map<String,Object?>.from(line)..remove('document_id'),
            );
          }
          final history = await db.rawQuery("""
            SELECT document_id,action,actor_name_snapshot,notes,created_at
            FROM approval_history
            WHERE document_id IN ($placeholders)
            ORDER BY document_id,created_at,id
          """, ids);
          for (final event in history) {
            final documentId = event['document_id'] as int;
            historyByDocument.putIfAbsent(documentId, () => []).add(
              Map<String,Object?>.from(event)..remove('document_id'),
            );
          }
        }
        final result = documents.map((document) {
          final id = document['id'] as int;
          final row = Map<String,Object?>.from(document)..remove('id');
          row['lines'] = linesByDocument[id] ?? <Map<String,Object?>>[];
          row['approval_history'] =
              historyByDocument[id] ?? <Map<String,Object?>>[];
          return row;
        }).toList();
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'documents': result,
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/inventory/snapshot') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeToken = request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final actors = await db.rawQuery("""
          SELECT u.id,u.role_id
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>?
            AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (actors.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final actor = actors.first;
        final permissionRows = await db.rawQuery("""
          SELECT CASE
            WHEN up.is_allowed IS NOT NULL THEN up.is_allowed
            WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed
            ELSE 0
          END AS allowed
          FROM users u
          LEFT JOIN user_permissions up
            ON up.user_id=u.id AND up.permission_key='stock.count'
          LEFT JOIN role_permissions rp
            ON rp.role_id=u.role_id AND rp.permission_key='stock.count'
          WHERE u.id=? AND u.is_active=1
          LIMIT 1
        """, [actor['id']]);
        if (permissionRows.isEmpty ||
            (permissionRows.first['allowed'] as int? ?? 0) != 1) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'stock.count permission required'});
          return;
        }
        final inventory = await db.rawQuery("""
          SELECT p.sync_uid,p.code,p.name,p.category,p.base_unit_name,
                 p.min_stock_base,
                 COALESCE((
                   SELECT SUM(CASE WHEN m.direction='IN'
                     THEN m.quantity_base ELSE -m.quantity_base END)
                   FROM stock_movements m
                   WHERE m.product_id=p.id
                 ),0) - COALESCE((
                   SELECT SUM(CASE
                     WHEN e.action='flag' THEN e.quantity_base
                     WHEN e.action IN ('write_off','restore') THEN -e.quantity_base
                     ELSE 0 END)
                   FROM hr_inventory_condition_events e
                   WHERE e.product_id=p.id AND e.condition_type='damaged'
                 ),0) AS available_base
          FROM products p
          WHERE p.is_active=1 AND p.approval_status='approved'
          ORDER BY p.name COLLATE NOCASE,p.sync_uid
        """);
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'inventory': inventory,
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/replica/changes') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (devices.isEmpty || devices.first['status'] != 'approved' ||
            !_constantTimeEquals(devices.first['token_hash'] as String, _hash(bearer))) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
          return;
        }
        final employeeSessionToken =
            request.headers.value('x-employee-session') ?? '';
        final employeeSessions = await db.rawQuery("""
          SELECT s.token_hash
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeSessionToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (employeeSessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final after = int.tryParse(request.uri.queryParameters['after'] ?? '') ?? 0;
        final requestedLimit = int.tryParse(request.uri.queryParameters['limit'] ?? '') ?? 200;
        if (after < 0) {
          await _reply(request, HttpStatus.badRequest, {'error': 'Invalid replica cursor'});
          return;
        }
        final limit = requestedLimit.clamp(1, 500).toInt();
        final changes = await db.query('sync_replica_change_log',
          where: 'sequence>?', whereArgs: [after],
          orderBy: 'sequence ASC', limit: limit);
        final next = changes.isEmpty
            ? after
            : changes.last['sequence'] as int;
        final more = await db.rawQuery(
          'SELECT 1 FROM sync_replica_change_log WHERE sequence>? LIMIT 1',
          [next],
        );
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'changes': changes,
          'next_sequence': next,
          'has_more': more.isNotEmpty,
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/replica/ack') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (devices.isEmpty || devices.first['status'] != 'approved' ||
            !_constantTimeEquals(devices.first['token_hash'] as String, _hash(bearer))) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
          return;
        }
        final employeeSessionToken =
            request.headers.value('x-employee-session') ?? '';
        final employeeSessions = await db.rawQuery("""
          SELECT s.token_hash
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeSessionToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (employeeSessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final body = await _readBody(request);
        final sequence = body['sequence'];
        if (sequence is! int || sequence < 0) {
          await _reply(request, HttpStatus.badRequest, {'error': 'Invalid acknowledgement sequence'});
          return;
        }
        final maximum = await db.rawQuery(
          'SELECT COALESCE(MAX(sequence),0) AS maximum FROM sync_replica_change_log',
        );
        final maxSequence = maximum.first['maximum'] as int;
        if (sequence > maxSequence) {
          await _reply(request, HttpStatus.conflict, {'error': 'Cannot acknowledge unseen replica changes'});
          return;
        }
        final existing = await db.query('sync_replica_peer_cursors',
          where: 'peer_device_id=?', whereArgs: [deviceId], limit: 1);
        final previous = existing.isEmpty
            ? 0
            : existing.first['acknowledged_sequence'] as int;
        if (sequence < previous) {
          await _reply(request, HttpStatus.conflict, {'error': 'Replica acknowledgement cannot move backwards'});
          return;
        }
        await db.insert('sync_replica_peer_cursors', {
          'peer_device_id': deviceId,
          'acknowledged_sequence': sequence,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await _reply(request, HttpStatus.ok, {
          'status': 'acknowledged',
          'sequence': sequence,
        });
        return;
      }
      if(request.method=='GET'&&request.uri.path=='/v1/products/permission'){
        final db=await WmsDatabase.instance.database;
        final actor=await _productWriter(request,db);
        await _reply(request,HttpStatus.ok,{'can_manage':actor!=null});
        return;
      }
      if(request.method=='POST'&&request.uri.path=='/v1/documents/drafts'){final db=await WmsDatabase.instance.database;await _remoteDocumentDraft(request,db);return;}
      if(request.method=='POST'&&request.uri.path=='/v1/products'){final db=await WmsDatabase.instance.database;await _remoteProductWrite(request,db,'create',null);return;}
      final productMatch=RegExp(r'^/v1/products/([a-fA-F0-9]{32})(/deactivate)?$').firstMatch(request.uri.path);
      if(productMatch!=null&&((request.method=='PUT'&&productMatch.group(2)==null)||(request.method=='POST'&&productMatch.group(2)=='/deactivate'))){final db=await WmsDatabase.instance.database;await _remoteProductWrite(request,db,productMatch.group(2)==null?'update':'deactivate',productMatch.group(1));return;}
      await _reply(request, HttpStatus.notFound, {'error': 'Endpoint not found'});
    } catch (error) {
      try {
        await _reply(request, HttpStatus.badRequest, {'error': error.toString()});
      } catch (_) {
        try { await request.response.close(); } catch (_) {}
      }
    }
  }

  Future<List<Map<String,Object?>>> registeredDevices() async {
    final db = await WmsDatabase.instance.database;
    return db.query('sync_devices', orderBy: 'created_at DESC');
  }

  Future<void> setDeviceStatus({
    required int id, required String status, required int adminId,
    String? deviceRole,
  }) async {
    if (!{'approved','revoked'}.contains(status)) throw ArgumentError('Invalid device status');
    if (deviceRole != null && !{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final db = await WmsDatabase.instance.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'sync_devices',
        where: 'id=?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Device not found');
      final device = rows.first;
      final previousStatus = device['status']?.toString() ?? 'unknown';
      final now = DateTime.now().toUtc().toIso8601String();
      await txn.update('sync_devices', {
        'status': status,
        'approved_by': adminId,
        'approved_at': status == 'approved' ? now : null,
        if (deviceRole != null) 'device_role': deviceRole,
      }, where: 'id=?', whereArgs: [id]);
      await txn.insert('audit_log', {
        'entity_type': 'sync_device',
        'entity_id': id,
        'action': status == 'approved' ? 'device_approved' : 'device_revoked',
        'actor_id': adminId,
        'details': 'Device ${device['device_label'] ?? device['device_id']}: $previousStatus -> $status',
        'created_at': now,
      });
    });
  }

  Future<Map<String,Object?>> registerWithHost({
    required String host, required String pairingCode,
    required String deviceLabel, required String deviceRole,
    required String certificateFingerprint,
  }) async {
    final normalized = host.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.port != port ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty) {
      throw ArgumentError('A verified https:// host endpoint is required; cleartext HTTP is disabled.');
    }
    final pin = DeviceTlsFingerprint.normalize(certificateFingerprint);
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    if (deviceLabel.trim().isEmpty) throw ArgumentError('Device label is required');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = _newPinnedLocalClient(pin);
    try {
      final request = await client.postUrl(uri.replace(path: '/v1/register'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({
        'pairing_code': pairingCode.trim(), 'device_id': deviceId,
        'device_label': deviceLabel.trim(), 'device_role': deviceRole,
      }));
      final response = await request.close();
      final payload = jsonDecode(await utf8.decoder.bind(response).join()) as Map<String, dynamic>;
      if (response.statusCode != HttpStatus.ok) {
        throw StateError(payload['error']?.toString() ?? 'Pairing failed');
      }
      final deviceToken = payload['device_token']?.toString() ?? '';
      if (deviceToken.length < 32) {
        throw StateError('Host returned an invalid device credential');
      }
      // Persist the client marker first. If any later secure-storage write
      // fails, the next startup still fails closed instead of opening a local
      // warehouse database on a device that has begun host enrollment.
      await _storage.write(key: 'wms_sync_host', value: normalized);
      await _storage.write(key: _clientFingerprintKey, value: pin);
      await _storage.write(key: 'wms_sync_device_id', value: deviceId);
      await _storage.write(key: 'wms_sync_device_token', value: deviceToken);
      await _storage.write(key: 'wms_sync_device_label', value: deviceLabel.trim());
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  /// Reads the host catalog into memory for a read-only remote view.
  /// This method never opens WmsDatabase or writes catalog rows locally.
  Future<Map<String,Object?>> fetchRemoteProductCatalog() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/catalog/snapshot');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final body = await utf8.decoder.bind(response).join();
      final decoded = jsonDecode(body);
      if (response.statusCode != HttpStatus.ok || decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 || decoded['products'] is! List ||
          decoded['units'] is! List || decoded['aliases'] is! List) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        throw StateError(message ?? 'Unable to read the host product catalog');
      }
      return <String,Object?>{
        'products': (decoded['products'] as List)
            .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList(),
        'units': (decoded['units'] as List)
            .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList(),
        'aliases': (decoded['aliases'] as List)
            .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList(),
        'generated_at': decoded['generated_at']?.toString(),
      };
    } finally {
      client.close(force: true);
    }
  }

  /// Reads live stock balances from the authoritative host. No local DB access.
  /// The host enforces the employee's stock.count permission on every request.
  /// Reads recent warehouse documents from the host; never accesses local WMS data.
  Future<Map<String,Object?>> fetchRemoteDocumentsSnapshot({int limit = 100}) async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/documents/snapshot',
      queryParameters: {'limit': limit.clamp(1, 200).toString()},
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['documents'] is! List) {
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Unable to read host documents');
      }
      return <String,Object?>{
        'documents': (decoded['documents'] as List)
            .whereType<Map>()
            .map((row) => Map<String,Object?>.from(row))
            .toList(),
        'generated_at': decoded['generated_at']?.toString(),
      };
    } finally {
      client.close(force: true);
    }
  }

  /// Creates a host-owned receipt/issue draft. This never writes a local DB.
  /// The caller must retain and reuse the same idempotency key for retries.
  Future<Map<String,Object?>> createRemoteDocumentDraft({
    required Map<String,Object?> payload,
    required String idempotencyKey,
  }) async {
    if(idempotencyKey.trim().length<16||idempotencyKey.length>128) {
      throw ArgumentError('A 16-128 character idempotency key is required');
    }
    final host=await _storage.read(key:'wms_sync_host');
    final deviceId=await _storage.read(key:'wms_sync_device_id');
    final deviceToken=await _storage.read(key:'wms_sync_device_token');
    final employeeToken=await _storage.read(key:'wms_sync_employee_session_token');
    if(host==null||deviceId==null||deviceToken==null||employeeToken==null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri=(await _localHostUri(host)).replace(path:'/v1/documents/drafts');
    final client=_newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request=await client.postUrl(uri);
      request.headers.contentType=ContentType.json;
      request.headers.set('x-device-id',deviceId);
      request.headers.set(HttpHeaders.authorizationHeader,'Bearer $deviceToken');
      request.headers.set('x-employee-session',employeeToken);
      request.headers.set('idempotency-key',idempotencyKey);
      request.write(jsonEncode(payload));
      final response=await request.close();
      final decoded=jsonDecode(await utf8.decoder.bind(response).join());
      if(response.statusCode!=HttpStatus.ok||decoded is! Map<String,dynamic>||
         decoded['status']!='created'||decoded['document_no'] is! String) {
        if(response.statusCode==HttpStatus.unauthorized) {
          await _storage.delete(key:'wms_sync_employee_session_token');
        }
        final message=decoded is Map?decoded['error']?.toString():null;
        throw StateError(message??'Unable to create host document draft');
      }
      return Map<String,Object?>.from(decoded);
    } finally {
      client.close(force:true);
    }
  }

  Future<Map<String,Object?>> fetchRemoteInventorySnapshot() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/inventory/snapshot',
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['inventory'] is! List) {
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        final message = decoded is Map
            ? decoded['error']?.toString()
            : null;
        throw StateError(message ?? 'Unable to read host inventory snapshot');
      }
      return <String,Object?>{
        'inventory': (decoded['inventory'] as List)
            .whereType<Map>()
            .map((row) => Map<String,Object?>.from(row))
            .toList(),
        'generated_at': decoded['generated_at']?.toString(),
      };
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> canManageRemoteProducts() async {
    final host=await _storage.read(key:'wms_sync_host');
    final device=await _storage.read(key:'wms_sync_device_id');
    final token=await _storage.read(key:'wms_sync_device_token');
    final employee=await _storage.read(key:'wms_sync_employee_session_token');
    if(host==null||device==null||token==null||employee==null)return false;
    final uri=(await _localHostUri(host)).replace(path:'/v1/products/permission');
    final client=_newPinnedLocalClient(await _requiredClientFingerprint());
    try{
      final request=await client.getUrl(uri);
      request.headers.set('x-device-id',device);
      request.headers.set(HttpHeaders.authorizationHeader,'Bearer $token');
      request.headers.set('x-employee-session',employee);
      final response=await request.close();
      final decoded=jsonDecode(await utf8.decoder.bind(response).join());
      if(response.statusCode!=HttpStatus.ok||decoded is! Map<String,dynamic>)return false;
      return decoded['can_manage']==true;
    }finally{client.close(force:true);}
  }

  Future<Map<String,Object?>> _mutateRemoteProduct(
    String method, String path, Map<String,Object?> payload,
  ) async {
    final host=await _storage.read(key:'wms_sync_host');
    final device=await _storage.read(key:'wms_sync_device_id');
    final token=await _storage.read(key:'wms_sync_device_token');
    final employee=await _storage.read(key:'wms_sync_employee_session_token');
    if(host==null||device==null||token==null||employee==null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri=(await _localHostUri(host)).replace(path:path);
    final client=_newPinnedLocalClient(await _requiredClientFingerprint());
    // Reuse one key for the single transport retry. If the host committed
    // before the connection dropped, its idempotency table returns that result
    // instead of creating or applying the product change twice.
    final idempotencyKey = _randomHex(16);
    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final request=await client.openUrl(method,uri);
          request.headers.contentType=ContentType.json;
          request.headers.set('x-device-id',device);
          request.headers.set(HttpHeaders.authorizationHeader,'Bearer $token');
          request.headers.set('x-employee-session',employee);
          request.headers.set('idempotency-key',idempotencyKey);
          if(payload.isNotEmpty) request.write(jsonEncode(payload));
          final response=await request.close();
          final decoded=jsonDecode(await utf8.decoder.bind(response).join());
          if(response.statusCode!=HttpStatus.ok||decoded is! Map<String,dynamic>) {
            if(response.statusCode==HttpStatus.unauthorized) {
              await _storage.delete(key:'wms_sync_employee_session_token');
            }
            throw StateError(decoded is Map?decoded['error']?.toString()??'Product operation failed':'Product operation failed');
          }
          return Map<String,Object?>.from(decoded);
        } on SocketException {
          if (attempt == 1) rethrow;
        } on HttpException {
          if (attempt == 1) rethrow;
        } on FormatException {
          if (attempt == 1) rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      throw StateError('Product operation could not be confirmed by the host');
    } finally {
      client.close(force:true);
    }
  }

  Future<Map<String,Object?>> createRemoteProduct(Map<String,Object?> product) =>
      _mutateRemoteProduct('POST','/v1/products',product);

  Future<Map<String,Object?>> updateRemoteProduct(
    String productSyncUid, Map<String,Object?> product,
  ) {
    if(!RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(productSyncUid)) {
      throw ArgumentError('Invalid product sync identity');
    }
    return _mutateRemoteProduct('PUT','/v1/products/$productSyncUid',product);
  }

  Future<Map<String,Object?>> deactivateRemoteProduct(String productSyncUid) {
    if(!RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(productSyncUid)) {
      throw ArgumentError('Invalid product sync identity');
    }
    return _mutateRemoteProduct('POST','/v1/products/$productSyncUid/deactivate',{});
  }

  /// Reads the authenticated host runtime profile and operational counters.
  /// This method is intentionally memory-only: it never opens WmsDatabase.
  Future<Map<String,Object?>> fetchRemoteRuntimeBootstrap() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/runtime/bootstrap',
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['employee'] is! Map ||
          decoded['permissions'] is! Map ||
          decoded['settings'] is! Map ||
          decoded['counters'] is! Map) {
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        final message = decoded is Map
            ? decoded['error']?.toString()
            : null;
        throw StateError(message ?? 'Host runtime bootstrap failed');
      }
      return Map<String,Object?>.from(decoded);
    } finally {
      client.close(force: true);
    }
  }

  /// Pulls the approved product catalog from the authoritative host.
  /// Local integer IDs are never copied; stable sync_uid values map records.
  Future<int> syncCatalogFromHost() async {
    await _requireHostBackedBusinessRepositories();
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/catalog/snapshot');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok || decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 || decoded['products'] is! List ||
          decoded['units'] is! List || decoded['aliases'] is! List) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Catalog synchronization failed');
      }
      final products = (decoded['products'] as List)
          .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList();
      final units = (decoded['units'] as List)
          .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList();
      final aliases = (decoded['aliases'] as List)
          .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList();
      final db = await WmsDatabase.instance.database;
      await db.transaction((txn) async {
        final localProductIds = <String,int>{};
        for (final product in products) {
          final uid = product['sync_uid']?.toString() ?? '';
          if (uid.isEmpty) throw StateError('Host sent a product without sync identity');
          final existing = await txn.query('products',
            where: 'sync_uid=?', whereArgs: [uid], limit: 1);
          final code = product['code']?.toString();
          final byCode = existing.isEmpty && code != null && code.isNotEmpty
              ? await txn.query('products', where: 'code=?', whereArgs: [code], limit: 1)
              : <Map<String,Object?>>[];
          final match = existing.isNotEmpty ? existing : byCode;
          final values = <String,Object?>{
            'sync_uid': uid,
            'code': product['code'],
            'name': product['name'],
            'category': product['category'],
            'base_unit_name': product['base_unit_name'],
            'tracking_mode': product['tracking_mode'],
            'purchase_price_minor': product['purchase_price_minor'],
            'issue_price_minor': product['issue_price_minor'],
            'min_stock_base': product['min_stock_base'],
            'is_active': 1,
            'approval_status': 'approved',
            'approved_by': product['approved_by'],
            'approved_at': product['approved_at'],
            'rejection_reason': null,
            'created_at': product['created_at'],
            'updated_at': product['updated_at'],
          };
          final int localId;
          if (match.isNotEmpty) {
            localId = match.first['id'] as int;
            await txn.update('products', values, where: 'id=?', whereArgs: [localId]);
          } else {
            localId = await txn.insert('products', values);
          }
          localProductIds[uid] = localId;
        }
        // Clear active/purchase flags before applying the authoritative unit set.
        // This respects the partial unique index allowing one purchase unit per product.
        for (final localId in localProductIds.values) {
          await txn.update('product_units', {
            'is_active': 0,
            'is_purchase_unit': 0,
          }, where: 'product_id=?', whereArgs: [localId]);
        }
        for (final unit in units) {
          final productUid = unit['product_sync_uid']?.toString() ?? '';
          final productId = localProductIds[productUid];
          final uid = unit['sync_uid']?.toString() ?? '';
          if (productId == null || uid.isEmpty) {
            throw StateError('Host sent a product unit with an unknown identity');
          }
          final values = <String,Object?>{
            'sync_uid': uid,
            'product_id': productId,
            'unit_name': unit['unit_name'],
            'factor_to_base': unit['factor_to_base'],
            'sort_order': unit['sort_order'],
            'sale_price_minor': unit['sale_price_minor'],
            'is_purchase_unit': unit['is_purchase_unit'],
            'is_active': unit['is_active'],
            'created_at': unit['created_at'],
          };
          final existing = await txn.query('product_units',
            where: 'sync_uid=?', whereArgs: [uid], limit: 1);
          final byName = existing.isEmpty
              ? await txn.query('product_units',
                  where: 'product_id=? AND unit_name=?',
                  whereArgs: [productId, unit['unit_name']], limit: 1)
              : <Map<String,Object?>>[];
          final match = existing.isNotEmpty ? existing : byName;
          if (match.isEmpty) {
            await txn.insert('product_units', values);
          } else {
            await txn.update('product_units', values,
              where: 'id=?', whereArgs: [match.first['id']]);
          }
        }
        for (final product in products) {
          final uid = product['sync_uid'].toString();
          final localId = localProductIds[uid]!;
          await txn.delete('product_aliases', where: 'product_id=?', whereArgs: [localId]);
        }
        for (final alias in aliases) {
          final productUid = alias['product_sync_uid']?.toString() ?? '';
          final productId = localProductIds[productUid];
          final value = alias['alias']?.toString().trim() ?? '';
          if (productId != null && value.isNotEmpty) {
            await txn.insert('product_aliases', {
              'product_id': productId,
              'alias': value,
              'created_at': DateTime.now().toUtc().toIso8601String(),
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
        }
      });
      return products.length;
    } finally {
      client.close(force: true);
    }
  }

  /// Reads the host's append-only business change feed. The caller must
  /// apply every returned change successfully before acknowledging its cursor.
  Future<Map<String,Object?>> fetchReplicaChanges({
    int afterSequence = 0,
    int limit = 200,
  }) async {
    if (afterSequence < 0) throw ArgumentError.value(afterSequence, 'afterSequence');
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/replica/changes',
      queryParameters: {
        'after': afterSequence.toString(),
        'limit': limit.clamp(1, 500).toString(),
      },
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['changes'] is! List ||
          decoded['next_sequence'] is! int) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Replica change feed request failed');
      }
      return Map<String,Object?>.from(decoded);
    } finally {
      client.close(force: true);
    }
  }

  Object? _canonicalReplicaValue(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return <String,Object?>{
        for (final key in keys) key: _canonicalReplicaValue(value[key]),
      };
    }
    if (value is List) return value.map(_canonicalReplicaValue).toList();
    return value;
  }

  String _replicaPayloadHash(Object? value) =>
      _hash(jsonEncode(_canonicalReplicaValue(value)));

  // Seeded system accounts are created independently on each phone. Their
  // timestamps naturally differ, while their accounting identity and
  // configuration must match. Treat only those timestamp-only differences
  // as equivalent; never relax conflict checks for user-defined accounts.
  bool _isEquivalentSystemAccount(
    Map<String, Object?>? local,
    Map<String, Object?> remote,
  ) {
    if (local == null ||
        local['account_code'] != remote['account_code'] ||
        local['is_system'] != 1 ||
        remote['is_system'] != 1) {
      return false;
    }
    final localComparable = Map<String, Object?>.from(local)
      ..remove('created_at')
      ..remove('updated_at');
    final remoteComparable = Map<String, Object?>.from(remote)
      ..remove('created_at')
      ..remove('updated_at');
    return _replicaPayloadHash(localComparable) ==
        _replicaPayloadHash(remoteComparable);
  }

  /// Pulls the authoritative host's full baseline and subsequent business
  /// changes into this phone. A divergent local row is recorded as a conflict
  /// instead of being silently overwritten.
  Future<int> syncReplicaFromHost({int pageSize = 200}) async {
    await _requireHostBackedBusinessRepositories();
    final db = await WmsDatabase.instance.database;
    await db.insert('sync_protocol_state', {
      'state_key': 'replica_mode',
      'state_value': 'client',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    final cursorRows = await db.query(
      'sync_protocol_state',
      columns: ['state_value'],
      where: "state_key='replica_last_applied_sequence'",
      limit: 1,
    );
    var cursor = cursorRows.isEmpty
        ? 0
        : int.tryParse(cursorRows.first['state_value'] as String? ?? '') ?? 0;
    var appliedCount = 0;

    while (true) {
      final batch = await fetchReplicaChanges(
        afterSequence: cursor,
        limit: pageSize,
      );
      final changes = (batch['changes'] as List)
          .whereType<Map>()
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      if (changes.isEmpty) break;

      final result = await db.transaction((txn) async {
        await txn.insert('sync_protocol_state', {
          'state_key': 'replica_apply',
          'state_value': '1',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await txn.execute('PRAGMA defer_foreign_keys = ON');
        var lastApplied = cursor;
        Map<String, Object?>? conflict;

        for (final change in changes) {
          final sequence = change['sequence'];
          final table = change['table_name']?.toString() ?? '';
          final operation = change['operation']?.toString() ?? '';
          final validTable = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,127}$')
              .hasMatch(table);
          if (sequence is! int ||
              !validTable ||
              table.startsWith('sync_') ||
              {
                'users', 'roles', 'permissions', 'role_permissions',
                'user_permissions', 'user_sessions', 'sync_devices',
                'app_settings', 'android_metadata',
              }.contains(table) ||
              !{'insert', 'update', 'delete'}.contains(operation)) {
            throw StateError('Host sent an unsupported replica change');
          }

          final exists = await txn.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
            [table],
          );
          if (exists.isEmpty) {
            throw StateError('Replica schema mismatch: missing table $table');
          }
          final columnsInfo = await txn.rawQuery('PRAGMA table_info("$table")');
          final allColumns = columnsInfo
              .map((column) => column['name'] as String)
              .toList();
          final pkColumns = columnsInfo
              .where((column) => (column['pk'] as int? ?? 0) > 0)
              .toList()
            ..sort((a, b) =>
                (a['pk'] as int).compareTo(b['pk'] as int));
          final pkNames = pkColumns
              .map((column) => column['name'] as String)
              .toList();
          if (pkNames.isEmpty) {
            throw StateError('Replica table has no primary key: $table');
          }

          final pkDecoded = jsonDecode(change['primary_key_json'] as String);
          if (pkDecoded is! Map<String, dynamic> ||
              pkNames.any((name) => !pkDecoded.containsKey(name))) {
            throw StateError('Invalid primary key in replica change for $table');
          }
          final where = pkNames.map((name) => '"$name"=?').join(' AND ');
          final whereArgs = pkNames.map((name) => pkDecoded[name]).toList();
          final projectedColumns = allColumns
              .where((name) =>
                  !{'password_hash', 'password_salt', 'token_hash'}
                      .contains(name))
              .toList();
          final localRows = await txn.query(
            table,
            columns: projectedColumns,
            where: where,
            whereArgs: whereArgs,
            limit: 1,
          );
          final localPayload = localRows.isEmpty
              ? null
              : Map<String, Object?>.from(localRows.first);
          final localHash = localPayload == null
              ? null
              : _replicaPayloadHash(localPayload);
          final states = await txn.query(
            'sync_replica_row_state',
            where: 'table_name=? AND primary_key_json=?',
            whereArgs: [table, change['primary_key_json']],
            limit: 1,
          );
          final previousHash = states.isEmpty
              ? null
              : states.first['payload_hash'] as String?;

          if (operation == 'delete') {
            if (localPayload != null &&
                (previousHash == null || localHash != previousHash)) {
              conflict = {
                'sequence': sequence,
                'table_name': table,
                'primary_key_json': change['primary_key_json'],
                'local_payload_json': jsonEncode(localPayload),
                'remote_payload_json': null,
              };
              break;
            }
            if (localPayload != null) {
              await txn.delete(table, where: where, whereArgs: whereArgs);
            }
            await txn.delete(
              'sync_replica_row_state',
              where: 'table_name=? AND primary_key_json=?',
              whereArgs: [table, change['primary_key_json']],
            );
          } else {
            final decodedRow = jsonDecode(change['row_json'] as String);
            if (decodedRow is! Map<String, dynamic>) {
              throw StateError('Invalid row payload for replica table $table');
            }
            final remotePayload = Map<String, Object?>.from(decodedRow);
            if (remotePayload.keys.any((name) => !allColumns.contains(name)) ||
                pkNames.any((name) => !remotePayload.containsKey(name))) {
              throw StateError('Replica payload schema mismatch for $table');
            }
            final remoteHash = _replicaPayloadHash(remotePayload);
            final isSafe = localPayload == null
                ? previousHash == null
                : (previousHash != null
                    ? localHash == previousHash
                    : (localHash == remoteHash ||
                        (table == 'accounting_accounts' &&
                            _isEquivalentSystemAccount(
                              localPayload,
                              remotePayload,
                            ))));
            if (!isSafe) {
              conflict = {
                'sequence': sequence,
                'table_name': table,
                'primary_key_json': change['primary_key_json'],
                'local_payload_json': jsonEncode(localPayload),
                'remote_payload_json': jsonEncode(remotePayload),
              };
              break;
            }

            final names = remotePayload.keys.toList();
            final quotedNames =
                names.map((name) => '"$name"').join(',');
            final placeholders = List.filled(names.length, '?').join(',');
            final conflictTarget =
                pkNames.map((name) => '"$name"').join(',');
            final updates = names
                .where((name) => !pkNames.contains(name))
                .map((name) => '"$name"=excluded."$name"')
                .join(',');
            final action = updates.isEmpty
                ? 'DO NOTHING'
                : 'DO UPDATE SET $updates';
            await txn.rawInsert(
              'INSERT INTO "$table" ($quotedNames) VALUES ($placeholders) '
              'ON CONFLICT ($conflictTarget) $action',
              names.map((name) => remotePayload[name]).toList(),
            );
            await txn.insert(
              'sync_replica_row_state',
              {
                'table_name': table,
                'primary_key_json': change['primary_key_json'],
                'payload_hash': remoteHash,
                'last_sequence': sequence,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }

          lastApplied = sequence;
        }

        await txn.insert(
          'sync_protocol_state',
          {
            'state_key': 'replica_last_applied_sequence',
            'state_value': lastApplied.toString(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await txn.insert(
          'sync_protocol_state',
          {
            'state_key': 'replica_apply',
            'state_value': '0',
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        if (conflict != null) {
          await txn.insert(
            'sync_replica_conflicts',
            {
              'sequence': conflict['sequence'],
              'table_name': conflict['table_name'],
              'primary_key_json': conflict['primary_key_json'],
              'local_payload_json': conflict['local_payload_json'],
              'remote_payload_json': conflict['remote_payload_json'],
              'created_at': DateTime.now().toUtc().toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
        return {
          'last_applied': lastApplied,
          'conflict': conflict,
        };
      });

      final lastApplied = result['last_applied'] as int;
      if (lastApplied > cursor) {
        await acknowledgeReplicaChanges(lastApplied);
        appliedCount += changes
            .where((change) => (change['sequence'] as int) <= lastApplied)
            .length;
        cursor = lastApplied;
      }
      final conflict = result['conflict'];
      if (conflict != null) {
        final conflictRow = conflict as Map;
        throw StateError(
          'Replica conflict at sequence ${conflictRow['sequence']} '
          'in table ${conflictRow['table_name']}; local data was preserved',
        );
      }
      if (batch['has_more'] != true) break;
    }
    return appliedCount;
  }

  Future<void> acknowledgeReplicaChanges(int sequence) async {
    await _requireHostBackedBusinessRepositories();
    if (sequence < 0) throw ArgumentError.value(sequence, 'sequence');
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/replica/ack');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.postUrl(uri);
      request.headers.contentType = ContentType.json;
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.write(jsonEncode({'sequence': sequence}));
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['status'] != 'acknowledged' ||
          decoded['sequence'] != sequence) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Replica acknowledgement failed');
      }
    } finally {
      client.close(force: true);
    }
  }

  /// Authenticates an employee against the host users table over pinned TLS.
  /// The password is never persisted; only the host-issued session token is
  /// stored in platform secure storage.
  Future<Map<String,Object?>> authenticateEmployeeWithHost({
    required String username,
    required String password,
  }) async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || deviceToken == null) {
      throw StateError('This device is not paired with a warehouse host');
    }
    if (username.trim().isEmpty || password.isEmpty) {
      throw ArgumentError('Username and password are required');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/employee-login');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.postUrl(uri);
      request.headers.contentType = ContentType.json;
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.write(jsonEncode({'username': username.trim(), 'password': password}));
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (decoded is! Map<String,dynamic> ||
          response.statusCode != HttpStatus.ok ||
          decoded['status'] != 'authenticated' ||
          decoded['session_token'] is! String ||
          decoded['employee'] is! Map) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Host employee authentication failed');
      }
      final sessionToken = decoded['session_token'] as String;
      if (sessionToken.length < 32) {
        throw StateError('Host returned an invalid employee session');
      }
      await _storage.write(
        key: 'wms_sync_employee_session_token', value: sessionToken,
      );
      return Map<String,Object?>.from(decoded['employee'] as Map);
    } finally {
      client.close(force: true);
    }
  }

  /// Checks the host-issued employee session; no local user database is used.
  Future<Map<String,Object?>> restoreHostEmployeeSession() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final sessionToken = await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        sessionToken == null) {
      throw StateError('No active host employee session');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/employee-session');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', sessionToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['status'] != 'authenticated' ||
          decoded['employee'] is! Map) {
        await _storage.delete(key: 'wms_sync_employee_session_token');
        throw StateError('Host employee session is expired or revoked');
      }
      return Map<String,Object?>.from(decoded['employee'] as Map);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> logoutEmployeeFromHost() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final sessionToken = await _storage.read(key: 'wms_sync_employee_session_token');
    if (host != null && deviceId != null && deviceToken != null &&
        sessionToken != null) {
      final uri = (await _localHostUri(host)).replace(path: '/v1/employee-logout');
      final client = _newPinnedLocalClient(await _requiredClientFingerprint());
      try {
        final request = await client.postUrl(uri);
        request.headers.contentType = ContentType.json;
        request.headers.set('x-device-id', deviceId);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
        request.headers.set('x-employee-session', sessionToken);
        final response = await request.close();
        await response.drain<void>();
        if (response.statusCode != HttpStatus.ok) {
          throw StateError('Host employee logout failed');
        }
      } finally {
        client.close(force: true);
      }
    }
    await _storage.delete(key: 'wms_sync_employee_session_token');
  }

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    // Validate that the secure transport is actually available before
    // touching any local warehouse database on this client.
    final uri = (await _localHostUri(host)).replace(path: '/v1/device-status');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ' + token);
      final response = await request.close();
      final payload = jsonDecode(await utf8.decoder.bind(response).join()) as Map<String, dynamic>;
      if (response.statusCode != HttpStatus.ok) {
        throw StateError(payload['error']?.toString() ?? payload['status']?.toString() ?? 'Connection failed');
      }
      return payload;
    } finally {
      client.close(force: true);
    }
  }
}).hasMatch(productUid)||
           unitName.isEmpty||quantity is! num||!quantity.isFinite||
           quantity<=0||quantity>1000000000) {
          throw ArgumentError('Invalid product, unit, or quantity');
        }
        final products=await tx.query('products',
          where:"sync_uid=? AND is_active=1 AND approval_status='approved'",
          whereArgs:[productUid],limit:1);
        if(products.isEmpty) throw StateError('Product is unavailable on host');
        final units=await tx.query('product_units',
          where:'product_id=? AND unit_name=? AND is_active=1',
          whereArgs:[products.first['id'],unitName],limit:1);
        if(units.isEmpty) throw StateError('Unit is not active for selected product');
        final factor=(units.first['factor_to_base'] as num).toDouble();
        final entered=quantity.toDouble();
        final base=entered*factor;
        if(!base.isFinite||base<=0) throw ArgumentError('Converted quantity is invalid');
        final price=kind=='receipt'?raw['unit_price_minor']:units.first['sale_price_minor'];
        if(price is! int||price<0||(kind=='receipt'&&price==0)) {
          throw ArgumentError(kind=='receipt'?'Purchase price is required':'Invalid issue price');
        }
        final lineId=await tx.insert('document_lines',{
          'document_id':docId,'product_id':products.first['id'],
          'product_name_snapshot':products.first['name'],
          'unit_name_snapshot':unitName,'entered_quantity':entered,
          'factor_to_base_snapshot':factor,'base_quantity':base,
          'unit_price_minor':price,
          'packaging_note':(raw['packaging_note']??'').toString().trim(),
          'created_at':now,
        });
        if(kind=='receipt') {
          final splits=raw['expiry_splits'];
          if(splits!=null&&splits is! List) throw ArgumentError('Invalid expiry splits');
          final splitList=splits is List&&splits.isNotEmpty?splits:[{'expiry_date':null,'quantity':entered}];
          var total=0.0;
          for(final split in splitList) {
            if(split is! Map) throw ArgumentError('Invalid expiry split');
            final splitQty=split['quantity'];
            final expiry=split['expiry_date'];
            if(splitQty is! num||!splitQty.isFinite||splitQty<=0||
               (expiry!=null&&(expiry is! String||DateTime.tryParse(expiry)==null||
                 !RegExp(r'^\d{4}-\d{2}-\d{2}
    final actor=await _productWriter(request,db);
    if(actor==null){await _reply(request,HttpStatus.forbidden,{'error':'Valid host session and products.manage permission required'});return;}
    final key=request.headers.value('idempotency-key')??'';
    if(key.length<16||key.length>128){await _reply(request,HttpStatus.badRequest,{'error':'Idempotency-Key required'});return;}
    final device=actor['device_id'];
    final body=action=='deactivate'?<String,dynamic>{}:await _readBody(request);
    final now=DateTime.now().toUtc().toIso8601String();
    final out=await db.transaction<Map<String,Object?>>((tx) async {
      final requestFingerprint = _hash(jsonEncode({
        'action': action,
        'product_sync_uid': uid,
        'body': body,
      }));
      final replay=await tx.query('sync_request_idempotency',where:'device_id=? AND idempotency_key=?',whereArgs:[device,key],limit:1);
      if(replay.isNotEmpty) {
        final previous = replay.first;
        if ((previous['actor_user_id'] as int?) != actor['user_id'] ||
            previous['request_fingerprint'] != requestFingerprint) {
          return <String,Object?>{'_idempotency_conflict': true};
        }
        return Map<String,Object?>.from(jsonDecode(previous['response_json'] as String) as Map);
      }
      final rows=uid==null?<Map<String,Object?>>[]:await tx.query('products',where:'sync_uid=?',whereArgs:[uid],limit:1);
      if(action!='create'&&rows.isEmpty)throw StateError('Product not found');
      int productId;
      if(action=='deactivate'){
        productId=rows.first['id'] as int;
        await tx.update('products',{'is_active':0,'updated_at':now},where:'id=?',whereArgs:[productId]);
      }else{
        final name=(body['name']??'').toString().trim(),base=(body['base_unit_name']??'').toString().trim();
        final mode=(body['tracking_mode']??'count').toString(),code=(body['code']??'').toString().trim(),category=(body['category']??'').toString().trim();
        final purchase=body['purchase_price_minor']??0,issue=body['issue_price_minor']??0,minimum=body['min_stock_base']??0,raw=body['units'];
        if(name.isEmpty||base.isEmpty||!{'count','weight','volume'}.contains(mode)||purchase is! int||purchase<0||issue is! int||issue<0||minimum is! num||!minimum.isFinite||minimum<0||raw is! List||raw.isEmpty||raw.length>80)throw ArgumentError('Invalid product fields');
        final units=<Map<String,Object?>>[];final seen=<String>{};var purchaseUnits=0;
        for(final item in raw){if(item is! Map)throw ArgumentError('Invalid unit');final n=(item['unit_name']??'').toString().trim(),f=item['factor_to_base'],p=item['sale_price_minor']??0;final buy=item['is_purchase_unit']==true;if(n.isEmpty||!seen.add(n.toLowerCase())||f is! num||!f.isFinite||f<=0||p is! int||p<0)throw ArgumentError('Invalid unit');if(buy)purchaseUnits++;units.add({'unit_name':n,'factor_to_base':f.toDouble(),'sale_price_minor':p,'is_purchase_unit':buy});}
        final baseUnit = units.firstWhere(
          (unit) => (unit['unit_name'] as String).toLowerCase() == base.toLowerCase(),
        );
        if (!seen.contains(base.toLowerCase()) ||
            baseUnit['factor_to_base'] != 1.0 ||
            purchaseUnits != 1) {
          throw ArgumentError(
            'Base unit must have conversion factor 1 and exactly one purchase unit is required',
          );
        }
        final stable=uid??_randomHex(16);
        if(action=='create'){
          productId=await tx.insert('products',{'sync_uid':stable,'code':code.isEmpty?null:code,'name':name,'category':category.isEmpty?null:category,'base_unit_name':base,'tracking_mode':mode,'purchase_price_minor':purchase,'issue_price_minor':issue,'min_stock_base':minimum,'is_active':1,'approval_status':'approved','approved_by':actor['user_id'],'approved_at':now,'created_at':now,'updated_at':now});
        }else{
          productId=rows.first['id'] as int;
          await tx.update('products',{'code':code.isEmpty?null:code,'name':name,'category':category.isEmpty?null:category,'base_unit_name':base,'tracking_mode':mode,'purchase_price_minor':purchase,'issue_price_minor':issue,'min_stock_base':minimum,'is_active':1,'approval_status':'approved','approved_by':actor['user_id'],'approved_at':now,'updated_at':now},where:'id=?',whereArgs:[productId]);
          // Preserve existing unit rows and their stable sync_uid values.
          // The UNIQUE(product_id, unit_name) constraint forbids deactivate-and-reinsert
          // when an edited product keeps the same unit names.
          final existingUnits = await tx.query(
            'product_units',
            where: 'product_id=?',
            whereArgs: [productId],
          );
          final incomingNames = units
              .map((unit) => (unit['unit_name'] as String).toLowerCase())
              .toSet();
          for (final existing in existingUnits) {
            final existingName = (existing['unit_name'] as String).toLowerCase();
            if (!incomingNames.contains(existingName)) {
              await tx.update(
                'product_units',
                {'is_active': 0},
                where: 'id=?',
                whereArgs: [existing['id']],
              );
            }
          }
          await tx.delete('product_aliases',where:'product_id=?',whereArgs:[productId]);
        }
        // Release the partial unique purchase-unit index before assigning
        // the incoming purchase unit. This allows changing the purchase unit
        // without depending on the order of units in the request.
        await tx.update(
          'product_units',
          {'is_purchase_unit': 0},
          where: 'product_id=?',
          whereArgs: [productId],
        );
        for (var i = 0; i < units.length; i++) {
          final unit = units[i];
          final existing = action == 'update'
              ? await tx.query(
                  'product_units',
                  where: 'product_id=? AND unit_name=?',
                  whereArgs: [productId, unit['unit_name']],
                  limit: 1,
                )
              : <Map<String, Object?>>[];
          final values = <String, Object?>{
            'factor_to_base': unit['factor_to_base'],
            'sort_order': i,
            'sale_price_minor': unit['sale_price_minor'],
            'is_purchase_unit': unit['is_purchase_unit'] == true ? 1 : 0,
            'is_active': 1,
          };
          if (existing.isEmpty) {
            await tx.insert('product_units', {
              'sync_uid': _randomHex(16),
              'product_id': productId,
              'unit_name': unit['unit_name'],
              ...values,
              'created_at': now,
            });
          } else {
            await tx.update(
              'product_units',
              values,
              where: 'id=?',
              whereArgs: [existing.first['id']],
            );
          }
        }
        final aliases=body['aliases']??[];
        if(aliases is! List||aliases.length>100)throw ArgumentError('Invalid aliases');
        for(final a in aliases){if(a is! String||a.trim().isEmpty||a.trim().length>120)throw ArgumentError('Invalid alias');await tx.insert('product_aliases',{'product_id':productId,'alias':a.trim(),'created_at':now},conflictAlgorithm:ConflictAlgorithm.ignore);}
        await tx.insert('audit_log',{'entity_type':'product','entity_id':productId,'action':action=='create'?'remote_created':'remote_updated','actor_id':actor['user_id'],'details':jsonEncode({'device_id':device,'product_sync_uid':stable,'before_digest':rows.isEmpty?null:_hash(jsonEncode(rows.first)),'after_digest':_hash(jsonEncode(body))}),'created_at':now});
        final result={'status':action=='create'?'created':'updated','product_sync_uid':stable};
        await tx.insert('sync_request_idempotency',{'device_id':device,'idempotency_key':key,'actor_user_id':actor['user_id'],'request_fingerprint':requestFingerprint,'response_json':jsonEncode(result),'created_at':now});
        return result;
      }
      await tx.insert('audit_log',{'entity_type':'product','entity_id':productId,'action':'remote_deactivated','actor_id':actor['user_id'],'details':jsonEncode({'device_id':device,'product_sync_uid':uid,'before_digest':_hash(jsonEncode(rows.first))}),'created_at':now});
      final result={'status':'deactivated','product_sync_uid':uid};
      await tx.insert('sync_request_idempotency',{'device_id':device,'idempotency_key':key,'actor_user_id':actor['user_id'],'request_fingerprint':requestFingerprint,'response_json':jsonEncode(result),'created_at':now});
      return result;
    });
    if (out['_idempotency_conflict'] == true) {
      await _reply(request, HttpStatus.conflict, {
        'error': 'Idempotency key was already used for a different actor or request',
      });
      return;
    }
    await _reply(request,HttpStatus.ok,out);
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (request.method == 'GET' && request.uri.path == '/v1/health') {
        await _reply(request, HttpStatus.ok, {
          'service': 'NaeemSoft-WMS local device gateway',
          'protocol': 1, 'status': 'online',
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/register') {
        final body = await _readBody(request);
        final suppliedCode = (body['pairing_code'] ?? '').toString();
        final expectedCode = await _storage.read(key: 'wms_sync_pairing_code');
        final deviceId = (body['device_id'] ?? '').toString().trim();
        final label = (body['device_label'] ?? '').toString().trim();
        final role = (body['device_role'] ?? '').toString();
        if (expectedCode == null || _pairingExpiresAt == null ||
            DateTime.now().isAfter(_pairingExpiresAt!) || _failedPairingAttempts >= 10 ||
            suppliedCode.length != 6 ||
            !_constantTimeEquals(_hash(suppliedCode), _hash(expectedCode))) {
          _failedPairingAttempts++;
          await _reply(request, HttpStatus.unauthorized, {'error': 'Invalid or expired pairing code'});
          return;
        }
        if (deviceId.length < 16 || deviceId.length > 96 || label.isEmpty ||
            label.length > 80 || !{'cashier','inventory'}.contains(role)) {
          await _reply(request, HttpStatus.badRequest, {'error': 'Invalid device registration details'});
          return;
        }
        if (_pairedDevicesThisSession >= 2) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Pairing session has reached its two-device limit'});
          return;
        }
        final db = await WmsDatabase.instance.database;
        final token = _randomHex(32);
        final now = DateTime.now().toUtc().toIso8601String();
        await db.insert('sync_devices', {
          'device_id': deviceId, 'device_label': label,
          'device_role': role, 'token_hash': _hash(token),
          'status': 'pending', 'created_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.abort);
        _pairedDevicesThisSession++;
        if (_pairedDevicesThisSession >= 2) {
          await _storage.delete(key: 'wms_sync_pairing_code');
        }
        await _reply(request, HttpStatus.ok, {
          'status': 'pending', 'device_id': deviceId,
          'device_token': token,
          'message': 'Waiting for administrator approval',
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/device-status') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final rows = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (rows.isEmpty || !_constantTimeEquals(
          rows.first['token_hash'] as String, _hash(bearer),
        )) {
          await _reply(request, HttpStatus.unauthorized, {'error': 'Device authentication failed'});
          return;
        }
        final row = rows.first;
        if (row['status'] == 'revoked') {
          await _reply(request, HttpStatus.forbidden, {'status': 'revoked'});
          return;
        }
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'status': row['status'], 'device_role': row['device_role'],
          'server': 'NaeemSoft-WMS', 'protocol': 1,
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/employee-login') {
        final body = await _readBody(request);
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'An approved paired device is required'});
          return;
        }

        final now = DateTime.now().toUtc();
        final failures = (_employeeLoginFailures[deviceId] ?? <DateTime>[])
          .where((time) => now.difference(time) < const Duration(minutes: 10))
          .toList();
        if (failures.length >= 5) {
          _employeeLoginFailures[deviceId] = failures;
          await _reply(request, HttpStatus.tooManyRequests,
            {'error': 'Too many sign-in attempts. Wait ten minutes and retry.'});
          return;
        }

        final username = (body['username'] ?? '').toString().trim();
        final password = (body['password'] ?? '').toString();
        if (username.isEmpty || username.length > 120 ||
            password.isEmpty || password.length > 1024) {
          await _reply(request, HttpStatus.badRequest,
            {'error': 'Invalid sign-in details'});
          return;
        }
        final users = await db.query('users',
          where: 'username=? AND is_active=1',
          whereArgs: [username], limit: 1);
        if (users.isEmpty) {
          failures.add(now);
          _employeeLoginFailures[deviceId] = failures;
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'Invalid username or password, or account disabled'});
          return;
        }
        final employee = users.first;
        final passwordHash = employee['password_hash'] as String? ?? '';
        final passwordSalt = employee['password_salt'] as String? ?? '';
        final validPassword = await PasswordSecurity.verify(
          password: password, storedHash: passwordHash,
          storedSalt: passwordSalt,
        );
        if (!validPassword) {
          failures.add(now);
          _employeeLoginFailures[deviceId] = failures;
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'Invalid username or password, or account disabled'});
          return;
        }

        // Do not create or restore a local user session on the client.
        // The host issues a random, expiring session and stores only its hash.
        final sessionToken = _randomHex(32);
        final sessionExpiry = now.add(const Duration(hours: 12));
        await db.insert('sync_employee_sessions', {
          'token_hash': _hash(sessionToken),
          'device_id': deviceId,
          'user_id': employee['id'],
          'password_hash_snapshot': passwordHash,
          'created_at': now.toIso8601String(),
          'expires_at': sessionExpiry.toIso8601String(),
        });
        _employeeLoginFailures.remove(deviceId);
        await db.update('sync_devices', {
          'last_seen_at': now.toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'status': 'authenticated',
          'session_token': sessionToken,
          'expires_at': sessionExpiry.toIso8601String(),
          'employee': {
            'id': employee['id'],
            'username': employee['username'],
            'full_name': employee['full_name'],
            'role_id': employee['role_id'],
            'department_id': employee['department_id'],
          },
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/employee-session') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeAuthorization =
            request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final sessions = await db.rawQuery("""
          SELECT s.expires_at,u.id,u.username,u.full_name,u.role_id,u.department_id
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [_hash(employeeAuthorization), deviceId, DateTime.now().toUtc().toIso8601String()]);
        if (sessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'status': 'session_expired'});
          return;
        }
        await _reply(request, HttpStatus.ok, {
          'status': 'authenticated',
          'expires_at': sessions.first['expires_at'],
          'employee': {
            'id': sessions.first['id'],
            'username': sessions.first['username'],
            'full_name': sessions.first['full_name'],
            'role_id': sessions.first['role_id'],
            'department_id': sessions.first['department_id'],
          },
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/employee-logout') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeAuthorization =
            request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        await db.delete('sync_employee_sessions',
          where: 'token_hash=? AND device_id=?',
          whereArgs: [_hash(employeeAuthorization), deviceId]);
        await _reply(request, HttpStatus.ok, {'status': 'signed_out'});
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/runtime/bootstrap') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeToken = request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final sessions = await db.rawQuery("""
          SELECT u.id,u.username,u.full_name,u.role_id,u.department_id,
                 u.is_primary_admin,r.name AS role_name,s.expires_at
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          LEFT JOIN roles r ON r.id=u.role_id
          WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>?
            AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (sessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final employee = sessions.first;
        final permissionRows = await db.rawQuery("""
          SELECT p.permission_key,
            CASE
              WHEN up.is_allowed IS NOT NULL THEN up.is_allowed
              WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed
              ELSE 0
            END AS is_allowed
          FROM permissions p
          LEFT JOIN user_permissions up
            ON up.user_id=? AND up.permission_key=p.permission_key
          LEFT JOIN role_permissions rp
            ON rp.role_id=? AND rp.permission_key=p.permission_key
          ORDER BY p.module,p.permission_key
        """, [employee['id'], employee['role_id']]);
        final settingsRows = await db.query('app_settings',
          where: """setting_key IN (
            'company_name','company_phone','company_email','company_country',
            'company_city','company_area','company_address','company_website',
            'company_registration','currency','currency_country',
            'currency_minor_digits','language'
          )""");
        final settings = <String,String>{
          for (final row in settingsRows)
            row['setting_key'] as String: row['setting_value'] as String,
        };
        final countRows = await db.rawQuery("""
          SELECT
            (SELECT COUNT(*) FROM products
              WHERE is_active=1 AND approval_status='approved') AS active_products,
            (SELECT COUNT(*) FROM products
              WHERE approval_status='pending') AS pending_products,
            (SELECT COUNT(*) FROM documents
              WHERE status='pending_approval') AS pending_documents,
            (SELECT COUNT(*) FROM suppliers WHERE is_active=1) AS active_suppliers,
            (SELECT COUNT(*) FROM customers WHERE is_active=1) AS active_customers,
            (SELECT COUNT(*) FROM documents
              WHERE status='approved') AS approved_documents
        """);
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'employee': {
            'username': employee['username'],
            'full_name': employee['full_name'],
            'role_name': employee['role_name'],
            'is_primary_admin': employee['is_primary_admin'] == 1,
            'expires_at': employee['expires_at'],
          },
          'permissions': {
            for (final row in permissionRows)
              row['permission_key'] as String: row['is_allowed'] == 1,
          },
          'settings': settings,
          'counters': countRows.first,
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/catalog/snapshot') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (devices.isEmpty || devices.first['status'] != 'approved' ||
            !_constantTimeEquals(devices.first['token_hash'] as String, _hash(bearer))) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
          return;
        }
        final employeeSessionToken =
            request.headers.value('x-employee-session') ?? '';
        final employeeSessions = await db.rawQuery("""
          SELECT s.token_hash
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeSessionToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (employeeSessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        // Expose stable cross-device identities only. Host-local SQLite
        // integer IDs and approval actor IDs must never leave the host.
        final products = await db.query(
          'products',
          columns: [
            'sync_uid',
            'code',
            'name',
            'category',
            'base_unit_name',
            'tracking_mode',
            'purchase_price_minor',
            'issue_price_minor',
            'min_stock_base',
            'is_active',
            'approval_status',
            'approved_at',
            'created_at',
            'updated_at',
          ],
          where: "is_active=1 AND approval_status='approved'",
          orderBy: 'sync_uid',
        );
        final units = await db.rawQuery("""
          SELECT u.sync_uid,p.sync_uid AS product_sync_uid,
                 u.unit_name,u.factor_to_base,u.sort_order,u.sale_price_minor,
                 u.is_purchase_unit,u.is_active,u.created_at
          FROM product_units u JOIN products p ON p.id=u.product_id
          WHERE p.is_active=1 AND p.approval_status='approved' AND u.is_active=1
          ORDER BY p.sync_uid,u.sort_order,u.id
        """);
        final aliases = await db.rawQuery("""
          SELECT a.alias,p.sync_uid AS product_sync_uid
          FROM product_aliases a JOIN products p ON p.id=a.product_id
          WHERE p.is_active=1 AND p.approval_status='approved'
          ORDER BY p.sync_uid,a.alias
        """);
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'products': products,
          'units': units,
          'aliases': aliases,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/documents/snapshot') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeToken = request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final actors = await db.rawQuery("""
          SELECT u.id,u.role_id
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>?
            AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (actors.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final actor = actors.first;
        final permissionRows = await db.rawQuery("""
          SELECT CASE
            WHEN up.is_allowed IS NOT NULL THEN up.is_allowed
            WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed
            ELSE 0
          END AS allowed
          FROM users u
          LEFT JOIN user_permissions up
            ON up.user_id=u.id AND up.permission_key='documents.view'
          LEFT JOIN role_permissions rp
            ON rp.role_id=u.role_id AND rp.permission_key='documents.view'
          WHERE u.id=? AND u.is_active=1
          LIMIT 1
        """, [actor['id']]);
        if (permissionRows.isEmpty ||
            (permissionRows.first['allowed'] as int? ?? 0) != 1) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'documents.view permission required'});
          return;
        }
        final requestedLimit =
            int.tryParse(request.uri.queryParameters['limit'] ?? '') ?? 100;
        final limit = requestedLimit.clamp(1, 200).toInt();
        final documents = await db.query('documents',
          columns: [
            'id','document_no','kind','document_type','status','party_type',
            'party_name_snapshot','notes','created_at',
            'submitted_at','approved_at','rejection_reason','delivery_status',
            'delivered_at','recipient_name','recipient_signature_note',
          ],
          orderBy: 'created_at DESC,id DESC', limit: limit);
        final ids = documents.map((row) => row['id'] as int).toList();
        final linesByDocument = <int,List<Map<String,Object?>>>{};
        final historyByDocument = <int,List<Map<String,Object?>>>{};
        if (ids.isNotEmpty) {
          final placeholders = List.filled(ids.length, '?').join(',');
          final lines = await db.rawQuery("""
            SELECT l.document_id,p.sync_uid AS product_sync_uid,
              l.product_name_snapshot,l.unit_name_snapshot,l.entered_quantity,
              l.factor_to_base_snapshot,l.base_quantity,l.unit_price_minor,
              l.packaging_note
            FROM document_lines l
            JOIN products p ON p.id=l.product_id
            WHERE l.document_id IN ($placeholders)
            ORDER BY l.document_id,l.id
          """, ids);
          for (final line in lines) {
            final documentId = line['document_id'] as int;
            linesByDocument.putIfAbsent(documentId, () => []).add(
              Map<String,Object?>.from(line)..remove('document_id'),
            );
          }
          final history = await db.rawQuery("""
            SELECT document_id,action,actor_name_snapshot,notes,created_at
            FROM approval_history
            WHERE document_id IN ($placeholders)
            ORDER BY document_id,created_at,id
          """, ids);
          for (final event in history) {
            final documentId = event['document_id'] as int;
            historyByDocument.putIfAbsent(documentId, () => []).add(
              Map<String,Object?>.from(event)..remove('document_id'),
            );
          }
        }
        final result = documents.map((document) {
          final id = document['id'] as int;
          final row = Map<String,Object?>.from(document)..remove('id');
          row['lines'] = linesByDocument[id] ?? <Map<String,Object?>>[];
          row['approval_history'] =
              historyByDocument[id] ?? <Map<String,Object?>>[];
          return row;
        }).toList();
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'documents': result,
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/inventory/snapshot') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeToken = request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final actors = await db.rawQuery("""
          SELECT u.id,u.role_id
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>?
            AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (actors.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final actor = actors.first;
        final permissionRows = await db.rawQuery("""
          SELECT CASE
            WHEN up.is_allowed IS NOT NULL THEN up.is_allowed
            WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed
            ELSE 0
          END AS allowed
          FROM users u
          LEFT JOIN user_permissions up
            ON up.user_id=u.id AND up.permission_key='stock.count'
          LEFT JOIN role_permissions rp
            ON rp.role_id=u.role_id AND rp.permission_key='stock.count'
          WHERE u.id=? AND u.is_active=1
          LIMIT 1
        """, [actor['id']]);
        if (permissionRows.isEmpty ||
            (permissionRows.first['allowed'] as int? ?? 0) != 1) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'stock.count permission required'});
          return;
        }
        final inventory = await db.rawQuery("""
          SELECT p.sync_uid,p.code,p.name,p.category,p.base_unit_name,
                 p.min_stock_base,
                 COALESCE((
                   SELECT SUM(CASE WHEN m.direction='IN'
                     THEN m.quantity_base ELSE -m.quantity_base END)
                   FROM stock_movements m
                   WHERE m.product_id=p.id
                 ),0) - COALESCE((
                   SELECT SUM(CASE
                     WHEN e.action='flag' THEN e.quantity_base
                     WHEN e.action IN ('write_off','restore') THEN -e.quantity_base
                     ELSE 0 END)
                   FROM hr_inventory_condition_events e
                   WHERE e.product_id=p.id AND e.condition_type='damaged'
                 ),0) AS available_base
          FROM products p
          WHERE p.is_active=1 AND p.approval_status='approved'
          ORDER BY p.name COLLATE NOCASE,p.sync_uid
        """);
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'inventory': inventory,
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/replica/changes') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (devices.isEmpty || devices.first['status'] != 'approved' ||
            !_constantTimeEquals(devices.first['token_hash'] as String, _hash(bearer))) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
          return;
        }
        final employeeSessionToken =
            request.headers.value('x-employee-session') ?? '';
        final employeeSessions = await db.rawQuery("""
          SELECT s.token_hash
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeSessionToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (employeeSessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final after = int.tryParse(request.uri.queryParameters['after'] ?? '') ?? 0;
        final requestedLimit = int.tryParse(request.uri.queryParameters['limit'] ?? '') ?? 200;
        if (after < 0) {
          await _reply(request, HttpStatus.badRequest, {'error': 'Invalid replica cursor'});
          return;
        }
        final limit = requestedLimit.clamp(1, 500).toInt();
        final changes = await db.query('sync_replica_change_log',
          where: 'sequence>?', whereArgs: [after],
          orderBy: 'sequence ASC', limit: limit);
        final next = changes.isEmpty
            ? after
            : changes.last['sequence'] as int;
        final more = await db.rawQuery(
          'SELECT 1 FROM sync_replica_change_log WHERE sequence>? LIMIT 1',
          [next],
        );
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'changes': changes,
          'next_sequence': next,
          'has_more': more.isNotEmpty,
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/replica/ack') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (devices.isEmpty || devices.first['status'] != 'approved' ||
            !_constantTimeEquals(devices.first['token_hash'] as String, _hash(bearer))) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
          return;
        }
        final employeeSessionToken =
            request.headers.value('x-employee-session') ?? '';
        final employeeSessions = await db.rawQuery("""
          SELECT s.token_hash
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeSessionToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (employeeSessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final body = await _readBody(request);
        final sequence = body['sequence'];
        if (sequence is! int || sequence < 0) {
          await _reply(request, HttpStatus.badRequest, {'error': 'Invalid acknowledgement sequence'});
          return;
        }
        final maximum = await db.rawQuery(
          'SELECT COALESCE(MAX(sequence),0) AS maximum FROM sync_replica_change_log',
        );
        final maxSequence = maximum.first['maximum'] as int;
        if (sequence > maxSequence) {
          await _reply(request, HttpStatus.conflict, {'error': 'Cannot acknowledge unseen replica changes'});
          return;
        }
        final existing = await db.query('sync_replica_peer_cursors',
          where: 'peer_device_id=?', whereArgs: [deviceId], limit: 1);
        final previous = existing.isEmpty
            ? 0
            : existing.first['acknowledged_sequence'] as int;
        if (sequence < previous) {
          await _reply(request, HttpStatus.conflict, {'error': 'Replica acknowledgement cannot move backwards'});
          return;
        }
        await db.insert('sync_replica_peer_cursors', {
          'peer_device_id': deviceId,
          'acknowledged_sequence': sequence,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await _reply(request, HttpStatus.ok, {
          'status': 'acknowledged',
          'sequence': sequence,
        });
        return;
      }
      if(request.method=='GET'&&request.uri.path=='/v1/products/permission'){
        final db=await WmsDatabase.instance.database;
        final actor=await _productWriter(request,db);
        await _reply(request,HttpStatus.ok,{'can_manage':actor!=null});
        return;
      }
      if(request.method=='POST'&&request.uri.path=='/v1/products'){final db=await WmsDatabase.instance.database;await _remoteProductWrite(request,db,'create',null);return;}
      final productMatch=RegExp(r'^/v1/products/([a-fA-F0-9]{32})(/deactivate)?$').firstMatch(request.uri.path);
      if(productMatch!=null&&((request.method=='PUT'&&productMatch.group(2)==null)||(request.method=='POST'&&productMatch.group(2)=='/deactivate'))){final db=await WmsDatabase.instance.database;await _remoteProductWrite(request,db,productMatch.group(2)==null?'update':'deactivate',productMatch.group(1));return;}
      await _reply(request, HttpStatus.notFound, {'error': 'Endpoint not found'});
    } catch (error) {
      try {
        await _reply(request, HttpStatus.badRequest, {'error': error.toString()});
      } catch (_) {
        try { await request.response.close(); } catch (_) {}
      }
    }
  }

  Future<List<Map<String,Object?>>> registeredDevices() async {
    final db = await WmsDatabase.instance.database;
    return db.query('sync_devices', orderBy: 'created_at DESC');
  }

  Future<void> setDeviceStatus({
    required int id, required String status, required int adminId,
    String? deviceRole,
  }) async {
    if (!{'approved','revoked'}.contains(status)) throw ArgumentError('Invalid device status');
    if (deviceRole != null && !{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final db = await WmsDatabase.instance.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'sync_devices',
        where: 'id=?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Device not found');
      final device = rows.first;
      final previousStatus = device['status']?.toString() ?? 'unknown';
      final now = DateTime.now().toUtc().toIso8601String();
      await txn.update('sync_devices', {
        'status': status,
        'approved_by': adminId,
        'approved_at': status == 'approved' ? now : null,
        if (deviceRole != null) 'device_role': deviceRole,
      }, where: 'id=?', whereArgs: [id]);
      await txn.insert('audit_log', {
        'entity_type': 'sync_device',
        'entity_id': id,
        'action': status == 'approved' ? 'device_approved' : 'device_revoked',
        'actor_id': adminId,
        'details': 'Device ${device['device_label'] ?? device['device_id']}: $previousStatus -> $status',
        'created_at': now,
      });
    });
  }

  Future<Map<String,Object?>> registerWithHost({
    required String host, required String pairingCode,
    required String deviceLabel, required String deviceRole,
    required String certificateFingerprint,
  }) async {
    final normalized = host.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.port != port ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty) {
      throw ArgumentError('A verified https:// host endpoint is required; cleartext HTTP is disabled.');
    }
    final pin = DeviceTlsFingerprint.normalize(certificateFingerprint);
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    if (deviceLabel.trim().isEmpty) throw ArgumentError('Device label is required');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = _newPinnedLocalClient(pin);
    try {
      final request = await client.postUrl(uri.replace(path: '/v1/register'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({
        'pairing_code': pairingCode.trim(), 'device_id': deviceId,
        'device_label': deviceLabel.trim(), 'device_role': deviceRole,
      }));
      final response = await request.close();
      final payload = jsonDecode(await utf8.decoder.bind(response).join()) as Map<String, dynamic>;
      if (response.statusCode != HttpStatus.ok) {
        throw StateError(payload['error']?.toString() ?? 'Pairing failed');
      }
      final deviceToken = payload['device_token']?.toString() ?? '';
      if (deviceToken.length < 32) {
        throw StateError('Host returned an invalid device credential');
      }
      // Persist the client marker first. If any later secure-storage write
      // fails, the next startup still fails closed instead of opening a local
      // warehouse database on a device that has begun host enrollment.
      await _storage.write(key: 'wms_sync_host', value: normalized);
      await _storage.write(key: _clientFingerprintKey, value: pin);
      await _storage.write(key: 'wms_sync_device_id', value: deviceId);
      await _storage.write(key: 'wms_sync_device_token', value: deviceToken);
      await _storage.write(key: 'wms_sync_device_label', value: deviceLabel.trim());
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  /// Reads the host catalog into memory for a read-only remote view.
  /// This method never opens WmsDatabase or writes catalog rows locally.
  Future<Map<String,Object?>> fetchRemoteProductCatalog() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/catalog/snapshot');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final body = await utf8.decoder.bind(response).join();
      final decoded = jsonDecode(body);
      if (response.statusCode != HttpStatus.ok || decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 || decoded['products'] is! List ||
          decoded['units'] is! List || decoded['aliases'] is! List) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        throw StateError(message ?? 'Unable to read the host product catalog');
      }
      return <String,Object?>{
        'products': (decoded['products'] as List)
            .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList(),
        'units': (decoded['units'] as List)
            .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList(),
        'aliases': (decoded['aliases'] as List)
            .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList(),
        'generated_at': decoded['generated_at']?.toString(),
      };
    } finally {
      client.close(force: true);
    }
  }

  /// Reads live stock balances from the authoritative host. No local DB access.
  /// The host enforces the employee's stock.count permission on every request.
  /// Reads recent warehouse documents from the host; never accesses local WMS data.
  Future<Map<String,Object?>> fetchRemoteDocumentsSnapshot({int limit = 100}) async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/documents/snapshot',
      queryParameters: {'limit': limit.clamp(1, 200).toString()},
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['documents'] is! List) {
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Unable to read host documents');
      }
      return <String,Object?>{
        'documents': (decoded['documents'] as List)
            .whereType<Map>()
            .map((row) => Map<String,Object?>.from(row))
            .toList(),
        'generated_at': decoded['generated_at']?.toString(),
      };
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String,Object?>> fetchRemoteInventorySnapshot() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/inventory/snapshot',
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['inventory'] is! List) {
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        final message = decoded is Map
            ? decoded['error']?.toString()
            : null;
        throw StateError(message ?? 'Unable to read host inventory snapshot');
      }
      return <String,Object?>{
        'inventory': (decoded['inventory'] as List)
            .whereType<Map>()
            .map((row) => Map<String,Object?>.from(row))
            .toList(),
        'generated_at': decoded['generated_at']?.toString(),
      };
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> canManageRemoteProducts() async {
    final host=await _storage.read(key:'wms_sync_host');
    final device=await _storage.read(key:'wms_sync_device_id');
    final token=await _storage.read(key:'wms_sync_device_token');
    final employee=await _storage.read(key:'wms_sync_employee_session_token');
    if(host==null||device==null||token==null||employee==null)return false;
    final uri=(await _localHostUri(host)).replace(path:'/v1/products/permission');
    final client=_newPinnedLocalClient(await _requiredClientFingerprint());
    try{
      final request=await client.getUrl(uri);
      request.headers.set('x-device-id',device);
      request.headers.set(HttpHeaders.authorizationHeader,'Bearer $token');
      request.headers.set('x-employee-session',employee);
      final response=await request.close();
      final decoded=jsonDecode(await utf8.decoder.bind(response).join());
      if(response.statusCode!=HttpStatus.ok||decoded is! Map<String,dynamic>)return false;
      return decoded['can_manage']==true;
    }finally{client.close(force:true);}
  }

  Future<Map<String,Object?>> _mutateRemoteProduct(
    String method, String path, Map<String,Object?> payload,
  ) async {
    final host=await _storage.read(key:'wms_sync_host');
    final device=await _storage.read(key:'wms_sync_device_id');
    final token=await _storage.read(key:'wms_sync_device_token');
    final employee=await _storage.read(key:'wms_sync_employee_session_token');
    if(host==null||device==null||token==null||employee==null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri=(await _localHostUri(host)).replace(path:path);
    final client=_newPinnedLocalClient(await _requiredClientFingerprint());
    // Reuse one key for the single transport retry. If the host committed
    // before the connection dropped, its idempotency table returns that result
    // instead of creating or applying the product change twice.
    final idempotencyKey = _randomHex(16);
    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final request=await client.openUrl(method,uri);
          request.headers.contentType=ContentType.json;
          request.headers.set('x-device-id',device);
          request.headers.set(HttpHeaders.authorizationHeader,'Bearer $token');
          request.headers.set('x-employee-session',employee);
          request.headers.set('idempotency-key',idempotencyKey);
          if(payload.isNotEmpty) request.write(jsonEncode(payload));
          final response=await request.close();
          final decoded=jsonDecode(await utf8.decoder.bind(response).join());
          if(response.statusCode!=HttpStatus.ok||decoded is! Map<String,dynamic>) {
            if(response.statusCode==HttpStatus.unauthorized) {
              await _storage.delete(key:'wms_sync_employee_session_token');
            }
            throw StateError(decoded is Map?decoded['error']?.toString()??'Product operation failed':'Product operation failed');
          }
          return Map<String,Object?>.from(decoded);
        } on SocketException {
          if (attempt == 1) rethrow;
        } on HttpException {
          if (attempt == 1) rethrow;
        } on FormatException {
          if (attempt == 1) rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      throw StateError('Product operation could not be confirmed by the host');
    } finally {
      client.close(force:true);
    }
  }

  Future<Map<String,Object?>> createRemoteProduct(Map<String,Object?> product) =>
      _mutateRemoteProduct('POST','/v1/products',product);

  Future<Map<String,Object?>> updateRemoteProduct(
    String productSyncUid, Map<String,Object?> product,
  ) {
    if(!RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(productSyncUid)) {
      throw ArgumentError('Invalid product sync identity');
    }
    return _mutateRemoteProduct('PUT','/v1/products/$productSyncUid',product);
  }

  Future<Map<String,Object?>> deactivateRemoteProduct(String productSyncUid) {
    if(!RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(productSyncUid)) {
      throw ArgumentError('Invalid product sync identity');
    }
    return _mutateRemoteProduct('POST','/v1/products/$productSyncUid/deactivate',{});
  }

  /// Reads the authenticated host runtime profile and operational counters.
  /// This method is intentionally memory-only: it never opens WmsDatabase.
  Future<Map<String,Object?>> fetchRemoteRuntimeBootstrap() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/runtime/bootstrap',
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['employee'] is! Map ||
          decoded['permissions'] is! Map ||
          decoded['settings'] is! Map ||
          decoded['counters'] is! Map) {
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        final message = decoded is Map
            ? decoded['error']?.toString()
            : null;
        throw StateError(message ?? 'Host runtime bootstrap failed');
      }
      return Map<String,Object?>.from(decoded);
    } finally {
      client.close(force: true);
    }
  }

  /// Pulls the approved product catalog from the authoritative host.
  /// Local integer IDs are never copied; stable sync_uid values map records.
  Future<int> syncCatalogFromHost() async {
    await _requireHostBackedBusinessRepositories();
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/catalog/snapshot');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok || decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 || decoded['products'] is! List ||
          decoded['units'] is! List || decoded['aliases'] is! List) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Catalog synchronization failed');
      }
      final products = (decoded['products'] as List)
          .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList();
      final units = (decoded['units'] as List)
          .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList();
      final aliases = (decoded['aliases'] as List)
          .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList();
      final db = await WmsDatabase.instance.database;
      await db.transaction((txn) async {
        final localProductIds = <String,int>{};
        for (final product in products) {
          final uid = product['sync_uid']?.toString() ?? '';
          if (uid.isEmpty) throw StateError('Host sent a product without sync identity');
          final existing = await txn.query('products',
            where: 'sync_uid=?', whereArgs: [uid], limit: 1);
          final code = product['code']?.toString();
          final byCode = existing.isEmpty && code != null && code.isNotEmpty
              ? await txn.query('products', where: 'code=?', whereArgs: [code], limit: 1)
              : <Map<String,Object?>>[];
          final match = existing.isNotEmpty ? existing : byCode;
          final values = <String,Object?>{
            'sync_uid': uid,
            'code': product['code'],
            'name': product['name'],
            'category': product['category'],
            'base_unit_name': product['base_unit_name'],
            'tracking_mode': product['tracking_mode'],
            'purchase_price_minor': product['purchase_price_minor'],
            'issue_price_minor': product['issue_price_minor'],
            'min_stock_base': product['min_stock_base'],
            'is_active': 1,
            'approval_status': 'approved',
            'approved_by': product['approved_by'],
            'approved_at': product['approved_at'],
            'rejection_reason': null,
            'created_at': product['created_at'],
            'updated_at': product['updated_at'],
          };
          final int localId;
          if (match.isNotEmpty) {
            localId = match.first['id'] as int;
            await txn.update('products', values, where: 'id=?', whereArgs: [localId]);
          } else {
            localId = await txn.insert('products', values);
          }
          localProductIds[uid] = localId;
        }
        // Clear active/purchase flags before applying the authoritative unit set.
        // This respects the partial unique index allowing one purchase unit per product.
        for (final localId in localProductIds.values) {
          await txn.update('product_units', {
            'is_active': 0,
            'is_purchase_unit': 0,
          }, where: 'product_id=?', whereArgs: [localId]);
        }
        for (final unit in units) {
          final productUid = unit['product_sync_uid']?.toString() ?? '';
          final productId = localProductIds[productUid];
          final uid = unit['sync_uid']?.toString() ?? '';
          if (productId == null || uid.isEmpty) {
            throw StateError('Host sent a product unit with an unknown identity');
          }
          final values = <String,Object?>{
            'sync_uid': uid,
            'product_id': productId,
            'unit_name': unit['unit_name'],
            'factor_to_base': unit['factor_to_base'],
            'sort_order': unit['sort_order'],
            'sale_price_minor': unit['sale_price_minor'],
            'is_purchase_unit': unit['is_purchase_unit'],
            'is_active': unit['is_active'],
            'created_at': unit['created_at'],
          };
          final existing = await txn.query('product_units',
            where: 'sync_uid=?', whereArgs: [uid], limit: 1);
          final byName = existing.isEmpty
              ? await txn.query('product_units',
                  where: 'product_id=? AND unit_name=?',
                  whereArgs: [productId, unit['unit_name']], limit: 1)
              : <Map<String,Object?>>[];
          final match = existing.isNotEmpty ? existing : byName;
          if (match.isEmpty) {
            await txn.insert('product_units', values);
          } else {
            await txn.update('product_units', values,
              where: 'id=?', whereArgs: [match.first['id']]);
          }
        }
        for (final product in products) {
          final uid = product['sync_uid'].toString();
          final localId = localProductIds[uid]!;
          await txn.delete('product_aliases', where: 'product_id=?', whereArgs: [localId]);
        }
        for (final alias in aliases) {
          final productUid = alias['product_sync_uid']?.toString() ?? '';
          final productId = localProductIds[productUid];
          final value = alias['alias']?.toString().trim() ?? '';
          if (productId != null && value.isNotEmpty) {
            await txn.insert('product_aliases', {
              'product_id': productId,
              'alias': value,
              'created_at': DateTime.now().toUtc().toIso8601String(),
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
        }
      });
      return products.length;
    } finally {
      client.close(force: true);
    }
  }

  /// Reads the host's append-only business change feed. The caller must
  /// apply every returned change successfully before acknowledging its cursor.
  Future<Map<String,Object?>> fetchReplicaChanges({
    int afterSequence = 0,
    int limit = 200,
  }) async {
    if (afterSequence < 0) throw ArgumentError.value(afterSequence, 'afterSequence');
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/replica/changes',
      queryParameters: {
        'after': afterSequence.toString(),
        'limit': limit.clamp(1, 500).toString(),
      },
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['changes'] is! List ||
          decoded['next_sequence'] is! int) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Replica change feed request failed');
      }
      return Map<String,Object?>.from(decoded);
    } finally {
      client.close(force: true);
    }
  }

  Object? _canonicalReplicaValue(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return <String,Object?>{
        for (final key in keys) key: _canonicalReplicaValue(value[key]),
      };
    }
    if (value is List) return value.map(_canonicalReplicaValue).toList();
    return value;
  }

  String _replicaPayloadHash(Object? value) =>
      _hash(jsonEncode(_canonicalReplicaValue(value)));

  // Seeded system accounts are created independently on each phone. Their
  // timestamps naturally differ, while their accounting identity and
  // configuration must match. Treat only those timestamp-only differences
  // as equivalent; never relax conflict checks for user-defined accounts.
  bool _isEquivalentSystemAccount(
    Map<String, Object?>? local,
    Map<String, Object?> remote,
  ) {
    if (local == null ||
        local['account_code'] != remote['account_code'] ||
        local['is_system'] != 1 ||
        remote['is_system'] != 1) {
      return false;
    }
    final localComparable = Map<String, Object?>.from(local)
      ..remove('created_at')
      ..remove('updated_at');
    final remoteComparable = Map<String, Object?>.from(remote)
      ..remove('created_at')
      ..remove('updated_at');
    return _replicaPayloadHash(localComparable) ==
        _replicaPayloadHash(remoteComparable);
  }

  /// Pulls the authoritative host's full baseline and subsequent business
  /// changes into this phone. A divergent local row is recorded as a conflict
  /// instead of being silently overwritten.
  Future<int> syncReplicaFromHost({int pageSize = 200}) async {
    await _requireHostBackedBusinessRepositories();
    final db = await WmsDatabase.instance.database;
    await db.insert('sync_protocol_state', {
      'state_key': 'replica_mode',
      'state_value': 'client',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    final cursorRows = await db.query(
      'sync_protocol_state',
      columns: ['state_value'],
      where: "state_key='replica_last_applied_sequence'",
      limit: 1,
    );
    var cursor = cursorRows.isEmpty
        ? 0
        : int.tryParse(cursorRows.first['state_value'] as String? ?? '') ?? 0;
    var appliedCount = 0;

    while (true) {
      final batch = await fetchReplicaChanges(
        afterSequence: cursor,
        limit: pageSize,
      );
      final changes = (batch['changes'] as List)
          .whereType<Map>()
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      if (changes.isEmpty) break;

      final result = await db.transaction((txn) async {
        await txn.insert('sync_protocol_state', {
          'state_key': 'replica_apply',
          'state_value': '1',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await txn.execute('PRAGMA defer_foreign_keys = ON');
        var lastApplied = cursor;
        Map<String, Object?>? conflict;

        for (final change in changes) {
          final sequence = change['sequence'];
          final table = change['table_name']?.toString() ?? '';
          final operation = change['operation']?.toString() ?? '';
          final validTable = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,127}$')
              .hasMatch(table);
          if (sequence is! int ||
              !validTable ||
              table.startsWith('sync_') ||
              {
                'users', 'roles', 'permissions', 'role_permissions',
                'user_permissions', 'user_sessions', 'sync_devices',
                'app_settings', 'android_metadata',
              }.contains(table) ||
              !{'insert', 'update', 'delete'}.contains(operation)) {
            throw StateError('Host sent an unsupported replica change');
          }

          final exists = await txn.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
            [table],
          );
          if (exists.isEmpty) {
            throw StateError('Replica schema mismatch: missing table $table');
          }
          final columnsInfo = await txn.rawQuery('PRAGMA table_info("$table")');
          final allColumns = columnsInfo
              .map((column) => column['name'] as String)
              .toList();
          final pkColumns = columnsInfo
              .where((column) => (column['pk'] as int? ?? 0) > 0)
              .toList()
            ..sort((a, b) =>
                (a['pk'] as int).compareTo(b['pk'] as int));
          final pkNames = pkColumns
              .map((column) => column['name'] as String)
              .toList();
          if (pkNames.isEmpty) {
            throw StateError('Replica table has no primary key: $table');
          }

          final pkDecoded = jsonDecode(change['primary_key_json'] as String);
          if (pkDecoded is! Map<String, dynamic> ||
              pkNames.any((name) => !pkDecoded.containsKey(name))) {
            throw StateError('Invalid primary key in replica change for $table');
          }
          final where = pkNames.map((name) => '"$name"=?').join(' AND ');
          final whereArgs = pkNames.map((name) => pkDecoded[name]).toList();
          final projectedColumns = allColumns
              .where((name) =>
                  !{'password_hash', 'password_salt', 'token_hash'}
                      .contains(name))
              .toList();
          final localRows = await txn.query(
            table,
            columns: projectedColumns,
            where: where,
            whereArgs: whereArgs,
            limit: 1,
          );
          final localPayload = localRows.isEmpty
              ? null
              : Map<String, Object?>.from(localRows.first);
          final localHash = localPayload == null
              ? null
              : _replicaPayloadHash(localPayload);
          final states = await txn.query(
            'sync_replica_row_state',
            where: 'table_name=? AND primary_key_json=?',
            whereArgs: [table, change['primary_key_json']],
            limit: 1,
          );
          final previousHash = states.isEmpty
              ? null
              : states.first['payload_hash'] as String?;

          if (operation == 'delete') {
            if (localPayload != null &&
                (previousHash == null || localHash != previousHash)) {
              conflict = {
                'sequence': sequence,
                'table_name': table,
                'primary_key_json': change['primary_key_json'],
                'local_payload_json': jsonEncode(localPayload),
                'remote_payload_json': null,
              };
              break;
            }
            if (localPayload != null) {
              await txn.delete(table, where: where, whereArgs: whereArgs);
            }
            await txn.delete(
              'sync_replica_row_state',
              where: 'table_name=? AND primary_key_json=?',
              whereArgs: [table, change['primary_key_json']],
            );
          } else {
            final decodedRow = jsonDecode(change['row_json'] as String);
            if (decodedRow is! Map<String, dynamic>) {
              throw StateError('Invalid row payload for replica table $table');
            }
            final remotePayload = Map<String, Object?>.from(decodedRow);
            if (remotePayload.keys.any((name) => !allColumns.contains(name)) ||
                pkNames.any((name) => !remotePayload.containsKey(name))) {
              throw StateError('Replica payload schema mismatch for $table');
            }
            final remoteHash = _replicaPayloadHash(remotePayload);
            final isSafe = localPayload == null
                ? previousHash == null
                : (previousHash != null
                    ? localHash == previousHash
                    : (localHash == remoteHash ||
                        (table == 'accounting_accounts' &&
                            _isEquivalentSystemAccount(
                              localPayload,
                              remotePayload,
                            ))));
            if (!isSafe) {
              conflict = {
                'sequence': sequence,
                'table_name': table,
                'primary_key_json': change['primary_key_json'],
                'local_payload_json': jsonEncode(localPayload),
                'remote_payload_json': jsonEncode(remotePayload),
              };
              break;
            }

            final names = remotePayload.keys.toList();
            final quotedNames =
                names.map((name) => '"$name"').join(',');
            final placeholders = List.filled(names.length, '?').join(',');
            final conflictTarget =
                pkNames.map((name) => '"$name"').join(',');
            final updates = names
                .where((name) => !pkNames.contains(name))
                .map((name) => '"$name"=excluded."$name"')
                .join(',');
            final action = updates.isEmpty
                ? 'DO NOTHING'
                : 'DO UPDATE SET $updates';
            await txn.rawInsert(
              'INSERT INTO "$table" ($quotedNames) VALUES ($placeholders) '
              'ON CONFLICT ($conflictTarget) $action',
              names.map((name) => remotePayload[name]).toList(),
            );
            await txn.insert(
              'sync_replica_row_state',
              {
                'table_name': table,
                'primary_key_json': change['primary_key_json'],
                'payload_hash': remoteHash,
                'last_sequence': sequence,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }

          lastApplied = sequence;
        }

        await txn.insert(
          'sync_protocol_state',
          {
            'state_key': 'replica_last_applied_sequence',
            'state_value': lastApplied.toString(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await txn.insert(
          'sync_protocol_state',
          {
            'state_key': 'replica_apply',
            'state_value': '0',
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        if (conflict != null) {
          await txn.insert(
            'sync_replica_conflicts',
            {
              'sequence': conflict['sequence'],
              'table_name': conflict['table_name'],
              'primary_key_json': conflict['primary_key_json'],
              'local_payload_json': conflict['local_payload_json'],
              'remote_payload_json': conflict['remote_payload_json'],
              'created_at': DateTime.now().toUtc().toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
        return {
          'last_applied': lastApplied,
          'conflict': conflict,
        };
      });

      final lastApplied = result['last_applied'] as int;
      if (lastApplied > cursor) {
        await acknowledgeReplicaChanges(lastApplied);
        appliedCount += changes
            .where((change) => (change['sequence'] as int) <= lastApplied)
            .length;
        cursor = lastApplied;
      }
      final conflict = result['conflict'];
      if (conflict != null) {
        final conflictRow = conflict as Map;
        throw StateError(
          'Replica conflict at sequence ${conflictRow['sequence']} '
          'in table ${conflictRow['table_name']}; local data was preserved',
        );
      }
      if (batch['has_more'] != true) break;
    }
    return appliedCount;
  }

  Future<void> acknowledgeReplicaChanges(int sequence) async {
    await _requireHostBackedBusinessRepositories();
    if (sequence < 0) throw ArgumentError.value(sequence, 'sequence');
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/replica/ack');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.postUrl(uri);
      request.headers.contentType = ContentType.json;
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.write(jsonEncode({'sequence': sequence}));
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['status'] != 'acknowledged' ||
          decoded['sequence'] != sequence) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Replica acknowledgement failed');
      }
    } finally {
      client.close(force: true);
    }
  }

  /// Authenticates an employee against the host users table over pinned TLS.
  /// The password is never persisted; only the host-issued session token is
  /// stored in platform secure storage.
  Future<Map<String,Object?>> authenticateEmployeeWithHost({
    required String username,
    required String password,
  }) async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || deviceToken == null) {
      throw StateError('This device is not paired with a warehouse host');
    }
    if (username.trim().isEmpty || password.isEmpty) {
      throw ArgumentError('Username and password are required');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/employee-login');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.postUrl(uri);
      request.headers.contentType = ContentType.json;
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.write(jsonEncode({'username': username.trim(), 'password': password}));
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (decoded is! Map<String,dynamic> ||
          response.statusCode != HttpStatus.ok ||
          decoded['status'] != 'authenticated' ||
          decoded['session_token'] is! String ||
          decoded['employee'] is! Map) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Host employee authentication failed');
      }
      final sessionToken = decoded['session_token'] as String;
      if (sessionToken.length < 32) {
        throw StateError('Host returned an invalid employee session');
      }
      await _storage.write(
        key: 'wms_sync_employee_session_token', value: sessionToken,
      );
      return Map<String,Object?>.from(decoded['employee'] as Map);
    } finally {
      client.close(force: true);
    }
  }

  /// Checks the host-issued employee session; no local user database is used.
  Future<Map<String,Object?>> restoreHostEmployeeSession() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final sessionToken = await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        sessionToken == null) {
      throw StateError('No active host employee session');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/employee-session');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', sessionToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['status'] != 'authenticated' ||
          decoded['employee'] is! Map) {
        await _storage.delete(key: 'wms_sync_employee_session_token');
        throw StateError('Host employee session is expired or revoked');
      }
      return Map<String,Object?>.from(decoded['employee'] as Map);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> logoutEmployeeFromHost() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final sessionToken = await _storage.read(key: 'wms_sync_employee_session_token');
    if (host != null && deviceId != null && deviceToken != null &&
        sessionToken != null) {
      final uri = (await _localHostUri(host)).replace(path: '/v1/employee-logout');
      final client = _newPinnedLocalClient(await _requiredClientFingerprint());
      try {
        final request = await client.postUrl(uri);
        request.headers.contentType = ContentType.json;
        request.headers.set('x-device-id', deviceId);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
        request.headers.set('x-employee-session', sessionToken);
        final response = await request.close();
        await response.drain<void>();
        if (response.statusCode != HttpStatus.ok) {
          throw StateError('Host employee logout failed');
        }
      } finally {
        client.close(force: true);
      }
    }
    await _storage.delete(key: 'wms_sync_employee_session_token');
  }

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    // Validate that the secure transport is actually available before
    // touching any local warehouse database on this client.
    final uri = (await _localHostUri(host)).replace(path: '/v1/device-status');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ' + token);
      final response = await request.close();
      final payload = jsonDecode(await utf8.decoder.bind(response).join()) as Map<String, dynamic>;
      if (response.statusCode != HttpStatus.ok) {
        throw StateError(payload['error']?.toString() ?? payload['status']?.toString() ?? 'Connection failed');
      }
      return payload;
    } finally {
      client.close(force: true);
    }
  }
}).hasMatch(expiry)))) {
              throw ArgumentError('Invalid expiry date or split quantity');
            }
            final splitBase=splitQty.toDouble()*factor;
            total+=splitBase;
            await tx.insert('document_line_expiry_splits',{
              'document_line_id':lineId,'expiry_date':expiry,
              'entered_quantity':splitQty,'unit_name_snapshot':unitName,
              'factor_to_base_snapshot':factor,'quantity_base':splitBase,
              'created_at':now,
            });
          }
          if((total-base).abs()>0.000001) {
            throw ArgumentError('Expiry split quantities must equal the line quantity');
          }
        }
      }
      await tx.insert('audit_log',{
        'entity_type':'document','entity_id':docId,
        'action':'remote_draft_created','actor_id':actor['user_id'],
        'details':jsonEncode({'device_id':device,'document_no':docNo,'kind':kind}),
        'created_at':now,
      });
      final response=<String,Object?>{
        'status':'created','document_no':docNo,'document_status':'draft',
      };
      await tx.insert('sync_request_idempotency',{
        'device_id':device,'idempotency_key':key,
        'actor_user_id':actor['user_id'],'request_fingerprint':fingerprint,
        'response_json':jsonEncode(response),'created_at':now,
      });
      await tx.update('sync_devices',{'last_seen_at':now},
        where:'device_id=?',whereArgs:[device]);
      return response;
    });
    if(result['_idempotency_conflict']==true) {
      await _reply(request,HttpStatus.conflict,{'error':'Idempotency key was already used for another request'});
      return;
    }
    await _reply(request,HttpStatus.ok,result);
  }

    Future<void> _remoteProductWrite(HttpRequest request, Database db,String action,String? uid) async {
    final actor=await _productWriter(request,db);
    if(actor==null){await _reply(request,HttpStatus.forbidden,{'error':'Valid host session and products.manage permission required'});return;}
    final key=request.headers.value('idempotency-key')??'';
    if(key.length<16||key.length>128){await _reply(request,HttpStatus.badRequest,{'error':'Idempotency-Key required'});return;}
    final device=actor['device_id'];
    final body=action=='deactivate'?<String,dynamic>{}:await _readBody(request);
    final now=DateTime.now().toUtc().toIso8601String();
    final out=await db.transaction<Map<String,Object?>>((tx) async {
      final requestFingerprint = _hash(jsonEncode({
        'action': action,
        'product_sync_uid': uid,
        'body': body,
      }));
      final replay=await tx.query('sync_request_idempotency',where:'device_id=? AND idempotency_key=?',whereArgs:[device,key],limit:1);
      if(replay.isNotEmpty) {
        final previous = replay.first;
        if ((previous['actor_user_id'] as int?) != actor['user_id'] ||
            previous['request_fingerprint'] != requestFingerprint) {
          return <String,Object?>{'_idempotency_conflict': true};
        }
        return Map<String,Object?>.from(jsonDecode(previous['response_json'] as String) as Map);
      }
      final rows=uid==null?<Map<String,Object?>>[]:await tx.query('products',where:'sync_uid=?',whereArgs:[uid],limit:1);
      if(action!='create'&&rows.isEmpty)throw StateError('Product not found');
      int productId;
      if(action=='deactivate'){
        productId=rows.first['id'] as int;
        await tx.update('products',{'is_active':0,'updated_at':now},where:'id=?',whereArgs:[productId]);
      }else{
        final name=(body['name']??'').toString().trim(),base=(body['base_unit_name']??'').toString().trim();
        final mode=(body['tracking_mode']??'count').toString(),code=(body['code']??'').toString().trim(),category=(body['category']??'').toString().trim();
        final purchase=body['purchase_price_minor']??0,issue=body['issue_price_minor']??0,minimum=body['min_stock_base']??0,raw=body['units'];
        if(name.isEmpty||base.isEmpty||!{'count','weight','volume'}.contains(mode)||purchase is! int||purchase<0||issue is! int||issue<0||minimum is! num||!minimum.isFinite||minimum<0||raw is! List||raw.isEmpty||raw.length>80)throw ArgumentError('Invalid product fields');
        final units=<Map<String,Object?>>[];final seen=<String>{};var purchaseUnits=0;
        for(final item in raw){if(item is! Map)throw ArgumentError('Invalid unit');final n=(item['unit_name']??'').toString().trim(),f=item['factor_to_base'],p=item['sale_price_minor']??0;final buy=item['is_purchase_unit']==true;if(n.isEmpty||!seen.add(n.toLowerCase())||f is! num||!f.isFinite||f<=0||p is! int||p<0)throw ArgumentError('Invalid unit');if(buy)purchaseUnits++;units.add({'unit_name':n,'factor_to_base':f.toDouble(),'sale_price_minor':p,'is_purchase_unit':buy});}
        final baseUnit = units.firstWhere(
          (unit) => (unit['unit_name'] as String).toLowerCase() == base.toLowerCase(),
        );
        if (!seen.contains(base.toLowerCase()) ||
            baseUnit['factor_to_base'] != 1.0 ||
            purchaseUnits != 1) {
          throw ArgumentError(
            'Base unit must have conversion factor 1 and exactly one purchase unit is required',
          );
        }
        final stable=uid??_randomHex(16);
        if(action=='create'){
          productId=await tx.insert('products',{'sync_uid':stable,'code':code.isEmpty?null:code,'name':name,'category':category.isEmpty?null:category,'base_unit_name':base,'tracking_mode':mode,'purchase_price_minor':purchase,'issue_price_minor':issue,'min_stock_base':minimum,'is_active':1,'approval_status':'approved','approved_by':actor['user_id'],'approved_at':now,'created_at':now,'updated_at':now});
        }else{
          productId=rows.first['id'] as int;
          await tx.update('products',{'code':code.isEmpty?null:code,'name':name,'category':category.isEmpty?null:category,'base_unit_name':base,'tracking_mode':mode,'purchase_price_minor':purchase,'issue_price_minor':issue,'min_stock_base':minimum,'is_active':1,'approval_status':'approved','approved_by':actor['user_id'],'approved_at':now,'updated_at':now},where:'id=?',whereArgs:[productId]);
          // Preserve existing unit rows and their stable sync_uid values.
          // The UNIQUE(product_id, unit_name) constraint forbids deactivate-and-reinsert
          // when an edited product keeps the same unit names.
          final existingUnits = await tx.query(
            'product_units',
            where: 'product_id=?',
            whereArgs: [productId],
          );
          final incomingNames = units
              .map((unit) => (unit['unit_name'] as String).toLowerCase())
              .toSet();
          for (final existing in existingUnits) {
            final existingName = (existing['unit_name'] as String).toLowerCase();
            if (!incomingNames.contains(existingName)) {
              await tx.update(
                'product_units',
                {'is_active': 0},
                where: 'id=?',
                whereArgs: [existing['id']],
              );
            }
          }
          await tx.delete('product_aliases',where:'product_id=?',whereArgs:[productId]);
        }
        // Release the partial unique purchase-unit index before assigning
        // the incoming purchase unit. This allows changing the purchase unit
        // without depending on the order of units in the request.
        await tx.update(
          'product_units',
          {'is_purchase_unit': 0},
          where: 'product_id=?',
          whereArgs: [productId],
        );
        for (var i = 0; i < units.length; i++) {
          final unit = units[i];
          final existing = action == 'update'
              ? await tx.query(
                  'product_units',
                  where: 'product_id=? AND unit_name=?',
                  whereArgs: [productId, unit['unit_name']],
                  limit: 1,
                )
              : <Map<String, Object?>>[];
          final values = <String, Object?>{
            'factor_to_base': unit['factor_to_base'],
            'sort_order': i,
            'sale_price_minor': unit['sale_price_minor'],
            'is_purchase_unit': unit['is_purchase_unit'] == true ? 1 : 0,
            'is_active': 1,
          };
          if (existing.isEmpty) {
            await tx.insert('product_units', {
              'sync_uid': _randomHex(16),
              'product_id': productId,
              'unit_name': unit['unit_name'],
              ...values,
              'created_at': now,
            });
          } else {
            await tx.update(
              'product_units',
              values,
              where: 'id=?',
              whereArgs: [existing.first['id']],
            );
          }
        }
        final aliases=body['aliases']??[];
        if(aliases is! List||aliases.length>100)throw ArgumentError('Invalid aliases');
        for(final a in aliases){if(a is! String||a.trim().isEmpty||a.trim().length>120)throw ArgumentError('Invalid alias');await tx.insert('product_aliases',{'product_id':productId,'alias':a.trim(),'created_at':now},conflictAlgorithm:ConflictAlgorithm.ignore);}
        await tx.insert('audit_log',{'entity_type':'product','entity_id':productId,'action':action=='create'?'remote_created':'remote_updated','actor_id':actor['user_id'],'details':jsonEncode({'device_id':device,'product_sync_uid':stable,'before_digest':rows.isEmpty?null:_hash(jsonEncode(rows.first)),'after_digest':_hash(jsonEncode(body))}),'created_at':now});
        final result={'status':action=='create'?'created':'updated','product_sync_uid':stable};
        await tx.insert('sync_request_idempotency',{'device_id':device,'idempotency_key':key,'actor_user_id':actor['user_id'],'request_fingerprint':requestFingerprint,'response_json':jsonEncode(result),'created_at':now});
        return result;
      }
      await tx.insert('audit_log',{'entity_type':'product','entity_id':productId,'action':'remote_deactivated','actor_id':actor['user_id'],'details':jsonEncode({'device_id':device,'product_sync_uid':uid,'before_digest':_hash(jsonEncode(rows.first))}),'created_at':now});
      final result={'status':'deactivated','product_sync_uid':uid};
      await tx.insert('sync_request_idempotency',{'device_id':device,'idempotency_key':key,'actor_user_id':actor['user_id'],'request_fingerprint':requestFingerprint,'response_json':jsonEncode(result),'created_at':now});
      return result;
    });
    if (out['_idempotency_conflict'] == true) {
      await _reply(request, HttpStatus.conflict, {
        'error': 'Idempotency key was already used for a different actor or request',
      });
      return;
    }
    await _reply(request,HttpStatus.ok,out);
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (request.method == 'GET' && request.uri.path == '/v1/health') {
        await _reply(request, HttpStatus.ok, {
          'service': 'NaeemSoft-WMS local device gateway',
          'protocol': 1, 'status': 'online',
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/register') {
        final body = await _readBody(request);
        final suppliedCode = (body['pairing_code'] ?? '').toString();
        final expectedCode = await _storage.read(key: 'wms_sync_pairing_code');
        final deviceId = (body['device_id'] ?? '').toString().trim();
        final label = (body['device_label'] ?? '').toString().trim();
        final role = (body['device_role'] ?? '').toString();
        if (expectedCode == null || _pairingExpiresAt == null ||
            DateTime.now().isAfter(_pairingExpiresAt!) || _failedPairingAttempts >= 10 ||
            suppliedCode.length != 6 ||
            !_constantTimeEquals(_hash(suppliedCode), _hash(expectedCode))) {
          _failedPairingAttempts++;
          await _reply(request, HttpStatus.unauthorized, {'error': 'Invalid or expired pairing code'});
          return;
        }
        if (deviceId.length < 16 || deviceId.length > 96 || label.isEmpty ||
            label.length > 80 || !{'cashier','inventory'}.contains(role)) {
          await _reply(request, HttpStatus.badRequest, {'error': 'Invalid device registration details'});
          return;
        }
        if (_pairedDevicesThisSession >= 2) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Pairing session has reached its two-device limit'});
          return;
        }
        final db = await WmsDatabase.instance.database;
        final token = _randomHex(32);
        final now = DateTime.now().toUtc().toIso8601String();
        await db.insert('sync_devices', {
          'device_id': deviceId, 'device_label': label,
          'device_role': role, 'token_hash': _hash(token),
          'status': 'pending', 'created_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.abort);
        _pairedDevicesThisSession++;
        if (_pairedDevicesThisSession >= 2) {
          await _storage.delete(key: 'wms_sync_pairing_code');
        }
        await _reply(request, HttpStatus.ok, {
          'status': 'pending', 'device_id': deviceId,
          'device_token': token,
          'message': 'Waiting for administrator approval',
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/device-status') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final rows = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (rows.isEmpty || !_constantTimeEquals(
          rows.first['token_hash'] as String, _hash(bearer),
        )) {
          await _reply(request, HttpStatus.unauthorized, {'error': 'Device authentication failed'});
          return;
        }
        final row = rows.first;
        if (row['status'] == 'revoked') {
          await _reply(request, HttpStatus.forbidden, {'status': 'revoked'});
          return;
        }
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'status': row['status'], 'device_role': row['device_role'],
          'server': 'NaeemSoft-WMS', 'protocol': 1,
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/employee-login') {
        final body = await _readBody(request);
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'An approved paired device is required'});
          return;
        }

        final now = DateTime.now().toUtc();
        final failures = (_employeeLoginFailures[deviceId] ?? <DateTime>[])
          .where((time) => now.difference(time) < const Duration(minutes: 10))
          .toList();
        if (failures.length >= 5) {
          _employeeLoginFailures[deviceId] = failures;
          await _reply(request, HttpStatus.tooManyRequests,
            {'error': 'Too many sign-in attempts. Wait ten minutes and retry.'});
          return;
        }

        final username = (body['username'] ?? '').toString().trim();
        final password = (body['password'] ?? '').toString();
        if (username.isEmpty || username.length > 120 ||
            password.isEmpty || password.length > 1024) {
          await _reply(request, HttpStatus.badRequest,
            {'error': 'Invalid sign-in details'});
          return;
        }
        final users = await db.query('users',
          where: 'username=? AND is_active=1',
          whereArgs: [username], limit: 1);
        if (users.isEmpty) {
          failures.add(now);
          _employeeLoginFailures[deviceId] = failures;
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'Invalid username or password, or account disabled'});
          return;
        }
        final employee = users.first;
        final passwordHash = employee['password_hash'] as String? ?? '';
        final passwordSalt = employee['password_salt'] as String? ?? '';
        final validPassword = await PasswordSecurity.verify(
          password: password, storedHash: passwordHash,
          storedSalt: passwordSalt,
        );
        if (!validPassword) {
          failures.add(now);
          _employeeLoginFailures[deviceId] = failures;
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'Invalid username or password, or account disabled'});
          return;
        }

        // Do not create or restore a local user session on the client.
        // The host issues a random, expiring session and stores only its hash.
        final sessionToken = _randomHex(32);
        final sessionExpiry = now.add(const Duration(hours: 12));
        await db.insert('sync_employee_sessions', {
          'token_hash': _hash(sessionToken),
          'device_id': deviceId,
          'user_id': employee['id'],
          'password_hash_snapshot': passwordHash,
          'created_at': now.toIso8601String(),
          'expires_at': sessionExpiry.toIso8601String(),
        });
        _employeeLoginFailures.remove(deviceId);
        await db.update('sync_devices', {
          'last_seen_at': now.toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'status': 'authenticated',
          'session_token': sessionToken,
          'expires_at': sessionExpiry.toIso8601String(),
          'employee': {
            'id': employee['id'],
            'username': employee['username'],
            'full_name': employee['full_name'],
            'role_id': employee['role_id'],
            'department_id': employee['department_id'],
          },
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/employee-session') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeAuthorization =
            request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final sessions = await db.rawQuery("""
          SELECT s.expires_at,u.id,u.username,u.full_name,u.role_id,u.department_id
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [_hash(employeeAuthorization), deviceId, DateTime.now().toUtc().toIso8601String()]);
        if (sessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'status': 'session_expired'});
          return;
        }
        await _reply(request, HttpStatus.ok, {
          'status': 'authenticated',
          'expires_at': sessions.first['expires_at'],
          'employee': {
            'id': sessions.first['id'],
            'username': sessions.first['username'],
            'full_name': sessions.first['full_name'],
            'role_id': sessions.first['role_id'],
            'department_id': sessions.first['department_id'],
          },
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/employee-logout') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeAuthorization =
            request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        await db.delete('sync_employee_sessions',
          where: 'token_hash=? AND device_id=?',
          whereArgs: [_hash(employeeAuthorization), deviceId]);
        await _reply(request, HttpStatus.ok, {'status': 'signed_out'});
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/runtime/bootstrap') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeToken = request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final sessions = await db.rawQuery("""
          SELECT u.id,u.username,u.full_name,u.role_id,u.department_id,
                 u.is_primary_admin,r.name AS role_name,s.expires_at
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          LEFT JOIN roles r ON r.id=u.role_id
          WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>?
            AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (sessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final employee = sessions.first;
        final permissionRows = await db.rawQuery("""
          SELECT p.permission_key,
            CASE
              WHEN up.is_allowed IS NOT NULL THEN up.is_allowed
              WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed
              ELSE 0
            END AS is_allowed
          FROM permissions p
          LEFT JOIN user_permissions up
            ON up.user_id=? AND up.permission_key=p.permission_key
          LEFT JOIN role_permissions rp
            ON rp.role_id=? AND rp.permission_key=p.permission_key
          ORDER BY p.module,p.permission_key
        """, [employee['id'], employee['role_id']]);
        final settingsRows = await db.query('app_settings',
          where: """setting_key IN (
            'company_name','company_phone','company_email','company_country',
            'company_city','company_area','company_address','company_website',
            'company_registration','currency','currency_country',
            'currency_minor_digits','language'
          )""");
        final settings = <String,String>{
          for (final row in settingsRows)
            row['setting_key'] as String: row['setting_value'] as String,
        };
        final countRows = await db.rawQuery("""
          SELECT
            (SELECT COUNT(*) FROM products
              WHERE is_active=1 AND approval_status='approved') AS active_products,
            (SELECT COUNT(*) FROM products
              WHERE approval_status='pending') AS pending_products,
            (SELECT COUNT(*) FROM documents
              WHERE status='pending_approval') AS pending_documents,
            (SELECT COUNT(*) FROM suppliers WHERE is_active=1) AS active_suppliers,
            (SELECT COUNT(*) FROM customers WHERE is_active=1) AS active_customers,
            (SELECT COUNT(*) FROM documents
              WHERE status='approved') AS approved_documents
        """);
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'employee': {
            'username': employee['username'],
            'full_name': employee['full_name'],
            'role_name': employee['role_name'],
            'is_primary_admin': employee['is_primary_admin'] == 1,
            'expires_at': employee['expires_at'],
          },
          'permissions': {
            for (final row in permissionRows)
              row['permission_key'] as String: row['is_allowed'] == 1,
          },
          'settings': settings,
          'counters': countRows.first,
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/catalog/snapshot') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (devices.isEmpty || devices.first['status'] != 'approved' ||
            !_constantTimeEquals(devices.first['token_hash'] as String, _hash(bearer))) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
          return;
        }
        final employeeSessionToken =
            request.headers.value('x-employee-session') ?? '';
        final employeeSessions = await db.rawQuery("""
          SELECT s.token_hash
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeSessionToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (employeeSessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        // Expose stable cross-device identities only. Host-local SQLite
        // integer IDs and approval actor IDs must never leave the host.
        final products = await db.query(
          'products',
          columns: [
            'sync_uid',
            'code',
            'name',
            'category',
            'base_unit_name',
            'tracking_mode',
            'purchase_price_minor',
            'issue_price_minor',
            'min_stock_base',
            'is_active',
            'approval_status',
            'approved_at',
            'created_at',
            'updated_at',
          ],
          where: "is_active=1 AND approval_status='approved'",
          orderBy: 'sync_uid',
        );
        final units = await db.rawQuery("""
          SELECT u.sync_uid,p.sync_uid AS product_sync_uid,
                 u.unit_name,u.factor_to_base,u.sort_order,u.sale_price_minor,
                 u.is_purchase_unit,u.is_active,u.created_at
          FROM product_units u JOIN products p ON p.id=u.product_id
          WHERE p.is_active=1 AND p.approval_status='approved' AND u.is_active=1
          ORDER BY p.sync_uid,u.sort_order,u.id
        """);
        final aliases = await db.rawQuery("""
          SELECT a.alias,p.sync_uid AS product_sync_uid
          FROM product_aliases a JOIN products p ON p.id=a.product_id
          WHERE p.is_active=1 AND p.approval_status='approved'
          ORDER BY p.sync_uid,a.alias
        """);
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'products': products,
          'units': units,
          'aliases': aliases,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/documents/snapshot') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeToken = request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final actors = await db.rawQuery("""
          SELECT u.id,u.role_id
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>?
            AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (actors.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final actor = actors.first;
        final permissionRows = await db.rawQuery("""
          SELECT CASE
            WHEN up.is_allowed IS NOT NULL THEN up.is_allowed
            WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed
            ELSE 0
          END AS allowed
          FROM users u
          LEFT JOIN user_permissions up
            ON up.user_id=u.id AND up.permission_key='documents.view'
          LEFT JOIN role_permissions rp
            ON rp.role_id=u.role_id AND rp.permission_key='documents.view'
          WHERE u.id=? AND u.is_active=1
          LIMIT 1
        """, [actor['id']]);
        if (permissionRows.isEmpty ||
            (permissionRows.first['allowed'] as int? ?? 0) != 1) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'documents.view permission required'});
          return;
        }
        final requestedLimit =
            int.tryParse(request.uri.queryParameters['limit'] ?? '') ?? 100;
        final limit = requestedLimit.clamp(1, 200).toInt();
        final documents = await db.query('documents',
          columns: [
            'id','document_no','kind','document_type','status','party_type',
            'party_name_snapshot','notes','created_at',
            'submitted_at','approved_at','rejection_reason','delivery_status',
            'delivered_at','recipient_name','recipient_signature_note',
          ],
          orderBy: 'created_at DESC,id DESC', limit: limit);
        final ids = documents.map((row) => row['id'] as int).toList();
        final linesByDocument = <int,List<Map<String,Object?>>>{};
        final historyByDocument = <int,List<Map<String,Object?>>>{};
        if (ids.isNotEmpty) {
          final placeholders = List.filled(ids.length, '?').join(',');
          final lines = await db.rawQuery("""
            SELECT l.document_id,p.sync_uid AS product_sync_uid,
              l.product_name_snapshot,l.unit_name_snapshot,l.entered_quantity,
              l.factor_to_base_snapshot,l.base_quantity,l.unit_price_minor,
              l.packaging_note
            FROM document_lines l
            JOIN products p ON p.id=l.product_id
            WHERE l.document_id IN ($placeholders)
            ORDER BY l.document_id,l.id
          """, ids);
          for (final line in lines) {
            final documentId = line['document_id'] as int;
            linesByDocument.putIfAbsent(documentId, () => []).add(
              Map<String,Object?>.from(line)..remove('document_id'),
            );
          }
          final history = await db.rawQuery("""
            SELECT document_id,action,actor_name_snapshot,notes,created_at
            FROM approval_history
            WHERE document_id IN ($placeholders)
            ORDER BY document_id,created_at,id
          """, ids);
          for (final event in history) {
            final documentId = event['document_id'] as int;
            historyByDocument.putIfAbsent(documentId, () => []).add(
              Map<String,Object?>.from(event)..remove('document_id'),
            );
          }
        }
        final result = documents.map((document) {
          final id = document['id'] as int;
          final row = Map<String,Object?>.from(document)..remove('id');
          row['lines'] = linesByDocument[id] ?? <Map<String,Object?>>[];
          row['approval_history'] =
              historyByDocument[id] ?? <Map<String,Object?>>[];
          return row;
        }).toList();
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'documents': result,
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/inventory/snapshot') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final deviceToken = authorization.startsWith('Bearer ')
            ? authorization.substring(7) : '';
        final employeeToken = request.headers.value('x-employee-session') ?? '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=? AND status=?',
          whereArgs: [deviceId, 'approved'], limit: 1);
        if (devices.isEmpty || !_constantTimeEquals(
          devices.first['token_hash'] as String, _hash(deviceToken),
        )) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'Approved paired device authentication required'});
          return;
        }
        final actors = await db.rawQuery("""
          SELECT u.id,u.role_id
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=? AND s.expires_at>?
            AND u.is_active=1 AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (actors.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final actor = actors.first;
        final permissionRows = await db.rawQuery("""
          SELECT CASE
            WHEN up.is_allowed IS NOT NULL THEN up.is_allowed
            WHEN rp.is_allowed IS NOT NULL THEN rp.is_allowed
            ELSE 0
          END AS allowed
          FROM users u
          LEFT JOIN user_permissions up
            ON up.user_id=u.id AND up.permission_key='stock.count'
          LEFT JOIN role_permissions rp
            ON rp.role_id=u.role_id AND rp.permission_key='stock.count'
          WHERE u.id=? AND u.is_active=1
          LIMIT 1
        """, [actor['id']]);
        if (permissionRows.isEmpty ||
            (permissionRows.first['allowed'] as int? ?? 0) != 1) {
          await _reply(request, HttpStatus.forbidden,
            {'error': 'stock.count permission required'});
          return;
        }
        final inventory = await db.rawQuery("""
          SELECT p.sync_uid,p.code,p.name,p.category,p.base_unit_name,
                 p.min_stock_base,
                 COALESCE((
                   SELECT SUM(CASE WHEN m.direction='IN'
                     THEN m.quantity_base ELSE -m.quantity_base END)
                   FROM stock_movements m
                   WHERE m.product_id=p.id
                 ),0) - COALESCE((
                   SELECT SUM(CASE
                     WHEN e.action='flag' THEN e.quantity_base
                     WHEN e.action IN ('write_off','restore') THEN -e.quantity_base
                     ELSE 0 END)
                   FROM hr_inventory_condition_events e
                   WHERE e.product_id=p.id AND e.condition_type='damaged'
                 ),0) AS available_base
          FROM products p
          WHERE p.is_active=1 AND p.approval_status='approved'
          ORDER BY p.name COLLATE NOCASE,p.sync_uid
        """);
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'inventory': inventory,
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/replica/changes') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (devices.isEmpty || devices.first['status'] != 'approved' ||
            !_constantTimeEquals(devices.first['token_hash'] as String, _hash(bearer))) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
          return;
        }
        final employeeSessionToken =
            request.headers.value('x-employee-session') ?? '';
        final employeeSessions = await db.rawQuery("""
          SELECT s.token_hash
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeSessionToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (employeeSessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final after = int.tryParse(request.uri.queryParameters['after'] ?? '') ?? 0;
        final requestedLimit = int.tryParse(request.uri.queryParameters['limit'] ?? '') ?? 200;
        if (after < 0) {
          await _reply(request, HttpStatus.badRequest, {'error': 'Invalid replica cursor'});
          return;
        }
        final limit = requestedLimit.clamp(1, 500).toInt();
        final changes = await db.query('sync_replica_change_log',
          where: 'sequence>?', whereArgs: [after],
          orderBy: 'sequence ASC', limit: limit);
        final next = changes.isEmpty
            ? after
            : changes.last['sequence'] as int;
        final more = await db.rawQuery(
          'SELECT 1 FROM sync_replica_change_log WHERE sequence>? LIMIT 1',
          [next],
        );
        await db.update('sync_devices', {
          'last_seen_at': DateTime.now().toUtc().toIso8601String(),
        }, where: 'device_id=?', whereArgs: [deviceId]);
        await _reply(request, HttpStatus.ok, {
          'protocol': 1,
          'changes': changes,
          'next_sequence': next,
          'has_more': more.isNotEmpty,
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/replica/ack') {
        final deviceId = request.headers.value('x-device-id') ?? '';
        final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
        final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
        final db = await WmsDatabase.instance.database;
        final devices = await db.query('sync_devices',
          where: 'device_id=?', whereArgs: [deviceId], limit: 1);
        if (devices.isEmpty || devices.first['status'] != 'approved' ||
            !_constantTimeEquals(devices.first['token_hash'] as String, _hash(bearer))) {
          await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
          return;
        }
        final employeeSessionToken =
            request.headers.value('x-employee-session') ?? '';
        final employeeSessions = await db.rawQuery("""
          SELECT s.token_hash
          FROM sync_employee_sessions s
          JOIN users u ON u.id=s.user_id
          WHERE s.token_hash=? AND s.device_id=?
            AND s.expires_at>? AND u.is_active=1
            AND s.password_hash_snapshot=u.password_hash
          LIMIT 1
        """, [
          _hash(employeeSessionToken), deviceId,
          DateTime.now().toUtc().toIso8601String(),
        ]);
        if (employeeSessions.isEmpty) {
          await _reply(request, HttpStatus.unauthorized,
            {'error': 'A valid host employee session is required'});
          return;
        }
        final body = await _readBody(request);
        final sequence = body['sequence'];
        if (sequence is! int || sequence < 0) {
          await _reply(request, HttpStatus.badRequest, {'error': 'Invalid acknowledgement sequence'});
          return;
        }
        final maximum = await db.rawQuery(
          'SELECT COALESCE(MAX(sequence),0) AS maximum FROM sync_replica_change_log',
        );
        final maxSequence = maximum.first['maximum'] as int;
        if (sequence > maxSequence) {
          await _reply(request, HttpStatus.conflict, {'error': 'Cannot acknowledge unseen replica changes'});
          return;
        }
        final existing = await db.query('sync_replica_peer_cursors',
          where: 'peer_device_id=?', whereArgs: [deviceId], limit: 1);
        final previous = existing.isEmpty
            ? 0
            : existing.first['acknowledged_sequence'] as int;
        if (sequence < previous) {
          await _reply(request, HttpStatus.conflict, {'error': 'Replica acknowledgement cannot move backwards'});
          return;
        }
        await db.insert('sync_replica_peer_cursors', {
          'peer_device_id': deviceId,
          'acknowledged_sequence': sequence,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await _reply(request, HttpStatus.ok, {
          'status': 'acknowledged',
          'sequence': sequence,
        });
        return;
      }
      if(request.method=='GET'&&request.uri.path=='/v1/products/permission'){
        final db=await WmsDatabase.instance.database;
        final actor=await _productWriter(request,db);
        await _reply(request,HttpStatus.ok,{'can_manage':actor!=null});
        return;
      }
      if(request.method=='POST'&&request.uri.path=='/v1/products'){final db=await WmsDatabase.instance.database;await _remoteProductWrite(request,db,'create',null);return;}
      final productMatch=RegExp(r'^/v1/products/([a-fA-F0-9]{32})(/deactivate)?$').firstMatch(request.uri.path);
      if(productMatch!=null&&((request.method=='PUT'&&productMatch.group(2)==null)||(request.method=='POST'&&productMatch.group(2)=='/deactivate'))){final db=await WmsDatabase.instance.database;await _remoteProductWrite(request,db,productMatch.group(2)==null?'update':'deactivate',productMatch.group(1));return;}
      await _reply(request, HttpStatus.notFound, {'error': 'Endpoint not found'});
    } catch (error) {
      try {
        await _reply(request, HttpStatus.badRequest, {'error': error.toString()});
      } catch (_) {
        try { await request.response.close(); } catch (_) {}
      }
    }
  }

  Future<List<Map<String,Object?>>> registeredDevices() async {
    final db = await WmsDatabase.instance.database;
    return db.query('sync_devices', orderBy: 'created_at DESC');
  }

  Future<void> setDeviceStatus({
    required int id, required String status, required int adminId,
    String? deviceRole,
  }) async {
    if (!{'approved','revoked'}.contains(status)) throw ArgumentError('Invalid device status');
    if (deviceRole != null && !{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final db = await WmsDatabase.instance.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'sync_devices',
        where: 'id=?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Device not found');
      final device = rows.first;
      final previousStatus = device['status']?.toString() ?? 'unknown';
      final now = DateTime.now().toUtc().toIso8601String();
      await txn.update('sync_devices', {
        'status': status,
        'approved_by': adminId,
        'approved_at': status == 'approved' ? now : null,
        if (deviceRole != null) 'device_role': deviceRole,
      }, where: 'id=?', whereArgs: [id]);
      await txn.insert('audit_log', {
        'entity_type': 'sync_device',
        'entity_id': id,
        'action': status == 'approved' ? 'device_approved' : 'device_revoked',
        'actor_id': adminId,
        'details': 'Device ${device['device_label'] ?? device['device_id']}: $previousStatus -> $status',
        'created_at': now,
      });
    });
  }

  Future<Map<String,Object?>> registerWithHost({
    required String host, required String pairingCode,
    required String deviceLabel, required String deviceRole,
    required String certificateFingerprint,
  }) async {
    final normalized = host.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.port != port ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty) {
      throw ArgumentError('A verified https:// host endpoint is required; cleartext HTTP is disabled.');
    }
    final pin = DeviceTlsFingerprint.normalize(certificateFingerprint);
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    if (deviceLabel.trim().isEmpty) throw ArgumentError('Device label is required');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = _newPinnedLocalClient(pin);
    try {
      final request = await client.postUrl(uri.replace(path: '/v1/register'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({
        'pairing_code': pairingCode.trim(), 'device_id': deviceId,
        'device_label': deviceLabel.trim(), 'device_role': deviceRole,
      }));
      final response = await request.close();
      final payload = jsonDecode(await utf8.decoder.bind(response).join()) as Map<String, dynamic>;
      if (response.statusCode != HttpStatus.ok) {
        throw StateError(payload['error']?.toString() ?? 'Pairing failed');
      }
      final deviceToken = payload['device_token']?.toString() ?? '';
      if (deviceToken.length < 32) {
        throw StateError('Host returned an invalid device credential');
      }
      // Persist the client marker first. If any later secure-storage write
      // fails, the next startup still fails closed instead of opening a local
      // warehouse database on a device that has begun host enrollment.
      await _storage.write(key: 'wms_sync_host', value: normalized);
      await _storage.write(key: _clientFingerprintKey, value: pin);
      await _storage.write(key: 'wms_sync_device_id', value: deviceId);
      await _storage.write(key: 'wms_sync_device_token', value: deviceToken);
      await _storage.write(key: 'wms_sync_device_label', value: deviceLabel.trim());
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  /// Reads the host catalog into memory for a read-only remote view.
  /// This method never opens WmsDatabase or writes catalog rows locally.
  Future<Map<String,Object?>> fetchRemoteProductCatalog() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/catalog/snapshot');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final body = await utf8.decoder.bind(response).join();
      final decoded = jsonDecode(body);
      if (response.statusCode != HttpStatus.ok || decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 || decoded['products'] is! List ||
          decoded['units'] is! List || decoded['aliases'] is! List) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        throw StateError(message ?? 'Unable to read the host product catalog');
      }
      return <String,Object?>{
        'products': (decoded['products'] as List)
            .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList(),
        'units': (decoded['units'] as List)
            .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList(),
        'aliases': (decoded['aliases'] as List)
            .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList(),
        'generated_at': decoded['generated_at']?.toString(),
      };
    } finally {
      client.close(force: true);
    }
  }

  /// Reads live stock balances from the authoritative host. No local DB access.
  /// The host enforces the employee's stock.count permission on every request.
  /// Reads recent warehouse documents from the host; never accesses local WMS data.
  Future<Map<String,Object?>> fetchRemoteDocumentsSnapshot({int limit = 100}) async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/documents/snapshot',
      queryParameters: {'limit': limit.clamp(1, 200).toString()},
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['documents'] is! List) {
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Unable to read host documents');
      }
      return <String,Object?>{
        'documents': (decoded['documents'] as List)
            .whereType<Map>()
            .map((row) => Map<String,Object?>.from(row))
            .toList(),
        'generated_at': decoded['generated_at']?.toString(),
      };
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String,Object?>> fetchRemoteInventorySnapshot() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/inventory/snapshot',
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['inventory'] is! List) {
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        final message = decoded is Map
            ? decoded['error']?.toString()
            : null;
        throw StateError(message ?? 'Unable to read host inventory snapshot');
      }
      return <String,Object?>{
        'inventory': (decoded['inventory'] as List)
            .whereType<Map>()
            .map((row) => Map<String,Object?>.from(row))
            .toList(),
        'generated_at': decoded['generated_at']?.toString(),
      };
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> canManageRemoteProducts() async {
    final host=await _storage.read(key:'wms_sync_host');
    final device=await _storage.read(key:'wms_sync_device_id');
    final token=await _storage.read(key:'wms_sync_device_token');
    final employee=await _storage.read(key:'wms_sync_employee_session_token');
    if(host==null||device==null||token==null||employee==null)return false;
    final uri=(await _localHostUri(host)).replace(path:'/v1/products/permission');
    final client=_newPinnedLocalClient(await _requiredClientFingerprint());
    try{
      final request=await client.getUrl(uri);
      request.headers.set('x-device-id',device);
      request.headers.set(HttpHeaders.authorizationHeader,'Bearer $token');
      request.headers.set('x-employee-session',employee);
      final response=await request.close();
      final decoded=jsonDecode(await utf8.decoder.bind(response).join());
      if(response.statusCode!=HttpStatus.ok||decoded is! Map<String,dynamic>)return false;
      return decoded['can_manage']==true;
    }finally{client.close(force:true);}
  }

  Future<Map<String,Object?>> _mutateRemoteProduct(
    String method, String path, Map<String,Object?> payload,
  ) async {
    final host=await _storage.read(key:'wms_sync_host');
    final device=await _storage.read(key:'wms_sync_device_id');
    final token=await _storage.read(key:'wms_sync_device_token');
    final employee=await _storage.read(key:'wms_sync_employee_session_token');
    if(host==null||device==null||token==null||employee==null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri=(await _localHostUri(host)).replace(path:path);
    final client=_newPinnedLocalClient(await _requiredClientFingerprint());
    // Reuse one key for the single transport retry. If the host committed
    // before the connection dropped, its idempotency table returns that result
    // instead of creating or applying the product change twice.
    final idempotencyKey = _randomHex(16);
    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final request=await client.openUrl(method,uri);
          request.headers.contentType=ContentType.json;
          request.headers.set('x-device-id',device);
          request.headers.set(HttpHeaders.authorizationHeader,'Bearer $token');
          request.headers.set('x-employee-session',employee);
          request.headers.set('idempotency-key',idempotencyKey);
          if(payload.isNotEmpty) request.write(jsonEncode(payload));
          final response=await request.close();
          final decoded=jsonDecode(await utf8.decoder.bind(response).join());
          if(response.statusCode!=HttpStatus.ok||decoded is! Map<String,dynamic>) {
            if(response.statusCode==HttpStatus.unauthorized) {
              await _storage.delete(key:'wms_sync_employee_session_token');
            }
            throw StateError(decoded is Map?decoded['error']?.toString()??'Product operation failed':'Product operation failed');
          }
          return Map<String,Object?>.from(decoded);
        } on SocketException {
          if (attempt == 1) rethrow;
        } on HttpException {
          if (attempt == 1) rethrow;
        } on FormatException {
          if (attempt == 1) rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      throw StateError('Product operation could not be confirmed by the host');
    } finally {
      client.close(force:true);
    }
  }

  Future<Map<String,Object?>> createRemoteProduct(Map<String,Object?> product) =>
      _mutateRemoteProduct('POST','/v1/products',product);

  Future<Map<String,Object?>> updateRemoteProduct(
    String productSyncUid, Map<String,Object?> product,
  ) {
    if(!RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(productSyncUid)) {
      throw ArgumentError('Invalid product sync identity');
    }
    return _mutateRemoteProduct('PUT','/v1/products/$productSyncUid',product);
  }

  Future<Map<String,Object?>> deactivateRemoteProduct(String productSyncUid) {
    if(!RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(productSyncUid)) {
      throw ArgumentError('Invalid product sync identity');
    }
    return _mutateRemoteProduct('POST','/v1/products/$productSyncUid/deactivate',{});
  }

  /// Reads the authenticated host runtime profile and operational counters.
  /// This method is intentionally memory-only: it never opens WmsDatabase.
  Future<Map<String,Object?>> fetchRemoteRuntimeBootstrap() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final employeeToken =
        await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        employeeToken == null) {
      throw StateError('Sign in with an approved host employee account first');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/runtime/bootstrap',
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', employeeToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['employee'] is! Map ||
          decoded['permissions'] is! Map ||
          decoded['settings'] is! Map ||
          decoded['counters'] is! Map) {
        if (response.statusCode == HttpStatus.unauthorized) {
          await _storage.delete(key: 'wms_sync_employee_session_token');
        }
        final message = decoded is Map
            ? decoded['error']?.toString()
            : null;
        throw StateError(message ?? 'Host runtime bootstrap failed');
      }
      return Map<String,Object?>.from(decoded);
    } finally {
      client.close(force: true);
    }
  }

  /// Pulls the approved product catalog from the authoritative host.
  /// Local integer IDs are never copied; stable sync_uid values map records.
  Future<int> syncCatalogFromHost() async {
    await _requireHostBackedBusinessRepositories();
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/catalog/snapshot');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok || decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 || decoded['products'] is! List ||
          decoded['units'] is! List || decoded['aliases'] is! List) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Catalog synchronization failed');
      }
      final products = (decoded['products'] as List)
          .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList();
      final units = (decoded['units'] as List)
          .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList();
      final aliases = (decoded['aliases'] as List)
          .whereType<Map>().map((row) => Map<String,Object?>.from(row)).toList();
      final db = await WmsDatabase.instance.database;
      await db.transaction((txn) async {
        final localProductIds = <String,int>{};
        for (final product in products) {
          final uid = product['sync_uid']?.toString() ?? '';
          if (uid.isEmpty) throw StateError('Host sent a product without sync identity');
          final existing = await txn.query('products',
            where: 'sync_uid=?', whereArgs: [uid], limit: 1);
          final code = product['code']?.toString();
          final byCode = existing.isEmpty && code != null && code.isNotEmpty
              ? await txn.query('products', where: 'code=?', whereArgs: [code], limit: 1)
              : <Map<String,Object?>>[];
          final match = existing.isNotEmpty ? existing : byCode;
          final values = <String,Object?>{
            'sync_uid': uid,
            'code': product['code'],
            'name': product['name'],
            'category': product['category'],
            'base_unit_name': product['base_unit_name'],
            'tracking_mode': product['tracking_mode'],
            'purchase_price_minor': product['purchase_price_minor'],
            'issue_price_minor': product['issue_price_minor'],
            'min_stock_base': product['min_stock_base'],
            'is_active': 1,
            'approval_status': 'approved',
            'approved_by': product['approved_by'],
            'approved_at': product['approved_at'],
            'rejection_reason': null,
            'created_at': product['created_at'],
            'updated_at': product['updated_at'],
          };
          final int localId;
          if (match.isNotEmpty) {
            localId = match.first['id'] as int;
            await txn.update('products', values, where: 'id=?', whereArgs: [localId]);
          } else {
            localId = await txn.insert('products', values);
          }
          localProductIds[uid] = localId;
        }
        // Clear active/purchase flags before applying the authoritative unit set.
        // This respects the partial unique index allowing one purchase unit per product.
        for (final localId in localProductIds.values) {
          await txn.update('product_units', {
            'is_active': 0,
            'is_purchase_unit': 0,
          }, where: 'product_id=?', whereArgs: [localId]);
        }
        for (final unit in units) {
          final productUid = unit['product_sync_uid']?.toString() ?? '';
          final productId = localProductIds[productUid];
          final uid = unit['sync_uid']?.toString() ?? '';
          if (productId == null || uid.isEmpty) {
            throw StateError('Host sent a product unit with an unknown identity');
          }
          final values = <String,Object?>{
            'sync_uid': uid,
            'product_id': productId,
            'unit_name': unit['unit_name'],
            'factor_to_base': unit['factor_to_base'],
            'sort_order': unit['sort_order'],
            'sale_price_minor': unit['sale_price_minor'],
            'is_purchase_unit': unit['is_purchase_unit'],
            'is_active': unit['is_active'],
            'created_at': unit['created_at'],
          };
          final existing = await txn.query('product_units',
            where: 'sync_uid=?', whereArgs: [uid], limit: 1);
          final byName = existing.isEmpty
              ? await txn.query('product_units',
                  where: 'product_id=? AND unit_name=?',
                  whereArgs: [productId, unit['unit_name']], limit: 1)
              : <Map<String,Object?>>[];
          final match = existing.isNotEmpty ? existing : byName;
          if (match.isEmpty) {
            await txn.insert('product_units', values);
          } else {
            await txn.update('product_units', values,
              where: 'id=?', whereArgs: [match.first['id']]);
          }
        }
        for (final product in products) {
          final uid = product['sync_uid'].toString();
          final localId = localProductIds[uid]!;
          await txn.delete('product_aliases', where: 'product_id=?', whereArgs: [localId]);
        }
        for (final alias in aliases) {
          final productUid = alias['product_sync_uid']?.toString() ?? '';
          final productId = localProductIds[productUid];
          final value = alias['alias']?.toString().trim() ?? '';
          if (productId != null && value.isNotEmpty) {
            await txn.insert('product_aliases', {
              'product_id': productId,
              'alias': value,
              'created_at': DateTime.now().toUtc().toIso8601String(),
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
        }
      });
      return products.length;
    } finally {
      client.close(force: true);
    }
  }

  /// Reads the host's append-only business change feed. The caller must
  /// apply every returned change successfully before acknowledging its cursor.
  Future<Map<String,Object?>> fetchReplicaChanges({
    int afterSequence = 0,
    int limit = 200,
  }) async {
    if (afterSequence < 0) throw ArgumentError.value(afterSequence, 'afterSequence');
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(
      path: '/v1/replica/changes',
      queryParameters: {
        'after': afterSequence.toString(),
        'limit': limit.clamp(1, 500).toString(),
      },
    );
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['protocol'] != 1 ||
          decoded['changes'] is! List ||
          decoded['next_sequence'] is! int) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Replica change feed request failed');
      }
      return Map<String,Object?>.from(decoded);
    } finally {
      client.close(force: true);
    }
  }

  Object? _canonicalReplicaValue(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return <String,Object?>{
        for (final key in keys) key: _canonicalReplicaValue(value[key]),
      };
    }
    if (value is List) return value.map(_canonicalReplicaValue).toList();
    return value;
  }

  String _replicaPayloadHash(Object? value) =>
      _hash(jsonEncode(_canonicalReplicaValue(value)));

  // Seeded system accounts are created independently on each phone. Their
  // timestamps naturally differ, while their accounting identity and
  // configuration must match. Treat only those timestamp-only differences
  // as equivalent; never relax conflict checks for user-defined accounts.
  bool _isEquivalentSystemAccount(
    Map<String, Object?>? local,
    Map<String, Object?> remote,
  ) {
    if (local == null ||
        local['account_code'] != remote['account_code'] ||
        local['is_system'] != 1 ||
        remote['is_system'] != 1) {
      return false;
    }
    final localComparable = Map<String, Object?>.from(local)
      ..remove('created_at')
      ..remove('updated_at');
    final remoteComparable = Map<String, Object?>.from(remote)
      ..remove('created_at')
      ..remove('updated_at');
    return _replicaPayloadHash(localComparable) ==
        _replicaPayloadHash(remoteComparable);
  }

  /// Pulls the authoritative host's full baseline and subsequent business
  /// changes into this phone. A divergent local row is recorded as a conflict
  /// instead of being silently overwritten.
  Future<int> syncReplicaFromHost({int pageSize = 200}) async {
    await _requireHostBackedBusinessRepositories();
    final db = await WmsDatabase.instance.database;
    await db.insert('sync_protocol_state', {
      'state_key': 'replica_mode',
      'state_value': 'client',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    final cursorRows = await db.query(
      'sync_protocol_state',
      columns: ['state_value'],
      where: "state_key='replica_last_applied_sequence'",
      limit: 1,
    );
    var cursor = cursorRows.isEmpty
        ? 0
        : int.tryParse(cursorRows.first['state_value'] as String? ?? '') ?? 0;
    var appliedCount = 0;

    while (true) {
      final batch = await fetchReplicaChanges(
        afterSequence: cursor,
        limit: pageSize,
      );
      final changes = (batch['changes'] as List)
          .whereType<Map>()
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      if (changes.isEmpty) break;

      final result = await db.transaction((txn) async {
        await txn.insert('sync_protocol_state', {
          'state_key': 'replica_apply',
          'state_value': '1',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await txn.execute('PRAGMA defer_foreign_keys = ON');
        var lastApplied = cursor;
        Map<String, Object?>? conflict;

        for (final change in changes) {
          final sequence = change['sequence'];
          final table = change['table_name']?.toString() ?? '';
          final operation = change['operation']?.toString() ?? '';
          final validTable = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,127}$')
              .hasMatch(table);
          if (sequence is! int ||
              !validTable ||
              table.startsWith('sync_') ||
              {
                'users', 'roles', 'permissions', 'role_permissions',
                'user_permissions', 'user_sessions', 'sync_devices',
                'app_settings', 'android_metadata',
              }.contains(table) ||
              !{'insert', 'update', 'delete'}.contains(operation)) {
            throw StateError('Host sent an unsupported replica change');
          }

          final exists = await txn.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
            [table],
          );
          if (exists.isEmpty) {
            throw StateError('Replica schema mismatch: missing table $table');
          }
          final columnsInfo = await txn.rawQuery('PRAGMA table_info("$table")');
          final allColumns = columnsInfo
              .map((column) => column['name'] as String)
              .toList();
          final pkColumns = columnsInfo
              .where((column) => (column['pk'] as int? ?? 0) > 0)
              .toList()
            ..sort((a, b) =>
                (a['pk'] as int).compareTo(b['pk'] as int));
          final pkNames = pkColumns
              .map((column) => column['name'] as String)
              .toList();
          if (pkNames.isEmpty) {
            throw StateError('Replica table has no primary key: $table');
          }

          final pkDecoded = jsonDecode(change['primary_key_json'] as String);
          if (pkDecoded is! Map<String, dynamic> ||
              pkNames.any((name) => !pkDecoded.containsKey(name))) {
            throw StateError('Invalid primary key in replica change for $table');
          }
          final where = pkNames.map((name) => '"$name"=?').join(' AND ');
          final whereArgs = pkNames.map((name) => pkDecoded[name]).toList();
          final projectedColumns = allColumns
              .where((name) =>
                  !{'password_hash', 'password_salt', 'token_hash'}
                      .contains(name))
              .toList();
          final localRows = await txn.query(
            table,
            columns: projectedColumns,
            where: where,
            whereArgs: whereArgs,
            limit: 1,
          );
          final localPayload = localRows.isEmpty
              ? null
              : Map<String, Object?>.from(localRows.first);
          final localHash = localPayload == null
              ? null
              : _replicaPayloadHash(localPayload);
          final states = await txn.query(
            'sync_replica_row_state',
            where: 'table_name=? AND primary_key_json=?',
            whereArgs: [table, change['primary_key_json']],
            limit: 1,
          );
          final previousHash = states.isEmpty
              ? null
              : states.first['payload_hash'] as String?;

          if (operation == 'delete') {
            if (localPayload != null &&
                (previousHash == null || localHash != previousHash)) {
              conflict = {
                'sequence': sequence,
                'table_name': table,
                'primary_key_json': change['primary_key_json'],
                'local_payload_json': jsonEncode(localPayload),
                'remote_payload_json': null,
              };
              break;
            }
            if (localPayload != null) {
              await txn.delete(table, where: where, whereArgs: whereArgs);
            }
            await txn.delete(
              'sync_replica_row_state',
              where: 'table_name=? AND primary_key_json=?',
              whereArgs: [table, change['primary_key_json']],
            );
          } else {
            final decodedRow = jsonDecode(change['row_json'] as String);
            if (decodedRow is! Map<String, dynamic>) {
              throw StateError('Invalid row payload for replica table $table');
            }
            final remotePayload = Map<String, Object?>.from(decodedRow);
            if (remotePayload.keys.any((name) => !allColumns.contains(name)) ||
                pkNames.any((name) => !remotePayload.containsKey(name))) {
              throw StateError('Replica payload schema mismatch for $table');
            }
            final remoteHash = _replicaPayloadHash(remotePayload);
            final isSafe = localPayload == null
                ? previousHash == null
                : (previousHash != null
                    ? localHash == previousHash
                    : (localHash == remoteHash ||
                        (table == 'accounting_accounts' &&
                            _isEquivalentSystemAccount(
                              localPayload,
                              remotePayload,
                            ))));
            if (!isSafe) {
              conflict = {
                'sequence': sequence,
                'table_name': table,
                'primary_key_json': change['primary_key_json'],
                'local_payload_json': jsonEncode(localPayload),
                'remote_payload_json': jsonEncode(remotePayload),
              };
              break;
            }

            final names = remotePayload.keys.toList();
            final quotedNames =
                names.map((name) => '"$name"').join(',');
            final placeholders = List.filled(names.length, '?').join(',');
            final conflictTarget =
                pkNames.map((name) => '"$name"').join(',');
            final updates = names
                .where((name) => !pkNames.contains(name))
                .map((name) => '"$name"=excluded."$name"')
                .join(',');
            final action = updates.isEmpty
                ? 'DO NOTHING'
                : 'DO UPDATE SET $updates';
            await txn.rawInsert(
              'INSERT INTO "$table" ($quotedNames) VALUES ($placeholders) '
              'ON CONFLICT ($conflictTarget) $action',
              names.map((name) => remotePayload[name]).toList(),
            );
            await txn.insert(
              'sync_replica_row_state',
              {
                'table_name': table,
                'primary_key_json': change['primary_key_json'],
                'payload_hash': remoteHash,
                'last_sequence': sequence,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }

          lastApplied = sequence;
        }

        await txn.insert(
          'sync_protocol_state',
          {
            'state_key': 'replica_last_applied_sequence',
            'state_value': lastApplied.toString(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await txn.insert(
          'sync_protocol_state',
          {
            'state_key': 'replica_apply',
            'state_value': '0',
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        if (conflict != null) {
          await txn.insert(
            'sync_replica_conflicts',
            {
              'sequence': conflict['sequence'],
              'table_name': conflict['table_name'],
              'primary_key_json': conflict['primary_key_json'],
              'local_payload_json': conflict['local_payload_json'],
              'remote_payload_json': conflict['remote_payload_json'],
              'created_at': DateTime.now().toUtc().toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }
        return {
          'last_applied': lastApplied,
          'conflict': conflict,
        };
      });

      final lastApplied = result['last_applied'] as int;
      if (lastApplied > cursor) {
        await acknowledgeReplicaChanges(lastApplied);
        appliedCount += changes
            .where((change) => (change['sequence'] as int) <= lastApplied)
            .length;
        cursor = lastApplied;
      }
      final conflict = result['conflict'];
      if (conflict != null) {
        final conflictRow = conflict as Map;
        throw StateError(
          'Replica conflict at sequence ${conflictRow['sequence']} '
          'in table ${conflictRow['table_name']}; local data was preserved',
        );
      }
      if (batch['has_more'] != true) break;
    }
    return appliedCount;
  }

  Future<void> acknowledgeReplicaChanges(int sequence) async {
    await _requireHostBackedBusinessRepositories();
    if (sequence < 0) throw ArgumentError.value(sequence, 'sequence');
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/replica/ack');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.postUrl(uri);
      request.headers.contentType = ContentType.json;
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.write(jsonEncode({'sequence': sequence}));
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['status'] != 'acknowledged' ||
          decoded['sequence'] != sequence) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Replica acknowledgement failed');
      }
    } finally {
      client.close(force: true);
    }
  }

  /// Authenticates an employee against the host users table over pinned TLS.
  /// The password is never persisted; only the host-issued session token is
  /// stored in platform secure storage.
  Future<Map<String,Object?>> authenticateEmployeeWithHost({
    required String username,
    required String password,
  }) async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || deviceToken == null) {
      throw StateError('This device is not paired with a warehouse host');
    }
    if (username.trim().isEmpty || password.isEmpty) {
      throw ArgumentError('Username and password are required');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/employee-login');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.postUrl(uri);
      request.headers.contentType = ContentType.json;
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.write(jsonEncode({'username': username.trim(), 'password': password}));
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (decoded is! Map<String,dynamic> ||
          response.statusCode != HttpStatus.ok ||
          decoded['status'] != 'authenticated' ||
          decoded['session_token'] is! String ||
          decoded['employee'] is! Map) {
        final message = decoded is Map ? decoded['error']?.toString() : null;
        throw StateError(message ?? 'Host employee authentication failed');
      }
      final sessionToken = decoded['session_token'] as String;
      if (sessionToken.length < 32) {
        throw StateError('Host returned an invalid employee session');
      }
      await _storage.write(
        key: 'wms_sync_employee_session_token', value: sessionToken,
      );
      return Map<String,Object?>.from(decoded['employee'] as Map);
    } finally {
      client.close(force: true);
    }
  }

  /// Checks the host-issued employee session; no local user database is used.
  Future<Map<String,Object?>> restoreHostEmployeeSession() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final sessionToken = await _storage.read(key: 'wms_sync_employee_session_token');
    if (host == null || deviceId == null || deviceToken == null ||
        sessionToken == null) {
      throw StateError('No active host employee session');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/employee-session');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
      request.headers.set('x-employee-session', sessionToken);
      final response = await request.close();
      final decoded = jsonDecode(await utf8.decoder.bind(response).join());
      if (response.statusCode != HttpStatus.ok ||
          decoded is! Map<String,dynamic> ||
          decoded['status'] != 'authenticated' ||
          decoded['employee'] is! Map) {
        await _storage.delete(key: 'wms_sync_employee_session_token');
        throw StateError('Host employee session is expired or revoked');
      }
      return Map<String,Object?>.from(decoded['employee'] as Map);
    } finally {
      client.close(force: true);
    }
  }

  Future<void> logoutEmployeeFromHost() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final deviceToken = await _storage.read(key: 'wms_sync_device_token');
    final sessionToken = await _storage.read(key: 'wms_sync_employee_session_token');
    if (host != null && deviceId != null && deviceToken != null &&
        sessionToken != null) {
      final uri = (await _localHostUri(host)).replace(path: '/v1/employee-logout');
      final client = _newPinnedLocalClient(await _requiredClientFingerprint());
      try {
        final request = await client.postUrl(uri);
        request.headers.contentType = ContentType.json;
        request.headers.set('x-device-id', deviceId);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $deviceToken');
        request.headers.set('x-employee-session', sessionToken);
        final response = await request.close();
        await response.drain<void>();
        if (response.statusCode != HttpStatus.ok) {
          throw StateError('Host employee logout failed');
        }
      } finally {
        client.close(force: true);
      }
    }
    await _storage.delete(key: 'wms_sync_employee_session_token');
  }

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    // Validate that the secure transport is actually available before
    // touching any local warehouse database on this client.
    final uri = (await _localHostUri(host)).replace(path: '/v1/device-status');
    final client = _newPinnedLocalClient(await _requiredClientFingerprint());
    try {
      final request = await client.getUrl(uri);
      request.headers.set('x-device-id', deviceId);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ' + token);
      final response = await request.close();
      final payload = jsonDecode(await utf8.decoder.bind(response).join()) as Map<String, dynamic>;
      if (response.statusCode != HttpStatus.ok) {
        throw StateError(payload['error']?.toString() ?? payload['status']?.toString() ?? 'Connection failed');
      }
      return payload;
    } finally {
      client.close(force: true);
    }
  }
}