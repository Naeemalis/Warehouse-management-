import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_globe_picker/flutter_globe_picker.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'pdf_fonts.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart';
import 'data/wms_database.dart';
import 'data/daily_backup_service.dart';
import 'data/access_control.dart';
import 'product_market_analytics_screen.dart';
import 'supply_chain_screen.dart';
import 'manufacturing_screen.dart';
import 'hr_management_screen.dart';
import 'inventory_status_screen.dart';
import 'opening_stock_screen.dart';
import 'cashbox_screen.dart';
import 'attendance_kiosk_screen.dart';
import 'device_sync_screen.dart';
import 'auth_gate.dart';
import 'installation_mode_gate.dart';
import 'access_admin_screen.dart';
import 'data/master_data_import.dart';
import 'data/master_data_transfer.dart';
import 'domain/unit_conversion.dart';
import 'windows_update_service.dart';


/// Camera-based continuous barcode scanner.
/// Confirms each newly detected code with a short system click only.
/// No vibration or haptic feedback is used.
class BarcodeCameraScanner extends StatefulWidget {
  const BarcodeCameraScanner({super.key, required this.onBarcode, required this.language});

  final ValueChanged<String> onBarcode;
  final String language;
  String tr(String ar, String en, String fr) => language == 'ar' ? ar : (language == 'fr' ? fr : en);

  static Future<void> open(
    BuildContext context, {
    required ValueChanged<String> onBarcode,
    required String language,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => BarcodeCameraScanner(onBarcode: onBarcode, language: language),
    );
  }

  @override
  State<BarcodeCameraScanner> createState() => _BarcodeCameraScannerState();
}

class _BarcodeCameraScannerState extends State<BarcodeCameraScanner> {
  String? _lastCode;
  DateTime? _lastAcceptedAt;
  final MobileScannerController _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    detectionTimeoutMs: 700,
    autoStart: true,
  );

  void _onDetect(BarcodeCapture capture) {
    for (final barcode in capture.barcodes) {
      final code = barcode.rawValue?.trim();
      if (code == null || code.isEmpty) continue;
      final now = DateTime.now();
      if (code == _lastCode &&
          _lastAcceptedAt != null &&
          now.difference(_lastAcceptedAt!) < const Duration(milliseconds: 1100)) {
        continue;
      }
      _lastCode = code;
      _lastAcceptedAt = now;
      SystemSound.play(SystemSoundType.click);
      widget.onBarcode(code);
      return;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      child: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: MobileScanner(
                controller: _controller,
                onDetect: _onDetect,
                fit: BoxFit.cover,
                errorBuilder: (context, error) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      widget.tr('الكاميرا غير متاحة: ${error.errorCode.name}', 'Camera unavailable: ${error.errorCode.name}', 'Caméra indisponible : ${error.errorCode.name}'),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 12,
              right: 12,
              child: IconButton.filledTonal(
                tooltip: widget.tr('إغلاق الماسح','Close scanner','Fermer le scanner'),
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close),
              ),
            ),
            Positioned(
              left: 24,
              right: 24,
              bottom: 36,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.all(Radius.circular(12)),
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(
                      widget.tr('وجّه الكاميرا نحو الباركود','Point the camera at a barcode','Dirigez la caméra vers le code-barres'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}


class FirstRunSetupGate extends StatefulWidget {
  const FirstRunSetupGate({
    super.key,
    required this.language,
    required this.onLanguage,
    required this.child,
  });

  final String language;
  final ValueChanged<String> onLanguage;
  final Widget child;

  @override
  State<FirstRunSetupGate> createState() => _FirstRunSetupGateState();
}

class _FirstRunSetupGateState extends State<FirstRunSetupGate> {
  final WmsDatabase db = WmsDatabase.instance;
  final companyName = TextEditingController();
  final phone = TextEditingController();
  final email = TextEditingController();
  final city = TextEditingController();
  final area = TextEditingController();
  final address = TextEditingController();
  GlobeCountry? country;
  GlobeCurrency? currency;
  String logoBase64 = '';
  bool checking = true;
  bool completed = false;
  bool saving = false;
  String? error;

  String tr(String ar, String en, String fr) =>
      widget.language == 'ar' ? ar : (widget.language == 'fr' ? fr : en);

  @override
  void initState() {
    super.initState();
    _checkSetup();
  }

  Future<void> _checkSetup() async {
    try {
      const preferences = FlutterSecureStorage();
      final skipped = await preferences.read(key: 'wms_initial_setup_skipped');
      final done = skipped == 'true' || await db.isInitialSetupComplete();
      if (!mounted) return;
      setState(() {
        completed = done;
        checking = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = e.toString();
        checking = false;
      });
    }
  }

  Future<void> _skipSetup() async {
    if (saving) return;
    try {
      const preferences = FlutterSecureStorage();
      await preferences.write(key: 'wms_initial_setup_skipped', value: 'true');
      if (!mounted) return;
      setState(() {
        completed = true;
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _pickCountry() async {
    final selected = await GlobePicker.country(
      context,
      search: const GlobeSearchConfig(
        fields: [GlobeField.countryName, GlobeField.alpha2Code, GlobeField.dialCode],
        autoFocus: true,
      ),
    );
    if (selected == null || !mounted) return;
    setState(() {
      country = selected;
      currency = selected.currency;
      error = null;
    });
  }

  Future<void> _pickCurrency() async {
    final selected = await GlobePicker.currency(context);
    if (selected == null || !mounted) return;
    setState(() {
      currency = selected;
      error = null;
    });
  }

  Future<void> _pickLogo() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty || !mounted) return;
    final bytes = picked.files.single.bytes;
    if (bytes == null || bytes.isEmpty) {
      setState(() => error = tr('تعذر قراءة ملف الشعار المختار','Could not read the selected logo','Impossible de lire le logo sélectionné'));
      return;
    }
    if (bytes.length > 3 * 1024 * 1024) {
      setState(() => error = tr('يجب ألا يتجاوز حجم الشعار 3 ميجابايت','Logo must be 3 MB or smaller','Le logo ne doit pas dépasser 3 Mo'));
      return;
    }
    setState(() {
      logoBase64 = base64Encode(bytes);
      error = null;
    });
  }

  Future<void> _completeSetup() async {
    if (saving) return;
    if (companyName.text.trim().isEmpty || country == null || currency == null) {
      setState(() => error = tr(
        'أدخل اسم المؤسسة واختر الدولة والعملة لإكمال الإعداد.',
        'Enter the organization name and select a country and currency to continue.',
        'Saisissez le nom de l’organisation et choisissez le pays et la devise pour continuer.',
      ));
      return;
    }
    setState(() { saving = true; error = null; });
    try {
      final selectedCountry = country!;
      final selectedCurrency = currency!;
      await db.completeInitialSetup(
        language: widget.language,
        countryName: selectedCountry.localizedName(Locale(widget.language)),
        countryCode: selectedCountry.alpha2Code,
        currencyCode: selectedCurrency.code,
        minorDigits: selectedCurrency.decimalDigits,
        companyProfile: {
          'company_name': companyName.text.trim(),
          'company_phone': phone.text.trim(),
          'company_email': email.text.trim(),
          'company_country': selectedCountry.localizedName(Locale(widget.language)),
          'company_city': city.text.trim(),
          'company_area': area.text.trim(),
          'company_address': address.text.trim(),
          'company_logo_base64': logoBase64,
        },
      );
      if (mounted) setState(() => completed = true);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    companyName.dispose();
    phone.dispose();
    email.dispose();
    city.dispose();
    area.dispose();
    address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (checking) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (completed) return widget.child;

    final selectedCountryName = country?.localizedName(Locale(widget.language));
    final selectedCurrencyName = currency == null
        ? null
        : '${currency!.localizedName(Locale(widget.language))} (${currency!.code})';
    return Directionality(
      textDirection: widget.language == 'ar' ? ui.TextDirection.rtl : ui.TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr('الإعداد الأول لنظام NaeemSoft WMS','NaeemSoft WMS initial setup','Configuration initiale de NaeemSoft WMS')),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(18),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Icon(Icons.warehouse_rounded, size: 48),
                        const SizedBox(height: 8),
                        Text(
                          tr('مرحباً بك — لنبدأ بإعداد المؤسسة','Welcome — let’s set up your organization','Bienvenue — configurons votre organisation'),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 20),
                        Text(tr('1. لغة واجهة النظام','1. Application language','1. Langue de l’application'),style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          value: widget.language,
                          decoration: InputDecoration(labelText: tr('لغة المستخدم','User language','Langue de l’utilisateur')),
                          items: const [
                            DropdownMenuItem(value:'ar',child:Text('العربية')),
                            DropdownMenuItem(value:'en',child:Text('English')),
                            DropdownMenuItem(value:'fr',child:Text('Français')),
                          ],
                          onChanged: saving ? null : (value) {
                            if (value != null) widget.onLanguage(value);
                          },
                        ),
                        const SizedBox(height: 18),
                        Text(tr('2. الدولة والعملة','2. Country and currency','2. Pays et devise'),style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: saving ? null : _pickCountry,
                          icon: const Icon(Icons.public),
                          label: Text(selectedCountryName ?? tr('اختر الدولة — جميع دول العالم','Choose a country — worldwide list','Choisir un pays — liste mondiale')),
                        ),
                        if (country != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text('${country!.flagEmoji}  ${country!.alpha2Code}',textAlign: TextAlign.center),
                          ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: saving ? null : _pickCurrency,
                          icon: const Icon(Icons.payments_outlined),
                          label: Text(selectedCurrencyName ?? tr('اختر العملة','Choose currency','Choisir la devise')),
                        ),
                        if (currency != null)
                          Text(
                            tr('عدد الخانات العشرية: ${currency!.decimalDigits}','Decimal places: ${currency!.decimalDigits}','Décimales : ${currency!.decimalDigits}'),
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        const SizedBox(height: 18),
                        Text(tr('3. بيانات المؤسسة','3. Organization details','3. Informations de l’organisation'),style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        if (logoBase64.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Image.memory(base64Decode(logoBase64),height:90,fit:BoxFit.contain),
                          )
                        else
                          const Icon(Icons.business_outlined,size:42),
                        OutlinedButton.icon(
                          onPressed: saving ? null : _pickLogo,
                          icon: const Icon(Icons.image_outlined),
                          label: Text(tr('اختيار شعار المؤسسة (اختياري)','Choose organization logo (optional)','Choisir le logo (facultatif)')),
                        ),
                        const SizedBox(height: 8),
                        TextField(controller:companyName,decoration:InputDecoration(
                          labelText:tr('اسم المؤسسة *','Organization name *','Nom de l’organisation *'))),
                        const SizedBox(height: 8),
                        TextField(controller:phone,maxLines:2,keyboardType:TextInputType.phone,decoration:InputDecoration(
                          labelText:tr('أرقام التواصل (يمكن إدخال أكثر من رقم)','Contact phone number(s)','Téléphone(s) de contact'),
                          hintText:tr('افصل بين الأرقام بفاصلة أو سطر جديد','Separate numbers with commas or new lines','Séparez les numéros par des virgules ou des lignes'))),
                        const SizedBox(height: 8),
                        TextField(controller:email,keyboardType:TextInputType.emailAddress,decoration:InputDecoration(
                          labelText:tr('البريد الإلكتروني (اختياري)','Email (optional)','E-mail (facultatif)'))),
                        const SizedBox(height: 8),
                        TextField(controller:city,decoration:InputDecoration(
                          labelText:tr('المدينة','City','Ville'))),
                        const SizedBox(height: 8),
                        TextField(controller:area,decoration:InputDecoration(
                          labelText:tr('المنطقة / الحي','Area / district','Zone / quartier'))),
                        const SizedBox(height: 8),
                        TextField(controller:address,maxLines:2,decoration:InputDecoration(
                          labelText:tr('العنوان التفصيلي','Detailed address','Adresse détaillée'))),
                        if (error != null) ...[
                          const SizedBox(height: 12),
                          Text(error!,style:TextStyle(color:Theme.of(context).colorScheme.error)),
                        ],
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed:saving ? null : _completeSetup,
                          icon:saving
                              ? const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2))
                              : const Icon(Icons.check_circle_outline),
                          label:Text(tr('حفظ الإعدادات والمتابعة','Save setup and continue','Enregistrer et continuer')),
                        ),
                        const SizedBox(height: 4),
                        TextButton.icon(
                          onPressed: saving ? null : _skipSetup,
                          icon: const Icon(Icons.skip_next),
                          label: Text(tr('تخطي الآن','Skip for now','Passer pour le moment')),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          tr('سيظهر بعد ذلك إنشاء حساب المدير الأول. تبقى الجلسة مفتوحة حتى تسجيل الخروج اليدوي.',
                             'Next, create the first administrator account. The session stays active until manual logout.',
                             'Ensuite, créez le premier compte administrateur. La session reste active jusqu’à la déconnexion manuelle.'),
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
      ),
    );
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await WmsDatabase.initializePlatformDatabase();
  final hasExistingDatabase = await WmsDatabase.databaseFileExists();
  await GlobeData.load();

  // Do not open/create a business database on a fresh installation until
  // the user explicitly chooses to create a warehouse on this device.
  const localPreferences = FlutterSecureStorage();
  final isPairedClient =
      await localPreferences.read(key: 'wms_sync_host') != null;
  var initialLanguage = await localPreferences.read(key: 'wms_ui_language') ?? 'ar';
  if (!{'ar', 'en', 'fr'}.contains(initialLanguage)) initialLanguage = 'ar';
  final hasSavedLocalLanguage = await localPreferences.read(key: 'wms_ui_language') != null;
  // A previously paired client may still contain a legacy local database.
  // Do not open it, run migrations, or initialize its backup as if it were
  // the authoritative warehouse. Preserve the file untouched.
  if (hasExistingDatabase && !isPairedClient) {
    await DailyBackupService.initialize();
    final database = await WmsDatabase.instance.database;
    final languageRows = await database.query(
      'app_settings',
      columns: ['setting_value'],
      where: 'setting_key=?',
      whereArgs: ['language'],
      limit: 1,
    );
    if (!hasSavedLocalLanguage && languageRows.isNotEmpty) {
      initialLanguage = languageRows.first['setting_value'] as String;
    }
  }

  runApp(NaeemWmsApp(
    initialLanguage: initialLanguage,
    hasExistingDatabase: hasExistingDatabase,
    isPairedClient: isPairedClient,
  ));
}

class DeveloperStartupGate extends StatefulWidget {
  const DeveloperStartupGate({super.key, required this.child, required this.language});
  final Widget child;
  final String language;

  @override
  State<DeveloperStartupGate> createState() => _DeveloperStartupGateState();
}

class _DeveloperStartupGateState extends State<DeveloperStartupGate> {
  bool _showDeveloper = true;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _showDeveloper = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_showDeveloper) return widget.child;
    final language = widget.language;
    final developerLabel = language == 'fr' ? 'Développeur'
        : language == 'en' ? 'Developer' : 'المطوّر';
    return Scaffold(
      backgroundColor: const Color(0xFFF5F7F6),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 92,
              height: 92,
              decoration: BoxDecoration(
                color: const Color(0xFF176B57),
                borderRadius: BorderRadius.circular(24),
              ),
              alignment: Alignment.center,
              child: const Icon(Icons.warehouse_rounded, color: Colors.white, size: 48),
            ),
            const SizedBox(height: 18),
            const Text('NaeemSoft WMS',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            const SizedBox(height: 22),
            Text(developerLabel, style: const TextStyle(color: Colors.black54, fontSize: 13)),
            const SizedBox(height: 5),
            const Text('Naeem Ali Saleh',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            const SizedBox(height: 7),
            const Text('+25377250484',
              style: TextStyle(fontSize: 13, color: Colors.black87)),
            const SizedBox(height: 3),
            const Text('engnaeemsaleh@gmail.com',
              style: TextStyle(fontSize: 13, color: Colors.black87)),
          ],
        ),
      ),
    );
  }
}

class NaeemWmsApp extends StatefulWidget {
  const NaeemWmsApp({
    super.key,
    required this.initialLanguage,
    required this.hasExistingDatabase,
    required this.isPairedClient,
  });
  final String initialLanguage;
  final bool hasExistingDatabase;
  final bool isPairedClient;
  @override
  State<NaeemWmsApp> createState() => _NaeemWmsAppState();
}

class _NaeemWmsAppState extends State<NaeemWmsApp> {
  late Locale locale;
  @override
  void initState() {
    super.initState();
    locale = Locale(widget.initialLanguage);
    if (Platform.isWindows) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkWindowsUpdates());
    }
  }

  Future<void> _checkWindowsUpdates() async {
    final release = await WindowsUpdateService.checkForUpdate();
    if (!mounted || release == null) return;
    final language = locale.languageCode;
    final isArabic = language == 'ar';
    final isFrench = language == 'fr';
    final title = isArabic ? 'يتوفر تحديث جديد' : (isFrench ? 'Mise à jour disponible' : 'Update available');
    final message = isArabic
        ? 'الإصدار الحالي: ${WindowsUpdateService.currentVersion}\\nالإصدار الجديد: ${release.version}\\nهل تريد تنزيل التحديث وتثبيته الآن؟'
        : (isFrench
            ? 'Version actuelle : ${WindowsUpdateService.currentVersion}\\nNouvelle version : ${release.version}\\nTélécharger et installer maintenant ?'
            : 'Current version: ${WindowsUpdateService.currentVersion}\\nNew version: ${release.version}\\nDownload and install now?');
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(isArabic ? 'لاحقاً' : (isFrench ? 'Plus tard' : 'Later')),
          ),
          FilledButton.icon(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              try {
                await WindowsUpdateService.downloadAndInstall(release);
              } catch (error) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('${isArabic ? 'تعذر تثبيت التحديث' : (isFrench ? 'Échec de la mise à jour' : 'Update failed')}: $error')),
                );
              }
            },
            icon: const Icon(Icons.system_update_alt),
            label: Text(isArabic ? 'تحديث الآن' : (isFrench ? 'Mettre à jour' : 'Update now')),
          ),
        ],
      ),
    );
  }

  Future<void> _changeLanguage(String value) async {
    if (!{'ar', 'en', 'fr'}.contains(value)) return;
    setState(() => locale = Locale(value));
    // Persist the presentation preference independently of the warehouse DB.
    // This also works on a client that must not create a local business DB.
    const localPreferences = FlutterSecureStorage();
    await localPreferences.write(key: 'wms_ui_language', value: value);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'NaeemSoft WMS',
    locale: locale,
    supportedLocales: const [Locale('ar'), Locale('en'), Locale('fr')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    theme: ThemeData(
      useMaterial3: true,
      colorSchemeSeed: const Color(0xFF176B57),
      scaffoldBackgroundColor: const Color(0xFFF5F7F6),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
        isDense: true,
      ),
    ),
    // Existing installations continue unchanged. Fresh installations must
    // explicitly choose host setup before a business database is created.
    home: InstallationModeGate(
      hasExistingDatabase: widget.hasExistingDatabase,
      isPairedClient: widget.isPairedClient,
      language: locale.languageCode,
      onLanguage: _changeLanguage,
      child: DeveloperStartupGate(
        language: locale.languageCode,
        child: AuthGate(
          language: locale.languageCode,
          onLanguage: _changeLanguage,
          isPairedClient: widget.isPairedClient,
          homeBuilder: (user, onLogout) => FirstRunSetupGate(
            language: locale.languageCode,
            onLanguage: _changeLanguage,
            child: WarehouseHome(
              language: locale.languageCode,
              onLanguage: _changeLanguage,
              currentUser: user,
              onLogout: onLogout,
            ),
          ),
        ),
      ),
    ),
  );
}

class WarehouseHome extends StatefulWidget {
  const WarehouseHome({super.key, required this.language, required this.onLanguage, required this.currentUser, required this.onLogout});
  final String language;
  final ValueChanged<String> onLanguage;
  final Map<String,Object?> currentUser;
  final VoidCallback onLogout;
  @override
  State<WarehouseHome> createState() => _WarehouseHomeState();
}

class _WarehouseHomeState extends State<WarehouseHome> {
  final db = WmsDatabase.instance;
  List<Map<String, Object?>> products = [];
  List<Map<String, Object?>> pending = [];
  List<Map<String, Object?>> pendingProducts = [];
  bool loading = true;
  String currencyCode = '';
  int minorDigits = 2;

  int get _currencyScale => minorDigits == 0 ? 1 : (minorDigits == 1 ? 10 : (minorDigits == 2 ? 100 : 1000));
  int moneyToMinor(double value) => (value * _currencyScale).round() * (1000 ~/ _currencyScale);

  static const Map<String, Map<String, String>> words = {
    'ar': {
      'title':'إدارة المستودع','gallery':'معرض المنتجات','receive':'استلام بضاعة',
      'issue':'صرف بضاعة','approvals':'طلبات الاعتماد','add':'إضافة منتج',
      'stock':'الرصيد بوحدة الأساس','empty':'لا توجد منتجات بعد','name':'اسم المنتج','supplierName':'اسم المورد','customerName':'اسم العميل',
      'base':'وحدة الأساس','mode':'نوع الصنف','count':'عددي','weight':'وزني',
      'volume':'سائل/حجمي','units':'وحدات التعبئة الإضافية',
      'unitHint':'مثال: باكت=6، كرتون=24 (مقابل وحدة الأساس)',
      'save':'حفظ','cancel':'إلغاء','supplier':'المورد','customer':'العميل / الجهة',
      'chooseParty':'اختر الطرف','chooseProduct':'اختر المنتج','chooseUnit':'اختر الوحدة',
      'quantity':'الكمية','price':'سعر الوحدة','addCart':'إضافة إلى السلة',
      'cart':'السلة','submit':'إرسال للاعتماد','pending':'بانتظار الاعتماد',
      'approve':'اعتماد','reject':'رفض','noPending':'لا توجد طلبات معلقة',
      'created':'تم حفظ المنتج','sent':'تم إرسال المستند للاعتماد',
      'selectAll':'أكمل البيانات المطلوبة','badUnits':'صيغة الوحدات غير صحيحة',
      'baseNote':'وحدة الأساس تسجل تلقائياً بمعامل 1',
      'receipt':'استلام','issueDoc':'صرف','approved':'تم الاعتماد وترحيل المخزون',
      'rejection':'سبب الرفض','confirm':'تأكيد','noStock':'لا يوجد رصيد متاح',
      'unit':'الوحدة','product':'المنتج','qty':'الكمية','document':'المستند',
      'language':'اللغة','loading':'جارٍ التحميل'
    },
    'en': {
      'title':'Warehouse Management','gallery':'Product Gallery','receive':'Receive Goods',
      'issue':'Issue Goods','approvals':'Approval Queue','add':'Add Product',
      'stock':'Base-unit balance','empty':'No products yet','name':'Product name','supplierName':'Supplier name','customerName':'Customer name',
      'base':'Base unit','mode':'Product type','count':'Countable','weight':'Weight',
      'volume':'Liquid / volume','units':'Additional packaging units',
      'unitHint':'Example: Pack=6, Carton=24 (in base units)',
      'save':'Save','cancel':'Cancel','supplier':'Supplier','customer':'Customer / department',
      'chooseParty':'Choose party','chooseProduct':'Choose product','chooseUnit':'Choose unit',
      'quantity':'Quantity','price':'Unit price','addCart':'Add to basket',
      'cart':'Basket','submit':'Submit for approval','pending':'Pending approval',
      'approve':'Approve','reject':'Reject','noPending':'No pending documents',
      'created':'Product saved','sent':'Document submitted for approval',
      'selectAll':'Complete all required fields','badUnits':'Invalid unit format',
      'baseNote':'Base unit is automatically stored with factor 1',
      'receipt':'Receipt','issueDoc':'Issue','approved':'Approved and stock posted',
      'rejection':'Rejection reason','confirm':'Confirm','noStock':'No available stock',
      'unit':'Unit','product':'Product','qty':'Quantity','document':'Document',
      'language':'Language','loading':'Loading'
    },
    'fr': {
      'title':'Gestion de l’entrepôt','gallery':'Catalogue des produits','receive':'Réception',
      'issue':'Sortie de stock','approvals':'Demandes d’approbation','add':'Ajouter un produit',
      'stock':'Solde en unité de base','empty':'Aucun produit','name':'Nom du produit','supplierName':'Nom du fournisseur','customerName':'Nom du client',
      'base':'Unité de base','mode':'Type de produit','count':'Unité','weight':'Poids',
      'volume':'Liquide / volume','units':'Unités d’emballage supplémentaires',
      'unitHint':'Exemple : Paquet=6, Carton=24 (en unités de base)',
      'save':'Enregistrer','cancel':'Annuler','supplier':'Fournisseur','customer':'Client / service',
      'chooseParty':'Choisir un tiers','chooseProduct':'Choisir un produit','chooseUnit':'Choisir une unité',
      'quantity':'Quantité','price':'Prix unitaire','addCart':'Ajouter au panier',
      'cart':'Panier','submit':'Soumettre pour approbation','pending':'En attente',
      'approve':'Approuver','reject':'Rejeter','noPending':'Aucune demande en attente',
      'created':'Produit enregistré','sent':'Document soumis pour approbation',
      'selectAll':'Veuillez remplir les champs obligatoires','badUnits':'Format des unités invalide',
      'baseNote':'L’unité de base est enregistrée avec le facteur 1',
      'receipt':'Réception','issueDoc':'Sortie','approved':'Approuvé et stock mis à jour',
      'rejection':'Motif du rejet','confirm':'Confirmer','noStock':'Stock disponible insuffisant',
      'unit':'Unité','product':'Produit','qty':'Quantité','document':'Document',
      'language':'Langue','loading':'Chargement'
    },
  };

