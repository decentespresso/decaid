import 'package:flutter/material.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart'
    show QrCode, QrErrorCorrectLevel, QrImage;

class QrCodeView extends StatefulWidget {
  final String data;
  final double size;

  const QrCodeView({super.key, required this.data, this.size = 180});

  @override
  State<QrCodeView> createState() => _QrCodeViewState();
}

class _QrCodeViewState extends State<QrCodeView> {
  late QrImage _image;

  @override
  void initState() {
    super.initState();
    _image = _encode(widget.data);
  }

  @override
  void didUpdateWidget(QrCodeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data) _image = _encode(widget.data);
  }

  static QrImage _encode(String data) => QrImage(
    QrCode.fromData(data: data, errorCorrectLevel: QrErrorCorrectLevel.M),
  );

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'QR code for ${widget.data}',
      child: Container(
        width: widget.size,
        height: widget.size,
        padding: EdgeInsets.all(widget.size * 0.06),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
        ),
        child: RepaintBoundary(child: CustomPaint(painter: _QrPainter(_image))),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  final QrImage image;

  _QrPainter(this.image);

  final Paint _dark = Paint()
    ..color = const Color(0xFF111111)
    ..isAntiAlias = false;

  @override
  void paint(Canvas canvas, Size size) {
    final count = image.moduleCount;
    final cell = size.shortestSide / count;
    final path = Path();
    for (var row = 0; row < count; row++) {
      for (var col = 0; col < count; col++) {
        if (!image.isDark(row, col)) continue;
        path.addRect(
          Rect.fromLTWH(col * cell, row * cell, cell + 0.3, cell + 0.3),
        );
      }
    }
    canvas.drawPath(path, _dark);
  }

  @override
  bool shouldRepaint(_QrPainter oldDelegate) => oldDelegate.image != image;
}
