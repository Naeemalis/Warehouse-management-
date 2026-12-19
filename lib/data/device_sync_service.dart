import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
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

  String _randomHex(int bytes) => List<int>.generate(
    bytes, (_) => Random.secure().nextInt(256),
  ).map((v) => v.toRadixString(16).padLeft(2, '0')).join();

  String _hash(String value) => sha256.convert(utf8.encode(value)).toString();

  String _fingerprintFromPem(String pem) {
    const beginMarker = '-----BEGIN CERTIFICATE-----';
    const endMarker = '-----END CERTIFICATE-----';
    final begin = pem.indexOf(beginMarker);
    final end = pem.indexOf(endMarker, begin + beginMarker.length);
    if (begin < 0 || end < 0) throw const FormatException('A PEM X.509 certificate is required');
    final encoded = pem.substring(begin + beginMarker.length, end).replaceAll(RegExp(r'\s'), '');
    final der = base64.decode(encoded);
    return sha256.convert(der).toString();
  }
  SecurityContext _serverSecurityContext(String certificatePem, String privateKeyPem) =>
      SecurityContext(withTrustedRoots: false)
        ..useCertificateChainBytes(utf8.encode(certificatePem))
        ..usePrivateKeyBytes(utf8.encode(privateKeyPem));

  Future<void> configureTlsIdentity({required String certificatePem, required String privateKeyPem}) async {
    _serverSecurityContext(certificatePem, privateKeyPem);
    _fingerprintFromPem(certificatePem);
    await _storage.write(key: 'wms_sync_tls_certificate_pem', value: certificatePem);
    await _storage.write(key: 'wms_sync_tls_private_key_pem', value: privateKeyPem);
  }

  Future<String> tlsFingerprint() async {
    final pem = await _storage.read(key: 'wms_sync_tls_certificate_pem');
    if (pem == null) throw StateError('Configure the TLS certificate and private key before starting the secure host.');
    return _fingerprintFromPem(pem);
  }

  HttpClient _newPinnedClient(String fingerprint) {
    final expected = fingerprint.toLowerCase().replaceAll(':', '');
    if (expected.length != 64 || int.tryParse(expected, radix: 16) == null) {
      throw const FormatException('Invalid TLS fingerprint');
    }
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = const Duration(seconds: 15);
    client.badCertificateCallback = (cert, host, port) =>
        _constantTimeEquals(sha256.convert(cert.der).toString(), expected);
    return client;
  }

  Future<String> _requiredPinnedFingerprint() async {
    final value = await _storage.read(key: 'wms_sync_host_fingerprint');
    if (value == null || value.length != 64 || int.tryParse(value, radix: 16) == null) {
      throw StateError('No trusted TLS fingerprint is stored. Re-pair using a verified secure QR code.');
    }
    return value;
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
    final code = (Random.secure().nextInt(900000) + 100000).toString();
    await _storage.write(key: 'wms_sync_pairing_code', value: code);
    final certificate = await _storage.read(key: 'wms_sync_tls_certificate_pem');
    final privateKey = await _storage.read(key: 'wms_sync_tls_private_key_pem');
    if (certificate == null || privateKey == null) {
      throw StateError('Secure device connection is disabled until a TLS certificate and private key are configured.');
    }
    _server = await HttpServer.bindSecure(
      InternetAddress.anyIPv4, port,
      _serverSecurityContext(certificate, privateKey), shared: false,
    );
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
      if (request.method == 'PUT' && request.uri.path == '/v1/backups') {
        await _receiveBackup(request);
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

  /// Stores a verified device archive separately; it never merges it into
  /// the main phone's live SQLite database.
  Future<void> _receiveBackup(HttpRequest request) async {
    final deviceId = request.headers.value('x-device-id') ?? '';
    final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
    final filename = request.headers.value('x-backup-filename') ?? '';
    final declaredHash = (request.headers.value('x-backup-sha256') ?? '').toLowerCase();
    if (!RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(deviceId) ||
        !RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}\.db$').hasMatch(filename) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(declaredHash) ||
        request.contentLength <= 0 ||
        request.contentLength > 512 * 1024 * 1024) {
      await _reply(request, HttpStatus.badRequest, {'error': 'Invalid backup metadata or size'});
      return;
    }

    final db = await WmsDatabase.instance.database;
    final rows = await db.query('sync_devices',
      where: 'device_id=?', whereArgs: [deviceId], limit: 1);
    if (rows.isEmpty || rows.first['status'] != 'approved' ||
        !_constantTimeEquals(rows.first['token_hash'] as String, _hash(bearer))) {
      await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
      return;
    }

    final root = await getDatabasesPath();
    final directory = Directory(p.join(root, 'received_backups', deviceId));
    await directory.create(recursive: true);
    final temporary = File(p.join(directory.path, '.$filename.uploading'));
    final destination = File(p.join(directory.path, filename));
    var received = 0;
    final sink = temporary.openWrite();
    try {
      await for (final chunk in request) {
        received += chunk.length;
        if (received > 512 * 1024 * 1024 || received > request.contentLength) {
          throw const FormatException('Backup upload exceeded its allowed size');
        }
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      if (received != request.contentLength || !await temporary.exists() ||
          await temporary.length() != request.contentLength) {
        throw const FormatException('Incomplete backup upload');
      }
      final actualHash = (await sha256.bind(temporary.openRead()).first).toString();
      if (!_constantTimeEquals(actualHash, declaredHash)) {
        throw const FormatException('Backup checksum mismatch');
      }
      final verificationDb = await openDatabase(temporary.path, readOnly: true);
      try {
        final check = await verificationDb.rawQuery('PRAGMA quick_check');
        if (check.isEmpty || check.first.values.first != 'ok') {
          throw const FormatException('SQLite integrity check failed');
        }
      } finally {
        await verificationDb.close();
      }

      if (await destination.exists()) await destination.delete();
      await temporary.rename(destination.path);
      final metadata = <String, Object?>{
        'device_id': deviceId,
        'device_label': rows.first['device_label'],
        'device_role': rows.first['device_role'],
        'filename': filename,
        'sha256': actualHash,
        'size_bytes': received,
        'received_at': DateTime.now().toUtc().toIso8601String(),
        'integrity': 'ok',
      };
      await File(p.join(directory.path, '$filename.json'))
          .writeAsString(jsonEncode(metadata), flush: true);
      await db.update('sync_devices', {
        'last_seen_at': DateTime.now().toUtc().toIso8601String(),
      }, where: 'device_id=?', whereArgs: [deviceId]);
      await _reply(request, HttpStatus.ok, {
        'status': 'received', 'filename': filename,
        'size_bytes': received, 'sha256': actualHash, 'integrity': 'ok',
      });
    } catch (error) {
      try { await sink.close(); } catch (_) {}
      if (await temporary.exists()) await temporary.delete();
      await _reply(request, HttpStatus.badRequest, {'error': error.toString()});
    }
  }

  /// Uploads every not-yet-confirmed local archive to the approved main phone.
  /// A per-archive receipt marker lets the client retry safely after interruptions.
  Future<bool> uploadLatestBackup() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) return false;

    final directory = Directory(p.join(await getDatabasesPath(), 'daily_backups'));
    if (!await directory.exists()) return false;
    final backups = <File>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File &&
          RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}[.]db$').hasMatch(p.basename(entity.path))) {
        backups.add(entity);
      }
    }
    if (backups.isEmpty) return false;
    // Oldest first: after a long offline period, deliver the complete retained history.
    backups.sort((a,b) => a.path.compareTo(b.path));
    final legacyMarker = 'wms_backup_uploaded_' + deviceId;
    final legacyValue = await _storage.read(key: legacyMarker);
    final uri = Uri.parse(host).replace(path: '/v1/backups');
    if (uri.scheme != 'https') throw StateError('Insecure HTTP backup transport is disabled');
    final client = _newPinnedClient(await _requiredPinnedFingerprint());
    var uploadedAny = false;
    try {
      for (final backup in backups) {
        final filename = p.basename(backup.path);
        final digest = (await sha256.bind(backup.openRead()).first).toString();
        final uploadKey = 'wms_backup_uploaded_' + deviceId + '_' + filename;
        final confirmed = await _storage.read(key: uploadKey);
        if (confirmed == digest || legacyValue == '$filename|$digest') continue;

        final request = await client.putUrl(uri);
        request.headers.contentType = ContentType('application', 'octet-stream');
        request.headers.contentLength = await backup.length();
        request.headers.set('x-device-id', deviceId);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.set('x-backup-filename', filename);
        request.headers.set('x-backup-sha256', digest);
        await request.addStream(backup.openRead());
        final response = await request.close();
        final payload = jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>;
        if (response.statusCode != HttpStatus.ok ||
            payload['status'] != 'received' || payload['integrity'] != 'ok') {
          throw StateError(payload['error']?.toString() ?? 'Main phone rejected backup');
        }
        await _storage.write(key: uploadKey, value: digest);
        uploadedAny = true;
      }
      if (uploadedAny && backups.isNotEmpty) {
        final newest = backups.last;
        final newestDigest = (await sha256.bind(newest.openRead()).first).toString();
        await _storage.write(key: legacyMarker, value: '${p.basename(newest.path)}|$newestDigest');
      }
      return uploadedAny;
    } finally {
      client.close(force: true);
    }
  }
  /// Lists device-specific archives received by this main phone.
  /// Archives remain separate from the live database and are never merged automatically.
  Future<List<Map<String,Object?>>> receivedBackups() async {
    final root = Directory(p.join(await getDatabasesPath(), 'received_backups'));
    if (!await root.exists()) return <Map<String,Object?>>[];
    final results = <Map<String,Object?>>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      await for (final metadataFile in entity.list(followLinks: false)) {
        if (metadataFile is! File || !metadataFile.path.endsWith('.db.json')) continue;
        try {
          final decoded = jsonDecode(await metadataFile.readAsString());
          if (decoded is! Map<String, dynamic>) continue;
          final filename = decoded['filename']?.toString() ?? '';
          if (!RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}[.]db$').hasMatch(filename)) continue;
          final archive = File(p.join(entity.path, filename));
          if (!await archive.exists()) continue;
          results.add(<String,Object?>{...decoded, 'path': archive.path, 'exists': true});
        } catch (_) {
          // Ignore malformed metadata; never expose an unverified archive as valid.
        }
      }
    }
    results.sort((a,b) => '${b['received_at'] ?? ''}'.compareTo('${a['received_at'] ?? ''}'));
    return results;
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
    required String hostFingerprint,
  }) async {
    final normalized = host.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(normalized);
    final fingerprint = hostFingerprint.toLowerCase().replaceAll(':', '');
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.port != port ||
        !RegExp(r'^[a-f0-9]{64}
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = _newPinnedClient(fingerprint);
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
      await _storage.write(key: 'wms_sync_host_fingerprint', value: fingerprint);
      await _storage.write(key: 'wms_sync_device_id', value: deviceId);
      await _storage.write(key: 'wms_sync_device_token', value: payload['device_token'] as String);
      await _storage.write(key: 'wms_sync_device_label', value: deviceLabel.trim());
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    final uri = Uri.parse(host).replace(path: '/v1/device-status');
    if (uri.scheme != 'https') throw StateError('Insecure HTTP status transport is disabled');
    final client = _newPinnedClient(await _requiredPinnedFingerprint());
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
).hasMatch(expected)) throw const FormatException('Invalid TLS fingerprint');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    client.badCertificateCallback = (cert, host, port) =>
        _constantTimeEquals(sha256.convert(cert.der).toString(), expected);
    return client;
  }

  Future<String> _requiredPinnedFingerprint() async {
    final value = await _storage.read(key: 'wms_sync_host_fingerprint');
    if (value == null || !RegExp(r'^[a-f0-9]{64}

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
    final code = (Random.secure().nextInt(900000) + 100000).toString();
    await _storage.write(key: 'wms_sync_pairing_code', value: code);
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: false);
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
      if (request.method == 'PUT' && request.uri.path == '/v1/backups') {
        await _receiveBackup(request);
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

  /// Stores a verified device archive separately; it never merges it into
  /// the main phone's live SQLite database.
  Future<void> _receiveBackup(HttpRequest request) async {
    final deviceId = request.headers.value('x-device-id') ?? '';
    final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
    final filename = request.headers.value('x-backup-filename') ?? '';
    final declaredHash = (request.headers.value('x-backup-sha256') ?? '').toLowerCase();
    if (!RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(deviceId) ||
        !RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}\.db$').hasMatch(filename) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(declaredHash) ||
        request.contentLength <= 0 ||
        request.contentLength > 512 * 1024 * 1024) {
      await _reply(request, HttpStatus.badRequest, {'error': 'Invalid backup metadata or size'});
      return;
    }

    final db = await WmsDatabase.instance.database;
    final rows = await db.query('sync_devices',
      where: 'device_id=?', whereArgs: [deviceId], limit: 1);
    if (rows.isEmpty || rows.first['status'] != 'approved' ||
        !_constantTimeEquals(rows.first['token_hash'] as String, _hash(bearer))) {
      await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
      return;
    }

    final root = await getDatabasesPath();
    final directory = Directory(p.join(root, 'received_backups', deviceId));
    await directory.create(recursive: true);
    final temporary = File(p.join(directory.path, '.$filename.uploading'));
    final destination = File(p.join(directory.path, filename));
    var received = 0;
    final sink = temporary.openWrite();
    try {
      await for (final chunk in request) {
        received += chunk.length;
        if (received > 512 * 1024 * 1024 || received > request.contentLength) {
          throw const FormatException('Backup upload exceeded its allowed size');
        }
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      if (received != request.contentLength || !await temporary.exists() ||
          await temporary.length() != request.contentLength) {
        throw const FormatException('Incomplete backup upload');
      }
      final actualHash = (await sha256.bind(temporary.openRead()).first).toString();
      if (!_constantTimeEquals(actualHash, declaredHash)) {
        throw const FormatException('Backup checksum mismatch');
      }
      final verificationDb = await openDatabase(temporary.path, readOnly: true);
      try {
        final check = await verificationDb.rawQuery('PRAGMA quick_check');
        if (check.isEmpty || check.first.values.first != 'ok') {
          throw const FormatException('SQLite integrity check failed');
        }
      } finally {
        await verificationDb.close();
      }

      if (await destination.exists()) await destination.delete();
      await temporary.rename(destination.path);
      final metadata = <String, Object?>{
        'device_id': deviceId,
        'device_label': rows.first['device_label'],
        'device_role': rows.first['device_role'],
        'filename': filename,
        'sha256': actualHash,
        'size_bytes': received,
        'received_at': DateTime.now().toUtc().toIso8601String(),
        'integrity': 'ok',
      };
      await File(p.join(directory.path, '$filename.json'))
          .writeAsString(jsonEncode(metadata), flush: true);
      await db.update('sync_devices', {
        'last_seen_at': DateTime.now().toUtc().toIso8601String(),
      }, where: 'device_id=?', whereArgs: [deviceId]);
      await _reply(request, HttpStatus.ok, {
        'status': 'received', 'filename': filename,
        'size_bytes': received, 'sha256': actualHash, 'integrity': 'ok',
      });
    } catch (error) {
      try { await sink.close(); } catch (_) {}
      if (await temporary.exists()) await temporary.delete();
      await _reply(request, HttpStatus.badRequest, {'error': error.toString()});
    }
  }

  /// Uploads every not-yet-confirmed local archive to the approved main phone.
  /// A per-archive receipt marker lets the client retry safely after interruptions.
  Future<bool> uploadLatestBackup() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) return false;

    final directory = Directory(p.join(await getDatabasesPath(), 'daily_backups'));
    if (!await directory.exists()) return false;
    final backups = <File>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File &&
          RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}[.]db$').hasMatch(p.basename(entity.path))) {
        backups.add(entity);
      }
    }
    if (backups.isEmpty) return false;
    // Oldest first: after a long offline period, deliver the complete retained history.
    backups.sort((a,b) => a.path.compareTo(b.path));
    final legacyMarker = 'wms_backup_uploaded_' + deviceId;
    final legacyValue = await _storage.read(key: legacyMarker);
    final uri = Uri.parse(host).replace(path: '/v1/backups');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    var uploadedAny = false;
    try {
      for (final backup in backups) {
        final filename = p.basename(backup.path);
        final digest = (await sha256.bind(backup.openRead()).first).toString();
        final uploadKey = 'wms_backup_uploaded_' + deviceId + '_' + filename;
        final confirmed = await _storage.read(key: uploadKey);
        if (confirmed == digest || legacyValue == '$filename|$digest') continue;

        final request = await client.putUrl(uri);
        request.headers.contentType = ContentType('application', 'octet-stream');
        request.headers.contentLength = await backup.length();
        request.headers.set('x-device-id', deviceId);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.set('x-backup-filename', filename);
        request.headers.set('x-backup-sha256', digest);
        await request.addStream(backup.openRead());
        final response = await request.close();
        final payload = jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>;
        if (response.statusCode != HttpStatus.ok ||
            payload['status'] != 'received' || payload['integrity'] != 'ok') {
          throw StateError(payload['error']?.toString() ?? 'Main phone rejected backup');
        }
        await _storage.write(key: uploadKey, value: digest);
        uploadedAny = true;
      }
      if (uploadedAny && backups.isNotEmpty) {
        final newest = backups.last;
        final newestDigest = (await sha256.bind(newest.openRead()).first).toString();
        await _storage.write(key: legacyMarker, value: '${p.basename(newest.path)}|$newestDigest');
      }
      return uploadedAny;
    } finally {
      client.close(force: true);
    }
  }
  /// Lists device-specific archives received by this main phone.
  /// Archives remain separate from the live database and are never merged automatically.
  Future<List<Map<String,Object?>>> receivedBackups() async {
    final root = Directory(p.join(await getDatabasesPath(), 'received_backups'));
    if (!await root.exists()) return <Map<String,Object?>>[];
    final results = <Map<String,Object?>>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      await for (final metadataFile in entity.list(followLinks: false)) {
        if (metadataFile is! File || !metadataFile.path.endsWith('.db.json')) continue;
        try {
          final decoded = jsonDecode(await metadataFile.readAsString());
          if (decoded is! Map<String, dynamic>) continue;
          final filename = decoded['filename']?.toString() ?? '';
          if (!RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}[.]db$').hasMatch(filename)) continue;
          final archive = File(p.join(entity.path, filename));
          if (!await archive.exists()) continue;
          results.add(<String,Object?>{...decoded, 'path': archive.path, 'exists': true});
        } catch (_) {
          // Ignore malformed metadata; never expose an unverified archive as valid.
        }
      }
    }
    results.sort((a,b) => '${b['received_at'] ?? ''}'.compareTo('${a['received_at'] ?? ''}'));
    return results;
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
    if (uri == null || uri.scheme != 'http' || uri.host.isEmpty || uri.port != port) {
      throw ArgumentError('Host must use http://IP:8787');
    }
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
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
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    final uri = Uri.parse(host).replace(path: '/v1/device-status');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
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
).hasMatch(value)) {
      throw StateError('No trusted TLS fingerprint is stored. Re-pair using a verified secure QR code.');
    }
    return value;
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
    final code = (Random.secure().nextInt(900000) + 100000).toString();
    await _storage.write(key: 'wms_sync_pairing_code', value: code);
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: false);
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
      if (request.method == 'PUT' && request.uri.path == '/v1/backups') {
        await _receiveBackup(request);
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

  /// Stores a verified device archive separately; it never merges it into
  /// the main phone's live SQLite database.
  Future<void> _receiveBackup(HttpRequest request) async {
    final deviceId = request.headers.value('x-device-id') ?? '';
    final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
    final filename = request.headers.value('x-backup-filename') ?? '';
    final declaredHash = (request.headers.value('x-backup-sha256') ?? '').toLowerCase();
    if (!RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(deviceId) ||
        !RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}\.db$').hasMatch(filename) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(declaredHash) ||
        request.contentLength <= 0 ||
        request.contentLength > 512 * 1024 * 1024) {
      await _reply(request, HttpStatus.badRequest, {'error': 'Invalid backup metadata or size'});
      return;
    }

    final db = await WmsDatabase.instance.database;
    final rows = await db.query('sync_devices',
      where: 'device_id=?', whereArgs: [deviceId], limit: 1);
    if (rows.isEmpty || rows.first['status'] != 'approved' ||
        !_constantTimeEquals(rows.first['token_hash'] as String, _hash(bearer))) {
      await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
      return;
    }

    final root = await getDatabasesPath();
    final directory = Directory(p.join(root, 'received_backups', deviceId));
    await directory.create(recursive: true);
    final temporary = File(p.join(directory.path, '.$filename.uploading'));
    final destination = File(p.join(directory.path, filename));
    var received = 0;
    final sink = temporary.openWrite();
    try {
      await for (final chunk in request) {
        received += chunk.length;
        if (received > 512 * 1024 * 1024 || received > request.contentLength) {
          throw const FormatException('Backup upload exceeded its allowed size');
        }
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      if (received != request.contentLength || !await temporary.exists() ||
          await temporary.length() != request.contentLength) {
        throw const FormatException('Incomplete backup upload');
      }
      final actualHash = (await sha256.bind(temporary.openRead()).first).toString();
      if (!_constantTimeEquals(actualHash, declaredHash)) {
        throw const FormatException('Backup checksum mismatch');
      }
      final verificationDb = await openDatabase(temporary.path, readOnly: true);
      try {
        final check = await verificationDb.rawQuery('PRAGMA quick_check');
        if (check.isEmpty || check.first.values.first != 'ok') {
          throw const FormatException('SQLite integrity check failed');
        }
      } finally {
        await verificationDb.close();
      }

      if (await destination.exists()) await destination.delete();
      await temporary.rename(destination.path);
      final metadata = <String, Object?>{
        'device_id': deviceId,
        'device_label': rows.first['device_label'],
        'device_role': rows.first['device_role'],
        'filename': filename,
        'sha256': actualHash,
        'size_bytes': received,
        'received_at': DateTime.now().toUtc().toIso8601String(),
        'integrity': 'ok',
      };
      await File(p.join(directory.path, '$filename.json'))
          .writeAsString(jsonEncode(metadata), flush: true);
      await db.update('sync_devices', {
        'last_seen_at': DateTime.now().toUtc().toIso8601String(),
      }, where: 'device_id=?', whereArgs: [deviceId]);
      await _reply(request, HttpStatus.ok, {
        'status': 'received', 'filename': filename,
        'size_bytes': received, 'sha256': actualHash, 'integrity': 'ok',
      });
    } catch (error) {
      try { await sink.close(); } catch (_) {}
      if (await temporary.exists()) await temporary.delete();
      await _reply(request, HttpStatus.badRequest, {'error': error.toString()});
    }
  }

  /// Uploads every not-yet-confirmed local archive to the approved main phone.
  /// A per-archive receipt marker lets the client retry safely after interruptions.
  Future<bool> uploadLatestBackup() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) return false;

    final directory = Directory(p.join(await getDatabasesPath(), 'daily_backups'));
    if (!await directory.exists()) return false;
    final backups = <File>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File &&
          RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}[.]db$').hasMatch(p.basename(entity.path))) {
        backups.add(entity);
      }
    }
    if (backups.isEmpty) return false;
    // Oldest first: after a long offline period, deliver the complete retained history.
    backups.sort((a,b) => a.path.compareTo(b.path));
    final legacyMarker = 'wms_backup_uploaded_' + deviceId;
    final legacyValue = await _storage.read(key: legacyMarker);
    final uri = Uri.parse(host).replace(path: '/v1/backups');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    var uploadedAny = false;
    try {
      for (final backup in backups) {
        final filename = p.basename(backup.path);
        final digest = (await sha256.bind(backup.openRead()).first).toString();
        final uploadKey = 'wms_backup_uploaded_' + deviceId + '_' + filename;
        final confirmed = await _storage.read(key: uploadKey);
        if (confirmed == digest || legacyValue == '$filename|$digest') continue;

        final request = await client.putUrl(uri);
        request.headers.contentType = ContentType('application', 'octet-stream');
        request.headers.contentLength = await backup.length();
        request.headers.set('x-device-id', deviceId);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.set('x-backup-filename', filename);
        request.headers.set('x-backup-sha256', digest);
        await request.addStream(backup.openRead());
        final response = await request.close();
        final payload = jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>;
        if (response.statusCode != HttpStatus.ok ||
            payload['status'] != 'received' || payload['integrity'] != 'ok') {
          throw StateError(payload['error']?.toString() ?? 'Main phone rejected backup');
        }
        await _storage.write(key: uploadKey, value: digest);
        uploadedAny = true;
      }
      if (uploadedAny && backups.isNotEmpty) {
        final newest = backups.last;
        final newestDigest = (await sha256.bind(newest.openRead()).first).toString();
        await _storage.write(key: legacyMarker, value: '${p.basename(newest.path)}|$newestDigest');
      }
      return uploadedAny;
    } finally {
      client.close(force: true);
    }
  }
  /// Lists device-specific archives received by this main phone.
  /// Archives remain separate from the live database and are never merged automatically.
  Future<List<Map<String,Object?>>> receivedBackups() async {
    final root = Directory(p.join(await getDatabasesPath(), 'received_backups'));
    if (!await root.exists()) return <Map<String,Object?>>[];
    final results = <Map<String,Object?>>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      await for (final metadataFile in entity.list(followLinks: false)) {
        if (metadataFile is! File || !metadataFile.path.endsWith('.db.json')) continue;
        try {
          final decoded = jsonDecode(await metadataFile.readAsString());
          if (decoded is! Map<String, dynamic>) continue;
          final filename = decoded['filename']?.toString() ?? '';
          if (!RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}[.]db$').hasMatch(filename)) continue;
          final archive = File(p.join(entity.path, filename));
          if (!await archive.exists()) continue;
          results.add(<String,Object?>{...decoded, 'path': archive.path, 'exists': true});
        } catch (_) {
          // Ignore malformed metadata; never expose an unverified archive as valid.
        }
      }
    }
    results.sort((a,b) => '${b['received_at'] ?? ''}'.compareTo('${a['received_at'] ?? ''}'));
    return results;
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
    if (uri == null || uri.scheme != 'http' || uri.host.isEmpty || uri.port != port) {
      throw ArgumentError('Host must use http://IP:8787');
    }
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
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
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    final uri = Uri.parse(host).replace(path: '/v1/device-status');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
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
).hasMatch(fingerprint)) {
      throw ArgumentError('Host must use https://IP:8787 and a valid SHA-256 TLS fingerprint');
    }
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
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
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    final uri = Uri.parse(host).replace(path: '/v1/device-status');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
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
).hasMatch(expected)) throw const FormatException('Invalid TLS fingerprint');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    client.badCertificateCallback = (cert, host, port) =>
        _constantTimeEquals(sha256.convert(cert.der).toString(), expected);
    return client;
  }

  Future<String> _requiredPinnedFingerprint() async {
    final value = await _storage.read(key: 'wms_sync_host_fingerprint');
    if (value == null || !RegExp(r'^[a-f0-9]{64}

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
    final code = (Random.secure().nextInt(900000) + 100000).toString();
    await _storage.write(key: 'wms_sync_pairing_code', value: code);
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: false);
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
      if (request.method == 'PUT' && request.uri.path == '/v1/backups') {
        await _receiveBackup(request);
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

  /// Stores a verified device archive separately; it never merges it into
  /// the main phone's live SQLite database.
  Future<void> _receiveBackup(HttpRequest request) async {
    final deviceId = request.headers.value('x-device-id') ?? '';
    final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
    final filename = request.headers.value('x-backup-filename') ?? '';
    final declaredHash = (request.headers.value('x-backup-sha256') ?? '').toLowerCase();
    if (!RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(deviceId) ||
        !RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}\.db$').hasMatch(filename) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(declaredHash) ||
        request.contentLength <= 0 ||
        request.contentLength > 512 * 1024 * 1024) {
      await _reply(request, HttpStatus.badRequest, {'error': 'Invalid backup metadata or size'});
      return;
    }

    final db = await WmsDatabase.instance.database;
    final rows = await db.query('sync_devices',
      where: 'device_id=?', whereArgs: [deviceId], limit: 1);
    if (rows.isEmpty || rows.first['status'] != 'approved' ||
        !_constantTimeEquals(rows.first['token_hash'] as String, _hash(bearer))) {
      await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
      return;
    }

    final root = await getDatabasesPath();
    final directory = Directory(p.join(root, 'received_backups', deviceId));
    await directory.create(recursive: true);
    final temporary = File(p.join(directory.path, '.$filename.uploading'));
    final destination = File(p.join(directory.path, filename));
    var received = 0;
    final sink = temporary.openWrite();
    try {
      await for (final chunk in request) {
        received += chunk.length;
        if (received > 512 * 1024 * 1024 || received > request.contentLength) {
          throw const FormatException('Backup upload exceeded its allowed size');
        }
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      if (received != request.contentLength || !await temporary.exists() ||
          await temporary.length() != request.contentLength) {
        throw const FormatException('Incomplete backup upload');
      }
      final actualHash = (await sha256.bind(temporary.openRead()).first).toString();
      if (!_constantTimeEquals(actualHash, declaredHash)) {
        throw const FormatException('Backup checksum mismatch');
      }
      final verificationDb = await openDatabase(temporary.path, readOnly: true);
      try {
        final check = await verificationDb.rawQuery('PRAGMA quick_check');
        if (check.isEmpty || check.first.values.first != 'ok') {
          throw const FormatException('SQLite integrity check failed');
        }
      } finally {
        await verificationDb.close();
      }

      if (await destination.exists()) await destination.delete();
      await temporary.rename(destination.path);
      final metadata = <String, Object?>{
        'device_id': deviceId,
        'device_label': rows.first['device_label'],
        'device_role': rows.first['device_role'],
        'filename': filename,
        'sha256': actualHash,
        'size_bytes': received,
        'received_at': DateTime.now().toUtc().toIso8601String(),
        'integrity': 'ok',
      };
      await File(p.join(directory.path, '$filename.json'))
          .writeAsString(jsonEncode(metadata), flush: true);
      await db.update('sync_devices', {
        'last_seen_at': DateTime.now().toUtc().toIso8601String(),
      }, where: 'device_id=?', whereArgs: [deviceId]);
      await _reply(request, HttpStatus.ok, {
        'status': 'received', 'filename': filename,
        'size_bytes': received, 'sha256': actualHash, 'integrity': 'ok',
      });
    } catch (error) {
      try { await sink.close(); } catch (_) {}
      if (await temporary.exists()) await temporary.delete();
      await _reply(request, HttpStatus.badRequest, {'error': error.toString()});
    }
  }

  /// Uploads every not-yet-confirmed local archive to the approved main phone.
  /// A per-archive receipt marker lets the client retry safely after interruptions.
  Future<bool> uploadLatestBackup() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) return false;

    final directory = Directory(p.join(await getDatabasesPath(), 'daily_backups'));
    if (!await directory.exists()) return false;
    final backups = <File>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File &&
          RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}[.]db$').hasMatch(p.basename(entity.path))) {
        backups.add(entity);
      }
    }
    if (backups.isEmpty) return false;
    // Oldest first: after a long offline period, deliver the complete retained history.
    backups.sort((a,b) => a.path.compareTo(b.path));
    final legacyMarker = 'wms_backup_uploaded_' + deviceId;
    final legacyValue = await _storage.read(key: legacyMarker);
    final uri = Uri.parse(host).replace(path: '/v1/backups');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    var uploadedAny = false;
    try {
      for (final backup in backups) {
        final filename = p.basename(backup.path);
        final digest = (await sha256.bind(backup.openRead()).first).toString();
        final uploadKey = 'wms_backup_uploaded_' + deviceId + '_' + filename;
        final confirmed = await _storage.read(key: uploadKey);
        if (confirmed == digest || legacyValue == '$filename|$digest') continue;

        final request = await client.putUrl(uri);
        request.headers.contentType = ContentType('application', 'octet-stream');
        request.headers.contentLength = await backup.length();
        request.headers.set('x-device-id', deviceId);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.set('x-backup-filename', filename);
        request.headers.set('x-backup-sha256', digest);
        await request.addStream(backup.openRead());
        final response = await request.close();
        final payload = jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>;
        if (response.statusCode != HttpStatus.ok ||
            payload['status'] != 'received' || payload['integrity'] != 'ok') {
          throw StateError(payload['error']?.toString() ?? 'Main phone rejected backup');
        }
        await _storage.write(key: uploadKey, value: digest);
        uploadedAny = true;
      }
      if (uploadedAny && backups.isNotEmpty) {
        final newest = backups.last;
        final newestDigest = (await sha256.bind(newest.openRead()).first).toString();
        await _storage.write(key: legacyMarker, value: '${p.basename(newest.path)}|$newestDigest');
      }
      return uploadedAny;
    } finally {
      client.close(force: true);
    }
  }
  /// Lists device-specific archives received by this main phone.
  /// Archives remain separate from the live database and are never merged automatically.
  Future<List<Map<String,Object?>>> receivedBackups() async {
    final root = Directory(p.join(await getDatabasesPath(), 'received_backups'));
    if (!await root.exists()) return <Map<String,Object?>>[];
    final results = <Map<String,Object?>>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      await for (final metadataFile in entity.list(followLinks: false)) {
        if (metadataFile is! File || !metadataFile.path.endsWith('.db.json')) continue;
        try {
          final decoded = jsonDecode(await metadataFile.readAsString());
          if (decoded is! Map<String, dynamic>) continue;
          final filename = decoded['filename']?.toString() ?? '';
          if (!RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}[.]db$').hasMatch(filename)) continue;
          final archive = File(p.join(entity.path, filename));
          if (!await archive.exists()) continue;
          results.add(<String,Object?>{...decoded, 'path': archive.path, 'exists': true});
        } catch (_) {
          // Ignore malformed metadata; never expose an unverified archive as valid.
        }
      }
    }
    results.sort((a,b) => '${b['received_at'] ?? ''}'.compareTo('${a['received_at'] ?? ''}'));
    return results;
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
    if (uri == null || uri.scheme != 'http' || uri.host.isEmpty || uri.port != port) {
      throw ArgumentError('Host must use http://IP:8787');
    }
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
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
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    final uri = Uri.parse(host).replace(path: '/v1/device-status');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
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
).hasMatch(value)) {
      throw StateError('No trusted TLS fingerprint is stored. Re-pair using a verified secure QR code.');
    }
    return value;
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
    final code = (Random.secure().nextInt(900000) + 100000).toString();
    await _storage.write(key: 'wms_sync_pairing_code', value: code);
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: false);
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
      if (request.method == 'PUT' && request.uri.path == '/v1/backups') {
        await _receiveBackup(request);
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

  /// Stores a verified device archive separately; it never merges it into
  /// the main phone's live SQLite database.
  Future<void> _receiveBackup(HttpRequest request) async {
    final deviceId = request.headers.value('x-device-id') ?? '';
    final authorization = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final bearer = authorization.startsWith('Bearer ') ? authorization.substring(7) : '';
    final filename = request.headers.value('x-backup-filename') ?? '';
    final declaredHash = (request.headers.value('x-backup-sha256') ?? '').toLowerCase();
    if (!RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(deviceId) ||
        !RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}\.db$').hasMatch(filename) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(declaredHash) ||
        request.contentLength <= 0 ||
        request.contentLength > 512 * 1024 * 1024) {
      await _reply(request, HttpStatus.badRequest, {'error': 'Invalid backup metadata or size'});
      return;
    }

    final db = await WmsDatabase.instance.database;
    final rows = await db.query('sync_devices',
      where: 'device_id=?', whereArgs: [deviceId], limit: 1);
    if (rows.isEmpty || rows.first['status'] != 'approved' ||
        !_constantTimeEquals(rows.first['token_hash'] as String, _hash(bearer))) {
      await _reply(request, HttpStatus.forbidden, {'error': 'Approved device authentication required'});
      return;
    }

    final root = await getDatabasesPath();
    final directory = Directory(p.join(root, 'received_backups', deviceId));
    await directory.create(recursive: true);
    final temporary = File(p.join(directory.path, '.$filename.uploading'));
    final destination = File(p.join(directory.path, filename));
    var received = 0;
    final sink = temporary.openWrite();
    try {
      await for (final chunk in request) {
        received += chunk.length;
        if (received > 512 * 1024 * 1024 || received > request.contentLength) {
          throw const FormatException('Backup upload exceeded its allowed size');
        }
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      if (received != request.contentLength || !await temporary.exists() ||
          await temporary.length() != request.contentLength) {
        throw const FormatException('Incomplete backup upload');
      }
      final actualHash = (await sha256.bind(temporary.openRead()).first).toString();
      if (!_constantTimeEquals(actualHash, declaredHash)) {
        throw const FormatException('Backup checksum mismatch');
      }
      final verificationDb = await openDatabase(temporary.path, readOnly: true);
      try {
        final check = await verificationDb.rawQuery('PRAGMA quick_check');
        if (check.isEmpty || check.first.values.first != 'ok') {
          throw const FormatException('SQLite integrity check failed');
        }
      } finally {
        await verificationDb.close();
      }

      if (await destination.exists()) await destination.delete();
      await temporary.rename(destination.path);
      final metadata = <String, Object?>{
        'device_id': deviceId,
        'device_label': rows.first['device_label'],
        'device_role': rows.first['device_role'],
        'filename': filename,
        'sha256': actualHash,
        'size_bytes': received,
        'received_at': DateTime.now().toUtc().toIso8601String(),
        'integrity': 'ok',
      };
      await File(p.join(directory.path, '$filename.json'))
          .writeAsString(jsonEncode(metadata), flush: true);
      await db.update('sync_devices', {
        'last_seen_at': DateTime.now().toUtc().toIso8601String(),
      }, where: 'device_id=?', whereArgs: [deviceId]);
      await _reply(request, HttpStatus.ok, {
        'status': 'received', 'filename': filename,
        'size_bytes': received, 'sha256': actualHash, 'integrity': 'ok',
      });
    } catch (error) {
      try { await sink.close(); } catch (_) {}
      if (await temporary.exists()) await temporary.delete();
      await _reply(request, HttpStatus.badRequest, {'error': error.toString()});
    }
  }

  /// Uploads every not-yet-confirmed local archive to the approved main phone.
  /// A per-archive receipt marker lets the client retry safely after interruptions.
  Future<bool> uploadLatestBackup() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) return false;

    final directory = Directory(p.join(await getDatabasesPath(), 'daily_backups'));
    if (!await directory.exists()) return false;
    final backups = <File>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File &&
          RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}[.]db$').hasMatch(p.basename(entity.path))) {
        backups.add(entity);
      }
    }
    if (backups.isEmpty) return false;
    // Oldest first: after a long offline period, deliver the complete retained history.
    backups.sort((a,b) => a.path.compareTo(b.path));
    final legacyMarker = 'wms_backup_uploaded_' + deviceId;
    final legacyValue = await _storage.read(key: legacyMarker);
    final uri = Uri.parse(host).replace(path: '/v1/backups');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    var uploadedAny = false;
    try {
      for (final backup in backups) {
        final filename = p.basename(backup.path);
        final digest = (await sha256.bind(backup.openRead()).first).toString();
        final uploadKey = 'wms_backup_uploaded_' + deviceId + '_' + filename;
        final confirmed = await _storage.read(key: uploadKey);
        if (confirmed == digest || legacyValue == '$filename|$digest') continue;

        final request = await client.putUrl(uri);
        request.headers.contentType = ContentType('application', 'octet-stream');
        request.headers.contentLength = await backup.length();
        request.headers.set('x-device-id', deviceId);
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.set('x-backup-filename', filename);
        request.headers.set('x-backup-sha256', digest);
        await request.addStream(backup.openRead());
        final response = await request.close();
        final payload = jsonDecode(await utf8.decoder.bind(response).join())
            as Map<String, dynamic>;
        if (response.statusCode != HttpStatus.ok ||
            payload['status'] != 'received' || payload['integrity'] != 'ok') {
          throw StateError(payload['error']?.toString() ?? 'Main phone rejected backup');
        }
        await _storage.write(key: uploadKey, value: digest);
        uploadedAny = true;
      }
      if (uploadedAny && backups.isNotEmpty) {
        final newest = backups.last;
        final newestDigest = (await sha256.bind(newest.openRead()).first).toString();
        await _storage.write(key: legacyMarker, value: '${p.basename(newest.path)}|$newestDigest');
      }
      return uploadedAny;
    } finally {
      client.close(force: true);
    }
  }
  /// Lists device-specific archives received by this main phone.
  /// Archives remain separate from the live database and are never merged automatically.
  Future<List<Map<String,Object?>>> receivedBackups() async {
    final root = Directory(p.join(await getDatabasesPath(), 'received_backups'));
    if (!await root.exists()) return <Map<String,Object?>>[];
    final results = <Map<String,Object?>>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      await for (final metadataFile in entity.list(followLinks: false)) {
        if (metadataFile is! File || !metadataFile.path.endsWith('.db.json')) continue;
        try {
          final decoded = jsonDecode(await metadataFile.readAsString());
          if (decoded is! Map<String, dynamic>) continue;
          final filename = decoded['filename']?.toString() ?? '';
          if (!RegExp(r'^naeemsoft_wms_[0-9]{8}_[0-9]{9}[.]db$').hasMatch(filename)) continue;
          final archive = File(p.join(entity.path, filename));
          if (!await archive.exists()) continue;
          results.add(<String,Object?>{...decoded, 'path': archive.path, 'exists': true});
        } catch (_) {
          // Ignore malformed metadata; never expose an unverified archive as valid.
        }
      }
    }
    results.sort((a,b) => '${b['received_at'] ?? ''}'.compareTo('${a['received_at'] ?? ''}'));
    return results;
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
    if (uri == null || uri.scheme != 'http' || uri.host.isEmpty || uri.port != port) {
      throw ArgumentError('Host must use http://IP:8787');
    }
    if (!{'cashier','inventory'}.contains(deviceRole)) throw ArgumentError('Invalid device role');
    final deviceId = await _storage.read(key: 'wms_sync_device_id') ?? ('wms-' + _randomHex(24));
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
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
      return {'status': payload['status'], 'device_id': deviceId};
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String,Object?>> checkClientStatus() async {
    final host = await _storage.read(key: 'wms_sync_host');
    final deviceId = await _storage.read(key: 'wms_sync_device_id');
    final token = await _storage.read(key: 'wms_sync_device_token');
    if (host == null || deviceId == null || token == null) throw StateError('This phone is not paired');
    final uri = Uri.parse(host).replace(path: '/v1/device-status');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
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
