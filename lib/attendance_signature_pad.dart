import 'dart:convert';
import 'package:flutter/material.dart';

/// Captures a handwritten employee signature as normalized vector strokes.
/// Coordinates are stored from 0.0 to 1.0 so the signature can be rendered
/// consistently on different screen sizes.
Future<String?> showAttendanceSignatureDialog(
  BuildContext context, {
  required String title,
  required String language,
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _AttendanceSignatureDialog(
      title: title,
      language: language,
    ),
  );
}

class _AttendanceSignatureDialog extends StatefulWidget {
  const _AttendanceSignatureDialog({
    required this.title,
    required this.language,
  });

  final String title;
  final String language;

  @override
  State<_AttendanceSignatureDialog> createState() =>
      _AttendanceSignatureDialogState();
}

class _AttendanceSignatureDialogState
    extends State<_AttendanceSignatureDialog> {
  final List<List<Offset>> _strokes = <List<Offset>>[];

  bool get _ar => widget.language == 'ar';
  String tr(String ar, String en, String fr) =>
      _ar ? ar : (widget.language == 'fr' ? fr : en);

  Offset _normalized(Offset point, Size size) => Offset(
        (point.dx / size.width).clamp(0.0, 1.0).toDouble(),
        (point.dy / size.height).clamp(0.0, 1.0).toDouble(),
      );

  void _start(DragStartDetails details, Size size) {
    setState(() => _strokes.add(<Offset>[_normalized(details.localPosition, size)]));
  }

  void _move(DragUpdateDetails details, Size size) {
    if (_strokes.isEmpty) return;
    setState(() => _strokes.last.add(_normalized(details.localPosition, size)));
  }

  String _encode() => jsonEncode(
        _strokes
            .where((stroke) => stroke.isNotEmpty)
            .map((stroke) => stroke.map((p) => <double>[p.dx, p.dy]).toList())
            .toList(),
      );

  @override
  Widget build(BuildContext context) {
    final hasInk = _strokes.any((stroke) => stroke.isNotEmpty);
    return Directionality(
      textDirection: _ar ? TextDirection.rtl : TextDirection.ltr,
      child: AlertDialog(
        title: Text(widget.title),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr(
                'وقّع داخل المساحة أدناه باستخدام إصبعك',
                'Sign in the area below using your finger',
                'Signez dans la zone ci-dessous avec votre doigt',
              )),
              const SizedBox(height: 12),
              Container(
                height: 190,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  border: Border.all(color: Theme.of(context).colorScheme.outline),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final size = Size(constraints.maxWidth, constraints.maxHeight);
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (d) => _start(d, size),
                        onPanUpdate: (d) => _move(d, size),
                        child: CustomPaint(
                          size: size,
                          painter: _SignaturePainter(_strokes),
                          child: const SizedBox.expand(),
                        ),
                      );
                    },
                  ),
                ),
              ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  onPressed: _strokes.isEmpty
                      ? null
                      : () => setState(_strokes.clear),
                  icon: const Icon(Icons.refresh),
                  label: Text(tr('مسح التوقيع','Clear signature','Effacer la signature')),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('إلغاء','Cancel','Annuler')),
          ),
          FilledButton.icon(
            onPressed: hasInk ? () => Navigator.of(context).pop(_encode()) : null,
            icon: const Icon(Icons.draw),
            label: Text(tr('اعتماد التوقيع والمتابعة','Confirm signature','Valider la signature')),
          ),
        ],
      ),
    );
  }
}

class _SignaturePainter extends CustomPainter {
  const _SignaturePainter(this.strokes);

  final List<List<Offset>> strokes;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.black
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    for (final stroke in strokes) {
      if (stroke.isEmpty) continue;
      if (stroke.length == 1) {
        canvas.drawCircle(
          Offset(stroke.first.dx * size.width, stroke.first.dy * size.height),
          1.2,
          paint..style = PaintingStyle.fill,
        );
        paint.style = PaintingStyle.stroke;
        continue;
      }
      final path = Path()
        ..moveTo(stroke.first.dx * size.width, stroke.first.dy * size.height);
      for (final point in stroke.skip(1)) {
        path.lineTo(point.dx * size.width, point.dy * size.height);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SignaturePainter oldDelegate) => true;
}
