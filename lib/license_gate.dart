import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';

import 'data/wms_database.dart';

class LicenseGate extends StatefulWidget {
  const LicenseGate({
    super.key,
    required this.language,
    required this.onLanguage,
    required this.child,
  });

  final String language;
  final ValueChanged<String> onLanguage;
  final Widget child;

  @override
  State<LicenseGate> createState() => _LicenseGateState();
}

class _LicenseGateState extends State<LicenseGate> {
  static const _publicKeyBase64 = 'SVEukCxlrC3heQB63RA8Sywx6W2SUwBYZlNth5SZZ2E=';
  final _db = WmsDatabase.instance;
  final _licenseController = TextEditingController();
  final _organizationNameController = TextEditingController();
  final _organizationIdInputController = TextEditingController();

  static const Map<String, String> _countries = {
    'Djibouti': 'DJF',
    'Yemen': 'YER',
    'Saudi Arabia': 'SAR',
    'United Arab Emirates': 'AED',
    'Somalia': 'SOS',
    'Ethiopia': 'ETB',
    'Kenya': 'KES',
    'Sudan': 'SDG',
    'Egypt': 'EGP',
    'Oman': 'OMR',
    'Qatar': 'QAR',
    'Kuwait': 'KWD',
    'Bahrain': 'BHD',
    'France': 'EUR',
    'United Kingdom': 'GBP',
    'United States': 'USD',
    'India': 'INR',
    'China': 'CNY',
    'Turkey': 'TRY',
  };

  Timer? _licenseTimer;
  bool _loading = true;
  bool _busy = false;
  String _mode = 'setup';
  String? _error;
  String? _organizationId;
  String? _selectedCountry;
  String _selectedLanguage = 'ar';
  String? _currency;
  String? _licenseMessage;

  String _tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  @override
  void initState() {
    super.initState();
    _selectedLanguage = widget.language;
    _load();
    _licenseTimer = Timer.periodic(const Duration(minutes: 1), (_) => _recheckActiveLicense());
  }

  Future<Map<String, String>> _settings() async {
    final database = await _db.database;
    final rows = await database.query('app_settings');
    return {
      for (final row in rows)
        row['setting_key'] as String: row['setting_value'] as String,
    };
  }

