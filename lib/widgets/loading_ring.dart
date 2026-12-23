import 'dart:math';

import 'package:flutter/material.dart';

import '../config/loading_tips.dart';

/// The globe with a thick grey circular loading bar around it, and a tip
/// underneath. Tap anywhere to slide to the next tip. The bar glides to each new [progress] value (0..1).
class LoadingRing extends StatefulWidget {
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
  State<LoadingRing> createState() => _LoadingRingState();
}

class _LoadingRingState extends State<LoadingRing> {
  static const Color _bar = Color(0xFF8A9096);
  static const Color _barTrack = Color(0x338A9096);
  static const double _thickness = 10;

  /// Shared, so a loader that carries on from another shows the same tip.
  static int? _index;

  @override
  void initState() {
    super.initState();
    if ((widget.from == 0 || _index == null) && kLoadingTips.isNotEmpty) {
      _index = Random().nextInt(kLoadingTips.length);
    }
  }

  void _nextTip() {
    if (kLoadingTips.isEmpty) return;
    setState(() => _index = ((_index ?? -1) + 1) % kLoadingTips.length);
  }

  @override
  Widget build(BuildContext context) {
    final index = _index;
    // Fills the screen so a tap anywhere counts.
    return SizedBox.expand(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _nextTip,
        child: LayoutBuilder(
          builder: (context, box) => Stack(
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: 140,
                height: 140,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      child: TweenAnimationBuilder<double>(
                        tween: Tween<double>(begin: widget.from, end: widget.progress),
                        duration: widget.duration,
                        curve: Curves.easeInOut,
                        builder: (context, value, _) => CircularProgressIndicator(
                          value: value,
                          strokeWidth: _thickness,
                          strokeCap: StrokeCap.butt,
                          color: _bar,
                          backgroundColor: _barTrack,
                        ),
                      ),
                    ),
                    Image.asset(
                      'assets/images/globe.png',
                      width: 104,
                      height: 104,
                      filterQuality: FilterQuality.medium,
                      gaplessPlayback: true,
                    ),
                  ],
                ),
              ),
              if (index != null && index < kLoadingTips.length)
                Positioned(
                  // Just below the ring, which stays centered.
                  top: box.maxHeight / 2 + 96,
                  left: 24,
                  right: 24,
                  child: ClipRect(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 300),
                      transitionBuilder: (child, animation) => SlideTransition(
                        // New tip comes from the right, old one leaves left.
                        position: Tween<Offset>(
                          begin: Offset(
                            child.key == ValueKey<int>(index) ? 1 : -1,
                            0,
                          ),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                      child: SizedBox(
                        key: ValueKey<int>(index),
                        width: double.infinity,
                        child: Text(
                          kLoadingTips[index],
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: _bar,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            height: 1.4,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}