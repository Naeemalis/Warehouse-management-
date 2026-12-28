import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:pointycastle/asymmetric/api.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';
import 'wms_database.dart';

class DeviceSyncService {
  DeviceSyncService._();
  static final DeviceSyncService instance = DeviceSyncService._();
  static const int port = 8787;
  static const _storage = FlutterSecureStorage();
  HttpServer? _server;
  String? _pairingCode;
  int _pairedDevicesThisSession = 0;
  DateTime? _pairingExpiresAt;
  int _failedPairingAttempts = 0;
  bool get isHosting => _server != null;
  String? _hostCertificateFingerprint;
  String? get hostCertificateFingerprint => _hostCertificateFingerprint;

  String _randomHex(int bytes) => List<int>.generate(
    bytes, (_) => Random.secure().nextInt(256),
  ).map((v) => v.toRadixString(16).padLeft(2, '0')).join();

  String _hash(String value) => sha256.convert(utf8.encode(value)).toString();

  HttpClient _newLocalClient(String expectedFingerprint) {
    if (!RegExp(r'^[a-f0-9]{64}

  /// Only pinned HTTPS hosts are accepted. Legacy HTTP pairings must be enrolled again.
  Future<Uri> _localHostUri(String savedHost) async {
    final uri = Uri.parse(savedHost);
    if (uri.scheme != 'https' || uri.host.isEmpty || uri.port != port ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty) {
      throw StateError('Secure pairing is required. Re-scan the host QR code.');
    }
    return uri;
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
    final code = (Random.secure().nextInt(900000) + 100000).toString();
    await _storage.write(key: 'wms_sync_pairing_code', value: code);
    final securityContext = await _secureHostContext();
    _server = await HttpServer.bindSecure(
      InternetAddress.anyIPv4, port, securityContext, shared: false,
    );
    final db = await WmsDatabase.instance.database;
    await db.insert('sync_protocol_state', {
      'state_key': 'replica_mode',
      'state_value': 'host',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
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
    if (request.contentLength > 8192) throw const FormatException('Request too large');
    final bytes = await request.fold<List<int>>(<int>[], (buffer, chunk) {
      if (buffer.length + chunk.length > 8192) throw const FormatException('Request too large');
      buffer.addAll(chunk);
      return buffer;
    });
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) throw const FormatException('Invalid request');
    return decoded;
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
        final products = await db.query('products',
          where: "is_active=1 AND approval_status='approved'",
          orderBy: 'sync_uid');
        final units = await db.rawQuery("""
          SELECT u.sync_uid,u.product_id,p.sync_uid AS product_sync_uid,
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
    final changed = await db.update('sync_devices', {
      'status': status,
      'approved_by': adminId,
      'approved_at': status == 'approved' ? DateTime.now().toUtc().toIso8601String() : null,
      if (deviceRole != null) 'device_role': deviceRole,
    }, where: 'id=?', whereArgs: [id]);
    if (changed != 1) throw StateError('Device not found');
  }

  Future<Map<String,Object?>> registerWithHost({
    required String host, required String pairingCode,
    required String certificateFingerprint,
    required String deviceLabel, required String deviceRole,
  }) async {
    final normalized = host.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.port != port ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty ||
        !RegExp(r'^[a-f0-9]{64}
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = _newLocalClient(certificateFingerprint);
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
      await _storage.write(key: 'wms_sync_host', value: normalized);
      await _storage.write(key: 'wms_sync_host_fingerprint', value: certificateFingerprint);
      await _storage.write(key: 'wms_sync_device_id', value: deviceId);
      await _storage.write(key: 'wms_sync_device_token', value: payload['device_token'] as String);
      await _storage.write(key: 'wms_sync_device_label', value: deviceLabel.trim());
      final localDb = await WmsDatabase.instance.database;
      await localDb.insert('sync_protocol_state', {
        'state_key': 'replica_mode',
        'state_value': 'client',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  /// Pulls the approved product catalog from the authoritative host.
  /// Local integer IDs are never copied; stable sync_uid values map records.
  Future<int> syncCatalogFromHost() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/catalog/snapshot');
    final client = await _newPairedClient();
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
    final client = await _newPairedClient();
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

  /// Pulls the authoritative host's full baseline and subsequent business
  /// changes into this phone. A divergent local row is recorded as a conflict
  /// instead of being silently overwritten.
  Future<int> syncReplicaFromHost({int pageSize = 200}) async {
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
                    : localHash == remoteHash);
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
    if (sequence < 0) throw ArgumentError.value(sequence, 'sequence');
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/replica/ack');
    final client = await _newPairedClient();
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

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    final localDb = await WmsDatabase.instance.database;
    await localDb.insert('sync_protocol_state', {
      'state_key': 'replica_mode',
      'state_value': 'client',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    final uri = (await _localHostUri(host)).replace(path: '/v1/device-status');
    final client = await _newPairedClient();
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
}).hasMatch(expectedFingerprint)) {
      throw StateError('A valid pinned host certificate fingerprint is required');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 4;
    client.badCertificateCallback = (certificate, host, requestPort) {
      if (requestPort != port) return false;
      final actual = sha256.convert(certificate.der).toString();
      return _constantTimeEquals(actual, expectedFingerprint);
    };
    return client;
  }

  Future<SecurityContext> _secureHostContext() async {
    var certificatePem = await _storage.read(key: 'wms_sync_tls_certificate');
    var privateKeyPem = await _storage.read(key: 'wms_sync_tls_private_key');
    if (certificatePem == null || privateKeyPem == null) {
      final pair = CryptoUtils.generateEcKeyPair();
      final privateKey = pair.privateKey as ECPrivateKey;
      final publicKey = pair.publicKey as ECPublicKey;
      final csr = X509Utils.generateEccCsrPem(
        {'CN': 'NaeemSoft-WMS Local Host'},
        privateKey,
        publicKey,
      );
      certificatePem = X509Utils.generateSelfSignedCertificate(
        privateKey, csr, 3650,
      );
      privateKeyPem = CryptoUtils.encodeEcPrivateKeyToPem(privateKey);
      await _storage.write(key: 'wms_sync_tls_certificate', value: certificatePem);
      await _storage.write(key: 'wms_sync_tls_private_key', value: privateKeyPem);
    }
    final der = base64.decode(
      certificatePem.replaceAll(RegExp(r'-----BEGIN CERTIFICATE-----|-----END CERTIFICATE-----|\s'), ''),
    );
    _hostCertificateFingerprint = sha256.convert(der).toString();
    final context = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(certificatePem))
      ..usePrivateKeyBytes(utf8.encode(privateKeyPem));
    return context;
  }

  Future<HttpClient> _newPairedClient() async {
    final fingerprint = await _storage.read(key: 'wms_sync_host_fingerprint');
    if (fingerprint == null) throw StateError('Secure pairing is required again');
    return _newLocalClient(fingerprint);
  }

  /// Migrates a previously paired local HTTPS URL to direct local HTTP.
  /// Device tokens remain unchanged, so existing approved phones do not need
  /// to be enrolled again after the certificate-free update.
  Future<Uri> _localHostUri(String savedHost) async {
    var uri = Uri.parse(savedHost);
    if (uri.scheme == 'https' && uri.port == port) {
      uri = uri.replace(scheme: 'http');
      await _storage.write(key: 'wms_sync_host', value: uri.toString());
      await _storage.delete(key: 'wms_sync_host_fingerprint');
    }
    if (uri.scheme != 'http' || uri.host.isEmpty || uri.port != port) {
      throw StateError('Saved host must be a local http://IP:$port address');
    }
    return uri;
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
    final code = (Random.secure().nextInt(900000) + 100000).toString();
    await _storage.write(key: 'wms_sync_pairing_code', value: code);
    // Direct local-network HTTP; pairing and device tokens authenticate requests.
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: false);
    final db = await WmsDatabase.instance.database;
    await db.insert('sync_protocol_state', {
      'state_key': 'replica_mode',
      'state_value': 'host',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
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
    if (request.contentLength > 8192) throw const FormatException('Request too large');
    final bytes = await request.fold<List<int>>(<int>[], (buffer, chunk) {
      if (buffer.length + chunk.length > 8192) throw const FormatException('Request too large');
      buffer.addAll(chunk);
      return buffer;
    });
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) throw const FormatException('Invalid request');
    return decoded;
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
        final products = await db.query('products',
          where: "is_active=1 AND approval_status='approved'",
          orderBy: 'sync_uid');
        final units = await db.rawQuery("""
          SELECT u.sync_uid,u.product_id,p.sync_uid AS product_sync_uid,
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
    final changed = await db.update('sync_devices', {
      'status': status,
      'approved_by': adminId,
      'approved_at': status == 'approved' ? DateTime.now().toUtc().toIso8601String() : null,
      if (deviceRole != null) 'device_role': deviceRole,
    }, where: 'id=?', whereArgs: [id]);
    if (changed != 1) throw StateError('Device not found');
  }

  Future<Map<String,Object?>> registerWithHost({
    required String host, required String pairingCode,
    required String deviceLabel, required String deviceRole,
  }) async {
    final normalized = host.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.scheme != 'http' || uri.host.isEmpty || uri.port != port ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty) {
      throw ArgumentError('Host must use local http://IP:8787');
    }
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = await _newPairedClient();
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
      await _storage.write(key: 'wms_sync_host', value: normalized);
      await _storage.write(key: 'wms_sync_device_id', value: deviceId);
      await _storage.write(key: 'wms_sync_device_token', value: payload['device_token'] as String);
      await _storage.write(key: 'wms_sync_device_label', value: deviceLabel.trim());
      final localDb = await WmsDatabase.instance.database;
      await localDb.insert('sync_protocol_state', {
        'state_key': 'replica_mode',
        'state_value': 'client',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  /// Pulls the approved product catalog from the authoritative host.
  /// Local integer IDs are never copied; stable sync_uid values map records.
  Future<int> syncCatalogFromHost() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/catalog/snapshot');
    final client = await _newPairedClient();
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
    final client = await _newPairedClient();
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

  /// Pulls the authoritative host's full baseline and subsequent business
  /// changes into this phone. A divergent local row is recorded as a conflict
  /// instead of being silently overwritten.
  Future<int> syncReplicaFromHost({int pageSize = 200}) async {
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
                    : localHash == remoteHash);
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
    if (sequence < 0) throw ArgumentError.value(sequence, 'sequence');
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/replica/ack');
    final client = await _newPairedClient();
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

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    final localDb = await WmsDatabase.instance.database;
    await localDb.insert('sync_protocol_state', {
      'state_key': 'replica_mode',
      'state_value': 'client',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    final uri = (await _localHostUri(host)).replace(path: '/v1/device-status');
    final client = await _newPairedClient();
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
}).hasMatch(certificateFingerprint)) {
      throw ArgumentError('Secure HTTPS host and certificate fingerprint are required');
    }
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = await _newPairedClient();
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
      await _storage.write(key: 'wms_sync_host', value: normalized);
      await _storage.write(key: 'wms_sync_device_id', value: deviceId);
      await _storage.write(key: 'wms_sync_device_token', value: payload['device_token'] as String);
      await _storage.write(key: 'wms_sync_device_label', value: deviceLabel.trim());
      final localDb = await WmsDatabase.instance.database;
      await localDb.insert('sync_protocol_state', {
        'state_key': 'replica_mode',
        'state_value': 'client',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  /// Pulls the approved product catalog from the authoritative host.
  /// Local integer IDs are never copied; stable sync_uid values map records.
  Future<int> syncCatalogFromHost() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/catalog/snapshot');
    final client = await _newPairedClient();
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
    final client = await _newPairedClient();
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

  /// Pulls the authoritative host's full baseline and subsequent business
  /// changes into this phone. A divergent local row is recorded as a conflict
  /// instead of being silently overwritten.
  Future<int> syncReplicaFromHost({int pageSize = 200}) async {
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
                    : localHash == remoteHash);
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
    if (sequence < 0) throw ArgumentError.value(sequence, 'sequence');
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/replica/ack');
    final client = await _newPairedClient();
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

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    final localDb = await WmsDatabase.instance.database;
    await localDb.insert('sync_protocol_state', {
      'state_key': 'replica_mode',
      'state_value': 'client',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    final uri = (await _localHostUri(host)).replace(path: '/v1/device-status');
    final client = await _newPairedClient();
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
}).hasMatch(expectedFingerprint)) {
      throw StateError('A valid pinned host certificate fingerprint is required');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 4;
    client.badCertificateCallback = (certificate, host, requestPort) {
      if (requestPort != port) return false;
      final actual = sha256.convert(certificate.der).toString();
      return _constantTimeEquals(actual, expectedFingerprint);
    };
    return client;
  }

  Future<SecurityContext> _secureHostContext() async {
    var certificatePem = await _storage.read(key: 'wms_sync_tls_certificate');
    var privateKeyPem = await _storage.read(key: 'wms_sync_tls_private_key');
    if (certificatePem == null || privateKeyPem == null) {
      final pair = CryptoUtils.generateEcKeyPair();
      final privateKey = pair.privateKey as ECPrivateKey;
      final publicKey = pair.publicKey as ECPublicKey;
      final csr = X509Utils.generateEccCsrPem(
        {'CN': 'NaeemSoft-WMS Local Host'},
        privateKey,
        publicKey,
      );
      certificatePem = X509Utils.generateSelfSignedCertificate(
        privateKey, csr, 3650,
      );
      privateKeyPem = CryptoUtils.encodeEcPrivateKeyToPem(privateKey);
      await _storage.write(key: 'wms_sync_tls_certificate', value: certificatePem);
      await _storage.write(key: 'wms_sync_tls_private_key', value: privateKeyPem);
    }
    final der = base64.decode(
      certificatePem.replaceAll(RegExp(r'-----BEGIN CERTIFICATE-----|-----END CERTIFICATE-----|\s'), ''),
    );
    _hostCertificateFingerprint = sha256.convert(der).toString();
    final context = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(certificatePem))
      ..usePrivateKeyBytes(utf8.encode(privateKeyPem));
    return context;
  }

  Future<HttpClient> _newPairedClient() async {
    final fingerprint = await _storage.read(key: 'wms_sync_host_fingerprint');
    if (fingerprint == null) throw StateError('Secure pairing is required again');
    return _newLocalClient(fingerprint);
  }

  /// Migrates a previously paired local HTTPS URL to direct local HTTP.
  /// Device tokens remain unchanged, so existing approved phones do not need
  /// to be enrolled again after the certificate-free update.
  Future<Uri> _localHostUri(String savedHost) async {
    var uri = Uri.parse(savedHost);
    if (uri.scheme == 'https' && uri.port == port) {
      uri = uri.replace(scheme: 'http');
      await _storage.write(key: 'wms_sync_host', value: uri.toString());
      await _storage.delete(key: 'wms_sync_host_fingerprint');
    }
    if (uri.scheme != 'http' || uri.host.isEmpty || uri.port != port) {
      throw StateError('Saved host must be a local http://IP:$port address');
    }
    return uri;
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
    final code = (Random.secure().nextInt(900000) + 100000).toString();
    await _storage.write(key: 'wms_sync_pairing_code', value: code);
    // Direct local-network HTTP; pairing and device tokens authenticate requests.
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: false);
    final db = await WmsDatabase.instance.database;
    await db.insert('sync_protocol_state', {
      'state_key': 'replica_mode',
      'state_value': 'host',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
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
    if (request.contentLength > 8192) throw const FormatException('Request too large');
    final bytes = await request.fold<List<int>>(<int>[], (buffer, chunk) {
      if (buffer.length + chunk.length > 8192) throw const FormatException('Request too large');
      buffer.addAll(chunk);
      return buffer;
    });
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) throw const FormatException('Invalid request');
    return decoded;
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
        final products = await db.query('products',
          where: "is_active=1 AND approval_status='approved'",
          orderBy: 'sync_uid');
        final units = await db.rawQuery("""
          SELECT u.sync_uid,u.product_id,p.sync_uid AS product_sync_uid,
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
    final changed = await db.update('sync_devices', {
      'status': status,
      'approved_by': adminId,
      'approved_at': status == 'approved' ? DateTime.now().toUtc().toIso8601String() : null,
      if (deviceRole != null) 'device_role': deviceRole,
    }, where: 'id=?', whereArgs: [id]);
    if (changed != 1) throw StateError('Device not found');
  }

  Future<Map<String,Object?>> registerWithHost({
    required String host, required String pairingCode,
    required String deviceLabel, required String deviceRole,
  }) async {
    final normalized = host.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(normalized);
    if (uri == null || uri.scheme != 'http' || uri.host.isEmpty || uri.port != port ||
        uri.userInfo.isNotEmpty || uri.query.isNotEmpty || uri.fragment.isNotEmpty) {
      throw ArgumentError('Host must use local http://IP:8787');
    }
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = await _newPairedClient();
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
      await _storage.write(key: 'wms_sync_host', value: normalized);
      await _storage.write(key: 'wms_sync_device_id', value: deviceId);
      await _storage.write(key: 'wms_sync_device_token', value: payload['device_token'] as String);
      await _storage.write(key: 'wms_sync_device_label', value: deviceLabel.trim());
      final localDb = await WmsDatabase.instance.database;
      await localDb.insert('sync_protocol_state', {
        'state_key': 'replica_mode',
        'state_value': 'client',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  /// Pulls the approved product catalog from the authoritative host.
  /// Local integer IDs are never copied; stable sync_uid values map records.
  Future<int> syncCatalogFromHost() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/catalog/snapshot');
    final client = await _newPairedClient();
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
    final client = await _newPairedClient();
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

  /// Pulls the authoritative host's full baseline and subsequent business
  /// changes into this phone. A divergent local row is recorded as a conflict
  /// instead of being silently overwritten.
  Future<int> syncReplicaFromHost({int pageSize = 200}) async {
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
                    : localHash == remoteHash);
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
    if (sequence < 0) throw ArgumentError.value(sequence, 'sequence');
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) {
      throw StateError('This phone is not paired');
    }
    final uri = (await _localHostUri(host)).replace(path: '/v1/replica/ack');
    final client = await _newPairedClient();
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

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    final localDb = await WmsDatabase.instance.database;
    await localDb.insert('sync_protocol_state', {
      'state_key': 'replica_mode',
      'state_value': 'client',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    final uri = (await _localHostUri(host)).replace(path: '/v1/device-status');
    final client = await _newPairedClient();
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