import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:share_plus/share_plus.dart';

const _storage = FlutterSecureStorage();
const _pinHashKey = 'developer.pin.hash';
const _pinSaltKey = 'developer.pin.salt';
const _seedKey = 'developer.ed25519.seed';
const _organizationsKey = 'developer.organizations.v1';
const _serialHistoryKey = 'developer.serial.history.v1';

void runDeveloperLicenseApp() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DeveloperLicenseApp());
}

class DeveloperLicenseApp extends StatelessWidget {
  const DeveloperLicenseApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'NaeemSoft Developer',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: const Color(0xFF176B57),
          scaffoldBackgroundColor: const Color(0xFFF4F7F5),
          inputDecorationTheme: const InputDecorationTheme(
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        home: const DeveloperHome(),
      );
}

class DeveloperHome extends StatefulWidget {
  const DeveloperHome({super.key});

  @override
  State<DeveloperHome> createState() => _DeveloperHomeState();
}

class _DeveloperHomeState extends State<DeveloperHome> {
  final _pin = TextEditingController();
  final _confirmPin = TextEditingController();
  final _name = TextEditingController();
  final _organizationId = TextEditingController();
  final _country = TextEditingController(text: 'Djibouti');
  final _currency = TextEditingController(text: 'DJF');
  final _serial = TextEditingController(text: '000');
  final _algorithm = Ed25519();

  bool _loading = true;
  bool _unlocked = false;
  bool _hasPin = false;
  bool _busy = false;
  String? _error;
  String? _publicKey;
  String? _token;
  List<Map<String, dynamic>> _organizations = [];
  String? _selectedId;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  @override
  void dispose() {
    _pin.dispose();
    _confirmPin.dispose();
    _name.dispose();
    _organizationId.dispose();
    _country.dispose();
    _currency.dispose();
    _serial.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    final hash = await _storage.read(key: _pinHashKey);
    if (!mounted) return;
    setState(() {
      _hasPin = hash != null;
      _loading = false;
    });
  }

  String _hashPin(String pin, String salt) =>
      sha256.convert(utf8.encode('$salt:$pin')).toString();

