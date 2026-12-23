import 'package:flutter/material.dart';

/// The globe with a circular loading bar around it. The bar glides to each new
/// [progress] value (0..1).
class LoadingRing extends StatelessWidget {
  final double progress;

  /// Where the bar starts when first shown (to carry on from another screen).
  final double from;
  final Color color;
  final Color track;
  final Duration duration;

  const LoadingRing({
    super.key,
    required this.progress,
    required this.color,
    required this.track,
    this.from = 0,
    this.duration = const Duration(milliseconds: 600),
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 184,
      height: 184,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: from, end: progress),
              duration: duration,
              curve: Curves.easeInOut,
              builder: (context, value, _) => CircularProgressIndicator(
                value: value,
                strokeWidth: 5,
                strokeCap: StrokeCap.round,
                color: color,
                backgroundColor: track,
              ),
            ),
          ),
          Image.asset(
            'assets/images/globe.png',
            width: 140,
            height: 140,
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
          ),
        ],
      ),
    );
  }
}