  Future<void> _saveSetting(String key, String value) async {
    final database = await _db.database;
    await database.insert(
      'app_settings',
      {'setting_key': key, 'setting_value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> _load() async {
    try {
      final settings = await _settings();
      final organizationId = settings['organization_id'];
      if (organizationId == null || organizationId.isEmpty) {
        if (mounted) setState(() => _mode = 'setup');
      } else {
        _organizationId = organizationId;
        _organizationNameController.text = settings['company_name'] ?? '';
        _organizationIdInputController.text = organizationId;
        _selectedCountry = settings['country'];
        _currency = settings['currency'];
        _selectedLanguage = settings['language'] ?? widget.language;
        final token = settings['license_token'];
        if (token == null || token.isEmpty) {
          if (mounted) setState(() => _mode = 'activate');
        } else {
          final result = await _verifyLicense(
            token: token,
            organizationId: organizationId,
            organizationName: settings['company_name'] ?? '',
            country: settings['country'] ?? '',
            currency: settings['currency'] ?? '',
            lastSeen: settings['license_last_seen_utc'],
          );
          if (result.valid) {
            await _saveSetting('license_last_seen_utc', DateTime.now().toUtc().toIso8601String());
            if (mounted) setState(() => _mode = 'active');
          } else {
            if (mounted) setState(() {
              _mode = 'activate';
              _licenseMessage = result.message;
            });
          }
        }
      }
    } catch (e) {
      if (mounted) setState(() {
        _mode = 'setup';
        _error = e.toString();
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _recheckActiveLicense() async {
    if (!mounted || _mode != 'active' || _organizationId == null) return;
    final settings = await _settings();
    final token = settings['license_token'];
    if (token == null || token.isEmpty) {
      if (mounted) setState(() => _mode = 'activate');
      return;
    }
    final result = await _verifyLicense(
      token: token,
      organizationId: _organizationId!,
      organizationName: settings['company_name'] ?? '',
      country: settings['country'] ?? '',
      currency: settings['currency'] ?? '',
      lastSeen: settings['license_last_seen_utc'],
    );
    if (!result.valid) {
      if (mounted) setState(() {
        _mode = 'activate';
        _licenseMessage = result.message;
      });
      return;
    }
    await _saveSetting('license_last_seen_utc', DateTime.now().toUtc().toIso8601String());
  }

  String _newOrganizationId() {
    final bytes = List<int>.generate(16, (_) => Random.secure().nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}'.toUpperCase();
  }

  Future<void> _saveOrganization() async {
    if (_busy) return;
    if (_selectedCountry == null || _organizationNameController.text.trim().isEmpty) {
      setState(() => _error = _tr(
        'أدخل اسم المؤسسة واختر الدولة.',
        'Enter the organization name and select a country.',
        'Saisissez le nom de l’organisation et choisissez un pays.',
      ));
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      final enteredId = _organizationIdInputController.text.trim();
      final id = enteredId.isEmpty ? _newOrganizationId() : enteredId;
      if (id.length < 8 || id.length > 80) {
        throw ArgumentError('Organization ID must contain between 8 and 80 characters.');
      }
      final currency = _countries[_selectedCountry]!;
      await _saveSetting('organization_id', id);
      await _saveSetting('company_name', _organizationNameController.text.trim());
      await _saveSetting('country', _selectedCountry!);
      await _saveSetting('currency', currency);
      await _saveSetting('language', _selectedLanguage);
      _organizationId = id;
      _currency = currency;
      widget.onLanguage(_selectedLanguage);
      if (mounted) setState(() => _mode = 'activate');
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<_LicenseCheck> _verifyLicense({
    required String token,
    required String organizationId,
    required String organizationName,
    required String country,
    required String currency,
    String? lastSeen,
  }) async {
    try {
      final parts = token.trim().split('.');
      if (parts.length != 2) {
        return _LicenseCheck(false, _tr('صيغة رمز التفعيل غير صحيحة.', 'Invalid activation-code format.', 'Format du code d’activation invalide.'));
      }
      final payloadBytes = base64Url.decode(base64Url.normalize(parts[0]));
      final signatureBytes = base64Url.decode(base64Url.normalize(parts[1]));
      final publicKey = SimplePublicKey(
        base64Decode(_publicKeyBase64),
        type: KeyPairType.ed25519,
      );
      final verified = await Ed25519().verify(
        utf8.encode(parts[0]),
        signature: Signature(signatureBytes, publicKey: publicKey),
      );
      if (!verified) {
        return _LicenseCheck(false, _tr('رمز التفعيل غير صالح أو تم تعديله.', 'Activation code is invalid or has been modified.', 'Le code d’activation est invalide ou a été modifié.'));
      }
      final payload = jsonDecode(utf8.decode(payloadBytes)) as Map<String, dynamic>;
      if (payload['version'] != 1) {
        return _LicenseCheck(false, _tr('إصدار الترخيص غير مدعوم.', 'Unsupported license version.', 'Version de licence non prise en charge.'));
      }
      if (payload['organizationId'] != organizationId ||
          payload['organizationName'] != organizationName ||
          payload['country'] != country ||
          payload['currency'] != currency) {
        return _LicenseCheck(false, _tr('بيانات الترخيص لا تطابق المؤسسة أو الدولة أو العملة المحددة.', 'The license does not match this organization, country, or currency.', 'La licence ne correspond pas à cette organisation, ce pays ou cette devise.'));
      }
      final activationCode = payload['activationCode'];
      if (activationCode is! String ||
          activationCode.length != 17 ||
          !activationCode.startsWith('NaeemSoft-WMS ') ||
          !activationCode.substring(14).codeUnits.every((unit) => unit >= 48 && unit <= 57)) {
        return _LicenseCheck(false, _tr('رقم إصدار التفعيل غير صالح.', 'Invalid activation serial.', 'Numéro de série d’activation invalide.'));
      }
      final startsAt = DateTime.parse(payload['startsAtUtc'] as String).toUtc();
      final expiresAt = DateTime.parse(payload['expiresAtUtc'] as String).toUtc();
      final now = DateTime.now().toUtc();
      if (lastSeen != null && lastSeen.isNotEmpty) {
        final previous = DateTime.parse(lastSeen).toUtc();
        if (now.isBefore(previous.subtract(const Duration(minutes: 5)))) {
          return _LicenseCheck(false, _tr('تم اكتشاف رجوع ساعة الجهاز إلى وقت سابق. صحح التاريخ والوقت ثم أعد المحاولة.', 'Device clock rollback detected. Correct the date and time, then retry.', 'Retour de l’horloge détecté. Corrigez la date et l’heure puis réessayez.'));
        }
      }
      if (now.isBefore(startsAt)) {
        return _LicenseCheck(false, _tr('لم يبدأ الترخيص بعد.', 'The license start date has not been reached.', 'La date de début de licence n’est pas encore atteinte.'));
      }
      if (!now.isBefore(expiresAt)) {
        return _LicenseCheck(false, _tr('انتهت مدة الترخيص. اطلب التجديد من مطوّر النظام.', 'The license has expired. Request renewal from the system developer.', 'La licence a expiré. Demandez son renouvellement au développeur.'));
      }
      return _LicenseCheck(true, '');
    } catch (_) {
      return _LicenseCheck(false, _tr('تعذر التحقق من رمز التفعيل. تحقق من الرمز وحاول مجدداً.', 'Could not verify the activation code. Check it and try again.', 'Impossible de vérifier le code. Vérifiez-le et réessayez.'));
    }
  }

  Future<void> _activate() async {
    if (_busy || _organizationId == null) return;
    setState(() { _busy = true; _error = null; });
    try {
      final settings = await _settings();
      final check = await _verifyLicense(
        token: _licenseController.text,
        organizationId: _organizationId!,
        organizationName: settings['company_name'] ?? '',
        country: settings['country'] ?? '',
        currency: settings['currency'] ?? '',
        lastSeen: settings['license_last_seen_utc'],
      );
      if (!check.valid) {
        setState(() => _error = check.message);
        return;
      }
      await _saveSetting('license_token', _licenseController.text.trim());
      await _saveSetting('license_last_seen_utc', DateTime.now().toUtc().toIso8601String());
      if (mounted) setState(() => _mode = 'active');
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _languagePicker() => DropdownButtonFormField<String>(
    value: _selectedLanguage,
    decoration: InputDecoration(labelText: _tr('اللغة','Language','Langue')),
    items: const [
      DropdownMenuItem(value: 'ar', child: Text('العربية')),
      DropdownMenuItem(value: 'en', child: Text('English')),
      DropdownMenuItem(value: 'fr', child: Text('Français')),
    ],
    onChanged: (value) {
      if (value == null) return;
      setState(() => _selectedLanguage = value);
      widget.onLanguage(value);
    },
  );

  Widget _errorText() {
    final message = _error ?? _licenseMessage;
    if (message == null || message.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(message, style: TextStyle(color: Theme.of(context).colorScheme.error)),
    );
  }

  @override
  void dispose() {
    _licenseTimer?.cancel();
    _licenseController.dispose();
    _organizationNameController.dispose();
    _organizationIdInputController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (_mode == 'active') return widget.child;

    final isSetup = _mode == 'setup';
    final title = isSetup
        ? _tr('الإعداد الأولي للمؤسسة','Organization setup','Configuration de l’organisation')
        : _tr('تفعيل NaeemSoft WMS','Activate NaeemSoft WMS','Activer NaeemSoft WMS');

    return Directionality(
      textDirection: widget.language == 'ar' ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(title: Text(title)),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Icon(Icons.verified_user_outlined, size: 52),
                      const SizedBox(height: 14),
                      Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 20),
                      if (isSetup) ...[
                        _languagePicker(),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          value: _selectedCountry,
                          isExpanded: true,
                          decoration: InputDecoration(labelText: _tr('الدولة','Country','Pays')),
                          items: _countries.keys.map((country) => DropdownMenuItem(
                            value: country,
                            child: Text(country),
                          )).toList(),
                          onChanged: (value) => setState(() {
                            _selectedCountry = value;
                            _currency = value == null ? null : _countries[value];
                          }),
                        ),
                        const SizedBox(height: 12),
                        InputDecorator(
                          decoration: InputDecoration(labelText: _tr('عملة المؤسسة','Organization currency','Devise de l’organisation')),
                          child: Text(_currency ?? _tr('اختر الدولة أولاً','Select a country first','Choisissez d’abord un pays')),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _organizationNameController,
                          decoration: InputDecoration(labelText: _tr('اسم المؤسسة','Organization name','Nom de l’organisation')),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _organizationIdInputController,
                          decoration: InputDecoration(
                            labelText: _tr('معرّف مؤسسة موجود (اختياري)','Existing organization ID (optional)','Identifiant d’organisation existant (facultatif)'),
                            helperText: _tr('اتركه فارغاً لإنشاء مؤسسة جديدة. أدخل معرّف المؤسسة على الأجهزة الإضافية.','Leave blank to create a new organization. Enter the existing ID on additional devices.','Laissez vide pour créer une organisation. Saisissez l’identifiant existant sur les autres appareils.'),
                          ),
                        ),
                        const SizedBox(height: 18),
                        FilledButton(
                          onPressed: _busy ? null : _saveOrganization,
                          child: _busy ? const CircularProgressIndicator() : Text(_tr('حفظ ومتابعة','Save and continue','Enregistrer et continuer')),
                        ),
                      ] else ...[
                        Text(_tr('أرسل هذه البيانات إلى مطوّر النظام لإصدار الترخيص.','Send these organization details to the system developer to issue the license.','Envoyez ces informations au développeur pour obtenir la licence.')),
                        const SizedBox(height: 6),
                        Text('${_organizationNameController.text} · ${_selectedCountry ?? ''} · ${_currency ?? ''}', style: Theme.of(context).textTheme.bodySmall),
                        const SizedBox(height: 8),
                        Row(children: [
                          Expanded(child: SelectableText(_organizationId ?? '')),
                          IconButton(
                            tooltip: _tr('نسخ المعرّف','Copy ID','Copier l’identifiant'),
                            onPressed: () => Clipboard.setData(ClipboardData(text: _organizationId ?? '')),
                            icon: const Icon(Icons.copy),
                          ),
                        ]),
                        const SizedBox(height: 14),
                        TextField(
                          controller: _licenseController,
                          minLines: 3,
                          maxLines: 5,
                          decoration: InputDecoration(
                            labelText: _tr('رمز التفعيل','Activation code','Code d’activation'),
                            hintText: _tr('الصق رمز الترخيص هنا','Paste the license token here','Collez le code de licence ici'),
                          ),
                        ),
                        _errorText(),
                        const SizedBox(height: 18),
                        FilledButton(
                          onPressed: _busy ? null : _activate,
                          child: _busy ? const CircularProgressIndicator() : Text(_tr('التحقق وتفعيل النظام','Verify and activate','Vérifier et activer')),
                        ),
                      ],
                      if (isSetup) _errorText(),
                      const SizedBox(height: 12),
                      Text(
                        _tr('يعمل الترخيص على مستوى المؤسسة ويشمل جميع أجهزتها.','One organization license covers all of its devices.','Une licence d’organisation couvre tous ses appareils.'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LicenseCheck {
  const _LicenseCheck(this.valid, this.message);
  final bool valid;
  final String message;
}
).hasMatch(activationCode)) {
        return _LicenseCheck(false, _tr('رقم إصدار التفعيل غير صالح.', 'Invalid activation serial.', 'Numéro de série d’activation invalide.'));
      }
      final startsAt = DateTime.parse(payload['startsAtUtc'] as String).toUtc();
      final expiresAt = DateTime.parse(payload['expiresAtUtc'] as String).toUtc();
      final now = DateTime.now().toUtc();
      if (lastSeen != null && lastSeen.isNotEmpty) {
        final previous = DateTime.parse(lastSeen).toUtc();
        if (now.isBefore(previous.subtract(const Duration(minutes: 5)))) {
          return _LicenseCheck(false, _tr('تم اكتشاف رجوع ساعة الجهاز إلى وقت سابق. صحح التاريخ والوقت ثم أعد المحاولة.', 'Device clock rollback detected. Correct the date and time, then retry.', 'Retour de l’horloge détecté. Corrigez la date et l’heure puis réessayez.'));
        }
      }
      if (now.isBefore(startsAt)) {
        return _LicenseCheck(false, _tr('لم يبدأ الترخيص بعد.', 'The license start date has not been reached.', 'La date de début de licence n’est pas encore atteinte.'));
      }
      if (!now.isBefore(expiresAt)) {
        return _LicenseCheck(false, _tr('انتهت مدة الترخيص. اطلب التجديد من مطوّر النظام.', 'The license has expired. Request renewal from the system developer.', 'La licence a expiré. Demandez son renouvellement au développeur.'));
      }
      return _LicenseCheck(true, '');
    } catch (_) {
      return _LicenseCheck(false, _tr('تعذر التحقق من رمز التفعيل. تحقق من الرمز وحاول مجدداً.', 'Could not verify the activation code. Check it and try again.', 'Impossible de vérifier le code. Vérifiez-le et réessayez.'));
    }
  }

  Future<void> _activate() async {
    if (_busy || _organizationId == null) return;
    setState(() { _busy = true; _error = null; });
    try {
      final settings = await _settings();
      final check = await _verifyLicense(
        token: _licenseController.text,
        organizationId: _organizationId!,
        organizationName: settings['company_name'] ?? '',
        country: settings['country'] ?? '',
        currency: settings['currency'] ?? '',
        lastSeen: settings['license_last_seen_utc'],
      );
      if (!check.valid) {
        setState(() => _error = check.message);
        return;
      }
      await _saveSetting('license_token', _licenseController.text.trim());
      await _saveSetting('license_last_seen_utc', DateTime.now().toUtc().toIso8601String());
      if (mounted) setState(() => _mode = 'active');
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _languagePicker() => DropdownButtonFormField<String>(
    value: _selectedLanguage,
    decoration: InputDecoration(labelText: _tr('اللغة','Language','Langue')),
    items: const [
      DropdownMenuItem(value: 'ar', child: Text('العربية')),
      DropdownMenuItem(value: 'en', child: Text('English')),
      DropdownMenuItem(value: 'fr', child: Text('Français')),
    ],
    onChanged: (value) {
      if (value == null) return;
      setState(() => _selectedLanguage = value);
      widget.onLanguage(value);
    },
  );

  Widget _errorText() {
    final message = _error ?? _licenseMessage;
    if (message == null || message.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(message, style: TextStyle(color: Theme.of(context).colorScheme.error)),
    );
  }

  @override
  void dispose() {
    _licenseTimer?.cancel();
    _licenseController.dispose();
    _organizationNameController.dispose();
    _organizationIdInputController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (_mode == 'active') return widget.child;

    final isSetup = _mode == 'setup';
    final title = isSetup
        ? _tr('الإعداد الأولي للمؤسسة','Organization setup','Configuration de l’organisation')
        : _tr('تفعيل NaeemSoft WMS','Activate NaeemSoft WMS','Activer NaeemSoft WMS');

    return Directionality(
      textDirection: widget.language == 'ar' ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(title: Text(title)),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Icon(Icons.verified_user_outlined, size: 52),
                      const SizedBox(height: 14),
                      Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 20),
                      if (isSetup) ...[
                        _languagePicker(),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<String>(
                          value: _selectedCountry,
                          isExpanded: true,
                          decoration: InputDecoration(labelText: _tr('الدولة','Country','Pays')),
                          items: _countries.keys.map((country) => DropdownMenuItem(
                            value: country,
                            child: Text(country),
                          )).toList(),
                          onChanged: (value) => setState(() {
                            _selectedCountry = value;
                            _currency = value == null ? null : _countries[value];
                          }),
                        ),
                        const SizedBox(height: 12),
                        InputDecorator(
                          decoration: InputDecoration(labelText: _tr('عملة المؤسسة','Organization currency','Devise de l’organisation')),
                          child: Text(_currency ?? _tr('اختر الدولة أولاً','Select a country first','Choisissez d’abord un pays')),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _organizationNameController,
                          decoration: InputDecoration(labelText: _tr('اسم المؤسسة','Organization name','Nom de l’organisation')),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _organizationIdInputController,
                          decoration: InputDecoration(
                            labelText: _tr('معرّف مؤسسة موجود (اختياري)','Existing organization ID (optional)','Identifiant d’organisation existant (facultatif)'),
                            helperText: _tr('اتركه فارغاً لإنشاء مؤسسة جديدة. أدخل معرّف المؤسسة على الأجهزة الإضافية.','Leave blank to create a new organization. Enter the existing ID on additional devices.','Laissez vide pour créer une organisation. Saisissez l’identifiant existant sur les autres appareils.'),
                          ),
                        ),
                        const SizedBox(height: 18),
                        FilledButton(
                          onPressed: _busy ? null : _saveOrganization,
                          child: _busy ? const CircularProgressIndicator() : Text(_tr('حفظ ومتابعة','Save and continue','Enregistrer et continuer')),
                        ),
                      ] else ...[
                        Text(_tr('أرسل هذه البيانات إلى مطوّر النظام لإصدار الترخيص.','Send these organization details to the system developer to issue the license.','Envoyez ces informations au développeur pour obtenir la licence.')),
                        const SizedBox(height: 6),
                        Text('${_organizationNameController.text} · ${_selectedCountry ?? ''} · ${_currency ?? ''}', style: Theme.of(context).textTheme.bodySmall),
                        const SizedBox(height: 8),
                        Row(children: [
                          Expanded(child: SelectableText(_organizationId ?? '')),
                          IconButton(
                            tooltip: _tr('نسخ المعرّف','Copy ID','Copier l’identifiant'),
                            onPressed: () => Clipboard.setData(ClipboardData(text: _organizationId ?? '')),
                            icon: const Icon(Icons.copy),
                          ),
                        ]),
                        const SizedBox(height: 14),
                        TextField(
                          controller: _licenseController,
                          minLines: 3,
                          maxLines: 5,
                          decoration: InputDecoration(
                            labelText: _tr('رمز التفعيل','Activation code','Code d’activation'),
                            hintText: _tr('الصق رمز الترخيص هنا','Paste the license token here','Collez le code de licence ici'),
                          ),
                        ),
                        _errorText(),
                        const SizedBox(height: 18),
                        FilledButton(
                          onPressed: _busy ? null : _activate,
                          child: _busy ? const CircularProgressIndicator() : Text(_tr('التحقق وتفعيل النظام','Verify and activate','Vérifier et activer')),
                        ),
                      ],
                      if (isSetup) _errorText(),
                      const SizedBox(height: 12),
                      Text(
                        _tr('يعمل الترخيص على مستوى المؤسسة ويشمل جميع أجهزتها.','One organization license covers all of its devices.','Une licence d’organisation couvre tous ses appareils.'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LicenseCheck {
  const _LicenseCheck(this.valid, this.message);
  final bool valid;
  final String message;
}
