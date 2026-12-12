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
  /// Build bounded table segments so very large reports do not create one
  /// enormous PDF table object. Every segment repeats the column headings.
  static List<pw.Widget> tableChunks({
    required List<String> headers,
    required List<List<dynamic>> rows,
    required pw.TextDirection textDirection,
    required pw.TextStyle headerStyle,
    required pw.TextStyle cellStyle,
    pw.BoxDecoration? headerDecoration,
    pw.BoxDecoration? rowDecoration,
    pw.BoxDecoration? oddRowDecoration,
    pw.TableBorder? border,
    Map<int, pw.TableColumnWidth>? columnWidths,
    pw.Alignment cellAlignment = pw.Alignment.center,
    pw.Alignment headerAlignment = pw.Alignment.center,
    pw.EdgeInsets cellPadding = const pw.EdgeInsets.all(4),
    int rowsPerChunk = 24,
  }) {
    final widgets = <pw.Widget>[];
    final count = rows.isEmpty ? 1 : (rows.length / rowsPerChunk).ceil();
    for (var chunk = 0; chunk < count; chunk++) {
      final start = chunk * rowsPerChunk;
      final end = (start + rowsPerChunk).clamp(0, rows.length).toInt();
      final segment = rows.isEmpty ? <List<dynamic>>[] : rows.sublist(start, end);
      widgets.add(pw.Directionality(
        textDirection: textDirection,
        child: pw.TableHelper.fromTextArray(
          headers: shapeRow(headers),
          data: shapeRows(segment),
          headerCount: 1,
          headerStyle: headerStyle,
          cellStyle: cellStyle,
          headerDecoration: headerDecoration,
          rowDecoration: rowDecoration,
          oddRowDecoration: oddRowDecoration,
          border: border,
          columnWidths: columnWidths,
          cellAlignment: cellAlignment,
          headerAlignment: headerAlignment,
          cellPadding: cellPadding,
        ),
      ));
      if (chunk + 1 < count) widgets.add(pw.SizedBox(height: 6));
    }
    return widgets;
  }

}
