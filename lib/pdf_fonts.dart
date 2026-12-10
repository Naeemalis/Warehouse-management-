import 'package:flutter/services.dart';
import 'package:pdf/widgets.dart' as pw;

/// Embedded Arabic fonts used by every WMS PDF report and invoice.
class NaeemPdfFonts {
  NaeemPdfFonts._();

  static pw.Font? regular;
  static pw.Font? bold;

  static Future<void> load() async {
    if (regular != null && bold != null) return;
    final regularData = await rootBundle.load(
      'assets/fonts/NotoNaskhArabic-Regular.ttf',
    );
    final boldData = await rootBundle.load(
      'assets/fonts/NotoNaskhArabic-Bold.ttf',
    );
    regular = pw.Font.ttf(regularData);
    bold = pw.Font.ttf(boldData);
  }
}
