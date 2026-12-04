import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Adds an independent secret gate around role and permission administration.
/// The secret is enrolled by the organization on first use and is never stored
/// in the application database or source code.
class RolesPermissionGate extends StatefulWidget {
  const RolesPermissionGate({
    super.key,
    required this.language,
    required this.child,
  });

  final String language;
  final Widget child;

  @override
  State<RolesPermissionGate> createState() => _RolesPermissionGateState();
}

class _RolesPermissionGateState extends State<RolesPermissionGate> {
  static const _hashKey = 'roles_admin_password_hash_v1';
  static const _saltKey = 'roles_admin_password_salt_v1';
  static const _iterations = 210000;
  static const _storage = FlutterSecureStorage();

  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  bool _loading = true;
  bool _mustEnroll = false;
  bool _unlocked = false;
  bool _busy = false;
  int _failedAttempts = 0;
  DateTime? _lockedUntil;
  String? _error;

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  @override
  void initState() {
    super.initState();
    _loadGate();
  }

  Future<void> _loadGate() async {
    final hash = await _storage.read(key: _hashKey);
    final salt = await _storage.read(key: _saltKey);
    if (!mounted) return;
    setState(() {
      _mustEnroll = hash == null || salt == null;
      _loading = false;
    });
  }

  Future<String> _deriveHash(String password, List<int> salt) async {
    final algorithm = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _iterations,
      bits: 256,
    );
    final key = await algorithm.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
    return base64UrlEncode(await key.extractBytes());
  }

  Future<void> _submit() async {
    if (_busy) return;
    final now = DateTime.now();
    if (_lockedUntil != null && now.isBefore(_lockedUntil!)) {
      setState(() => _error = tr(
        'تم إيقاف المحاولات مؤقتاً. انتظر دقيقة ثم حاول مجدداً.',
        'Attempts are temporarily locked. Wait one minute and try again.',
        'Les tentatives sont temporairement bloquées. Attendez une minute.',
      ));
      return;
    }

    final value = _password.text;
    if (_mustEnroll) {
      if (value.length < 12 || value != _confirmation.text) {
        setState(() => _error = tr(
          'أنشئ كلمة مرور مستقلة من 12 خانة على الأقل، وأكدها بشكل مطابق.',
          'Create a separate password of at least 12 characters and confirm it.',
          'Créez un mot de passe distinct d’au moins 12 caractères et confirmez-le.',
        ));
        return;
      }
    } else if (value.isEmpty) {
      setState(() => _error = tr(
        'أدخل كلمة مرور الإدارة.',
        'Enter the administration password.',
        'Saisissez le mot de passe d’administration.',
      ));
      return;
    }

    setState(() { _busy = true; _error = null; });
    try {
      if (_mustEnroll) {
        final salt = List<int>.generate(16, (_) => Random.secure().nextInt(256));
        final hash = await _deriveHash(value, salt);
        await _storage.write(key: _saltKey, value: base64UrlEncode(salt));
        await _storage.write(key: _hashKey, value: hash);
        if (mounted) setState(() {
          _mustEnroll = false;
          _unlocked = true;
          _failedAttempts = 0;
        });
      } else {
        final saltText = await _storage.read(key: _saltKey);
        final expected = await _storage.read(key: _hashKey);
        if (saltText == null || expected == null) {
          throw StateError('Administration password data is incomplete');
        }
        final actual = await _deriveHash(value, base64Url.decode(saltText));
        if (actual == expected) {
          if (mounted) setState(() {
            _unlocked = true;
            _failedAttempts = 0;
            _lockedUntil = null;
          });
        } else {
          _failedAttempts++;
          if (_failedAttempts >= 5) {
            _failedAttempts = 0;
            _lockedUntil = DateTime.now().add(const Duration(minutes: 1));
          }
          if (mounted) setState(() => _error = tr(
            'كلمة المرور غير صحيحة.',
            'Incorrect administration password.',
            'Mot de passe d’administration incorrect.',
          ));
        }
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      _password.clear();
      _confirmation.clear();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_unlocked) return widget.child;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(Icons.lock_outline, size: 46),
                  const SizedBox(height: 12),
                  Text(
                    tr('حماية الأدوار والصلاحيات',
                      'Roles & permissions security',
                      'Sécurité des rôles et autorisations'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _mustEnroll
                        ? tr(
                            'أنشئ كلمة مرور إدارية مستقلة. لا تعتمد على حساب الموظف أو دوره الوظيفي.',
                            'Create a separate administration password. Employee accounts and job roles cannot unlock this area.',
                            'Créez un mot de passe d’administration distinct. Les comptes et rôles des employés ne peuvent pas ouvrir cette zone.',
                          )
                        : tr(
                            'أدخل كلمة المرور الإدارية المستقلة للمتابعة.',
                            'Enter the separate administration password to continue.',
                            'Saisissez le mot de passe d’administration distinct pour continuer.',
                          ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _password,
                    obscureText: true,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: tr('كلمة مرور الإدارة',
                        'Administration password', 'Mot de passe administrateur'),
                    ),
                    onSubmitted: (_) => _submit(),
                  ),
                  if (_mustEnroll) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _confirmation,
                      obscureText: true,
                      decoration: InputDecoration(
                        labelText: tr('تأكيد كلمة المرور',
                          'Confirm password', 'Confirmer le mot de passe'),
                      ),
                      onSubmitted: (_) => _submit(),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    )),
                  ],
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(
                            width: 18, height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(_mustEnroll
                            ? tr('حفظ كلمة المرور وفتح الإدارة',
                                'Save password and unlock',
                                'Enregistrer et déverrouiller')
                            : tr('فتح الأدوار والصلاحيات',
                                'Unlock roles & permissions',
                                'Déverrouiller les rôles')),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
