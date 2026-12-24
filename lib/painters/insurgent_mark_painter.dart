import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../theme/conquera_theme.dart';

/// A warning sign above every territory where anti espionage has spotted an
/// insurgent.
class InsurgentMarkPainter extends CustomPainter {
  /// Icon positions of the territories concerned.
  final List<Offset> anchors;

  /// Sign height in map units.
  final double size;
  final double wrapWidth;

  InsurgentMarkPainter({
    required this.anchors,
    required this.size,
    this.wrapWidth = 0,
  });

  @override
  void paint(Canvas canvas, Size canvasSize) {
    if (anchors.isEmpty) return;
    const icon = Icons.warning_amber_rounded;
    final text = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontSize: size,
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          color: ConqueraColors.danger,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    for (final anchor in anchors) {
      for (var copy = 0; copy < (wrapWidth > 0 ? 2 : 1); copy++) {
        // Above the building icon, so both stay readable.
        text.paint(
          canvas,
          anchor.translate(copy * wrapWidth - text.width / 2, -size * 1.5),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant InsurgentMarkPainter old) =>
      !listEquals(old.anchors, anchors) ||
      old.size != size ||
      old.wrapWidth != wrapWidth;
}