  String get lang => widget.language;
  String t(String key) => words[lang]?[key] ?? words['en']![key]!;
  String tr3(String ar, String en, String fr) => lang=='ar' ? ar : (lang=='fr' ? fr : en);
  Color productStatusColor(Map<String,Object?> product) {
    final stock=(product['stock_base'] as num?)?.toDouble() ?? 0;
    final expiry=DateTime.tryParse(product['nearest_expiry_date']?.toString() ?? '');
    final today=DateTime.now();
    final todayDate=DateTime(today.year,today.month,today.day);
    if(expiry!=null && !expiry.isAfter(todayDate)) return Colors.red.shade900;
    if(expiry!=null && expiry.difference(todayDate).inDays<=30) return Colors.deepOrange;
    if(stock<=0) return Colors.red;
    final lastActivity=DateTime.tryParse(product['last_activity_at']?.toString() ?? '');
    if(lastActivity!=null && todayDate.difference(DateTime(lastActivity.year,lastActivity.month,lastActivity.day)).inDays>=30) return Colors.deepPurple;
    return Colors.green;
  }

  bool get rtl => lang == 'ar';

  @override
  void initState() {
    super.initState();
    refresh();
    loadCurrency();
  }

  Future<void> loadCurrency() async {
    final database = await db.database;
    final rows = await database.query('app_settings', columns: ['setting_key','setting_value'], where: "setting_key IN ('currency','currency_minor_digits')");
    final values = <String,String>{for (final row in rows) row['setting_key'] as String: row['setting_value'] as String};
    if (mounted) setState(() {
      currencyCode = values['currency'] ?? '';
      minorDigits = (int.tryParse(values['currency_minor_digits'] ?? '2') ?? 2).clamp(0,3).toInt();
    });
  }

  Future<void> refresh() async {
    setState(() => loading = true);
    products = await db.listProducts();
    pending = await db.pendingDocuments();
    pendingProducts = await db.listPendingProducts();
    if (mounted) setState(() => loading = false);
  }