  Future<void> _unlock() async {
    final pin = _pin.text.trim();
    if (pin.length < 6) {
      setState(() => _error = 'استخدم رمز دخول من 6 أرقام على الأقل.');
      return;
    }
    if (!_hasPin && pin != _confirmPin.text.trim()) {
      setState(() => _error = 'رمزا الدخول غير متطابقين.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!_hasPin) {
        final random = Random.secure();
        final salt = base64UrlEncode(List<int>.generate(16, (_) => random.nextInt(256)));
        await _storage.write(key: _pinSaltKey, value: salt);
        await _storage.write(key: _pinHashKey, value: _hashPin(pin, salt));
      } else {
        final salt = await _storage.read(key: _pinSaltKey) ?? '';
        final expected = await _storage.read(key: _pinHashKey);
        if (expected == null || _hashPin(pin, salt) != expected) {
          throw StateError('رمز الدخول غير صحيح.');
        }
      }

      var seedText = await _storage.read(key: _seedKey);
      if (seedText == null) {
        final pair = await _algorithm.newKeyPair();
        final seed = await pair.extractPrivateKeyBytes();
        seedText = base64Encode(seed);
        await _storage.write(key: _seedKey, value: seedText);
      }
      final pair = await _algorithm.newKeyPairFromSeed(base64Decode(seedText));
      final publicKey = await pair.extractPublicKey();
      final rawOrganizations = await _storage.read(key: _organizationsKey);
      final decoded = rawOrganizations == null
          ? <dynamic>[]
          : jsonDecode(rawOrganizations) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _organizations = decoded
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList();
        _publicKey = base64Encode(publicKey.bytes);
        _unlocked = true;
        _busy = false;
        _pin.clear();
        _confirmPin.clear();
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString().replaceFirst('Bad state: ', '');
          _busy = false;
        });
      }
    }
  }

  Future<void> _saveOrganizations() async {
    await _storage.write(
      key: _organizationsKey,
      value: jsonEncode(_organizations),
    );
  }

  Future<void> _addOrganization() async {
    final name = _name.text.trim();
    final id = _organizationId.text.trim();
    final country = _country.text.trim();
    final currency = _currency.text.trim().toUpperCase();
    if (name.isEmpty || id.isEmpty || country.isEmpty || currency.isEmpty) {
      setState(() => _error = 'أكمل اسم المؤسسة ومعرّفها والدولة والعملة.');
      return;
    }
    if (_organizations.any((item) => item['id'] == id)) {
      setState(() => _error = 'معرّف المؤسسة مسجل مسبقاً.');
      return;
    }
    final item = {
      'id': id,
      'name': name,
      'country': country,
      'currency': currency,
      'createdAtUtc': DateTime.now().toUtc().toIso8601String(),
      'licenses': <dynamic>[],
    };
    setState(() {
      _organizations.add(item);
      _selectedId = id;
      _error = null;
      _name.clear();
      _organizationId.clear();
    });
    await _saveOrganizations();
  }

  DateTime _addCalendarYear(DateTime date) {
    final year = date.year + 1;
    final lastDay = DateTime.utc(year, date.month + 1, 0).day;
    return DateTime.utc(
      year, date.month, date.day < lastDay ? date.day : lastDay,
      date.hour, date.minute, date.second, date.millisecond, date.microsecond,
    );
  }

  String _b64url(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  int _serialHistoryForSelected() {
    final usedSerials = <int>{};
    // Activation serials are tracked across all organizations, not per organization.
    for (final organization in _organizations) {
      for (final license in (organization['licenses'] as List? ?? [])) {
        final value = int.tryParse(
          (license as Map)['activationCode'].toString().split(' ').last,
        );
        if (value != null) usedSerials.add(value);
      }
    }
    var candidate = 0;
    while (candidate <= 999 && usedSerials.contains(candidate)) {
      candidate++;
    }
    return candidate > 999 ? 999 : candidate;
  }

  Future<void> _issueLicense() async {
    final serialText = _serial.text.trim();
    final serial = int.tryParse(serialText);
    if (serial == null || serial < 0 || serial > 999 || serialText.length != 3) {
      setState(() => _error = 'رقم التفعيل يجب أن يكون ثلاث خانات من 000 إلى 999.');
      return;
    }
    final index = _organizations.indexWhere((item) => item['id'] == _selectedId);
    if (index < 0) {
      setState(() => _error = 'اختر مؤسسة مسجلة أولاً.');
      return;
    }
    final organization = _organizations[index];
    final history = await _storage.read(key: _serialHistoryKey);
    final used = history == null ? <dynamic>[] : jsonDecode(history) as List<dynamic>;
    final activationCode = 'NaeemSoft-WMS $serialText';
    if (used.any((entry) =>
        (entry as Map)['organizationId'] == organization['id'] &&
        entry['activationCode'] == activationCode)) {
      setState(() => _error = 'رقم التفعيل مستخدم لهذه المؤسسة من قبل.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _token = null;
    });
    try {
      final now = DateTime.now().toUtc();
      final previousLicenses = List<dynamic>.from(organization['licenses'] as List? ?? []);
      var startsAt = now;
      for (final license in previousLicenses) {
        final previousExpiry = DateTime.tryParse(
          (license as Map)['expiresAtUtc']?.toString() ?? '',
        );
        if (previousExpiry != null && previousExpiry.isAfter(startsAt)) {
          startsAt = previousExpiry;
        }
      }
      final expiry = _addCalendarYear(startsAt);
      final seedText = await _storage.read(key: _seedKey);
      if (seedText == null) throw StateError('مفتاح التوقيع غير موجود على هذا الجهاز.');
      final pair = await _algorithm.newKeyPairFromSeed(base64Decode(seedText));
      final payload = <String, Object>{
        'version': 1,
        'activationCode': activationCode,
        'licenseId': now.microsecondsSinceEpoch.toString(),
        'organizationId': organization['id'] as String,
        'organizationName': organization['name'] as String,
        'country': organization['country'] as String,
        'currency': organization['currency'] as String,
        'issuedAtUtc': now.toIso8601String(),
        'startsAtUtc': startsAt.toIso8601String(),
        'expiresAtUtc': expiry.toIso8601String(),
        'duration': '12_calendar_months',
      };
      final encodedPayload = _b64url(utf8.encode(jsonEncode(payload)));
      final signature = await _algorithm.sign(
        utf8.encode(encodedPayload),
        keyPair: pair,
      );
      final token = '$encodedPayload.${_b64url(signature.bytes)}';
      used.add({
        'organizationId': organization['id'],
        'activationCode': activationCode,
        'issuedAtUtc': now.toIso8601String(),
        'expiresAtUtc': expiry.toIso8601String(),
      });
      await _storage.write(key: _serialHistoryKey, value: jsonEncode(used));
      final licenses = List<dynamic>.from(organization['licenses'] as List? ?? []);
      licenses.add({
        'activationCode': activationCode,
        'issuedAtUtc': now.toIso8601String(),
        'expiresAtUtc': expiry.toIso8601String(),
      });
      _organizations[index] = {...organization, 'licenses': licenses};
      await _saveOrganizations();
      if (!mounted) return;
      setState(() {
        _token = token;
        _busy = false;
        _serial.text = serial == 999 ? '000' : (serial + 1).toString().padLeft(3, '0');
      });
    } catch (error) {
      if (mounted) setState(() {
        _error = error.toString();
        _busy = false;
      });
    }
  }

  Future<void> _copy(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم النسخ.')),
      );
    }
  }

  Future<void> _shareToken() async {
    final token = _token;
    if (token == null) return;
    await Share.share(token, subject: 'NaeemSoft WMS license');
  }

  void _lock() => setState(() {
        _unlocked = false;
        _token = null;
        _publicKey = null;
        _selectedId = null;
      });

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!_unlocked) {
      return Scaffold(
        appBar: AppBar(title: const Text('NaeemSoft Developer')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.verified_user_outlined, size: 64),
                  const SizedBox(height: 16),
                  Text(
                    _hasPin ? 'دخول المطوّر' : 'إنشاء رمز دخول المطوّر',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 12),
                  const Text('يعمل التطبيق دون إنترنت. احتفظ برمز الدخول ولا تشاركه.'),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _pin,
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(labelText: 'رمز الدخول (6 أرقام أو أكثر)'),
                  ),
                  if (!_hasPin) ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: _confirmPin,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: const InputDecoration(labelText: 'تأكيد رمز الدخول'),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(_error!, style: const TextStyle(color: Colors.red)),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _busy ? null : _unlock,
                    child: Text(_busy ? 'جارٍ التحقق...' : 'فتح تطبيق المطوّر'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final selectedMatches = _organizations.where((item) => item['id'] == _selectedId);
    final selected = selectedMatches.isEmpty ? null : selectedMatches.first;
    return Scaffold(
      appBar: AppBar(
        title: const Text('NaeemSoft Developer'),
        actions: [
          IconButton(
            tooltip: 'قفل التطبيق',
            onPressed: _lock,
            icon: const Icon(Icons.lock_outline),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('مفتاح التحقق العام', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  SelectableText(_publicKey ?? ''),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _publicKey == null ? null : () => _copy(_publicKey!),
                    icon: const Icon(Icons.copy),
                    label: const Text('نسخ المفتاح العام'),
                  ),
                  const Text(
                    'هذا المفتاح يوضع في نسخة المؤسسات فقط. المفتاح الخاص لا يظهر ولا يُصدّر.',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text('تسجيل مؤسسة جديدة', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 10),
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'اسم المؤسسة')),
          const SizedBox(height: 8),
          TextField(controller: _organizationId, decoration: const InputDecoration(labelText: 'معرّف المؤسسة (Organization ID)')),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: TextField(controller: _country, decoration: const InputDecoration(labelText: 'الدولة'))),
            const SizedBox(width: 8),
            Expanded(child: TextField(controller: _currency, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'العملة'))),
          ]),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _addOrganization,
            icon: const Icon(Icons.add_business),
            label: const Text('حفظ المؤسسة'),
          ),
          const Divider(height: 28),
          Text('إصدار / تجديد ترخيص', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            value: _selectedId,
            decoration: const InputDecoration(labelText: 'اختر المؤسسة'),
            items: _organizations.map((item) => DropdownMenuItem<String>(
              value: item['id'] as String,
              child: Text(item['name'] as String),
            )).toList(),
            onChanged: (value) {
              if (value == null) return;
              setState(() {
              _selectedId = value;
              _token = null;
              final history = _serialHistoryForSelected();
              _serial.text = history.toString().padLeft(3, '0');
              });
            },
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _serial,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
            decoration: const InputDecoration(labelText: 'رقم التفعيل (000 إلى 999)'),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _busy || selected == null ? null : _issueLicense,
            icon: const Icon(Icons.key),
            label: Text(_busy ? 'جارٍ إصدار الترخيص...' : 'إصدار رمز التفعيل لمدة 12 شهراً'),
          ),
          if (selected != null) ...[
            const SizedBox(height: 8),
            Text('المؤسسة: ${selected['name']}'),
            Text('المعرّف: ${selected['id']}'),
            Text('التراخيص السابقة: ${(selected['licenses'] as List? ?? []).length}'),
          ],
          if (_token != null) ...[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('رمز التفعيل الكامل', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    SelectableText(_token!),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, children: [
                      OutlinedButton.icon(
                        onPressed: () => _copy(_token!),
                        icon: const Icon(Icons.copy),
                        label: const Text('نسخ الرمز'),
                      ),
                      FilledButton.icon(
                        onPressed: _shareToken,
                        icon: const Icon(Icons.share),
                        label: const Text('مشاركة الرمز'),
                      ),
                    ]),
                    const Text('أرسل الرمز كاملاً إلى المؤسسة. لا ترسل المفتاح الخاص.'),
                  ],
                ),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: Colors.red)),
          ],
          const SizedBox(height: 24),
          Text('المؤسسات المسجلة: ${_organizations.length}'),
        ],
      ),
    );
  }
}
