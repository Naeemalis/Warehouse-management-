import 'package:arabic_reshaper/arabic_reshaper.dart';
import 'package:flutter/services.dart';
import 'package:pdf/widgets.dart' as pw;

/// Shared Arabic shaping and embedded Noto Naskh fonts for every WMS PDF.
class NaeemPdfFonts {
  NaeemPdfFonts._();

  static pw.Font? regular;
  static pw.Font? bold;
  static final ArabicReshaper _reshaper = ArabicReshaper.instance;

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

  /// Shape Arabic glyphs before handing text to package:pdf.
  /// Keep logical character order; the PDF widget still receives RTL direction.
  static String shape(String value) {
    if (!ArabicReshaper.isArabic(value)) return value;
    return _reshaper.reshape(value);
  }

  static pw.Text text(
    String value, {
    pw.TextStyle? style,
    pw.TextAlign? textAlign,
    pw.TextDirection? textDirection,
  }) => pw.Text(
    shape(value),
    style: style,
    textAlign: textAlign,
    textDirection: textDirection,
  );

  static List<dynamic> shapeRow(Iterable<dynamic> row) => row
      .map((cell) => cell is String ? shape(cell) : cell)
      .toList();

  static List<List<dynamic>> shapeRows(Iterable<Iterable<dynamic>> rows) =>
      rows.map(shapeRow).toList();
}