  void message(String value) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: rtl ? ui.TextDirection.rtl : ui.TextDirection.ltr,
    child: Scaffold(
      appBar: AppBar(
        title: Text(t('title')),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.menu),
            onSelected: (v) {
              if(v=='returns') showReturns();
              else if(v=='docs') showDocuments();
              else if(v=='statement') showCustomerAccounts();
              else if(v=='supplierStatement') showSupplierAccounts();
              else if(v=='issues') showDocuments(kind:'issue',documentType:'standard');
              else if(v=='sales') showDocuments(kind:'issue',documentType:'sale');
              else if(v=='reports') showDailyReports();
              else if(v=='parties') manageParties();
              else if(v=='deliveries') showDeliveries();
              else if(v=='approvals') showApprovals();
              else if(v=='productApprovals') showProductApprovals();
              else if(v=='admin') showAccessAdmin();
              else if(v=='market') showMarketAnalytics();
              else if(v=='supplyChain') showSupplyChain();
              else if(v=='manufacturing') showManufacturing();
              else if(v=='hr') showHrManagement();
              else if(v=='attendance') showAttendanceKiosk();
              else if(v=='inventoryStatus') showInventoryStatus();
              else if(v=='openingStock') showOpeningStock();
              else if(v=='cashbox') showCashbox();
              else if(v=='devices') showDeviceSync();
              else if(v=='company') showCompanyProfile();
              else if(v=='logout') widget.onLogout();
              else if(v=='ar'||v=='en'||v=='fr') widget.onLanguage(v);
            },
            itemBuilder: (_) => [
              PopupMenuItem(value:'returns',child:Text(tr3('المرتجعات','Returns','Retours'))),
              PopupMenuItem(value:'docs',child:Text(tr3('الفواتير','Invoices','Factures'))),
              PopupMenuItem(value:'statement',child:Text(tr3('كشف حساب عميل والدفعات','Customer statement & payments','Relevé client et paiements'))),
              PopupMenuItem(value:'supplierStatement',child:Text(tr3('كشف حساب المورد والدفعات','Supplier statement & payments','Relevé fournisseur et paiements'))),
              PopupMenuItem(value:'issues',child:Text(tr3('سجل الصرف','Issue register','Registre des sorties'))),
              PopupMenuItem(value:'sales',child:Text(tr3('سجل المبيعات','Sales register','Registre des ventes'))),
              PopupMenuItem(value:'reports',child:Text(tr3('التقارير اليومية','Daily reports','Rapports quotidiens'))),
              PopupMenuItem(value:'parties',child:Text(tr3('الموردون والعملاء','Suppliers and customers','Fournisseurs et clients'))),
              PopupMenuItem(value:'deliveries',child:Text(tr3('التسليمات','Deliveries','Livraisons'))),
              PopupMenuItem(value:'approvals',child:Text(t('approvals'))),
              PopupMenuItem(value:'productApprovals',child:Text(
                tr3('مراجعة واعتماد المنتجات','Review & approve products','Vérifier et approuver les produits') +
                ' (${pendingProducts.length})')),
              PopupMenuItem(value:'admin',child:Text(tr3('المستخدمون والأقسام والصلاحيات','Users, Departments & Permissions','Utilisateurs, services et autorisations'))),
              PopupMenuItem(value:'market',child:Text(tr3('أداء وتحليل المنتجات والسوق','Product Performance & Market Intelligence','Performance des produits et intelligence de marché'))),
              PopupMenuItem(value:'supplyChain',child:Text(tr3('إدارة سلسلة التوريد واحتياجات المخزون','Supply Chain & Inventory Planning','Chaîne d’approvisionnement et planification du stock'))),
              PopupMenuItem(value:'manufacturing',child:Text(tr3('إدارة التصنيع والمنتجات الناتجة','Manufacturing & Finished Products','Fabrication et produits finis'))),
              PopupMenuItem(value:'hr',child:Text(tr3('إدارة الموظفين والموارد البشرية','Employee & Human Resources','Gestion des ressources humaines'))),
              PopupMenuItem(value:'attendance',child:Text(tr3('تسجيل حضور الموظفين','Employee Attendance','Pointage des employés'))),
              PopupMenuItem(value:'inventoryStatus',child:Text(tr3('جرد وحالة المخزون','Inventory status & stocktake','État et inventaire du stock'))),
              PopupMenuItem(value:'openingStock',child:Text(tr3('مخزون أول المدة','Opening inventory','Stock initial'))),
              PopupMenuItem(value:'cashbox',child:Text(tr3('الصندوق والأرباح اليومية','Cashbox & daily profit','Caisse et résultat quotidien'))),
              PopupMenuItem(value:'devices',child:Text(tr3('ربط الهواتف والمزامنة','Phone connection & sync','Connexion des téléphones et synchronisation'))),
              PopupMenuItem(value:'company',child:Text(tr3('بيانات المؤسسة','Organization profile','Profil de l’organisation'))),
              PopupMenuItem(value:'logout',child:Text(tr3('تبديل المستخدم','Switch user','Changer d’utilisateur'))),
              const PopupMenuDivider(),
              const PopupMenuItem(value:'ar',child:Text('العربية')),
              const PopupMenuItem(value:'en',child:Text('English')),
              const PopupMenuItem(value:'fr',child:Text('Français')),
            ],
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: refresh,
        child: loading
          ? Center(child: Text(t('loading')))
          : Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12,12,12,4),
                child: Row(children: [
                  Expanded(child: _action(t('receive'), Icons.move_to_inbox, () => openTransaction(true))),
                  const SizedBox(width:8),
                  Expanded(child: _action(t('issue'), Icons.outbox, () => openTransaction(false))),
                  const SizedBox(width:8),
                  Expanded(child: _action(tr3('مبيعات','Sales','Ventes'), Icons.point_of_sale, () => _openSalesCashier())),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16,14,16,8),
                child: Row(children: [
                  Expanded(child: Text(t('gallery'), style: Theme.of(context).textTheme.titleLarge)),
                  PopupMenuButton<String>(
  tooltip:tr3('استيراد وتصدير الأصناف','Import / export products','Importer / exporter les produits'),
  onSelected:(v){if(v=='import')importMasterData('products');if(v=='xlsx')exportMasterData('products');if(v=='csv')exportMasterData('products',csv:true);},
  itemBuilder:(_)=>[
    PopupMenuItem(value:'import',child:Text(tr3('استيراد ملف','Import file','Importer un fichier'))),
    PopupMenuItem(value:'xlsx',child:Text(tr3('تصدير Excel','Export Excel','Exporter Excel'))),
    PopupMenuItem(value:'csv',child:Text(tr3('تصدير CSV','Export CSV','Exporter CSV'))),
  ],
),
FilledButton.tonalIcon(onPressed: addProduct, icon: const Icon(Icons.add), label: Text(t('add'))),
                ]),
              ),
              Expanded(child: products.isEmpty
                ? ListView(children: [const SizedBox(height:90), Icon(Icons.inventory_2_outlined,size:68,color:Theme.of(context).colorScheme.primary), const SizedBox(height:12), Center(child:Text(t('empty')))])
                : GridView.builder(
                    padding: const EdgeInsets.all(12),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 4, mainAxisExtent: 112,
                      crossAxisSpacing: 6, mainAxisSpacing: 6),
                    itemCount: products.length,
                    itemBuilder: (context,index) {
                      final p = products[index];
                      return Card(child: Stack(children:[
                        Positioned.fill(child:InkWell(
                          borderRadius:BorderRadius.circular(12),
                          onTap:()=>openTransaction(false,selectedProduct:p),
                          onLongPress:()=>editProduct(p),
                          child:Padding(padding:const EdgeInsets.all(6),child:Column(
                            crossAxisAlignment:CrossAxisAlignment.start,children:[
                              Icon(Icons.inventory_2_outlined,size:22,color:productStatusColor(p)),const Spacer(),
                              Text('${p['name']}',maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:11,fontWeight:FontWeight.w600)),
                              const SizedBox(height:2),
                              Text('${p['stock_base']} ${p['base_unit_name']}',maxLines:1,overflow:TextOverflow.ellipsis,style:Theme.of(context).textTheme.labelSmall?.copyWith(fontSize:9)),
                            ],
                          )),
                        )),
                        PositionedDirectional(top:0,end:0,child:PopupMenuButton<String>(
                          icon:const Icon(Icons.more_vert,size:16),padding:EdgeInsets.zero,constraints:const BoxConstraints(minWidth:30,minHeight:30),
                          onSelected:(v) async {
                            if(v=='edit'){await editProduct(p);}
                            if(v=='history'){await showProductHistory(p);}
                            if(v=='archive'){
                              final ok=await showDialog<bool>(context:context,builder:(d)=>AlertDialog(
                                title:Text(tr3('حذف الصنف من القائمة؟','Remove product?','Retirer le produit ?')),
                                content:Text(tr3('سيتم إخفاؤه من الأصناف النشطة مع الاحتفاظ بسجل الفواتير وحركات المخزون.','It will be hidden from active products while invoice and stock history are preserved.','Il sera masqué des produits actifs, en conservant l’historique.')),
                                actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:Text(t('cancel'))),FilledButton(onPressed:()=>Navigator.pop(d,true),child:Text(t('confirm')))]));
                              if(ok==true){await db.archiveProduct(p['id'] as int);await refresh();}
                            }
                          },
                          itemBuilder:(_)=>[
                            PopupMenuItem(value:'history',child:Text(tr3('كشف حركة وصلاحية الصنف','Stock & expiry history','Historique du stock et des dates'))),
                            PopupMenuItem(value:'edit',child:Text(tr3('تعديل الصنف','Edit product','Modifier le produit'))),
                            PopupMenuItem(value:'archive',child:Text(tr3('حذف / أرشفة','Archive product','Archiver le produit'))),
                          ],
                        )),
                      ]));
                    },
                  )),
            ]),
      ),
    ),
  );

  Widget _action(String label, IconData icon, VoidCallback onTap) => FilledButton.icon(
    style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical:14)),
    onPressed: onTap, icon: Icon(icon), label: Text(label, maxLines:1, overflow:TextOverflow.ellipsis));

  Future<void> addProduct({String? initialBarcode}) async {
    final name = TextEditingController();
    final category = TextEditingController();
    final barcode = TextEditingController(text:initialBarcode ?? '');
    final aliases = TextEditingController();
    final base = TextEditingController(text: lang == 'ar' ? 'حبة' : 'piece');
    final units = TextEditingController();
    final baseSalePrice = TextEditingController();
    final supplySalePrice = TextEditingController();
    String mode = 'count';
    final result = await showDialog<bool>(context:context, builder:(ctx) => StatefulBuilder(
      builder:(ctx,setLocal) => AlertDialog(
        title:Text(t('add')),
        content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min, children:[
          TextField(controller:name, decoration:InputDecoration(labelText:t('name'))),
          const SizedBox(height:8),
          TextField(controller:category,decoration:InputDecoration(
            labelText:tr3('التصنيف','Category','Catégorie'))),
          const SizedBox(height:8),
          TextField(controller:barcode,decoration:InputDecoration(
            labelText:tr3('الباركود / رمز الصنف','Barcode / Product code','Code-barres / Référence'),
            hintText:tr3('امسح الرمز أو أدخله يدوياً','Scan or enter the code','Scanner ou saisir le code'))),
          const SizedBox(height:8),
          TextField(controller:aliases, maxLines:2, decoration:InputDecoration(
            labelText:tr3('أسماء بديلة للصنف (اختياري)','Alternative product names (optional)','Noms alternatifs du produit (facultatif)'),
            hintText:tr3('افصل بين الأسماء بفاصلة أو سطر جديد','Separate names with commas or new lines','Séparez les noms par des virgules ou des retours à la ligne'),
          )),
          const SizedBox(height:10),
          TextField(controller:base, decoration:InputDecoration(labelText:t('base'))),
          const SizedBox(height:10),
          DropdownButtonFormField<String>(
            value:mode, decoration:InputDecoration(labelText:t('mode')),
            items:[DropdownMenuItem(value:'count',child:Text(t('count'))),DropdownMenuItem(value:'weight',child:Text(t('weight'))),DropdownMenuItem(value:'volume',child:Text(t('volume')))],
            onChanged:(v)=>setLocal(()=>mode=v??'count')),
          const SizedBox(height:10),
          TextField(controller:baseSalePrice,keyboardType:const TextInputType.numberWithOptions(decimal:true),
            decoration:InputDecoration(labelText:tr3('سعر بيع وحدة الأساس','Base-unit sale price','Prix de vente de l’unité de base'))),
          const SizedBox(height:10),
          TextField(controller:supplySalePrice,keyboardType:const TextInputType.numberWithOptions(decimal:true),
            decoration:InputDecoration(labelText:tr3('سعر بيع وحدة التوريد','Supply-unit sale price','Prix de vente de l’unité d’approvisionnement'))),
          const SizedBox(height:10),
          TextField(controller:units, decoration:InputDecoration(labelText:tr3('وحدات التفرّع (من الأكبر إلى الأصغر)','Nested units (largest to smallest)','Unités imbriquées (de la plus grande à la plus petite)'),
            hintText:tr3('مثال: كرتون=12، باكت=12 (كل معامل نسبةً إلى الوحدة الأصغر التالية)','Example: Carton=12, Pack=12 (each factor is relative to the next smaller unit)','Exemple : Carton=12, Paquet=12 (facteur relatif à la plus petite unité suivante)')), maxLines:3),
          Align(alignment:AlignmentDirectional.centerStart, child:Text(t('baseNote'),style:Theme.of(ctx).textTheme.bodySmall)),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(t('cancel'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(t('save'))),
        ],
      )));
    if (result != true) return;
    if (name.text.trim().isEmpty || base.text.trim().isEmpty) { message(t('selectAll')); return; }
    final parsedBasePrice=double.tryParse(baseSalePrice.text.replaceAll(',','.'));
    final parsedSupplyPrice=double.tryParse(supplySalePrice.text.replaceAll(',','.'));
    if(parsedBasePrice==null||!parsedBasePrice.isFinite||parsedBasePrice<=0||
      parsedSupplyPrice==null||!parsedSupplyPrice.isFinite||parsedSupplyPrice<=0){
      message(tr3('أدخل سعراً صحيحاً لوحدة الأساس ووحدة التوريد','Enter valid base-unit and supply-unit sale prices','Saisissez des prix valides pour l’unité de base et l’unité d’approvisionnement'));return;
    }
    try {
      final unitRows=buildHierarchicalUnitDefinitions(
        baseUnitName:base.text.trim(), baseSalePrice:parsedBasePrice,
        supplySalePrice:parsedSupplyPrice, definitions:units.text);
      final alternativeNames = aliases.text.split(RegExp(r'[,،;\n]+'))
          .map((value) => value.trim()).where((value) => value.isNotEmpty).toSet().toList();
      await db.saveProduct(
        name:name.text,baseUnit:base.text,trackingMode:mode,units:unitRows,
        aliases:alternativeNames,
        category:category.text.trim().isEmpty?null:category.text.trim(),
        code:barcode.text.trim().isEmpty?null:barcode.text.trim(),
      );
      await refresh();
      message(tr3('تم إرسال المنتج للمراجعة. لن يظهر في عمليات المخزون قبل اعتماده.',
        'Product submitted for review. It will not be available in stock operations until approved.',
        'Produit soumis à vérification. Il ne sera pas disponible avant son approbation.'));
    } catch (_) { message(t('badUnits')); }
  }

  Future<void> openTransaction(bool receiving,{Map<String,Object?>? selectedProduct}) async {
    if(receiving){await _openReceiptTransaction(receiving:receiving,selectedProduct:selectedProduct);}
    else{await _openIssueCashier(selectedProduct:selectedProduct);}
  }

  Future<void> _openSalesCashier({Map<String,Object?>? selectedProduct}) async {
    await _openIssueCashier(selectedProduct:selectedProduct,sales:true);
  }

  Future<void> _openIssueCashier({Map<String,Object?>? selectedProduct,bool sales=false}) async {
    final customers=await db.listParties('customers');
    final available=(await db.listProducts()).where((p)=>((p['stock_base'] as num?)?.toDouble()??0)>0).toList();
    if(!mounted)return;
    if(customers.isEmpty){
      final c=TextEditingController();
      final phone=TextEditingController();
      final address=TextEditingController();
      final ok=await showDialog<bool>(context:context,builder:(x)=>AlertDialog(
        title:Text(t('customer')),
        content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
          TextField(controller:c,decoration:InputDecoration(labelText:tr3('اسم العميل','Customer name','Nom du client'))),
          const SizedBox(height:8),
          TextField(controller:phone,keyboardType:TextInputType.phone,decoration:InputDecoration(labelText:tr3('رقم الهاتف','Phone number','Numéro de téléphone'))),
          const SizedBox(height:8),
          TextField(controller:address,maxLines:2,decoration:InputDecoration(labelText:tr3('العنوان','Address','Adresse'))),
        ])),
        actions:[TextButton(onPressed:()=>Navigator.pop(x,false),child:Text(t('cancel'))),FilledButton(onPressed:()=>Navigator.pop(x,true),child:Text(t('save')))]));
      if(ok==true&&c.text.trim().isNotEmpty){await db.saveParty(supplier:false,name:c.text.trim(),phone:phone.text,address:address.text);await _openIssueCashier(selectedProduct:selectedProduct,sales:sales);}
      return;
    }
    if(available.isEmpty){message(tr3('لا توجد أصناف لها رصيد متاح للصرف','No products have available stock','Aucun produit avec stock disponible'));return;}
    int? customerId=customers.first['id'] as int;
    int? productId;
    Map<String,Object?>? unit;
    List<Map<String,Object?>> units=[];
    final basket=<Map<String,Object?>>[];
    final productSearch=TextEditingController();
    final barcodeFocus=FocusNode();
    List<Map<String,Object?>> visibleAvailable=List.of(available);
    String qty='';
    int? editingScannedLine;
    bool continuousSelection=false;
    bool continuousBarcode=false;
    bool cameraScanning=false;
    bool handlingCameraCode=false;
    String? lastCameraCode;
    DateTime? lastCameraAcceptedAt;
    int selectedProductCount()=>basket.map((line)=>line['product_id']).toSet().length;
    double selectedQuantityTotal()=>basket.fold<double>(0,(sum,line)=>sum+(line['quantity'] as num).toDouble());
    Future<void> handleBarcode(String raw,StateSetter setLocal) async {
      final code=raw.trim();
      if(code.isEmpty)return;
      productSearch.clear();
      Map<String,Object?>? found;
      try {
        final allProducts=await db.listProducts();
        for(final candidate in allProducts){
          if((candidate['code']??'').toString().trim().toLowerCase()==code.toLowerCase()){
            found=candidate;
            break;
          }
        }
      } catch (_) {
        message(tr3('تعذر البحث عن الباركود في قاعدة البيانات','Could not search the barcode database','Impossible de rechercher le code-barres'));
        return;
      }
      if(found==null){
        final add=await showDialog<bool>(
          context:context,
          builder:(dialogContext)=>AlertDialog(
            title:Text(tr3('باركود جديد','New barcode','Nouveau code-barres')),
            content:Text(tr3(
              'هذا الباركود غير مسجل. هل تريد إضافة صنف جديد بهذا الباركود؟',
              'This barcode is not registered. Do you want to add a new product with this barcode?',
              'Ce code-barres n’est pas enregistré. Voulez-vous ajouter un nouveau produit avec ce code ?')),
            actions:[
              TextButton(onPressed:()=>Navigator.pop(dialogContext,false),child:Text(t('cancel'))),
              FilledButton(onPressed:()=>Navigator.pop(dialogContext,true),child:Text(tr3('إضافة الصنف','Add product','Ajouter le produit'))),
            ],
          ),
        );
        if(add==true){
          await addProduct(initialBarcode:code);
          if(mounted){
            setLocal(()=>visibleAvailable=List.of(available));
            message(tr3('تم تسجيل الصنف. أضف رصيده من شاشة التوريد قبل صرفه.','Product saved. Add stock through Receiving before issuing it.','Produit enregistré. Ajoutez du stock via Réception avant la sortie.'));
          }
        }
        if(continuousBarcode&&mounted)barcodeFocus.requestFocus();
        return;
      }
      final scannedProduct=found;
      Map<String,Object?>? availableProduct;
      for(final candidate in available){
        if(candidate['id']==scannedProduct['id']){availableProduct=candidate;break;}
      }
      if(availableProduct==null){
        message(tr3(
          'الصنف مسجل في قاعدة البيانات ولكن رصيده غير متاح للصرف. راجع المخزون أو التوريد.',
          'This product exists, but it has no available stock to issue. Check inventory or receive stock.',
          'Ce produit existe, mais son stock disponible est insuffisant. Vérifiez le stock ou la réception.'));
        if(continuousBarcode&&mounted)barcodeFocus.requestFocus();
        return;
      }
      final scannedUnits=await db.listUnits(scannedProduct['id'] as int);
      if(scannedUnits.isEmpty){
        message(tr3('لا توجد وحدات معرفة لهذا الصنف','No units are configured for this product','Aucune unité définie pour ce produit'));
        if(continuousBarcode&&mounted)barcodeFocus.requestFocus();
        return;
      }
      if(sales){
        // Sales cashier: scanning selects the product only. The cashier enters quantity manually.
        final scanUnit=scannedUnits.first;
        setLocal((){
          visibleAvailable=List.of(available);
          productId=scannedProduct['id'] as int;
          units=scannedUnits;
          unit=scanUnit;
          editingScannedLine=basket.indexWhere((line)=>
            line['product_id']==scannedProduct['id']&&line['unit_name']==scanUnit['unit_name']);
          qty=editingScannedLine! >= 0
            ? (basket[editingScannedLine!]['quantity'] as num).toString()
            : '';
          if(editingScannedLine! < 0)editingScannedLine=null;
        });
        await SystemSound.play(SystemSoundType.click);
      }else{
        // Issue cashier: scanning selects the product only; quantity is entered manually.
        final selectedUnit=scannedUnits.first;
        setLocal(() {
          visibleAvailable=List.of(available);
          productId=scannedProduct['id'] as int;
          units=scannedUnits;
          unit=selectedUnit;
          editingScannedLine=basket.indexWhere((line)=>
            line['product_id']==scannedProduct['id']&&line['unit_name']==selectedUnit['unit_name']);
          qty=editingScannedLine! >= 0
            ? (basket[editingScannedLine!]['quantity'] as num).toString()
            : '';
          if(editingScannedLine! < 0)editingScannedLine=null;
        });
        await SystemSound.play(SystemSoundType.click);
      }
      if(continuousBarcode&&mounted)barcodeFocus.requestFocus();
    }
    Future<void> selectProduct(Map<String,Object?> p,StateSetter setLocal) async {
      final loaded=await db.listUnits(p['id'] as int);
      setLocal(() { productId=p['id'] as int; units=loaded; unit=null; qty=''; editingScannedLine=null; });
    }
    Map<String,Object?>? initial;
    if(selectedProduct!=null){
      for(final candidate in available){
        if(candidate['id']==selectedProduct['id']){initial=candidate;break;}
      }
    }
    if(initial!=null){
      productId=initial['id'] as int;
      units=await db.listUnits(productId!);
    }
    await showDialog<void>(context:context,barrierDismissible:false,builder:(ctx)=>Dialog(
      insetPadding:const EdgeInsets.all(10),
      child:SafeArea(child:SizedBox(width:MediaQuery.of(ctx).size.width*.96>920?920:MediaQuery.of(ctx).size.width*.96,height:MediaQuery.of(ctx).size.height*.94,
        child:StatefulBuilder(builder:(ctx,setLocal)=>Padding(padding:const EdgeInsets.all(10),child:Column(children:[
          Row(children:[Expanded(child:Text(sales?tr3('كاشير المبيعات','Sales cashier','Caisse de vente'):tr3('كاشير الصرف','Issue cashier','Caisse de sortie'),style:Theme.of(ctx).textTheme.titleLarge)),
            IconButton(onPressed:()=>Navigator.pop(ctx),icon:const Icon(Icons.close))]),
          DropdownButtonFormField<int>(value:customerId,isExpanded:true,decoration:InputDecoration(labelText:t('customer')),
            items:customers.map((c)=>DropdownMenuItem(value:c['id'] as int,child:Text(c['name'].toString()))).toList(),
            onChanged:(v)=>setLocal(()=>customerId=v)),
          const SizedBox(height:6),
          Align(
            alignment:AlignmentDirectional.centerStart,
            child:Text(
              tr3('معرض الأصناف المتاحة','Available products','Produits disponibles'),
              maxLines:1,
              overflow:TextOverflow.ellipsis,
              style:Theme.of(ctx).textTheme.titleSmall,
            ),
          ),
          const SizedBox(height:2),
          Wrap(
            alignment:WrapAlignment.start,
            crossAxisAlignment:WrapCrossAlignment.center,
            spacing:8,
            runSpacing:0,
            children:[
              Row(mainAxisSize:MainAxisSize.min,children:[
                Text(tr3('اختيار مستمر','Continuous selection','Sélection continue'),
                  style:Theme.of(ctx).textTheme.labelMedium),
                Switch.adaptive(
                  value:continuousSelection,
                  onChanged:(value){
                    setLocal((){
                      continuousSelection=value;
                      if(value){productId=null;units=[];unit=null;qty='';}
                    });
                  },
                ),
              ]),
              Row(mainAxisSize:MainAxisSize.min,children:[
                Text(tr3('مسح باركود مستمر','Continuous barcode','Scan continu'),
                  style:Theme.of(ctx).textTheme.labelMedium),
                Switch.adaptive(
                  value:continuousBarcode,
                  onChanged:(value){
                    setLocal(()=>continuousBarcode=value);
                    if(value)barcodeFocus.requestFocus();
                  },
                ),
              ]),
            ],
          ),
          const SizedBox(height:4),
          TextField(
            controller:productSearch,
            focusNode:barcodeFocus,
            textInputAction:TextInputAction.done,
            onSubmitted:(value)=>handleBarcode(value,setLocal),
            decoration:InputDecoration(
              isDense:true,
              prefixIcon:Icon(continuousBarcode?Icons.qr_code_scanner:Icons.search,size:18),
              labelText:continuousBarcode
                ?tr3('امسح باركود الصنف','Scan product barcode','Scanner le code-barres')
                :tr3('بحث عن صنف بالاسم أو الرمز','Search products by name or code','Rechercher par nom ou code'),
              suffixIcon:Row(
                mainAxisSize:MainAxisSize.min,
                children:[
                  IconButton(
                    tooltip:cameraScanning
                      ?tr3('إيقاف مسح الكاميرا','Stop camera scanning','Arrêter le scan')
                      :tr3('تشغيل مسح الكاميرا دون إخفاء شاشة الكاشير','Start camera scanning without covering cashier','Démarrer le scan sans masquer la caisse'),
                    icon:Icon(cameraScanning?Icons.camera_alt:Icons.camera_alt_outlined,size:20,
                      color:cameraScanning?Theme.of(ctx).colorScheme.primary:null),
                    onPressed:()=>setLocal(()=>cameraScanning=!cameraScanning),
                  ),
                  if(productSearch.text.isNotEmpty) IconButton(
                    icon:const Icon(Icons.close,size:18),
                    tooltip:tr3('مسح البحث','Clear search','Effacer la recherche'),
                    onPressed:()=>setLocal((){productSearch.clear();visibleAvailable=List.of(available);}),
                  ),
                ],
              ),
            ),
            onChanged:(value){
              final query=value.trim().toLowerCase();
              setLocal((){
                visibleAvailable=query.isEmpty?List.of(available):available.where((p){
                  final name=(p['name']??'').toString().toLowerCase();
                  final code=(p['code']??'').toString().toLowerCase();
                  final aliases=(p['search_aliases']??'').toString().toLowerCase();
                  return name.contains(query)||code.contains(query)||aliases.contains(query);
                }).toList();
              });
            },
          ),
          if(cameraScanning)
            SizedBox(width:1,height:1,child:Opacity(opacity:0,child:MobileScanner(
              fit:BoxFit.cover,
              onDetect:(capture) async {
                if(handlingCameraCode)return;
                for(final barcode in capture.barcodes){
                  final code=barcode.rawValue?.trim();
                  if(code==null||code.isEmpty)continue;
                  final now=DateTime.now();
                  if(code==lastCameraCode&&lastCameraAcceptedAt!=null&&
                    now.difference(lastCameraAcceptedAt!)<const Duration(milliseconds:900))continue;
                  lastCameraCode=code;
                  lastCameraAcceptedAt=now;
                  handlingCameraCode=true;
                  try{await handleBarcode(code,setLocal);}
                  finally{handlingCameraCode=false;}
                  break;
                }
              },
            ))),
          if(cameraScanning)
            Align(alignment:AlignmentDirectional.centerStart,
              child:Text(tr3('الكاميرا تعمل في الخلفية — شاشة الكاشير والسلة ظاهرتان','Camera scanning is active — cashier and cart stay visible','Scan actif — caisse et panier restent visibles'),
                style:Theme.of(ctx).textTheme.labelSmall?.copyWith(color:Theme.of(ctx).colorScheme.primary))),
          Expanded(flex:5,child:visibleAvailable.isEmpty
            ?Center(child:Text(tr3('لا توجد أصناف مطابقة للبحث','No matching products','Aucun produit correspondant')))
            :GridView.builder(
            padding:const EdgeInsets.symmetric(vertical:4),
            gridDelegate:const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent:118,mainAxisExtent:58,crossAxisSpacing:4,mainAxisSpacing:4),
            itemCount:visibleAvailable.length,itemBuilder:(ctx,i){
              final p=visibleAvailable[i];
              final selectedQty=basket.where((line)=>line['product_id']==p['id'])
                .fold<double>(0,(sum,line)=>sum+(line['quantity'] as num).toDouble());
              final active=productId==p['id']||(!sales&&selectedQty>0);
              return OutlinedButton(
                style:OutlinedButton.styleFrom(padding:const EdgeInsets.all(2),
                  backgroundColor:active?Colors.green.withValues(alpha:.16):null,
                  side:BorderSide(color:active?Colors.green:Theme.of(ctx).colorScheme.outline,width:active?1.5:1)),
                onPressed:()=>selectProduct(p,setLocal),
                child:Stack(children:[
                  if(active)const PositionedDirectional(top:0,end:0,child:Icon(Icons.check_circle,color:Colors.green,size:15)),
                  Center(child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
                    Icon(active?Icons.inventory_2:Icons.inventory_2_outlined,size:12,color:active?Colors.green:null),
                    Text(p['name'].toString(),maxLines:2,overflow:TextOverflow.ellipsis,textAlign:TextAlign.center,
                      style:TextStyle(fontSize:8,fontWeight:FontWeight.w700,height:1.0,color:active?Colors.green.shade800:null)),
                    if(selectedQty>0)Text('× '+selectedQty.toStringAsFixed(selectedQty==selectedQty.roundToDouble()?0:2),
                      style:const TextStyle(fontSize:9,fontWeight:FontWeight.bold,color:Colors.green)),
                    Text((p['stock_base'] as num).toStringAsFixed(2)+' '+p['base_unit_name'].toString(),
                      style:Theme.of(ctx).textTheme.labelSmall?.copyWith(fontSize:7),maxLines:1,overflow:TextOverflow.ellipsis),
                  ])),
                ]));
            })),
          const Divider(height:10),
          Row(children:[
            Text(tr3('الكمية','Quantity','Quantité')+': ',style:Theme.of(ctx).textTheme.titleSmall),
            Text(qty.isEmpty?'0':qty,style:Theme.of(ctx).textTheme.titleLarge?.copyWith(fontSize:18,fontWeight:FontWeight.bold)),
          ]),
          SizedBox(height:MediaQuery.of(ctx).size.height<700?112:142,child:Row(children:[
            Expanded(flex:3,child:GridView.count(
              crossAxisCount:4,shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),
              mainAxisSpacing:4,crossAxisSpacing:4,childAspectRatio:1.5,
              children:['1','2','3','4','5','6','7','8','9','½','0','¼','⌫','.'].map((k)=>
                OutlinedButton(style:OutlinedButton.styleFrom(padding:EdgeInsets.zero),
                  onPressed:()=>setLocal((){
                    if(k=='⌫'){if(qty.isNotEmpty)qty=qty.substring(0,qty.length-1);}
                    else if(k=='½'){qty='0.5';}
                    else if(k=='¼'){qty='0.25';}
                    else if(k=='.'){if(!qty.contains('.'))qty+='.';}
                    else{qty+=k;}
                  }),child:Text(k,style:const TextStyle(fontSize:12,fontWeight:FontWeight.w600)))).toList(),
            )),
            const VerticalDivider(width:10),
            Expanded(flex:2,child:units.isEmpty
              ?Center(child:Text(tr3('اختر صنفاً','Select product','Choisir un produit'),textAlign:TextAlign.center))
              :GridView.builder(
                gridDelegate:const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount:2,mainAxisExtent:58,crossAxisSpacing:4,mainAxisSpacing:4),
                itemCount:units.length,
                itemBuilder:(ctx,i){
                  final u=units[i];final active=unit?['id']==u['id'];
                  final price=((u['sale_price_minor'] as num?)?.toDouble()??0)/1000;
                  return OutlinedButton(
                    style:OutlinedButton.styleFrom(
                      padding:const EdgeInsets.all(3),
                      backgroundColor:active?Theme.of(ctx).colorScheme.secondaryContainer:null),
                    onPressed:()=>setLocal(()=>unit=u),
                    child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
                      Text(u['unit_name'].toString(),maxLines:1,overflow:TextOverflow.ellipsis,
                        style:const TextStyle(fontWeight:FontWeight.bold,fontSize:12)),
                      Text(price.toStringAsFixed(minorDigits),style:Theme.of(ctx).textTheme.labelSmall),
                    ]));
                })),
          ])),
          const SizedBox(height:5),
          SizedBox(width:double.infinity,child:FilledButton.icon(
            onPressed:productId==null||unit==null?null:(){
              final n=double.tryParse(qty.replaceAll(',','.'))??0;
              if(n<=0){message(tr3('أدخل كمية صحيحة','Enter a valid quantity','Saisissez une quantité valide'));return;}
              final p=available.firstWhere((p)=>p['id']==productId);final u=unit!;
              final existingLine=basket.indexWhere((line)=>
                line['product_id']==productId&&line['unit_name']==u['unit_name']);
              if(editingScannedLine!=null&&editingScannedLine!>=0&&editingScannedLine!<basket.length&&
                existingLine==editingScannedLine){
                basket[editingScannedLine!]['quantity']=n;
              }else if(existingLine>=0){
                basket[existingLine]['quantity']=((basket[existingLine]['quantity'] as num).toDouble()+n);
              }else{
                basket.add({'product_id':productId,'product_name':p['name'],'unit_name':u['unit_name'],
                  'factor_to_base':u['factor_to_base'],'quantity':n,'unit_price_minor':u['sale_price_minor']??0});
              }
              editingScannedLine=null;
              qty='';
              // Sales and issue cashiers: clear the selected product after adding it to the cart.
              productId=null;
              units=[];
              unit=null;
              editingScannedLine=null;
              setLocal((){});
            },icon:const Icon(Icons.add_shopping_cart),label:Text(t('addCart')))),
          const Divider(height:10),
          Align(alignment:AlignmentDirectional.centerStart,child:Wrap(spacing:14,runSpacing:4,children:[
            Text(tr3('الأصناف المختارة: ','Selected products: ','Articles sélectionnés : ')+selectedProductCount().toString(),
              style:const TextStyle(fontWeight:FontWeight.bold)),
            Text(tr3('إجمالي القطع: ','Total quantity: ','Quantité totale : ')+selectedQuantityTotal().toStringAsFixed(
              selectedQuantityTotal()==selectedQuantityTotal().roundToDouble()?0:2),
              style:const TextStyle(fontWeight:FontWeight.bold,color:Colors.green)),
          ])),
          Expanded(flex:2,child:ListView.builder(itemCount:basket.length,itemBuilder:(ctx,i){
            final l=basket[i];final total=(l['quantity'] as num)*(l['unit_price_minor'] as num)/1000;
            return ListTile(dense:true,minVerticalPadding:0,visualDensity:const VisualDensity(horizontal:0,vertical:-3),contentPadding:EdgeInsets.zero,title:Text(l['product_name'].toString(),maxLines:1,overflow:TextOverflow.ellipsis),
              subtitle:Text(l['quantity'].toString()+' × '+l['unit_name'].toString()),
              trailing:Row(mainAxisSize:MainAxisSize.min,children:[Text(total.toStringAsFixed(minorDigits)),
                IconButton(icon:const Icon(Icons.close),onPressed:()=>setLocal(()=>basket.removeAt(i)))]));
          })),
          SizedBox(width:double.infinity,child:FilledButton(onPressed:basket.isEmpty?null:()async{
            try{
              final customer=customers.firstWhere((c)=>c['id']==customerId);
              final id=await db.createDocument(kind:'issue',documentType:sales?'sale':'standard',partyType:'customer',partyId:customerId!,
                partyName:customer['name'] as String,createdBy:1,lines:basket.map((e)=>Map<String,Object?>.from(e)).toList());
              await db.submitDocument(documentId:id,userId:1);
              if(ctx.mounted)Navigator.pop(ctx);await refresh();message(t('sent'));
            }catch(e){message(e.toString());}
          },child:Text(t('submit')))),
        ]))))),
    ));
    productSearch.dispose();
    barcodeFocus.dispose();
  }

  Future<void> _openReceiptTransaction({required bool receiving,Map<String,Object?>? selectedProduct}) async {
    final partyTable=receiving?'suppliers':'customers';
    final stockLocations=await db.listStockLocations();
    final commercialLocations=stockLocations.where((l)=>l['code']=='COMMERCIAL_MAIN').toList();
    int? stockLocationId=commercialLocations.isEmpty
      ? (stockLocations.isEmpty?null:stockLocations.first['id'] as int)
      : commercialLocations.first['id'] as int;
    final partyRows=await db.listParties(partyTable);
    var productRows=await db.listProducts();
    if (!mounted) return;
    if (partyRows.isEmpty) {
      final controller=TextEditingController();
      final created=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
        title:Text(receiving?t('supplier'):t('customer')),
        content:TextField(controller:controller,decoration:InputDecoration(labelText:t(receiving?'supplierName':'customerName'))),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(t('cancel'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(t('save')))]));
      if (created==true && controller.text.trim().isNotEmpty) {
        await db.saveParty(supplier:receiving,name:controller.text);
        await openTransaction(receiving,selectedProduct:selectedProduct);
      }
      return;
    }
    if (productRows.isEmpty) { await addProduct(); productRows=await db.listProducts(); if(productRows.isEmpty)return; }
    int? partyId=partyRows.first['id'] as int;
    int? productId=selectedProduct?['id'] as int? ?? productRows.first['id'] as int;
    List<Map<String,Object?>> units=receiving?await db.listUnits(productId):await db.listPurchaseUnits(productId);
    int? unitId=units.isEmpty?null:(units.firstWhere((u)=>(u['is_purchase_unit'] as num? ?? 0)==1,orElse:()=>units.first)['id'] as int);
    final quantity=TextEditingController();
    final price=TextEditingController();
    final productSearch=TextEditingController();
    List<Map<String,Object?>> supplierProductRows=receiving
      ? await db.listSupplierProductSuggestions(partyId)
      : <Map<String,Object?>>[];
    List<Map<String,Object?>> orderedProducts(String rawQuery) {
      final query=rawQuery.trim().toLowerCase();
      bool matches(Map<String,Object?> p) {
        if(query.isEmpty)return true;
        final name=(p['name']??'').toString().toLowerCase();
        final code=(p['code']??'').toString().toLowerCase();
        return name.contains(query)||code.contains(query);
      }
      final suggestedIds=supplierProductRows.map((p)=>p['id']).toSet();
      return [
        ...supplierProductRows.where(matches),
        ...productRows.where((p)=>!suggestedIds.contains(p['id'])&&matches(p)),
      ];
    }
    List<Map<String,Object?>> visibleProductRows=orderedProducts('');
    final basket=<Map<String,Object?>>[];
    final expirySplits=<Map<String,Object?>>[];
    final expiryQty=TextEditingController(text:'1');

    await showDialog<void>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setLocal)=>AlertDialog(
      title:Text(receiving?t('receive'):t('issue')),
      content:SizedBox(
        width:MediaQuery.of(ctx).size.width*.94,
        height:MediaQuery.of(ctx).size.height*.78,
        child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<int>(
          value:partyId,decoration:InputDecoration(labelText:receiving?t('supplier'):t('customer')),
          items:partyRows.map((p)=>DropdownMenuItem(value:p['id'] as int,child:Text('${p['name']}'))).toList(),
          onChanged:(v) async {
            final suggestions=receiving&&v!=null
              ? await db.listSupplierProductSuggestions(v)
              : <Map<String,Object?>>[];
            if(!ctx.mounted)return;
            setLocal((){
              partyId=v;
              supplierProductRows=suggestions;
              visibleProductRows=orderedProducts(productSearch.text);
              productId=null;
              units=[];
              unitId=null;
              quantity.clear();
              price.clear();
              expirySplits.clear();
            });
          }),
        if(receiving) ...[
          const SizedBox(height:10),
          DropdownButtonFormField<int>(
            value:stockLocationId,
            isExpanded:true,
            decoration:InputDecoration(labelText:tr3('مخزن الاستلام','Receiving warehouse','Entrepôt de réception')),
            items:stockLocations.map((location)=>DropdownMenuItem<int>(
              value:location['id'] as int,
              child:Text(location['location_type']=='factory'
                ?tr3('مخزن المصنع','Factory warehouse','Entrepôt de l’usine')
                :tr3('المخزن التجاري','Commercial warehouse','Entrepôt commercial')),
            )).toList(),
            onChanged:(value)=>setLocal(()=>stockLocationId=value),
          ),
        ],
        const SizedBox(height:10),
        Align(
          alignment:AlignmentDirectional.centerStart,
          child:Text(tr3('معرض الأصناف','Product gallery','Catalogue des produits'),
            style:Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight:FontWeight.bold))),
        const SizedBox(height:8),
        TextField(
          controller:productSearch,
          textInputAction:TextInputAction.search,
          decoration:InputDecoration(
            prefixIcon:const Icon(Icons.search),
            labelText:tr3('بحث عن صنف بالاسم أو الرمز','Search by product name or code','Rechercher par nom ou code'),
            suffixIcon:Row(
              mainAxisSize:MainAxisSize.min,
              children:[
                if (Platform.isAndroid) IconButton(
                  tooltip:tr3('فتح كاميرا الباركود','Open barcode camera','Ouvrir le scanner'),
                  icon:const Icon(Icons.camera_alt_outlined),
                  onPressed:() async {
                    await BarcodeCameraScanner.open(
                      ctx,
                      language: lang,
                      onBarcode:(scanned) async {
                        if(!ctx.mounted)return;
                        final match=productRows.where((p)=>
                          (p['code']??'').toString().trim().toLowerCase()==scanned.trim().toLowerCase()).toList();
                        if(match.isEmpty){
                          message(tr3('الباركود غير مسجل. عرّف الصنف أولاً.','Barcode not registered. Create the product first.','Code-barres non enregistré. Créez d’abord le produit.'));
                          return;
                        }
                        final selected=match.first;
                        final selectedId=selected['id'] as int;
                        final selectedUnits=receiving?await db.listUnits(selectedId):await db.listPurchaseUnits(selectedId);
                        setLocal(() {
                          productSearch.text=scanned;
                          visibleProductRows=[selected];
                          productId=selectedId;
                          units=selectedUnits;
                          unitId=selectedUnits.isEmpty?null:(selectedUnits.firstWhere((u)=>(u['is_purchase_unit'] as num? ?? 0)==1,orElse:()=>selectedUnits.first)['id'] as int);
                          quantity.clear();
                          final prior=supplierProductRows.where((item)=>item['id']==selectedId).toList();
                          final previousPrice=prior.isEmpty?null:(prior.first['last_unit_price_minor'] as num?)?.toDouble();
                          price.text=receiving&&previousPrice!=null&&prior.isNotEmpty&&selectedUnits.isNotEmpty&&
                            prior.first['last_unit_name_snapshot']==selectedUnits.firstWhere((u)=>(u['is_purchase_unit'] as num? ?? 0)==1,orElse:()=>selectedUnits.first)['unit_name']
                            ? (previousPrice/1000).toStringAsFixed(minorDigits)
                            : '';
                          expirySplits.clear();
                        });
                      },
                    );
                  },
                ),
                if(productSearch.text.isNotEmpty) IconButton(
                  tooltip:tr3('مسح البحث','Clear search','Effacer la recherche'),
                  icon:const Icon(Icons.close),
                  onPressed:()=>setLocal((){productSearch.clear();visibleProductRows=orderedProducts('');}),
                ),
              ],
            ),
          ),
          onChanged:(value){
            setLocal((){
              visibleProductRows=orderedProducts(value);
            });
          },
        ),
        if(receiving&&supplierProductRows.isNotEmpty)
          Align(
            alignment:AlignmentDirectional.centerStart,
            child:Padding(
              padding:const EdgeInsets.only(top:4,bottom:4),
              child:Text(
                tr3('الأصناف التي وردها هذا المورد سابقاً','Previously supplied by this supplier','Déjà fournis par ce fournisseur'),
                style:Theme.of(ctx).textTheme.labelLarge?.copyWith(fontWeight:FontWeight.bold),
              ),
            ),
          ),
        const SizedBox(height:6),
        SizedBox(
          height:visibleProductRows.isEmpty?58:320,
          child:visibleProductRows.isEmpty
            ? Center(child:Text(productSearch.text.trim().isEmpty?t('empty'):tr3('لا توجد أصناف مطابقة للبحث','No matching products','Aucun produit correspondant')))
            : GridView.builder(
                gridDelegate:const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount:5,mainAxisExtent:50,crossAxisSpacing:3,mainAxisSpacing:3),
                itemCount:visibleProductRows.length,
                itemBuilder:(context,index){
                  final p=visibleProductRows[index];
                  final selected=p['id']==productId;
                  return Card(
                    color:selected?Theme.of(ctx).colorScheme.primaryContainer:null,
                    child:InkWell(
                      borderRadius:BorderRadius.circular(10),
                      onTap:() async {
                        final v=p['id'] as int;
                        final u=receiving?await db.listUnits(v):await db.listPurchaseUnits(v);
                        final prior=supplierProductRows.where((item)=>item['id']==v).toList();
                        final previousPrice=prior.isEmpty?null:(prior.first['last_unit_price_minor'] as num?)?.toDouble();
                        setLocal(() {
                          productId=v; units=u;
                          unitId=u.isEmpty?null:(u.firstWhere((x)=>(x['is_purchase_unit'] as num? ?? 0)==1,orElse:()=>u.first)['id'] as int);
                          quantity.clear();
                          price.text=receiving&&previousPrice!=null&&prior.isNotEmpty&&u.isNotEmpty&&
                            prior.first['last_unit_name_snapshot']==u.firstWhere((x)=>(x['is_purchase_unit'] as num? ?? 0)==1,orElse:()=>u.first)['unit_name']
                            ? (previousPrice/1000).toStringAsFixed(minorDigits)
                            : '';
                          expirySplits.clear();
                        });
                      },
                      child:Padding(padding:const EdgeInsets.all(3),child:Column(
                        mainAxisAlignment:MainAxisAlignment.center,
                        children:[
                          const Icon(Icons.inventory_2_outlined,size:9),
                          const SizedBox(height:1),
                          Text('${p['name']}',maxLines:2,textAlign:TextAlign.center,
                            overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:7,fontWeight:FontWeight.w600,height:1.0)),
                          Text('${p['base_unit_name']}',maxLines:1,overflow:TextOverflow.ellipsis,
                            style:Theme.of(ctx).textTheme.labelSmall?.copyWith(fontSize:6)),
                        ]))),
                  );
                })),
        Align(
          alignment:AlignmentDirectional.centerStart,
          child:TextButton.icon(
            onPressed:() async {
              final previousIds=productRows.map((p)=>p['id']).toSet();
              await addProduct();
              final refreshed=await db.listProducts();
              final newlyCreated=refreshed.where((p)=>!previousIds.contains(p['id'])).toList();
              if(newlyCreated.isEmpty)return;
              newlyCreated.sort((a,b)=>(a['id'] as int).compareTo(b['id'] as int));
              final createdProduct=newlyCreated.last;
              final v=createdProduct['id'] as int;
              final u=await db.listPurchaseUnits(v);
              setLocal(() {
                productRows=refreshed;
                visibleProductRows=orderedProducts(productSearch.text);
                productId=v; units=u;
                unitId=u.isEmpty?null:u.first['id'] as int;
              });
            },
            icon:const Icon(Icons.add_circle_outline),
            label:Text(tr3('تعريف صنف جديد','Define new product','Définir un nouveau produit')))),
        if(productId!=null) ...[
          const SizedBox(height:6),
          DropdownButtonFormField<int>(
            value:units.any((u)=>u['id']==unitId)?unitId:null,
            decoration:InputDecoration(labelText:t('unit')),
            items:units.map((u)=>DropdownMenuItem(value:u['id'] as int,
              child:Text('${u['unit_name']}  (×${u['factor_to_base']})'))).toList(),
            onChanged:(v) { setLocal(() { unitId=v; quantity.clear(); price.clear(); expirySplits.clear(); }); }),
          Align(
            alignment:AlignmentDirectional.centerStart,
            child:TextButton.icon(
              onPressed:(){
                final baseName=productRows.firstWhere((p)=>p['id']==productId)['base_unit_name'];
                final base=units.where((u)=>u['unit_name']==baseName && (u['factor_to_base'] as num).toDouble()==1.0).toList();
                if(base.isEmpty){message(tr3('الوحدة الأساسية غير معرفة لهذا الصنف','Base unit is not defined for this product','L’unité de base n’est pas définie pour ce produit'));return;}
                setLocal((){unitId=base.first['id'] as int;quantity.clear();price.clear();expirySplits.clear();});
              },
              icon:const Icon(Icons.straighten),
              label:Text(tr3('استخدام الوحدة الأساسية','Use base unit','Utiliser l’unité de base')),
            ),
          ),
        ],
        const SizedBox(height:10),
        TextField(controller:quantity,readOnly:true,showCursor:true,decoration:InputDecoration(labelText:t('quantity'),hintText:'0')),
        const SizedBox(height:8),
        GridView.count(
          crossAxisCount:3,
          shrinkWrap:true,
          mainAxisSpacing:5,
          crossAxisSpacing:5,
          childAspectRatio:2.5,
          physics:const NeverScrollableScrollPhysics(),
          children:['1','2','3','4','5','6','7','8','9','½','0','¼','⅛','⅒','.','⌫'].map((key)=>OutlinedButton(
            onPressed:(){
              setLocal((){
                if(key=='⌫'){
                  if(quantity.text.isNotEmpty) quantity.text=quantity.text.substring(0,quantity.text.length-1);
                } else if(key=='½'){
                  quantity.text='0.5';
                } else if(key=='¼'){
                  quantity.text='0.25';
                } else if(key=='⅛'){
                  quantity.text='0.125';
                } else if(key=='⅒'){
                  quantity.text='0.1';
                } else if(key=='.'){
                  if(!quantity.text.contains('.') && !quantity.text.contains(',')) quantity.text += '.';
                } else {
                  quantity.text += key;
                }
              });
            },
            child:Text(key,style:const TextStyle(fontSize:18,fontWeight:FontWeight.w600)),
          )).toList(),
        ),
        if(receiving) ...[
          const SizedBox(height:10),
          Row(children:[
            Expanded(child:TextField(controller:expiryQty,keyboardType:const TextInputType.numberWithOptions(decimal:true),
              decoration:InputDecoration(labelText:tr3('كمية تاريخ الصلاحية','Quantity for expiry date','Quantité pour date d’expiration')))),
            const SizedBox(width:8),
            FilledButton.tonalIcon(onPressed:() async {
              final picked=await showDatePicker(
                context:ctx,
                initialDate:DateTime.now().add(const Duration(days:365)),
                firstDate:DateTime(2000),lastDate:DateTime(2100),
              );
              if(picked==null)return;
              final splitQty=double.tryParse(expiryQty.text.replaceAll(',','.'))??0;
              final selectedUnit=units.firstWhere((u)=>u['id']==unitId);
              final splitFactor=(selectedUnit['factor_to_base'] as num).toDouble();
              if(splitQty<=0){message(tr3('أدخل كمية صحيحة','Enter a valid quantity','Saisissez une quantité valide'));return;}
              setLocal((){
                expirySplits.add({
                  'expiry_date':picked.toIso8601String().substring(0,10),
                  'quantity':splitQty,
                  'unit_name':selectedUnit['unit_name'],
                  'factor_to_base':splitFactor,
                });
                expiryQty.text='1';
              });
            },icon:const Icon(Icons.event),label:Text(tr3('إضافة صلاحية','Add expiry','Ajouter date')) ),
          ]),
          if(expirySplits.isNotEmpty) ...[
            const SizedBox(height:6),
            Align(alignment:AlignmentDirectional.centerStart,child:Text(tr3('توزيع الكمية حسب الصلاحية','Quantity by expiry date','Quantité par date d’expiration'),style:const TextStyle(fontWeight:FontWeight.w600))),
            ...expirySplits.asMap().entries.map((entry)=>ListTile(
              dense:true,contentPadding:EdgeInsets.zero,
              title:Text('${entry.value['expiry_date']}'),
              subtitle:Text('${entry.value['quantity']} × ${entry.value['unit_name']}'),
              trailing:IconButton(icon:const Icon(Icons.close),onPressed:()=>setLocal(()=>expirySplits.removeAt(entry.key))),
            )),
            Text(tr3('يجب أن يساوي مجموع كميات الصلاحية كمية السطر.','Expiry quantities must equal the line quantity.','La somme des quantités doit égaler la quantité de la ligne.'),
              style:Theme.of(ctx).textTheme.bodySmall),
          ],
        ],
        const SizedBox(height:8),
        TextField(controller:price,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:receiving?tr3('سعر الشراء للوحدة','Purchase price per unit','Prix d’achat par unité'):tr3('سعر الصرف للوحدة','Issue price per unit','Prix de sortie par unité'))),
        const SizedBox(height:12),
        FilledButton.icon(onPressed:(){
          if(productId==null||unitId==null)return;
          final product=productRows.firstWhere((p)=>p['id']==productId);
          final unit=units.firstWhere((u)=>u['id']==unitId);
          final q=double.tryParse(quantity.text.replaceAll(',','.'))??0;
          if(q<=0)return;
          final enteredPrice=double.tryParse(price.text.replaceAll(',','.'));
          if(receiving&&(enteredPrice==null||!enteredPrice.isFinite||enteredPrice<=0)){
            message(tr3('سعر الشراء إلزامي ويجب أن يكون أكبر من صفر','Purchase price is required and must be greater than zero','Le prix d’achat est obligatoire et doit être supérieur à zéro'));return;
          }
          final lineFactor=(unit['factor_to_base'] as num).toDouble();
          if(receiving&&expirySplits.isNotEmpty){
            final splitBase=expirySplits.fold<double>(0,(sum,s)=>
              sum+(s['quantity'] as num).toDouble()*(s['factor_to_base'] as num).toDouble());
            if((splitBase-q*lineFactor).abs()>0.000001){
              message(tr3('مجموع كميات الصلاحية لا يساوي كمية السطر','Expiry quantities do not equal line quantity','La somme des quantités ne correspond pas à la ligne'));
              return;
            }
          }
          basket.add({
            'product_id':productId,'product_name':product['name'],
            'unit_name':unit['unit_name'],'factor_to_base':lineFactor,
            'expiry_splits':receiving?expirySplits.map((s)=>Map<String,Object?>.from(s)).toList():null,
            'quantity':q,'unit_price_minor':moneyToMinor(double.tryParse(price.text.replaceAll(',','.'))??0),
          });
          quantity.clear();
          expirySplits.clear(); expiryQty.text='1';
          setLocal((){});
        },icon:const Icon(Icons.add_shopping_cart),label:Text(t('addCart'))),
        const Divider(height:22),
        Align(alignment:AlignmentDirectional.centerStart,child:Text('${t('cart')} (${basket.length})',style:const TextStyle(fontWeight:FontWeight.bold))),
        ...basket.map((line)=>ListTile(
          dense:true,contentPadding:EdgeInsets.zero,
          title:Text('${line['product_name']}'),
          subtitle:Text('${line['quantity']} × ${line['unit_name']}'),
          trailing:IconButton(icon:const Icon(Icons.close),onPressed:()=>setLocal(()=>basket.remove(line))),
        )),
      ]))),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx),child:Text(t('cancel'))),
        FilledButton(onPressed:basket.isEmpty?null:() async {
          try {
            final party=partyRows.firstWhere((p)=>p['id']==partyId);
            final id=await db.createDocument(
              kind:receiving?'receipt':'issue',
              partyType:receiving?'supplier':'customer',
              partyId:partyId!,partyName:party['name'] as String,createdBy:1,
              stockLocationId:receiving?stockLocationId:null,
              lines:basket.map((e)=>Map<String,Object?>.from(e)).toList(),
            );
            await db.submitDocument(documentId:id,userId:1);
            if(ctx.mounted) Navigator.pop(ctx);
            await refresh(); message(t('sent'));
          } catch(e) { message(e.toString()); }
        },child:Text(t('submit'))),
      ],
    )));
  }



  Future<void> showProductApprovals() async {
    await refresh();
    if (!mounted) return;
    var rows = List<Map<String,Object?>>.from(pendingProducts);
    await showModalBottomSheet<void>(
      context:context,
      isScrollControlled:true,
      builder:(ctx)=>StatefulBuilder(builder:(ctx,setSheet)=>Directionality(
        textDirection:rtl?ui.TextDirection.rtl:ui.TextDirection.ltr,
        child:SafeArea(child:Padding(
          padding:const EdgeInsets.all(16),
          child:SizedBox(
            height:MediaQuery.of(ctx).size.height*.78,
            child:Column(children:[
              Text(tr3('مراجعة واعتماد المنتجات','Review and approve products','Vérifier et approuver les produits'),
                style:Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height:8),
              Text(tr3('لن يصبح المنتج متاحاً للتوريد أو الصرف أو البيع حتى تتم مراجعة بياناته واعتمادها.',
                'Products stay unavailable for receiving, issuing, and sales until their details are reviewed and approved.',
                'Les produits restent indisponibles à la réception, à la sortie et à la vente jusqu’à leur vérification et approbation.')),
              const SizedBox(height:8),
              Expanded(child:rows.isEmpty
                ? Center(child:Text(tr3('لا توجد منتجات بانتظار المراجعة','No products awaiting review','Aucun produit en attente de vérification')))
                : ListView.builder(
                    itemCount:rows.length,
                    itemBuilder:(ctx,index){
                      final product=rows[index];
                      return Card(child:ListTile(
                        leading:const Icon(Icons.fact_check_outlined),
                        title:Text('${product['name']}'),
                        subtitle:Text([
                          product['category']?.toString()??'',
                          product['code']?.toString()??'',
                          '${product['base_unit_name']} · ${product['tracking_mode']}',
                        ].where((v)=>v.trim().isNotEmpty).join(' • ')),
                        trailing:const Icon(Icons.chevron_right),
                        onTap:() async {
                          await _reviewPendingProduct(product);
                          await refresh();
                          setSheet(()=>rows=List<Map<String,Object?>>.from(pendingProducts));
                        },
                      ));
                    },
                  )),
            ]),
          ),
        )),
      )),
    );
  }

  Future<void> _reviewPendingProduct(Map<String,Object?> product) async {
    final productId=product['id'] as int;
    final units=await db.listUnits(productId);
    if(!mounted)return;
    final action=await showDialog<String>(
      context:context,
      builder:(ctx)=>AlertDialog(
        title:Text(tr3('مراجعة بيانات المنتج','Review product details','Vérifier les détails du produit')),
        content:SizedBox(
          width:560,
          height:480,
          child:ListView(children:[
            ListTile(title:Text(tr3('اسم المنتج','Product name','Nom du produit')),subtitle:Text('${product['name']}')),
            ListTile(title:Text(tr3('التصنيف','Category','Catégorie')),subtitle:Text('${product['category']??'—'}')),
            ListTile(title:Text(tr3('الباركود / الرمز','Barcode / code','Code-barres / référence')),subtitle:Text('${product['code']??'—'}')),
            ListTile(title:Text(tr3('الأسماء البديلة','Alternative names','Noms alternatifs')),subtitle:Text('${product['search_aliases']??'—'}')),
            ListTile(title:Text(tr3('وحدة الأساس','Base unit','Unité de base')),subtitle:Text('${product['base_unit_name']}')),
            ListTile(title:Text(tr3('طريقة التتبع','Tracking mode','Mode de suivi')),subtitle:Text('${product['tracking_mode']}')),
            ListTile(title:Text(tr3('سعر الشراء المسجل','Recorded purchase price','Prix d’achat enregistré')),
              subtitle:Text('${(((product['purchase_price_minor'] as num?)??0)/1000).toStringAsFixed(minorDigits)} $currencyCode')),
            ListTile(title:Text(tr3('سعر الصرف المسجل','Recorded issue price','Prix de sortie enregistré')),
              subtitle:Text('${(((product['issue_price_minor'] as num?)??0)/1000).toStringAsFixed(minorDigits)} $currencyCode')),
            ListTile(title:Text(tr3('تاريخ الإضافة','Date added','Date d’ajout')),subtitle:Text('${product['created_at']??'—'}')),
            if(product['approval_status']=='rejected')
              ListTile(
                leading:const Icon(Icons.warning_amber,color:Colors.red),
                title:Text(tr3('سبب الرفض','Rejection reason','Motif du refus')),
                subtitle:Text('${product['rejection_reason']??'—'}'),
              ),
            const Divider(),
            Text(tr3('وحدات القياس والتحويل والأسعار','Units, conversions and prices','Unités, conversions et prix'),
              style:Theme.of(ctx).textTheme.titleMedium),
            if(units.isEmpty) Text(tr3('لا توجد وحدات معرفة','No units defined','Aucune unité définie')),
            ...units.map((unit)=>ListTile(
              dense:true,
              title:Text('${unit['unit_name']}'),
              subtitle:Text('${tr3('معامل التحويل','Conversion factor','Facteur de conversion')}: ${unit['factor_to_base']} • ${tr3('سعر البيع','Sale price','Prix de vente')}: ${(((unit['sale_price_minor'] as num?)??0)/1000).toStringAsFixed(minorDigits)} $currencyCode'),
              trailing:(unit['is_purchase_unit']==1)?const Icon(Icons.local_shipping_outlined):null,
            )),
          ]),
        ),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,'cancel'),child:Text(t('cancel'))),
          TextButton(
            onPressed:()=>Navigator.pop(ctx,'edit'),
            child:Text(tr3('تعديل البيانات وإعادة الإرسال','Edit and resubmit','Modifier et soumettre à nouveau'))),
          if(product['approval_status']=='pending')
            TextButton(
              onPressed:()=>Navigator.pop(ctx,'reject'),
              child:Text(tr3('رفض مع ذكر السبب','Reject with reason','Refuser avec motif'),
                style:const TextStyle(color:Colors.red))),
          if(product['approval_status']=='pending')
            FilledButton.icon(
              onPressed:()=>Navigator.pop(ctx,'approve'),
              icon:const Icon(Icons.check_circle_outline),
              label:Text(tr3('اعتماد المنتج','Approve product','Approuver le produit')),
            ),
        ],
      ),
    );
    if(action=='edit'){
      await editProduct(product);
      return;
    }
    if(action=='approve'){
      try{
        await db.approveProduct(
          productId:productId,
          approverId:(widget.currentUser['id'] as num?)?.toInt()??1,
        );
        message(tr3('تم اعتماد المنتج وأصبح متاحاً للاستخدام.',
          'Product approved and now available.',
          'Produit approuvé et désormais disponible.'));
      }catch(e){message(e.toString());}
    }else if(action=='reject'){
      final reason=TextEditingController();
      final rejection=await showDialog<String>(
        context:context,
        builder:(ctx)=>AlertDialog(
          title:Text(tr3('سبب رفض المنتج','Reason for rejection','Motif du refus')),
          content:TextField(controller:reason,maxLines:3,
            decoration:InputDecoration(hintText:tr3('اكتب البيانات المطلوب تصحيحها','Describe what must be corrected','Décrivez les corrections nécessaires'))),
          actions:[
            TextButton(onPressed:()=>Navigator.pop(ctx,null),child:Text(t('cancel'))),
            FilledButton(onPressed:()=>Navigator.pop(ctx,reason.text.trim()),child:Text(tr3('تأكيد الرفض','Confirm rejection','Confirmer le refus'))),
          ],
        ),
      );
      if(rejection!=null&&rejection.trim().isNotEmpty){
        try{
          await db.rejectProduct(
            productId:productId,
            approverId:(widget.currentUser['id'] as num?)?.toInt()??1,
            reason:rejection,
          );
          message(tr3('تم رفض المنتج وحفظ سبب الرفض.','Product rejected; reason saved.','Produit refusé ; motif enregistré.'));
        }catch(e){message(e.toString());}
      }else if(rejection!=null){
        message(tr3('يجب كتابة سبب الرفض.','A rejection reason is required.','Un motif de refus est obligatoire.'));
      }
    }
  }

  Future<void> showProductHistory(Map<String,Object?> product) async {
    final productId=product['id'] as int;
    final batches=await db.productBatchBalances(productId);
    final movements=await db.productMovementHistory(productId);
    if(!mounted)return;
    await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
      title:Text('${tr3('كشف حركة وصلاحية','Stock and expiry history','Historique du stock et des dates')} — ${product['name']}'),
      content:SizedBox(width:520,height:520,child:ListView(
        children:[
          Text(tr3('الكميات حسب تاريخ الصلاحية','Quantities by expiry date','Quantités par date d’expiration'),
            style:Theme.of(ctx).textTheme.titleMedium),
          const SizedBox(height:8),
          if(batches.isEmpty) Text(tr3('لا توجد دفعات استلام معتمدة','No approved receipt batches','Aucun lot de réception approuvé')),
          ...batches.map((b){
            final received=(b['received_quantity'] as num).toDouble();
            final remaining=(b['remaining_quantity_base'] as num).toDouble();
            final receivedBase=(b['received_quantity_base'] as num).toDouble();
            final issued=receivedBase-remaining;
            final factor=(b['factor_to_base_snapshot'] as num).toDouble();
            final remainingInReceiptUnit=factor==0?0:remaining/factor;
            final issuedInReceiptUnit=factor==0?0:issued/factor;
            final expiry=b['expiry_date']?.toString()??tr3('غير محدد','Not recorded','Non renseignée');
            return Card(child:ListTile(
              title:Text('${tr3('الصلاحية','Expiry','Expiration')}: $expiry'),
              subtitle:Text('${tr3('المستلم','Received','Reçu')}: $received ${b['unit_name_snapshot']}  •  ${tr3('المصروف','Issued','Sorti')}: ${issuedInReceiptUnit.toStringAsFixed(3)} ${b['unit_name_snapshot']}  •  ${tr3('المتبقي','Remaining','Restant')}: ${remainingInReceiptUnit.toStringAsFixed(3)} ${b['unit_name_snapshot']}'),
              trailing:Text('${remaining.toStringAsFixed(2)} ${product['base_unit_name']}'),
            ));
          }),
          const Divider(height:24),
          Text(tr3('سجل الحركات','Movement ledger','Journal des mouvements'),style:Theme.of(ctx).textTheme.titleMedium),
          const SizedBox(height:8),
          if(movements.isEmpty) Text(tr3('لا توجد حركات بعد','No movements yet','Aucun mouvement')),
          ...movements.map((m){
            final incoming=m['direction']=='IN';
            final allocated=(m['allocated_quantity'] as num?)?.toDouble();
            final unit=m['allocated_unit']??m['unit_name_snapshot'];
            final qty=allocated??(m['entered_quantity'] as num).toDouble();
            return ListTile(
              dense:true,
              leading:Icon(incoming?Icons.south_west:Icons.north_east,
                color:incoming?Colors.green:Colors.deepOrange),
              title:Text('${incoming?tr3('استلام','Receipt','Réception'):tr3('صرف','Issue','Sortie')} • ${m['document_no']}'),
              subtitle:Text('${m['created_at']}\n$qty $unit • ${tr3('الصلاحية','Expiry','Expiration')}: ${m['expiry_date']??'—'}'),
              trailing:Text('${(m['allocated_base_quantity'] as num?)?.toStringAsFixed(2)??(m['quantity_base'] as num).toStringAsFixed(2)} ${product['base_unit_name']}'),
            );
          }),
        ],
      )),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:Text(t('cancel')))],
    ));
  }


  Future<void> editProduct(Map<String,Object?> product) async {
    final name=TextEditingController(text:'${product['name']}');
    final category=TextEditingController(text:'${product['category']??''}');
    final barcode=TextEditingController(text:'${product['code']??''}');
    final aliases=TextEditingController(text:'${product['search_aliases']??''}'.replaceAll(' | ', ', '));
    final purchase=TextEditingController(text:'${(((product['purchase_price_minor'] as num?) ?? 0) / 1000).toStringAsFixed(minorDigits)}');
    final issue=TextEditingController(text:'${(((product['issue_price_minor'] as num?) ?? 0) / 1000).toStringAsFixed(minorDigits)}');
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(tr3('تعديل المنتج','Edit product','Modifier le produit')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:name,decoration:InputDecoration(labelText:t('name'))),
        const SizedBox(height:8),
        TextField(controller:category,decoration:InputDecoration(labelText:tr3('التصنيف','Category','Catégorie'))),
        const SizedBox(height:8),
        TextField(controller:barcode,decoration:InputDecoration(labelText:tr3('الباركود / رمز الصنف','Barcode / Product code','Code-barres / Référence'))),
        const SizedBox(height:8),
        TextField(controller:aliases,maxLines:2,decoration:InputDecoration(
          labelText:tr3('أسماء بديلة للصنف','Alternative product names','Noms alternatifs'),
          hintText:tr3('افصل بينها بفاصلة','Separate with commas','Séparez par des virgules'))),
        const SizedBox(height:8),
        TextField(controller:purchase,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr3('سعر الشراء','Purchase price','Prix d’achat'))),
        const SizedBox(height:8),
        TextField(controller:issue,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr3('سعر الصرف','Issue price','Prix de sortie'))),
      ]),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(t('cancel'))),
        FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(t('save'))),
      ]));
    if(ok==true){
      try{
        await db.updateProduct(productId:product['id'] as int,name:name.text,
          purchasePriceMinor:moneyToMinor(double.tryParse(purchase.text)??0),
          issuePriceMinor:moneyToMinor(double.tryParse(issue.text)??0),
          category:category.text.trim(),
          code:barcode.text.trim().isEmpty?null:barcode.text.trim(),
          aliases:aliases.text.split(RegExp(r'[,،;\n]+')).map((v)=>v.trim()).where((v)=>v.isNotEmpty).toSet().toList());
        await refresh();
        message(tr3('تم حفظ التعديلات وإرسال المنتج للمراجعة من جديد.',
          'Changes saved; the product was sent for approval again.',
          'Modifications enregistrées ; le produit est soumis à nouveau à approbation.'));
      }catch(e){message(e.toString());}
    }
  }

  Future<void> manageParties() async {
    String kind='suppliers';
    List<Map<String,Object?>> rows=await db.listParties(kind);
    await showModalBottomSheet<void>(
      context:context,isScrollControlled:true,
      builder:(ctx)=>StatefulBuilder(builder:(ctx,setSheet)=>Directionality(
        textDirection:rtl?ui.TextDirection.rtl:ui.TextDirection.ltr,
        child:SafeArea(child:Padding(padding:const EdgeInsets.all(16),child:SizedBox(
          height:MediaQuery.of(ctx).size.height*.7,
          child:Column(children:[
            Text(tr3('إدارة الموردين والعملاء','Manage suppliers and customers','Gérer les fournisseurs et les clients'),
              style:Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height:12),
            SegmentedButton<String>(
              segments:[
                ButtonSegment(value:'suppliers',label:Text(t('supplier'))),
                ButtonSegment(value:'customers',label:Text(t('customer'))),
              ],
              selected:{kind},
              onSelectionChanged:(v) async {
                final k=v.first;
                final r=await db.listParties(k);
                setSheet(() { kind=k; rows=r; });
              },
            ),
            const SizedBox(height:8),
            Row(children:[
              Expanded(child:OutlinedButton.icon(
                onPressed:() async {
                  await importMasterData(kind);
                  final refreshed=await db.listParties(kind);
                  setSheet(()=>rows=refreshed);
                },
                icon:const Icon(Icons.file_upload_outlined),
                label:Text(tr3('استيراد','Import','Importer')),
              )),
              const SizedBox(width:8),
              PopupMenuButton<String>(
                tooltip:tr3('تصدير البيانات','Export data','Exporter les données'),
                onSelected:(v)=>exportMasterData(kind,csv:v=='csv'),
                itemBuilder:(_)=>[
                  PopupMenuItem(value:'xlsx',child:Text(tr3('تصدير Excel','Export Excel','Exporter Excel'))),
                  PopupMenuItem(value:'csv',child:Text(tr3('تصدير CSV','Export CSV','Exporter CSV'))),
                ],
                icon:const Icon(Icons.file_download_outlined),
              ),
            ]),
            const SizedBox(height:8),
            Expanded(child:rows.isEmpty?Center(child:Text(tr3('لا توجد بيانات','No records','Aucune donnée'))):ListView(
              children:rows.map((p)=>ListTile(
                leading:const Icon(Icons.person_outline),
                title:Text('${p['name']}'),
                subtitle:Text([p['phone'],p['address']].where((v)=>v!=null&&v.toString().trim().isNotEmpty).join(' · ')),
                trailing:PopupMenuButton<String>(
                  onSelected:(action) async {
                    if(action=='edit'){await editParty(kind,p);final refreshed=await db.listParties(kind);setSheet(()=>rows=refreshed);}
                    if(action=='archive'){
                      final ok=await showDialog<bool>(context:ctx,builder:(d)=>AlertDialog(
                        title:Text(tr3('إيقاف هذا السجل؟','Archive this record?','Archiver cet enregistrement ?')),
                        content:Text(tr3('سيختفي من قوائم الاختيار مع بقاء الفواتير السابقة.','It will be hidden from selectors while historical documents remain.','Il sera masqué des listes, sans supprimer l’historique.')),
                        actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:Text(t('cancel'))),FilledButton(onPressed:()=>Navigator.pop(d,true),child:Text(t('confirm')))]));
                      if(ok==true){await db.archiveParty(table:kind,id:p['id'] as int); final r=await db.listParties(kind);setSheet(()=>rows=r);}
                    }
                  },
                  itemBuilder:(_)=>[
                    PopupMenuItem(value:'edit',child:Text(tr3('تعديل الاسم','Edit name','Modifier le nom'))),
                    PopupMenuItem(value:'archive',child:Text(tr3('حذف / إيقاف','Archive','Archiver'))),
                  ],
                ),
              )).toList())),
            FilledButton.icon(
              onPressed:() async {
                final name=TextEditingController();
                final phone=TextEditingController();
                final address=TextEditingController();
                final notes=TextEditingController();
                final ok=await showDialog<bool>(context:ctx,builder:(d)=>AlertDialog(
                  title:Text(kind=='suppliers'?t('supplier'):t('customer')),
                  content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
                    TextField(controller:name,decoration:InputDecoration(labelText:kind=='suppliers'?tr3('اسم المورد / اسم المؤسسة','Supplier / company name','Fournisseur / nom de l’entreprise'):tr3('اسم العميل الكامل','Customer full name','Nom complet du client'))),
                    const SizedBox(height:8),
                    TextField(controller:phone,keyboardType:TextInputType.phone,decoration:InputDecoration(labelText:tr3('رقم الهاتف','Phone number','Numéro de téléphone'))),
                    const SizedBox(height:8),
                    TextField(controller:address,maxLines:2,decoration:InputDecoration(labelText:tr3('العنوان','Address','Adresse'))),
                    const SizedBox(height:8),
                    TextField(controller:notes,maxLines:2,decoration:InputDecoration(labelText:tr3('ملاحظات (اختياري)','Notes (optional)','Notes (facultatif)'))),
                  ])),
                  actions:[
                    TextButton(onPressed:()=>Navigator.pop(d,false),child:Text(t('cancel'))),
                    FilledButton(onPressed:()=>Navigator.pop(d,true),child:Text(t('save'))),
                  ]));
                if(ok==true&&name.text.trim().isNotEmpty){
                  await db.saveParty(supplier:kind=='suppliers',name:name.text,phone:phone.text,address:address.text,notes:notes.text);
                  final r=await db.listParties(kind);
                  setSheet(() { rows=r; });
                }
              },
              icon:const Icon(Icons.add),label:Text(lang=='ar'?'إضافة':'Add')),
          ]),
        ))),
      )),
    );
  }


  Future<void> importMasterData(String kind) async {
    try {
      final picked=await MasterDataTransfer.pickImportFile();
      if(picked==null)return;
      final rows=MasterDataTransfer.readRows(picked.bytes,picked.name);
      if(rows.isEmpty){message(tr3('الملف لا يحتوي على سجلات','The file contains no records','Le fichier ne contient aucun enregistrement'));return;}
      final preview=await showDialog<bool>(context:context,builder:(d)=>AlertDialog(
        title:Text(tr3('معاينة الاستيراد','Import preview','Aperçu de l’importation')),
        content:SizedBox(width:420,height:260,child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(tr3('عدد السجلات: '+rows.length.toString(),'Records: '+rows.length.toString(),'Enregistrements : '+rows.length.toString())),
          const SizedBox(height:8),
          Text(tr3('سيتم تحديث السجلات المطابقة وإضافة السجلات الجديدة. لن تتغير أرصدة الحسابات أو حركات المخزون.','Matching records will be updated and new records added. Account balances and stock movements will not change.','Les enregistrements correspondants seront mis à jour et les soldes et mouvements de stock resteront inchangés.'),style:Theme.of(d).textTheme.bodySmall),
          const Divider(),
          Expanded(child:ListView.builder(itemCount:rows.length<8?rows.length:8,itemBuilder:(_,i)=>ListTile(dense:true,leading:Text((i+1).toString()),title:Text(rows[i]['name']??rows[i]['code']??'—',maxLines:1,overflow:TextOverflow.ellipsis),subtitle:Text(rows[i]['phone']??rows[i]['base_unit_name']??'')))),
        ])),
        actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:Text(t('cancel'))),FilledButton(onPressed:()=>Navigator.pop(d,true),child:Text(tr3('اعتماد الاستيراد','Import','Importer')))],
      ));
      if(preview!=true)return;
      final result=kind=='products'?await db.importProducts(rows):await db.importParties(table:kind,rows:rows);
      if(kind=='products')await refresh();
      final inserted=result['inserted']??0,updated=result['updated']??0,skipped=result['skipped']??0;
      final errors=(result['errors'] as List?)??[];
      message(tr3('اكتمل الاستيراد: أضيف '+inserted.toString()+'، حُدّث '+updated.toString()+'، تم تخطي '+skipped.toString(),'Import complete: '+inserted.toString()+' added, '+updated.toString()+' updated, '+skipped.toString()+' skipped','Importation terminée : '+inserted.toString()+' ajoutés, '+updated.toString()+' mis à jour, '+skipped.toString()+' ignorés'));
      if(errors.isNotEmpty&&mounted){
        await showDialog<void>(context:context,builder:(d)=>AlertDialog(
          title:Text(tr3('ملاحظات الاستيراد','Import notes','Notes d’importation')),
          content:SizedBox(width:420,height:260,child:ListView(children:errors.take(40).map((e)=>Text(e.toString())).toList())),
          actions:[TextButton(onPressed:()=>Navigator.pop(d),child:Text(t('confirm')))],
        ));
      }
    }catch(e){message(tr3('تعذر استيراد الملف: '+e.toString(),'Could not import file: '+e.toString(),'Impossible d’importer le fichier : '+e.toString()));}
  }

  Future<void> exportMasterData(String kind,{bool csv=false}) async {
    try{
      final headers=<String>[];
      final rows=<Map<String,String>>[];
      if(kind=='suppliers'||kind=='customers'){
        headers.addAll(['name','phone','address','notes']);
        final records=await db.listParties(kind);
        for(final r in records){rows.add({'name':(r['name']??'').toString(),'phone':(r['phone']??'').toString(),'address':(r['address']??'').toString(),'notes':(r['notes']??'').toString()});}
      }else{
        headers.addAll(['code','name','category','base_unit_name','tracking_mode','base_sale_price','supply_sale_price','unit_definitions']);
        final records=await db.listProducts();
        for(final p in records){
          final units=await db.listUnits(p['id'] as int);
          final baseName=p['base_unit_name'].toString();
          final base=units.where((u)=>u['unit_name']==baseName).toList();
          final purchase=units.where((u)=>(u['is_purchase_unit'] as num? ?? 0)==1).toList();
          final nested=units.where((u)=>u['unit_name']!=baseName).toList()..sort((a,b)=>(b['factor_to_base'] as num).compareTo(a['factor_to_base'] as num));
          final definitions=<String>[];
          for(var i=0;i<nested.length;i++){
            final current=(nested[i]['factor_to_base'] as num).toDouble();
            final next=i+1<nested.length?(nested[i+1]['factor_to_base'] as num).toDouble():1.0;
            definitions.add(nested[i]['unit_name'].toString()+'='+(current/next).toString());
          }
          rows.add({'code':(p['code']??'').toString(),'name':(p['name']??'').toString(),'category':(p['category']??'').toString(),'base_unit_name':baseName,'tracking_mode':(p['tracking_mode']??'count').toString(),'base_sale_price':base.isEmpty?'0':(((base.first['sale_price_minor'] as num?)??0)/1000).toStringAsFixed(minorDigits),'supply_sale_price':purchase.isEmpty?'0':(((purchase.first['sale_price_minor'] as num?)??0)/1000).toStringAsFixed(minorDigits),'unit_definitions':definitions.join(',')});
        }
      }
      final bytes=MasterDataTransfer.encodeRows(headers,rows,csv:csv);
      final ext=csv?'csv':'xlsx';
      await MasterDataTransfer.shareExport(bytes:bytes,filename:'naeemsoft-'+kind+'.'+ext,csv:csv);
    }catch(e){message(tr3('تعذر تصدير البيانات: '+e.toString(),'Could not export data: '+e.toString(),'Impossible d’exporter les données : '+e.toString()));}
  }

  Future<void> showDeliveries() async {
    final docs=await db.awaitingDeliveryDocuments();
    if(!mounted)return;
    await showModalBottomSheet<void>(
      context:context,isScrollControlled:true,
      builder:(ctx)=>Directionality(textDirection:rtl?ui.TextDirection.rtl:ui.TextDirection.ltr,
        child:SafeArea(child:Padding(padding:const EdgeInsets.all(16),child:SizedBox(
          height:MediaQuery.of(ctx).size.height*.65,
          child:Column(children:[
            Text(tr3('طلبات صرف معتمدة بانتظار التسليم','Approved issues awaiting delivery','Sorties approuvées en attente de livraison'),
              style:Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height:12),
            Expanded(child:docs.isEmpty
              ?Center(child:Text(tr3('لا توجد تسليمات معلقة','No pending deliveries','Aucune livraison en attente')))
              :ListView.builder(itemCount:docs.length,itemBuilder:(ctx,i){
                final doc=docs[i];
                return Card(child:ListTile(
                  title:Text('${doc['document_no']} · ${doc['party_name_snapshot']}'),
                  subtitle:Text(tr3('معتمد — لم يؤكد التسليم','Approved — delivery not confirmed','Approuvé — livraison non confirmée')),
                  trailing:FilledButton.tonal(
                    onPressed:() async {
                      final recipient=TextEditingController(text:'${doc['party_name_snapshot']}');
                      final note=TextEditingController();
                      final ok=await showDialog<bool>(context:ctx,builder:(d)=>AlertDialog(
                        title:Text(tr3('تأكيد التسليم الفعلي','Confirm physical delivery','Confirmer la livraison physique')),
                        content:Column(mainAxisSize:MainAxisSize.min,children:[
                          TextField(controller:recipient,decoration:InputDecoration(labelText:tr3('اسم المستلم','Recipient name','Nom du destinataire'))),
                          const SizedBox(height:8),
                          TextField(controller:note,decoration:InputDecoration(labelText:tr3('ملاحظة / إثبات التوقيع','Delivery note / signature record','Note de livraison / preuve de signature'))),
                        ]),
                        actions:[
                          TextButton(onPressed:()=>Navigator.pop(d,false),child:Text(t('cancel'))),
                          FilledButton(onPressed:()=>Navigator.pop(d,true),child:Text(t('confirm'))),
                        ]));
                      if(ok==true&&recipient.text.trim().isNotEmpty){
                        await db.confirmDelivery(documentId:doc['id'] as int,userId:1,
                          recipientName:recipient.text.trim(),signatureNote:note.text.trim());
                        await refresh();
                        if(ctx.mounted)Navigator.pop(ctx);
                        message(tr3('تم تسجيل التسليم','Delivery recorded','Livraison enregistrée'));
                      }
                    },
                    child:Text(tr3('تأكيد التسليم','Confirm delivery','Confirmer la livraison')),
                  ),
                ));
              })),
          ]),
        )))),
    );
  }


  Future<void> showApprovals() async {
    await refresh();
    if(!mounted)return;
    var sheetPending=List<Map<String,Object?>>.from(pending);
    final selectedReceipts=<int>{};
    await showModalBottomSheet<void>(
      context:context,isScrollControlled:true,
      builder:(ctx)=>StatefulBuilder(builder:(ctx,setSheet){
        return Directionality(textDirection:rtl?ui.TextDirection.rtl:ui.TextDirection.ltr,
          child:SafeArea(child:Padding(padding:const EdgeInsets.all(16),child:SizedBox(
            height:MediaQuery.of(ctx).size.height*.78,
            child:Column(children:[
              Text(t('approvals'),style:Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height:8),
              if(sheetPending.any((d)=>d['kind']=='receipt'))
                Row(children:[
                  Expanded(child:Text(tr3('حدد عدة فواتير استلام ثم اعتمدها دفعة واحدة','Select multiple receipt invoices and approve them together','Sélectionnez plusieurs réceptions pour les approuver ensemble'))),
                  FilledButton.icon(
                    onPressed:selectedReceipts.isEmpty?null:() async {
                      final result=await db.approvePendingReceiptDocuments(
                        documentIds:selectedReceipts.toList(),
                        approverId:(widget.currentUser['id'] as num?)?.toInt()??1,
                      );
                      final success=result.values.where((v)=>v==null).length;
                      final failed=result.values.where((v)=>v!=null).length;
                      await refresh();
                      setSheet((){
                        sheetPending=List<Map<String,Object?>>.from(pending);
                        selectedReceipts.clear();
                      });
                      message(tr3('تم اعتماد $success فاتورة، وتعذر اعتماد $failed','Approved $success invoices; $failed failed',' $success factures approuvées ; $failed échecs'));
                    },
                    icon:const Icon(Icons.done_all),
                    label:Text(tr3('اعتماد المحدد','Approve selected','Approuver la sélection')),
                  ),
                ]),
              if(sheetPending.any((d)=>d['kind']=='receipt'))
                Align(alignment:AlignmentDirectional.centerStart,child:TextButton(
                  onPressed:(){
                    setSheet((){
                      final ids=sheetPending.where((d)=>d['kind']=='receipt').map((d)=>d['id'] as int);
                      if(selectedReceipts.length==ids.length){selectedReceipts.clear();}else{selectedReceipts.addAll(ids);}
                    });
                  },
                  child:Text(tr3('تحديد / إلغاء تحديد فواتير الاستلام','Select / clear receipt invoices','Sélectionner / désélectionner les réceptions')),
                )),
              Expanded(child:sheetPending.isEmpty?Center(child:Text(t('noPending'))):ListView.builder(
                itemCount:sheetPending.length,
                itemBuilder:(ctx,i){
                  final doc=sheetPending[i];
                  final isReceipt=doc['kind']=='receipt';
                  final id=doc['id'] as int;
                  return Card(child:ListTile(
                    leading:isReceipt?Checkbox(
                      value:selectedReceipts.contains(id),
                      onChanged:(v)=>setSheet(()=>v==true?selectedReceipts.add(id):selectedReceipts.remove(id)),
                    ):const Icon(Icons.description_outlined),
                    title:Text('${doc['document_no']} · ${doc['party_name_snapshot']}'),
                    subtitle:Text(doc['document_type']=='sale'?tr3('مبيعات','Sales','Ventes'):isReceipt?t('receipt')
                      :doc['kind']=='issue'?t('issue')
                      :doc['kind']=='return_in'?tr3('مرتجع عميل','Customer return','Retour client')
                      :tr3('مرتجع مورد','Supplier return','Retour fournisseur')),
                    trailing:Wrap(spacing:4,children:[
                      IconButton(tooltip:t('approve'),icon:const Icon(Icons.check_circle,color:Colors.green),onPressed:() async {
                        try {
                          await db.approveDocument(documentId:id,approverId:(widget.currentUser['id'] as num?)?.toInt()??1);
                          await refresh();
                          setSheet(()=>sheetPending=List<Map<String,Object?>>.from(pending));
                          message(t('approved'));
                        } catch(e){message(e.toString());}
                      }),
                      IconButton(tooltip:t('reject'),icon:const Icon(Icons.cancel,color:Colors.red),onPressed:() async {
                        final reason=TextEditingController();
                        final ok=await showDialog<bool>(context:ctx,builder:(d)=>AlertDialog(
                          title:Text(t('rejection')),content:TextField(controller:reason),
                          actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:Text(t('cancel'))),FilledButton(onPressed:()=>Navigator.pop(d,true),child:Text(t('confirm')))]));
                        if(ok==true&&reason.text.trim().isNotEmpty){
                          await db.rejectDocument(documentId:id,userId:(widget.currentUser['id'] as num?)?.toInt()??1,reason:reason.text);
                          await refresh();
                          setSheet(()=>sheetPending=List<Map<String,Object?>>.from(pending));
                        }
                        reason.dispose();
                      }),
                    ]),
                  ));
                })),
            ]),
          ))));
      }),
    );
  }

  Future<void> editParty(String table, Map<String,Object?> party) async {
    final name=TextEditingController(text:'${party['name']}');
    final phone=TextEditingController(text:'${party['phone']??''}');
    final address=TextEditingController(text:'${party['address']??''}');
    final notes=TextEditingController(text:'${party['notes']??''}');
    final ok=await showDialog<bool>(context:context,builder:(d)=>AlertDialog(
      title:Text(tr3('تعديل البيانات','Edit details','Modifier les informations')),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:name,decoration:InputDecoration(labelText:table=='suppliers'?tr3('اسم المورد / اسم المؤسسة','Supplier / company name','Fournisseur / nom de l’entreprise'):tr3('اسم العميل الكامل','Customer full name','Nom complet du client'))),
        const SizedBox(height:8),
        TextField(controller:phone,keyboardType:TextInputType.phone,decoration:InputDecoration(labelText:tr3('رقم الهاتف','Phone number','Numéro de téléphone'))),
        const SizedBox(height:8),
        TextField(controller:address,maxLines:2,decoration:InputDecoration(labelText:tr3('العنوان','Address','Adresse'))),
        const SizedBox(height:8),
        TextField(controller:notes,maxLines:2,decoration:InputDecoration(labelText:tr3('ملاحظات (اختياري)','Notes (optional)','Notes (facultatif)'))),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:Text(t('cancel'))),FilledButton(onPressed:()=>Navigator.pop(d,true),child:Text(t('save')))],
    ));
    if(ok==true){
      await db.updateParty(table:table,id:party['id'] as int,name:name.text,phone:phone.text,address:address.text,notes:notes.text);
      message(tr3('تم تحديث البيانات','Details updated','Informations mises à jour'));
    }
  }

  String money(Object? minor) {
    final value = (((minor as num?)?.toDouble() ?? 0) / 1000).toStringAsFixed(minorDigits);
    return currencyCode.isEmpty ? value : '$value $currencyCode';
  }

  String pdfMoney(Object? minor) {
    final value = ((minor as num?)?.toDouble() ?? 0) / 1000;
    final pattern = '#,##0' + (minorDigits == 0 ? '' : '.${List.filled(minorDigits, '0').join()}');
    final formatted = NumberFormat(pattern, lang).format(value);
    return currencyCode.isEmpty ? formatted : '$formatted $currencyCode';
  }

  String pdfDate(Object? value) {
    final parsed = DateTime.tryParse(value?.toString() ?? '');
    if (parsed == null) return value?.toString() ?? '';
    return DateFormat('yyyy-MM-dd HH:mm', lang).format(parsed);
  }

  pw.TextDirection get pdfTextDirection =>
      rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr;

  pw.Widget pdfTableCell(Object? value, {pw.TextStyle? style}) {
    final text = value?.toString() ?? '';
    final hasArabic = RegExp(r'[\u0600-\u06FF]').hasMatch(text);
    return pw.Padding(
      padding: const pw.EdgeInsets.all(4),
      child: pw.Directionality(
        textDirection: hasArabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
        child: NaeemPdfFonts.text(text, textAlign: hasArabic ? pw.TextAlign.right : pw.TextAlign.left, style: style),
      ),
    );
  }

  pw.Widget pdfLabelValue(String label, Object? value, {bool valueIsRtl = false, pw.TextStyle? style}) {
    final valueText = value?.toString() ?? '';
    final labelStyle = style ?? pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 9);
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Directionality(
        textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.SizedBox(
              width: 105,
              child: pw.Directionality(
                textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
                child: NaeemPdfFonts.text(label, textAlign: rtl ? pw.TextAlign.right : pw.TextAlign.left, style: labelStyle),
              ),
            ),
            pw.SizedBox(width: 8),
            pw.Expanded(
              child: pw.Directionality(
                textDirection: valueIsRtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
                child: NaeemPdfFonts.text(
                  valueText,
                  textAlign: valueIsRtl ? pw.TextAlign.right : pw.TextAlign.left,
                  style: style ?? labelStyle,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }


  pw.Widget companyPdfHeader(Map<String, String> profile) {
    final name = (profile['company_name'] ?? '').trim();
    final details = <String>[
      profile['company_phone'] ?? '',
      profile['company_email'] ?? '',
      [
        profile['company_country'] ?? '',
        profile['company_city'] ?? '',
        profile['company_area'] ?? '',
        profile['company_address'] ?? '',
      ].where((v) => v.trim().isNotEmpty).join(' - '),
      profile['company_website'] ?? '',
      profile['company_registration'] ?? '',
    ].where((v) => v.trim().isNotEmpty).toList();
    pw.MemoryImage? logo;
    final encoded = profile['company_logo_base64'] ?? '';
    if (encoded.isNotEmpty) {
      try { logo = pw.MemoryImage(base64Decode(encoded)); } catch (_) {}
    }
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        if (logo != null)
          pw.Center(child: pw.Container(
            height: 58, width: 150,
            margin: const pw.EdgeInsets.only(bottom: 5),
            child: pw.Image(logo, fit: pw.BoxFit.contain),
          )),
        pw.Center(child: NaeemPdfFonts.text(
          name.isEmpty ? 'NaeemSoft WMS' : name,
          textDirection: RegExp(r'[\u0600-\u06FF]').hasMatch(name)
              ? pw.TextDirection.rtl : pw.TextDirection.ltr,
          textAlign: pw.TextAlign.center,
          style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 20),
        )),
        ...details.map((line) {
          final hasArabic = RegExp(r'[\u0600-\u06FF]').hasMatch(line);
          return pw.Center(child: NaeemPdfFonts.text(
            line,
            textDirection: hasArabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 8),
          ));
        }),
        pw.SizedBox(height: 8),
      ],
    );
  }

  pw.Widget developerPdfFooter(pw.Context context) {
    final developerLabel = lang == 'fr' ? 'Developer'
        : lang == 'en' ? 'Developer' : 'المطوّر';
    final pageLabel = lang == 'fr' ? 'Page' : lang == 'en' ? 'Page' : 'صفحة';
    return pw.Container(
      margin: const pw.EdgeInsets.only(top: 8),
      padding: const pw.EdgeInsets.only(top: 5),
      decoration: const pw.BoxDecoration(
        border: pw.Border(top: pw.BorderSide(color: PdfColors.grey500, width: 0.5)),
      ),
      child: pw.Directionality(
        textDirection: pw.TextDirection.ltr,
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                pw.Directionality(
                  textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
                  child: NaeemPdfFonts.text(developerLabel, textAlign: rtl ? pw.TextAlign.right : pw.TextAlign.left,
                    style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
                ),
                pw.Directionality(
                  textDirection: pw.TextDirection.ltr,
                  child: NaeemPdfFonts.text('Naeem Ali Saleh',
                    style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
                ),
                pw.Directionality(
                  textDirection: pw.TextDirection.ltr,
                  child: NaeemPdfFonts.text('+25377250484  |  engnaeemsaleh@gmail.com',
                    style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey700)),
                ),
              ],
            ),
            pw.Row(children: [
              pw.Directionality(
                textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
                child: NaeemPdfFonts.text(pageLabel,
                  style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
              ),
              pw.SizedBox(width: 4),
              pw.Directionality(
                textDirection: pw.TextDirection.ltr,
                child: NaeemPdfFonts.text('${context.pageNumber}/${context.pagesCount}',
                  style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  Future<Uint8List> buildPeriodReportPdf({
    required List<Map<String,Object?>> rows,
    required List<Map<String,Object?>> detailRows,
    required String reportType,
    required DateTime from,
    required DateTime until,
    String? partyName,
  }) async {
    await NaeemPdfFonts.load();
    final companyProfile=await db.companyProfile();
    final title=reportType=='receipt'
      ?tr3('تقرير التوريد حسب المورد','Receiving report by supplier','Rapport des réceptions par fournisseur')
      :reportType=='sale'
        ?tr3('تقرير المبيعات حسب العميل','Sales report by customer','Rapport des ventes par client')
        :tr3('تقرير المنصرف حسب جهة الصرف','Issue report by recipient','Rapport des sorties par destinataire');
    final gross=rows.fold<num>(0,(sum,row)=>sum+(row['total_minor'] as num? ?? 0));
    final returned=rows.fold<num>(0,(sum,row)=>sum+(row['returned_minor'] as num? ?? 0));
    final net=gross-returned;
    final pdf=pw.Document(theme:pw.ThemeData.withFont(base:NaeemPdfFonts.regular!,bold:NaeemPdfFonts.bold!));
    final invoiceRows=rows.map((row){
      final amount=(row['total_minor'] as num? ?? 0);
      final returns=(row['returned_minor'] as num? ?? 0);
      return <String>['${row['document_no']}',pdfDate(row['approved_at']),
        '${row['party_name_snapshot']??''}','${row['line_count']??0}',
        pdfMoney(amount),pdfMoney(amount-returns)];
    }).toList();
    final itemRows=detailRows.map((line)=><String>[
      '${line['document_no']}','${line['product_name_snapshot']}',
      '${line['entered_quantity']}','${line['unit_name_snapshot']}',
      pdfMoney(line['unit_price_minor']),pdfMoney(line['line_total_minor']),
    ]).toList();
    pdf.addPage(pw.MultiPage(
      maxPages:1000,
      pageFormat:PdfPageFormat.a4,
      footer:developerPdfFooter,
      build:(context)=>[
        companyPdfHeader(companyProfile),
        pw.Center(child:NaeemPdfFonts.text(title,textDirection:pdfTextDirection,
          style:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:16))),
        pw.SizedBox(height:6),
        pdfLabelValue(tr3('الفترة','Period','Période'),' ${pdfDate(from.toIso8601String())} — ${pdfDate(until.toIso8601String())}'),
        if(partyName!=null)pdfLabelValue(tr3('الطرف','Party','Tiers'),partyName,valueIsRtl:rtl),
        pdfLabelValue(tr3('تاريخ الطباعة','Print date','Date d’impression'),pdfDate(DateTime.now().toIso8601String())),
        pw.SizedBox(height:10),
        ...NaeemPdfFonts.tableChunks(
          headers:[tr3('رقم الفاتورة','Invoice','Facture'),tr3('التاريخ','Date','Date'),
            tr3('المورد / العميل / الجهة','Supplier / Customer / Recipient','Fournisseur / Client / Destinataire'),
            tr3('البنود','Lines','Lignes'),tr3('الإجمالي','Gross','Brut'),tr3('الصافي','Net','Net')],
          rows:invoiceRows,textDirection:pdfTextDirection,rowsPerChunk:20,
          headerStyle:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:7),
          cellStyle:pw.TextStyle(font:NaeemPdfFonts.regular!,fontSize:7),
          headerDecoration:const pw.BoxDecoration(color:PdfColors.grey300),
          border:pw.TableBorder.all(),cellAlignment:pw.Alignment.center,
          headerAlignment:pw.Alignment.center,cellPadding:const pw.EdgeInsets.all(4)),
        pw.SizedBox(height:12),
        NaeemPdfFonts.text(tr3('تفاصيل الأصناف','Item details','Détails des articles'),
          textDirection:pdfTextDirection,style:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:12)),
        pw.SizedBox(height:6),
        ...NaeemPdfFonts.tableChunks(
          headers:[tr3('رقم الفاتورة','Invoice','Facture'),tr3('الصنف','Product','Produit'),
            tr3('الكمية','Quantity','Quantité'),tr3('الوحدة','Unit','Unité'),
            tr3('سعر الوحدة','Unit price','Prix unitaire'),tr3('الإجمالي','Line total','Total ligne')],
          rows:itemRows,textDirection:pdfTextDirection,rowsPerChunk:20,
          headerStyle:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:7),
          cellStyle:pw.TextStyle(font:NaeemPdfFonts.regular!,fontSize:7),
          headerDecoration:const pw.BoxDecoration(color:PdfColors.grey300),
          border:pw.TableBorder.all(),cellAlignment:pw.Alignment.center,
          headerAlignment:pw.Alignment.center,cellPadding:const pw.EdgeInsets.all(4)),
        pw.SizedBox(height:12),
        pdfLabelValue(tr3('عدد الفواتير','Invoice count','Nombre de factures'),rows.length),
        pdfLabelValue(tr3('إجمالي الفواتير','Gross invoices','Total brut'),pdfMoney(gross)),
        pdfLabelValue(tr3('إجمالي المرتجعات المرتبطة','Linked returns','Retours liés'),pdfMoney(returned)),
        pdfLabelValue(tr3('الصافي بعد المرتجعات','Net after returns','Net après retours'),pdfMoney(net),
          style:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:13)),
      ],
    ));
    return pdf.save();
  }

  Future<void> printPeriodReportPdf({
    required List<Map<String,Object?>> rows,
    required List<Map<String,Object?>> detailRows,
    required String reportType,
    required DateTime from,
    required DateTime until,
    String? partyName,
  }) async {
    final bytes=await buildPeriodReportPdf(rows:rows,detailRows:detailRows,reportType:reportType,
      from:from,until:until,partyName:partyName);
    await Printing.layoutPdf(name:'naeemsoft-$reportType-report.pdf',onLayout:(_)=>bytes);
  }

  Future<Uint8List> buildDocumentPdf(int documentId) async {
    await NaeemPdfFonts.load();
    final companyProfile=await db.companyProfile();
    final result=await db.documentDetails(documentId);
    final doc=result['document'] as Map<String,Object?>;
    final lines=result['lines'] as List<Map<String,Object?>>;
    final pdf=pw.Document(theme:pw.ThemeData.withFont(base:NaeemPdfFonts.regular!,bold:NaeemPdfFonts.bold!));
    final documentKind=doc['kind'];
    final isSupplierDocument=documentKind=='receipt'||documentKind=='return_out';
    final lineRows=lines.map((line)=><String>[
      '${line['product_name_snapshot']}','${line['entered_quantity']}',
      '${line['unit_name_snapshot']}',pdfMoney(line['unit_price_minor']),
      pdfMoney((line['entered_quantity'] as num)*(line['unit_price_minor'] as num)),
    ]).toList();
    final documentTitle =
        documentKind=='receipt'?tr3('سند استلام بضاعة','Goods Receipt','Bon de réception')
        :documentKind=='issue'&&doc['document_type']=='sale'?tr3('فاتورة مبيعات','Sales Invoice','Facture de vente')
        :documentKind=='issue'?tr3('سند صرف بضاعة','Goods Issue','Bon de sortie')
        :documentKind=='return_in'?tr3('مرتجع عميل','Customer Return','Retour client')
        :tr3('مرتجع مورد','Supplier Return','Retour fournisseur');
    // Keep the invoice identity visible on every page of a long document.
    pdf.addPage(pw.MultiPage(
      maxPages:1000,
      pageFormat:PdfPageFormat.a4,
      footer:developerPdfFooter,
      header:(context)=>pw.Column(
        crossAxisAlignment:pw.CrossAxisAlignment.stretch,
        children:[
          companyPdfHeader(companyProfile),
          pw.Center(child:NaeemPdfFonts.text(documentTitle,textDirection:pdfTextDirection,
            style:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:16))),
          pw.SizedBox(height:6),
          pdfLabelValue(tr3('رقم السند','Document No.','N° du document'),doc['document_no']),
          pdfLabelValue(tr3('التاريخ','Date','Date'),pdfDate(doc['created_at'])),
          pdfLabelValue(isSupplierDocument?tr3('المورد','Supplier','Fournisseur'):tr3('العميل / الجهة','Customer / Department','Client / Service'),doc['party_name_snapshot'],valueIsRtl:rtl),
          pw.SizedBox(height:8),
        ],
      ),
      build:(context)=>[
        ...NaeemPdfFonts.tableChunks(
          headers:[tr3('الصنف','Product','Produit'),tr3('الكمية','Quantity','Quantité'),
            tr3('الوحدة','Unit','Unité'),tr3('سعر الوحدة','Unit Price','Prix unitaire'),
            tr3('الإجمالي','Total','Total')],
          rows:lineRows,textDirection:pdfTextDirection,rowsPerChunk:20,
          headerStyle:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:9),
          cellStyle:pw.TextStyle(font:NaeemPdfFonts.regular!,fontSize:9),
          headerDecoration:const pw.BoxDecoration(color:PdfColors.grey300),
          border:pw.TableBorder.all(),cellAlignment:pw.Alignment.center,
          headerAlignment:pw.Alignment.center,cellPadding:const pw.EdgeInsets.all(5)),
        pw.SizedBox(height:10),
        pw.Align(alignment:rtl?pw.Alignment.centerRight:pw.Alignment.centerLeft,
          child:pdfLabelValue(tr3('الإجمالي','Grand Total','Total général'),
            pdfMoney(doc['total_minor']),style:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:14))),
      ],
    ));
    return pdf.save();
  }

  Future<Uint8List> buildStatementPdf({
    required bool supplier,
    required Map<String,Object?> statement,
  }) async {
    await NaeemPdfFonts.load();
    final companyProfile=await db.companyProfile();
    final party=(supplier?statement['supplier']:statement['customer']) as Map<String,Object?>;
    final entries=statement['entries'] as List<Map<String,Object?>>;
    final pdf=pw.Document(theme:pw.ThemeData.withFont(base:NaeemPdfFonts.regular!,bold:NaeemPdfFonts.bold!));
    final entryRows=entries.map((e)=><String>[
      '${e['document_no']}',pdfDate(e['entry_date']),pdfMoney(e['debit_minor']),
      pdfMoney(e['credit_minor']),pdfMoney(e['balance_minor']),
    ]).toList();
    pdf.addPage(pw.MultiPage(
      maxPages:1000,
      pageFormat:PdfPageFormat.a4,
      footer:developerPdfFooter,
      build:(context)=>[
        companyPdfHeader(companyProfile),
        pw.Center(child:NaeemPdfFonts.text(supplier?tr3('كشف حساب مورد','Supplier Statement','Relevé fournisseur')
          :tr3('كشف حساب عميل','Customer Statement','Relevé client'),
          textDirection:pdfTextDirection,style:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:16))),
        pdfLabelValue(tr3('الطرف','Party','Tiers'),party['name'],valueIsRtl:rtl),
        pdfLabelValue(tr3('تاريخ الطباعة','Print Date','Date d’impression'),pdfDate(DateTime.now().toIso8601String())),
        pw.SizedBox(height:10),
        ...NaeemPdfFonts.tableChunks(
          headers:[tr3('المستند','Document','Document'),tr3('التاريخ','Date','Date'),
            tr3('مدين','Debit','Débit'),tr3('دائن','Credit','Crédit'),tr3('الرصيد','Balance','Solde')],
          rows:entryRows,textDirection:pdfTextDirection,rowsPerChunk:20,
          headerStyle:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:8),
          cellStyle:pw.TextStyle(font:NaeemPdfFonts.regular!,fontSize:8),
          headerDecoration:const pw.BoxDecoration(color:PdfColors.grey300),
          border:pw.TableBorder.all(),cellAlignment:pw.Alignment.center,
          headerAlignment:pw.Alignment.center,cellPadding:const pw.EdgeInsets.all(4)),
        pw.SizedBox(height:10),
        pdfLabelValue(tr3('إجمالي الفواتير','Total Invoices','Total des factures'),pdfMoney(statement['total_debit_minor'])),
        pdfLabelValue(tr3('إجمالي المرتجعات','Total Returns','Total des retours'),pdfMoney(statement['total_returned_minor'])),
        pdfLabelValue(tr3('إجمالي الدفعات','Total Payments','Total des paiements'),pdfMoney(statement['total_paid_minor'])),
        pdfLabelValue(tr3('الرصيد النهائي','Final Balance','Solde final'),pdfMoney(statement['balance_minor']),
          style:pw.TextStyle(font:NaeemPdfFonts.bold!,fontSize:13)),
      ],
    ));
    return pdf.save();
  }

  Future<void> shareDocumentPdf(int id) async {
    final bytes=await buildDocumentPdf(id);
    final result=await db.documentDetails(id);
    final doc=result['document'] as Map<String,Object?>;
    await Printing.sharePdf(bytes:bytes,filename:'${doc['document_no']}.pdf');
  }

  Future<void> printDocumentPdf(int id) async {
    final bytes=await buildDocumentPdf(id);
    final result=await db.documentDetails(id);
    final doc=result['document'] as Map<String,Object?>;
    await Printing.layoutPdf(name:'${doc['document_no']}.pdf',onLayout:(_)=>bytes);
  }

  Future<void> shareStatementPdf({required bool supplier,required Map<String,Object?> statement}) async {
    final bytes=await buildStatementPdf(supplier:supplier,statement:statement);
    final party=(supplier?statement['supplier']:statement['customer']) as Map<String,Object?>;
    await Printing.sharePdf(bytes:bytes,filename:'statement-${party['name']}.pdf');
  }

  Future<void> printStatementPdf({required bool supplier,required Map<String,Object?> statement}) async {
    final bytes=await buildStatementPdf(supplier:supplier,statement:statement);
    await Printing.layoutPdf(name:supplier?'supplier-statement.pdf':'customer-statement.pdf',onLayout:(_)=>bytes);
  }




  Future<void> showCompanyProfile() async {
    final profile = await db.companyProfile();
    final fields = <String, TextEditingController>{
      'company_name': TextEditingController(text: profile['company_name']),
      'company_phone': TextEditingController(text: profile['company_phone']),
      'company_email': TextEditingController(text: profile['company_email']),
      'company_country': TextEditingController(text: profile['company_country']),
      'company_city': TextEditingController(text: profile['company_city']),
      'company_area': TextEditingController(text: profile['company_area']),
      'company_address': TextEditingController(text: profile['company_address']),
      'company_website': TextEditingController(text: profile['company_website']),
      'company_registration': TextEditingController(text: profile['company_registration']),
    };
    String logoBase64 = profile['company_logo_base64'] ?? '';
    String? error;
    String label(String ar, String en, String fr) => tr3(ar, en, fr);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setLocal) => AlertDialog(
          title: Text(label('بيانات المؤسسة', 'Organization profile', 'Profil de l’organisation')),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (logoBase64.isNotEmpty)
                    Container(
                      height: 90, width: double.infinity,
                      alignment: Alignment.center,
                      margin: const EdgeInsets.only(bottom: 10),
                      child: Image.memory(base64Decode(logoBase64), fit: BoxFit.contain),
                    )
                  else
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: Icon(Icons.business, size: 48),
                    ),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      onPressed: () async {
                        final picked = await FilePicker.platform.pickFiles(
                          type: FileType.image, allowMultiple: false, withData: true,
                        );
                        if (picked == null || picked.files.isEmpty) return;
                        final bytes = picked.files.single.bytes;
                        if (bytes == null || bytes.isEmpty) {
                          setLocal(() => error = label('تعذر قراءة الصورة المختارة','Could not read the selected image','Impossible de lire l’image sélectionnée'));
                          return;
                        }
                        if (bytes.length > 3 * 1024 * 1024) {
                          setLocal(() => error = label('حجم الشعار أكبر من 3 ميجابايت','Logo must be 3 MB or smaller','Le logo doit faire 3 Mo ou moins'));
                          return;
                        }
                        setLocal(() { logoBase64 = base64Encode(bytes); error = null; });
                      },
                      icon: const Icon(Icons.image_outlined),
                      label: Text(label('اختيار الشعار','Choose logo','Choisir le logo')),
                    )),
                    if (logoBase64.isNotEmpty)
                      IconButton(
                        tooltip: label('إزالة الشعار','Remove logo','Supprimer le logo'),
                        onPressed: () => setLocal(() => logoBase64 = ''),
                        icon: const Icon(Icons.delete_outline),
                      ),
                  ]),
                  const SizedBox(height: 10),
                  TextField(controller: fields['company_name'], decoration: InputDecoration(
                    labelText: label('اسم المؤسسة الرسمي *','Official organization name *','Nom officiel de l’organisation *'),
                  )),
                  const SizedBox(height: 8),
                  TextField(controller: fields['company_phone'], keyboardType: TextInputType.phone,
                    decoration: InputDecoration(labelText: label('رقم الهاتف','Phone','Téléphone'))),
                  const SizedBox(height: 8),
                  TextField(controller: fields['company_email'], keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(labelText: label('البريد الإلكتروني','Email','E-mail'))),
                  const SizedBox(height: 8),
                  TextField(controller: fields['company_country'], decoration: InputDecoration(labelText: label('الدولة','Country','Pays'))),
                  const SizedBox(height: 8),
                  TextField(controller: fields['company_city'], decoration: InputDecoration(labelText: label('المدينة','City','Ville'))),
                  const SizedBox(height: 8),
                  TextField(controller: fields['company_area'], decoration: InputDecoration(labelText: label('المنطقة / الحي','Area / district','Zone / quartier'))),
                  const SizedBox(height: 8),
                  TextField(controller: fields['company_address'], maxLines: 2,
                    decoration: InputDecoration(labelText: label('العنوان التفصيلي','Detailed address','Adresse détaillée'))),
                  const SizedBox(height: 8),
                  TextField(controller: fields['company_website'], keyboardType: TextInputType.url,
                    decoration: InputDecoration(labelText: label('الموقع الإلكتروني','Website','Site web'))),
                  const SizedBox(height: 8),
                  TextField(controller: fields['company_registration'],
                    decoration: InputDecoration(labelText: label('رقم التسجيل (اختياري)','Registration number (optional)','Numéro d’enregistrement (facultatif)'))),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(t('cancel'))),
            FilledButton(
              onPressed: () {
                if ((fields['company_name']?.text.trim() ?? '').isEmpty) {
                  setLocal(() => error = label('اسم المؤسسة مطلوب','Organization name is required','Le nom de l’organisation est obligatoire'));
                  return;
                }
                Navigator.pop(dialogContext, true);
              },
              child: Text(t('save')),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      try {
        final values = <String, String>{
          for (final entry in fields.entries) entry.key: entry.value.text.trim(),
          'company_logo_base64': logoBase64,
        };
        await db.saveCompanyProfile(values);
        message(label('تم حفظ بيانات المؤسسة','Organization profile saved','Profil de l’organisation enregistré'));
      } catch (e) {
        message(e.toString());
      }
    }
    for (final controller in fields.values) {
      controller.dispose();
    }
  }

  Future<void> showMarketAnalytics() async {
    final userId = (widget.currentUser['id'] as num).toInt();
    final allowed = await db.userHasPermission(userId, 'market.analytics.view');
    if (!mounted) return;
    if (!allowed) {
      message(tr3('ليس لديك صلاحية الاطلاع على تحليل السوق. اطلب منحك الصلاحية بشكل مستقل.',
        'You do not have permission to view market analytics. Ask an administrator to grant it explicitly.',
        'Vous n’avez pas l’autorisation de consulter l’analyse du marché. Demandez une autorisation explicite.'));
      return;
    }
    await Navigator.push(context, MaterialPageRoute(builder: (_) =>
      ProductMarketAnalyticsScreen(language: lang, user: widget.currentUser)));
  }

  Future<void> showManufacturing() async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ManufacturingScreen(
        userId: (widget.currentUser['id'] as num?)?.toInt() ?? 1,
        language: widget.language,
        minorDigits: minorDigits,
      ),
    ));
    if (mounted) await refresh();
  }

  Future<void> showSupplyChain() async {
    final userId = (widget.currentUser['id'] as num?)?.toInt() ?? 1;
    final allowed = await db.userHasPermission(userId, 'supply_chain.view');
    if (!mounted) return;
    if (!allowed) {
      message(tr3('ليس لديك صلاحية عرض إدارة سلسلة التوريد. اطلب منح الصلاحية بشكل مستقل.',
        'You do not have permission to view Supply Chain Management.',
        'Vous n’avez pas l’autorisation de consulter la chaîne d’approvisionnement.'));
      return;
    }
    await Navigator.push(context, MaterialPageRoute(builder: (_) =>
      SupplyChainScreen(language: lang, user: widget.currentUser)));
    await refresh();
  }

  Future<void> showAttendanceKiosk() async {
    await Navigator.push(context,MaterialPageRoute(builder:(_)=>AttendanceKioskScreen(language:lang)));
    await refresh();
  }

  Future<void> showHrManagement() async {
    final userId = (widget.currentUser['id'] as num?)?.toInt() ?? 1;
    final allowed = await db.userHasPermission(userId, 'hr.manage');
    if (!mounted) return;
    if (!allowed) {
      message(tr3('ليس لديك صلاحية إدارة الموارد البشرية. يجب منح صلاحية HR بشكل صريح.',
        'You do not have explicit permission to manage HR.',
        'Vous ne disposez pas de l’autorisation explicite pour gérer les RH.'));
      return;
    }
    await Navigator.push(context, MaterialPageRoute(builder: (_) => HrManagementScreen(
      language: lang,
      currentUser: widget.currentUser,
      currencyCode: currencyCode,
      minorDigits: minorDigits,
    )));
    await refresh();
  }

  Future<void> showCashbox() async {
    final userId=(widget.currentUser['id'] as num?)?.toInt()??1;
    final allowed=await db.userHasPermission(userId,'cashbox.manage');
    if(!mounted)return;
    if(!allowed){
      message(tr3('ليس لديك صلاحية إدارة الصندوق والتقارير المالية.','You do not have permission to manage the cashbox and financial reports.','Vous n’avez pas l’autorisation de gérer la caisse et les rapports financiers.'));
      return;
    }
    await Navigator.push(context,MaterialPageRoute(builder:(_)=>CashboxScreen(
      language:lang,currencyCode:currencyCode,
    )));
    await refresh();
  }

  Future<void> showDeviceSync() async {
    final userId = (widget.currentUser['id'] as num?)?.toInt() ?? 1;
    final allowed = await db.userHasPermission(userId, 'devices.manage');
    if (!mounted) return;
    if (!allowed) {
      message(tr3('ليس لديك صلاحية إدارة ربط الأجهزة.','You do not have permission to manage device connections.','Vous n’avez pas l’autorisation de gérer les connexions des appareils.'));
      return;
    }
    await Navigator.push(context, MaterialPageRoute(builder: (_) => DeviceSyncScreen(
      language: lang, userId: userId,
    )));
  }

  Future<void> showInventoryStatus() async {
    final userId=(widget.currentUser['id'] as num?)?.toInt()??1;
    final allowed=await db.userHasPermission(userId,'stock.count');
    if(!mounted)return;
    if(!allowed){
      message(tr3('ليس لديك صلاحية الجرد ومتابعة حالة المخزون.','You do not have permission to view stocktake and inventory status.','Vous n’avez pas l’autorisation de consulter l’inventaire.'));
      return;
    }
    await Navigator.push(context,MaterialPageRoute(builder:(_)=>InventoryStatusScreen(
      language:lang,user:widget.currentUser,currencyCode:currencyCode,
    )));
    await refresh();
  }

  Future<void> showOpeningStock() async {
    final userId=(widget.currentUser['id'] as num?)?.toInt()??1;
    final allowed=await db.userHasPermission(userId,'stock.opening');
    if(!mounted)return;
    if(!allowed){
      message(tr3('ليس لديك صلاحية إدخال واعتماد مخزون أول المدة.','You do not have permission to enter and approve opening inventory.','Vous n’avez pas l’autorisation de saisir et valider le stock initial.'));
      return;
    }
    await Navigator.push(context,MaterialPageRoute(builder:(_)=>OpeningStockScreen(
      language:lang,user:widget.currentUser,currencyCode:currencyCode,
    )));
    await refresh();
  }

  Future<void> showAccessAdmin() async {
    await Navigator.push(context,MaterialPageRoute(builder:(_)=>AccessAdminScreen(language: lang, currentUserId: (widget.currentUser['id'] as num).toInt())));
  }

  Future<void> showReturns() async {
    String returnKind='return_in';
    String sourceKind='issue';
    List<Map<String,Object?>> sourceDocs=(await db.listDocuments(kind:sourceKind))
        .where((d)=>d['status']=='approved').toList();
    int? selectedId=sourceDocs.isEmpty?null:sourceDocs.first['id'] as int;
    List<Map<String,Object?>> sourceLines=selectedId==null?[]:await db.returnableDocumentLines(selectedId);
    final quantities=<int,TextEditingController>{};
    for(final line in sourceLines){quantities[line['id'] as int]=TextEditingController();}
    if(!mounted)return;
    await showModalBottomSheet<void>(
      context:context,isScrollControlled:true,
      builder:(ctx)=>StatefulBuilder(builder:(ctx,setSheet)=>Directionality(
        textDirection:rtl?ui.TextDirection.rtl:ui.TextDirection.ltr,
        child:SafeArea(child:Padding(padding:const EdgeInsets.all(14),child:SizedBox(
          height:MediaQuery.of(ctx).size.height*.84,
          child:Column(children:[
            Text(tr3('إنشاء مرتجع','Create a return','Créer un retour'),style:Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height:10),
            DropdownButtonFormField<String>(
              value:returnKind,
              decoration:InputDecoration(labelText:tr3('نوع المرتجع','Return type','Type de retour')),
              items:[
                DropdownMenuItem(value:'return_in',child:Text(tr3('مرتجع عميل','Customer return','Retour client'))),
                DropdownMenuItem(value:'return_out',child:Text(tr3('مرتجع مورد','Supplier return','Retour fournisseur'))),
              ],
              onChanged:(v) async {
                if(v==null)return;
                final nextSource=v=='return_in'?'issue':'receipt';
                final found=(await db.listDocuments(kind:nextSource)).where((d)=>d['status']=='approved').toList();
                final nextId=found.isEmpty?null:found.first['id'] as int;
                final nextLines=nextId==null? <Map<String,Object?>>[] : await db.returnableDocumentLines(nextId);
                for(final c in quantities.values){c.dispose();}
                quantities.clear();
                for(final line in nextLines){quantities[line['id'] as int]=TextEditingController();}
                if(ctx.mounted)setSheet((){returnKind=v;sourceKind=nextSource;sourceDocs=found;selectedId=nextId;sourceLines=nextLines;});
              },
            ),
            const SizedBox(height:8),
            DropdownButtonFormField<int>(
              value:selectedId,
              isExpanded:true,
              decoration:InputDecoration(labelText:tr3('الفاتورة الأصلية المعتمدة','Approved original invoice','Facture originale approuvée')),
              items:sourceDocs.map((d)=>DropdownMenuItem<int>(
                value:d['id'] as int,
                child:Text(d['document_no'].toString()+' · '+(d['party_name_snapshot']??'').toString()),
              )).toList(),
              onChanged:(v) async {
                if(v==null)return;
                final found=await db.returnableDocumentLines(v);
                for(final c in quantities.values){c.dispose();}
                quantities.clear();
                for(final line in found){quantities[line['id'] as int]=TextEditingController();}
                if(ctx.mounted)setSheet((){selectedId=v;sourceLines=found;});
              },
            ),
            const SizedBox(height:8),
            Expanded(child:sourceDocs.isEmpty
              ?Center(child:Text(tr3('لا توجد فواتير معتمدة قابلة للمرتجع','No approved invoices available for return','Aucune facture approuvée disponible pour retour')))
              :sourceLines.isEmpty
                ?Center(child:Text(tr3('لا توجد كميات متبقية للمرتجع','No remaining quantities to return','Aucune quantité restante à retourner')))
                :ListView.separated(
                  itemCount:sourceLines.length,
                  separatorBuilder:(_,__)=>const Divider(height:1),
                  itemBuilder:(ctx,i){
                    final line=sourceLines[i];
                    final remaining=(line['remaining_base'] as num).toDouble()/
                      (line['factor_to_base_snapshot'] as num).toDouble();
                    return ListTile(
                      contentPadding:EdgeInsets.zero,
                      title:Text(line['product_name_snapshot'].toString()),
                      subtitle:Text(
                        tr3('المتبقي للمرتجع','Remaining returnable','Restant à retourner')+
                        ': '+remaining.toStringAsFixed(3)+' '+line['unit_name_snapshot'].toString(),
                      ),
                      trailing:SizedBox(width:104,child:TextField(
                        controller:quantities[line['id'] as int],
                        keyboardType:const TextInputType.numberWithOptions(decimal:true),
                        decoration:InputDecoration(
                          isDense:true,
                          labelText:tr3('الكمية','Quantity','Quantité'),
                          hintText:'0',
                        ),
                      )),
                    );
                  },
                )),
            const SizedBox(height:8),
            SizedBox(width:double.infinity,child:FilledButton.icon(
              onPressed:sourceDocs.isEmpty||selectedId==null?null:() async {
                final selected=<Map<String,Object?>>[];
                for(final line in sourceLines){
                  final controller=quantities[line['id'] as int];
                  final qty=double.tryParse(controller?.text.trim().replaceAll(',','.')??'')??0;
                  if(qty>0)selected.add({'source_line_id':line['id'],'quantity':qty});
                }
                if(selected.isEmpty){
                  message(tr3('أدخل كمية مرتجع واحدة على الأقل','Enter at least one return quantity','Saisissez au moins une quantité à retourner'));
                  return;
                }
                try{
                  final id=await db.createReturnDocument(
                    originalDocumentId:selectedId!,
                    kind:returnKind,
                    createdBy:1,
                    lines:selected,
                  );
                  await db.submitDocument(documentId:id,userId:1);
                  if(ctx.mounted)Navigator.pop(ctx);
                  await refresh();
                  message(tr3('تم إرسال المرتجع للموافقة','Return submitted for approval','Retour soumis pour approbation'));
                }catch(e){message(e.toString());}
              },
              icon:const Icon(Icons.assignment_return),
              label:Text(tr3('إرسال المرتجع للموافقة','Submit return for approval','Soumettre le retour pour approbation')),
            )),
          ]),
        )))),
      ),
    );
    for(final c in quantities.values){c.dispose();}
  }


  Future<void> showDailyReports() async {
    DateTime selectedDay=DateTime.now();
    DateTimeRange? customRange;
    String selectedType='issue';
    String selectedPeriod='day';
    String? selectedPartyName;
    bool reportLoading=false;
    List<Map<String,Object?>> parties=await db.reportPartyOptions(selectedType);
    DateTimeRange getRange(){
      if(selectedPeriod=='custom' && customRange!=null) {
        return DateTimeRange(start:DateTime(customRange!.start.year,customRange!.start.month,customRange!.start.day),
          end:DateTime(customRange!.end.year,customRange!.end.month,customRange!.end.day));
      }
      final day=DateTime(selectedDay.year,selectedDay.month,selectedDay.day);
      if(selectedPeriod=='week'){
        final start=day.subtract(Duration(days:day.weekday-1));
        return DateTimeRange(start:start,end:start.add(const Duration(days:6)));
      }
      if(selectedPeriod=='month') return DateTimeRange(start:DateTime(day.year,day.month,1),end:DateTime(day.year,day.month+1,0));
      if(selectedPeriod=='year') return DateTimeRange(start:DateTime(day.year,1,1),end:DateTime(day.year,12,31));
      return DateTimeRange(start:day,end:day);
    }
    Future<List<Map<String,Object?>>> loadRows() async {
      final range=getRange();
      return db.periodDocumentReport(from:range.start,
        untilExclusive:DateTime(range.end.year,range.end.month,range.end.day+1),
        reportType:selectedType,partyName:selectedPartyName);
    }
    List<Map<String,Object?>> rows=await loadRows();
    if(!mounted)return;
    await showModalBottomSheet<void>(
      context:context,isScrollControlled:true,
      builder:(sheetContext)=>StatefulBuilder(builder:(sheetContext,setSheet)=>Directionality(
        textDirection:rtl?ui.TextDirection.rtl:ui.TextDirection.ltr,
        child:SafeArea(child:Padding(padding:const EdgeInsets.all(14),child:SizedBox(
          height:MediaQuery.of(sheetContext).size.height*.88,
          child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
            Text(tr3('تقارير التوريد والمبيعات والمنصرف','Receiving, sales and issue reports','Rapports des réceptions, ventes et sorties'),
              style:Theme.of(sheetContext).textTheme.titleLarge,textAlign:TextAlign.center),
            const SizedBox(height:10),
            DropdownButtonFormField<String>(
              value:selectedType,
              decoration:InputDecoration(labelText:tr3('نوع التقرير','Report type','Type de rapport')),
              items:[
                DropdownMenuItem(value:'receipt',child:Text(tr3('التوريد والمشتريات','Receiving / purchases','Réceptions / achats'))),
                DropdownMenuItem(value:'sale',child:Text(tr3('المبيعات','Sales','Ventes'))),
                DropdownMenuItem(value:'issue',child:Text(tr3('المنصرف','Goods issued','Sorties de stock'))),
              ],
              onChanged:(value) async {
                if(value==null)return;
                setSheet(()=>reportLoading=true);
                selectedType=value;selectedPartyName=null;
                parties=await db.reportPartyOptions(value);
                rows=await loadRows();
                if(sheetContext.mounted)setSheet(()=>reportLoading=false);
              },
            ),
            const SizedBox(height:8),
            DropdownButtonFormField<String>(
              value:selectedPeriod,
              decoration:InputDecoration(labelText:tr3('الفترة الزمنية','Period','Période')),
              items:[
                DropdownMenuItem(value:'day',child:Text(tr3('يومي','Daily','Quotidien'))),
                DropdownMenuItem(value:'week',child:Text(tr3('أسبوعي','Weekly','Hebdomadaire'))),
                DropdownMenuItem(value:'month',child:Text(tr3('شهري','Monthly','Mensuel'))),
                DropdownMenuItem(value:'year',child:Text(tr3('سنوي','Yearly','Annuel'))),
                DropdownMenuItem(value:'custom',child:Text(tr3('فترة مخصصة','Custom range','Période personnalisée'))),
              ],
              onChanged:(value) async {
                if(value==null)return;
                selectedPeriod=value;
                if(value=='custom'){
                  final picked=await showDateRangePicker(context:sheetContext,
                    firstDate:DateTime(2000),lastDate:DateTime(2100),
                    initialDateRange:customRange??DateTimeRange(start:selectedDay,end:selectedDay),
                    locale:Locale(lang));
                  if(picked!=null)customRange=picked;
                  else {selectedPeriod='day';}
                }
                setSheet(()=>reportLoading=true);
                rows=await loadRows();
                if(sheetContext.mounted)setSheet(()=>reportLoading=false);
              },
            ),
            const SizedBox(height:8),
            DropdownButtonFormField<String?>(
              value:selectedPartyName,
              decoration:InputDecoration(labelText:selectedType=='receipt'
                ?tr3('المورد','Supplier','Fournisseur')
                :selectedType=='sale'?tr3('العميل','Customer','Client')
                :tr3('جهة الصرف','Issue recipient','Destinataire')),
              items:[
                DropdownMenuItem<String?>(value:null,child:Text(tr3('الكل','All','Tous'))),
                ...parties.map((p)=>DropdownMenuItem<String?>(
                  value:p['name']?.toString(),child:Text(p['name']?.toString()??''))),
              ],
              onChanged:(value) async {
                selectedPartyName=value;
                setSheet(()=>reportLoading=true);
                rows=await loadRows();
                if(sheetContext.mounted)setSheet(()=>reportLoading=false);
              },
            ),
            const SizedBox(height:8),
            Row(children:[
              Expanded(child:OutlinedButton.icon(
                onPressed:() async {
                  final picked=await showDatePicker(context:sheetContext,
                    initialDate:selectedDay,firstDate:DateTime(2000),lastDate:DateTime(2100),locale:Locale(lang));
                  if(picked==null)return;
                  selectedDay=picked;
                  if(selectedPeriod=='custom')customRange=null;
                  setSheet(()=>reportLoading=true);
                  rows=await loadRows();
                  if(sheetContext.mounted)setSheet(()=>reportLoading=false);
                },
                icon:const Icon(Icons.calendar_month),
                label:Text(DateFormat('yyyy-MM-dd').format(selectedDay)))),
              const SizedBox(width:8),
              Expanded(child:FilledButton.icon(
                onPressed:reportLoading?null:() async {
                  setSheet(()=>reportLoading=true);
                  try {
                    final range=getRange();
                    final detailRows=await db.periodDocumentReportLines(
                      from:range.start,untilExclusive:DateTime(range.end.year,range.end.month,range.end.day+1),
                      reportType:selectedType,partyName:selectedPartyName);
                    await printPeriodReportPdf(rows:rows,detailRows:detailRows,reportType:selectedType,
                      from:range.start,until:range.end,partyName:selectedPartyName);
                  } catch(e) {
                    if(sheetContext.mounted) ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content:Text('${tr3('تعذر طباعة التقرير','Could not print report','Impossible d’imprimer le rapport')}: $e')));
                  } finally {
                    if(sheetContext.mounted)setSheet(()=>reportLoading=false);
                  }
                },
                icon:const Icon(Icons.print),
                label:Text(tr3('طباعة التقرير','Print report','Imprimer le rapport')))),
            ]),
            if(reportLoading) const Padding(
              padding:EdgeInsets.symmetric(vertical:6),
              child:LinearProgressIndicator(),
            ),
            const SizedBox(height:6),
            Builder(builder:(ctx){
              final range=getRange();
              return Text('${DateFormat('yyyy-MM-dd').format(range.start)} — ${DateFormat('yyyy-MM-dd').format(range.end)}',
                textAlign:TextAlign.center,style:Theme.of(ctx).textTheme.labelMedium);
            }),
            Card(child:Padding(padding:const EdgeInsets.all(12),child:Row(children:[
              Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text(tr3('عدد الفواتير','Invoices','Factures')),
                Text('${rows.length}',style:Theme.of(sheetContext).textTheme.titleLarge),
              ])),
              Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text(tr3('الإجمالي','Gross total','Total brut')),
                Text(money(rows.fold<num>(0,(sum,row)=>sum+(row['total_minor'] as num? ?? 0))),
                  style:Theme.of(sheetContext).textTheme.titleLarge),
              ])),
              Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text(tr3('المرتجعات','Returns','Retours')),
                Text(money(rows.fold<num>(0,(sum,row)=>sum+(row['returned_minor'] as num? ?? 0))),
                  style:Theme.of(sheetContext).textTheme.titleLarge),
              ])),
            ]))),
            Expanded(child:reportLoading?const Center(child:CircularProgressIndicator())
              :rows.isEmpty?Center(child:Text(tr3('لا توجد فواتير معتمدة في الفترة المحددة','No approved invoices in this period','Aucune facture approuvée pour cette période')))
              :ListView.separated(
                itemCount:rows.length,separatorBuilder:(_,__)=>const Divider(height:1),
                itemBuilder:(ctx,index){
                  final row=rows[index];
                  final gross=(row['total_minor'] as num? ?? 0);
                  final returned=(row['returned_minor'] as num? ?? 0);
                  return ListTile(
                    leading:Icon(selectedType=='sale'?Icons.point_of_sale:selectedType=='receipt'?Icons.move_to_inbox:Icons.outbox),
                    title:Text('${row['document_no']} · ${row['party_name_snapshot']??''}'),
                    subtitle:Text('${pdfDate(row['approved_at'])} · ${row['line_count']} ${tr3('بنود','lines','lignes')} · ${row['total_base']}'),
                    trailing:Column(mainAxisAlignment:MainAxisAlignment.center,crossAxisAlignment:CrossAxisAlignment.end,children:[
                      Text(money(gross-returned)),
                      if(returned>0)Text(tr3('مرتجع: ','Returned: ','Retourné : ')+money(returned),style:Theme.of(ctx).textTheme.labelSmall),
                    ]),
                    onTap:()=>showDocumentDetails(row['id'] as int),
                  );
                },
              )),
          ]),
        ))),
      )),
    );
  }

  Future<void> showDocuments({String? kind,String? documentType}) async {
    final docs=await db.listDocuments(kind:kind,documentType:documentType);
    if(!mounted)return;
    await showModalBottomSheet<void>(
      context:context,isScrollControlled:true,
      builder:(ctx)=>Directionality(textDirection:rtl?ui.TextDirection.rtl:ui.TextDirection.ltr,
        child:SafeArea(child:Padding(padding:const EdgeInsets.all(14),child:SizedBox(
          height:MediaQuery.of(ctx).size.height*.78,
          child:Column(children:[
            Text(documentType=='sale'?tr3('سجل المبيعات','Sales register','Registre des ventes'):kind=='issue'?tr3('سجل الصرف','Issue register','Registre des sorties'):tr3('الفواتير والمستندات','Invoices and documents','Factures et documents'),style:Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height:10),
            Expanded(child:docs.isEmpty?Center(child:Text(tr3('لا توجد فواتير','No documents','Aucun document'))):ListView.builder(
              itemCount:docs.length,itemBuilder:(ctx,i){
                final d=docs[i];
                final kind=d['kind'];
                final kindLabel=d['document_type']=='sale'?tr3('مبيعات','Sale','Vente')
                  :kind=='receipt'?tr3('استلام','Receipt','Réception')
                  :kind=='issue'?tr3('صرف','Issue','Sortie')
                  :kind=='return_in'?tr3('مرتجع عميل','Customer return','Retour client')
                  :tr3('مرتجع مورد','Supplier return','Retour fournisseur');
                return Card(child:ListTile(
                  leading:Icon(d['document_type']=='sale'?Icons.point_of_sale:kind=='receipt'?Icons.move_to_inbox:kind=='issue'?Icons.outbox:Icons.assignment_return),
                  title:Text('${d['document_no']} · ${d['party_name_snapshot']??''}'),
                  subtitle:Text('${kindLabel} · ${d['status']} · ${money(d['total_minor'])}'),
                  trailing:const Icon(Icons.chevron_right),
                  onTap:()=>showDocumentDetails(d['id'] as int),
                ));
              })),
          ]),
        )))),
    );
  }

  Future<void> showDocumentDetails(int id) async {
    final result=await db.documentDetails(id);
    final doc=result['document'] as Map<String,Object?>;
    final lines=result['lines'] as List<Map<String,Object?>>;
    if(!mounted)return;
    await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
      title:Text('${doc['document_no']}'),
      content:SizedBox(width:420,child:SingleChildScrollView(child:Column(
        crossAxisAlignment:CrossAxisAlignment.start,mainAxisSize:MainAxisSize.min,children:[
          Text('${doc['party_name_snapshot']??''}'),
          Text(doc['document_type']=='sale'?tr3('نوع المستند: مبيعات','Document type: Sale','Type de document : vente'):doc['kind']=='issue'?tr3('نوع المستند: صرف','Document type: Issue','Type de document : sortie'):doc['kind']=='receipt'?tr3('نوع المستند: استلام','Document type: Receipt','Type de document : réception'):tr3('نوع المستند: مرتجع','Document type: Return','Type de document : retour')),
          Text('${doc['status']} · ${doc['created_at']}'),
          const Divider(),
          ...lines.map((l)=>ListTile(
            contentPadding:EdgeInsets.zero,dense:true,
            title:Text('${l['product_name_snapshot']}'),
            subtitle:Text('${l['entered_quantity']} × ${l['unit_name_snapshot']}'),
            trailing:Text(money((l['entered_quantity'] as num)* (l['unit_price_minor'] as num))),
          )),
          const Divider(),
          Text('${tr3('الإجمالي','Total','Total')}: ${money(doc['total_minor'])}',style:const TextStyle(fontWeight:FontWeight.bold)),
        ],
      ))),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx),child:Text(t('cancel'))),
        IconButton(tooltip:tr3('طباعة','Print','Imprimer'),onPressed:()=>printDocumentPdf(id),icon:const Icon(Icons.print)),
        IconButton(tooltip:tr3('مشاركة PDF','Share PDF','Partager PDF'),onPressed:()=>shareDocumentPdf(id),icon:const Icon(Icons.share)),
        if(doc['status']=='approved' && ['receipt','issue'].contains(doc['kind']))
          IconButton(
            tooltip:tr3('إلغاء الفاتورة وعكس المخزون','Cancel invoice and reverse stock','Annuler la facture et inverser le stock'),
            color:Theme.of(ctx).colorScheme.error,
            onPressed:() async {
              final reasonController=TextEditingController();
              final confirmed=await showDialog<bool>(context:ctx,builder:(confirmContext)=>AlertDialog(
                title:Text(tr3('تأكيد إلغاء الفاتورة','Confirm invoice cancellation','Confirmer l’annulation')),
                content:Column(mainAxisSize:MainAxisSize.min,children:[
                  Text(tr3('سيتم إنشاء حركة عكسية للمخزون وإلغاء أثر الفاتورة من الأرصدة والتقارير. لا يمكن التراجع عن هذه العملية.','A stock reversal will be posted and this invoice will be excluded from balances and reports. This cannot be undone.','Une écriture inverse sera créée et la facture sera exclue des soldes et rapports. Cette opération est irréversible.')),
                  const SizedBox(height:8),
                  TextField(controller:reasonController,decoration:InputDecoration(labelText:tr3('سبب الإلغاء (اختياري)','Cancellation reason (optional)','Motif (facultatif)'))),
                ]),
                actions:[
                  TextButton(onPressed:()=>Navigator.pop(confirmContext,false),child:Text(t('cancel'))),
                  FilledButton(onPressed:()=>Navigator.pop(confirmContext,true),child:Text(tr3('إلغاء الفاتورة','Cancel invoice','Annuler la facture'))),
                ],
              ));
              if(confirmed!=true){reasonController.dispose();return;}
              try{
                await db.cancelApprovedDocument(
                  documentId:id,
                  userId:(widget.currentUser['id'] as num?)?.toInt()??1,
                  reason:reasonController.text,
                );
                reasonController.dispose();
                if(ctx.mounted)Navigator.pop(ctx);
                if(mounted){
                  Navigator.pop(context);
                  await refresh();
                  message(tr3('تم إلغاء الفاتورة وإرجاع الكمية إلى المخزون','Invoice cancelled and quantity returned to stock','Facture annulée et quantité remise en stock'));
                }
              }catch(e){
                reasonController.dispose();
                if(ctx.mounted)ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content:Text(e.toString())));
              }
            },
            icon:const Icon(Icons.cancel_outlined),
          ),
      ],
    ));
  }

  Future<void> showCustomerAccounts() async {
    final customers=await db.listParties('customers');
    if(customers.isEmpty){message(tr3('أضف عميلاً أولاً','Add a customer first','Ajoutez d’abord un client'));return;}
    int? selected=customers.first['id'] as int;
    Map<String,Object?>? statement=await db.customerStatement(selected);
    await showModalBottomSheet<void>(
      context:context,isScrollControlled:true,
      builder:(ctx)=>StatefulBuilder(builder:(ctx,setSheet)=>Directionality(
        textDirection:rtl?ui.TextDirection.rtl:ui.TextDirection.ltr,
        child:SafeArea(child:Padding(padding:const EdgeInsets.all(14),child:SizedBox(
          height:MediaQuery.of(ctx).size.height*.82,
          child:Column(children:[
            Text(tr3('كشف حساب العميل','Customer statement','Relevé du client'),style:Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height:10),
            DropdownButtonFormField<int>(
              value:selected,decoration:InputDecoration(labelText:t('customer')),
              items:customers.map((c)=>DropdownMenuItem(value:c['id'] as int,child:Text('${c['name']}'))).toList(),
              onChanged:(v) async {if(v==null)return;final s=await db.customerStatement(v);setSheet((){selected=v;statement=s;});},
            ),
            if(statement!=null)...[
              const SizedBox(height:10),
              Row(children:[
                Expanded(child:Text('${tr3('إجمالي المستحق','Total issued','Total dû')}: ${money(statement!['total_debit_minor'])}')),
                Expanded(child:Text('${tr3('المدفوع','Paid','Payé')}: ${money(statement!['total_paid_minor'])}')),
              ]),
              Row(children:[
                Expanded(child:Text('${tr3('المرتجعات','Returns','Retours')}: ${money(statement!['total_returned_minor'])}')),
              ]),
              const SizedBox(height:6),
              Text('${tr3('الرصيد المتبقي','Balance due','Solde restant')}: ${money(statement!['balance_minor'])}',style:Theme.of(ctx).textTheme.titleMedium),
              Text((statement!['balance_minor'] as num).toDouble()>=0
                ?tr3('حالة الحساب: العميل مدين','Account status: customer owes','Statut : le client est débiteur')
                :tr3('حالة الحساب: رصيد دائن للعميل','Account status: credit owed to customer','Statut : solde créditeur du client'),
                style:Theme.of(ctx).textTheme.bodySmall),
              const SizedBox(height:8),
              SizedBox(width:double.infinity,child:FilledButton.icon(
                onPressed:() async { await recordCustomerPayment(selected!,ctx); final updated=await db.customerStatement(selected!); setSheet((){statement=updated;}); },
                icon:const Icon(Icons.payments_outlined),label:Text(tr3('تسجيل دفعة','Record payment','Enregistrer un paiement')),
              )),
              Row(children:[
                Expanded(child:OutlinedButton.icon(onPressed:()=>printStatementPdf(supplier:false,statement:statement!),icon:const Icon(Icons.print),label:Text(tr3('طباعة الكشف','Print statement','Imprimer')))),
                const SizedBox(width:8),
                Expanded(child:OutlinedButton.icon(onPressed:()=>shareStatementPdf(supplier:false,statement:statement!),icon:const Icon(Icons.share),label:Text(tr3('مشاركة PDF','Share PDF','Partager PDF')))),
              ]),
              const Divider(),
              Expanded(child:(statement!['entries'] as List<Map<String,Object?>>).isEmpty
                ?Center(child:Text(tr3('لا توجد حركات مالية','No account entries','Aucune opération')))
                :ListView.builder(itemCount:(statement!['entries'] as List).length,itemBuilder:(ctx,i){
                  final e=(statement!['entries'] as List<Map<String,Object?>>)[i];
                  final payment=e['entry_type']=='payment';
                  final isReturn=e['entry_type']=='return_in';
                  final credit=payment||isReturn;
                  final label=payment?tr3('دفعة','Payment','Paiement')
                    :(isReturn?tr3('مرتجع عميل','Customer return','Retour client'):(e['document_type']=='sale'?tr3('فاتورة مبيعات','Sales invoice','Facture de vente'):tr3('فاتورة صرف','Issue invoice','Facture de sortie')));
                  return ListTile(
                    dense:true,leading:Icon(credit?Icons.receipt_long:Icons.payments),
                    title:Text('${e['document_no']} · $label'),
                    subtitle:Text('${e['entry_date']} · ${e['status']}'),
                    trailing:Column(mainAxisAlignment:MainAxisAlignment.center,crossAxisAlignment:CrossAxisAlignment.end,children:[
                      Text(credit?'+${money(e['credit_minor'])}':'-${money(e['debit_minor'])}'),
                      Text('${tr3('الرصيد','Balance','Solde')}: ${money(e['balance_minor'])}',style:Theme.of(ctx).textTheme.bodySmall),
                    ]),
                  );
                })),
            ],
          ]),
        ))),
      )),
    );
  }


  Future<void> showSupplierAccounts() async {
    final suppliers=await db.listParties('suppliers');
    if(suppliers.isEmpty){message(tr3('أضف مورداً أولاً','Add a supplier first','Ajoutez d’abord un fournisseur'));return;}
    int? selected=suppliers.first['id'] as int;
    Map<String,Object?>? statement=await db.supplierStatement(selected);
    await showModalBottomSheet<void>(
      context:context,isScrollControlled:true,
      builder:(ctx)=>StatefulBuilder(builder:(ctx,setSheet)=>Directionality(
        textDirection:rtl?ui.TextDirection.rtl:ui.TextDirection.ltr,
        child:SafeArea(child:Padding(padding:const EdgeInsets.all(14),child:SizedBox(
          height:MediaQuery.of(ctx).size.height*.82,
          child:Column(children:[
            Text(tr3('كشف حساب المورد','Supplier statement','Relevé du fournisseur'),style:Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height:10),
            DropdownButtonFormField<int>(
              value:selected,decoration:InputDecoration(labelText:t('supplier')),
              items:suppliers.map((p)=>DropdownMenuItem(value:p['id'] as int,child:Text('${p['name']}'))).toList(),
              onChanged:(v) async {if(v==null)return;final s=await db.supplierStatement(v);setSheet((){selected=v;statement=s;});},
            ),
            if(statement!=null)...[
              const SizedBox(height:10),
              Row(children:[
                Expanded(child:Text('${tr3('إجمالي التوريد','Total receipts','Total des réceptions')}: ${money(statement!['total_debit_minor'])}')),
                Expanded(child:Text('${tr3('المدفوع','Paid','Payé')}: ${money(statement!['total_paid_minor'])}')),
              ]),
              Row(children:[
                Expanded(child:Text('${tr3('مرتجعات المورد','Supplier returns','Retours fournisseur')}: ${money(statement!['total_returned_minor'])}')),
              ]),
              const SizedBox(height:6),
              Text('${tr3('الرصيد المتبقي','Outstanding balance','Solde restant')}: ${money(statement!['balance_minor'])}',style:Theme.of(ctx).textTheme.titleMedium),
              Text((statement!['balance_minor'] as num).toDouble()>=0
                ?tr3('حالة الحساب: رصيد دائن للمورد (مستحق علينا)','Account status: payable to supplier','Statut : dette envers le fournisseur')
                :tr3('حالة الحساب: رصيد مدين للمورد','Account status: supplier owes us','Statut : le fournisseur nous doit'),
                style:Theme.of(ctx).textTheme.bodySmall),
              const SizedBox(height:8),
              SizedBox(width:double.infinity,child:FilledButton.icon(
                onPressed:() async {await recordSupplierPayment(selected!,ctx);final updated=await db.supplierStatement(selected!);setSheet((){statement=updated;});},
                icon:const Icon(Icons.payments_outlined),label:Text(tr3('تسجيل دفعة للمورد','Record supplier payment','Enregistrer un paiement fournisseur')),
              )),
              Row(children:[
                Expanded(child:OutlinedButton.icon(onPressed:()=>printStatementPdf(supplier:true,statement:statement!),icon:const Icon(Icons.print),label:Text(tr3('طباعة الكشف','Print statement','Imprimer')))),
                const SizedBox(width:8),
                Expanded(child:OutlinedButton.icon(onPressed:()=>shareStatementPdf(supplier:true,statement:statement!),icon:const Icon(Icons.share),label:Text(tr3('مشاركة PDF','Share PDF','Partager PDF')))),
              ]),
              const Divider(),
              Expanded(child:(statement!['entries'] as List<Map<String,Object?>>).isEmpty
                ?Center(child:Text(tr3('لا توجد حركات مالية','No account entries','Aucune opération')))
                :ListView.builder(itemCount:(statement!['entries'] as List).length,itemBuilder:(ctx,i){
                  final e=(statement!['entries'] as List<Map<String,Object?>>)[i];
                  final credit=(e['credit_minor'] as num).round()>0;
                  final isPayment=e['entry_type']=='payment';
                  final label=isPayment?tr3('دفعة للمورد','Payment to supplier','Paiement fournisseur')
                    :(e['entry_type']=='return_out'?tr3('مرتجع مورد','Supplier return','Retour fournisseur'):tr3('فاتورة توريد','Receipt invoice','Facture de réception'));
                  return ListTile(
                    dense:true,leading:Icon(credit?Icons.payments:Icons.receipt_long),
                    title:Text('${e['document_no']} · $label'),
                    subtitle:Text('${e['entry_date']} · ${e['status']}'),
                    trailing:Column(mainAxisAlignment:MainAxisAlignment.center,crossAxisAlignment:CrossAxisAlignment.end,children:[
                      Text(credit?'-${money(e['credit_minor'])}':'+${money(e['debit_minor'])}'),
                      Text('${tr3('الرصيد','Balance','Solde')}: ${money(e['balance_minor'])}',style:Theme.of(ctx).textTheme.bodySmall),
                    ]),
                  );
                })),
            ],
          ]),
        ))),
      )),
    );
  }

  Future<void> recordSupplierPayment(int supplierId, BuildContext sheetContext) async {
    final amount=TextEditingController();
    final reference=TextEditingController();
    final notes=TextEditingController();
    String method='cash';
    final ok=await showDialog<bool>(context:context,builder:(d)=>StatefulBuilder(builder:(d,setLocal)=>AlertDialog(
      title:Text(tr3('تسجيل دفعة للمورد','Record supplier payment','Enregistrer un paiement fournisseur')),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:amount,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr3('المبلغ','Amount','Montant'))),
        const SizedBox(height:8),
        DropdownButtonFormField<String>(value:method,decoration:InputDecoration(labelText:tr3('طريقة الدفع','Payment method','Mode de paiement')),
          items:[DropdownMenuItem(value:'cash',child:Text(tr3('نقداً','Cash','Espèces'))),DropdownMenuItem(value:'bank',child:Text(tr3('تحويل بنكي','Bank transfer','Virement'))),DropdownMenuItem(value:'other',child:Text(tr3('أخرى','Other','Autre')))],
          onChanged:(v)=>setLocal(()=>method=v??'cash')),
        const SizedBox(height:8),
        TextField(controller:reference,decoration:InputDecoration(labelText:tr3('رقم المرجع','Reference','Référence'))),
        const SizedBox(height:8),
        TextField(controller:notes,decoration:InputDecoration(labelText:tr3('ملاحظات','Notes','Notes'))),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:Text(t('cancel'))),FilledButton(onPressed:()=>Navigator.pop(d,true),child:Text(t('save')))],
    )));
    if(ok==true){
      final value=double.tryParse(amount.text.replaceAll(',','.'))??0;
      if(value<=0){message(tr3('أدخل مبلغاً صحيحاً','Enter a valid amount','Saisissez un montant valide'));return;}
      await db.addSupplierPayment(supplierId:supplierId,amountMinor:moneyToMinor(value),
        paymentDate:DateTime.now().toIso8601String(),method:method,
        referenceNo:reference.text,notes:notes.text);
      if(sheetContext.mounted){message(tr3('تم تسجيل الدفعة','Payment recorded','Paiement enregistré'));}
    }
  }

  Future<void> recordCustomerPayment(int customerId, BuildContext sheetContext) async {
    final amount=TextEditingController();
    final reference=TextEditingController();
    final notes=TextEditingController();
    String method='cash';
    final dueMonth=TextEditingController(text:'${DateTime.now().year}-${DateTime.now().month.toString().padLeft(2,'0')}');
    final ok=await showDialog<bool>(context:context,builder:(d)=>StatefulBuilder(builder:(d,setLocal)=>AlertDialog(
      title:Text(tr3('تسجيل دفعة من العميل','Record customer payment','Enregistrer un paiement client')),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:amount,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr3('المبلغ','Amount','Montant'))),
        const SizedBox(height:8),
        TextField(controller:dueMonth,decoration:InputDecoration(
          labelText:tr3('السداد مقابل شهر (YYYY-MM)','Payment for month (YYYY-MM)','Paiement pour le mois (AAAA-MM)'),
          hintText:'2026-11',
        )),
        const SizedBox(height:8),
        DropdownButtonFormField<String>(value:method,decoration:InputDecoration(labelText:tr3('طريقة الدفع','Payment method','Mode de paiement')),
          items:[DropdownMenuItem(value:'cash',child:Text(tr3('نقداً','Cash','Espèces'))),DropdownMenuItem(value:'bank',child:Text(tr3('تحويل بنكي','Bank transfer','Virement'))),DropdownMenuItem(value:'other',child:Text(tr3('أخرى','Other','Autre')))],
          onChanged:(v)=>setLocal(()=>method=v??'cash')),
        const SizedBox(height:8),
        TextField(controller:reference,decoration:InputDecoration(labelText:tr3('رقم المرجع','Reference','Référence'))),
        const SizedBox(height:8),
        TextField(controller:notes,decoration:InputDecoration(labelText:tr3('ملاحظات','Notes','Notes'))),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:Text(t('cancel'))),FilledButton(onPressed:()=>Navigator.pop(d,true),child:Text(t('save')))],
    )));
    if(ok==true){
      final value=double.tryParse(amount.text.replaceAll(',','.'))??0;
      if(value<=0){message(tr3('أدخل مبلغاً صحيحاً','Enter a valid amount','Saisissez un montant valide'));return;}
      final monthKey=dueMonth.text.trim();
      if(!RegExp(r'^\d{4}-(0[1-9]|1[0-2])$').hasMatch(monthKey)){
        message(tr3('أدخل الشهر بصيغة YYYY-MM','Enter month as YYYY-MM','Saisissez le mois au format AAAA-MM'));return;
      }
      await db.addCustomerPayment(customerId:customerId,amountMinor:moneyToMinor(value),
        paymentDate:DateTime.now().toIso8601String(),dueMonth:monthKey,method:method,
        referenceNo:reference.text,notes:notes.text);
      if(sheetContext.mounted){ message(tr3('تم تسجيل الدفعة','Payment recorded','Paiement enregistré')); }
    }
  }

}
