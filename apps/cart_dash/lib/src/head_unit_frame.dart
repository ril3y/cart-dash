import 'package:flutter/material.dart';

/// The head unit's screen: 1280x720 logical pixels at device pixel ratio
/// 1.0 (density 160, 1 dp = 1 px).
const Size kHeadUnitSize = Size(1280, 720);

/// Debug wrapper that makes layouts match the head unit exactly on any
/// host: the child always gets a 1280x720 canvas and a MediaQuery with
/// `devicePixelRatio: 1.0` (so 1x art and text metrics are what the unit
/// uses), scaled to fit and letterboxed if the window is a different size.
/// On the head unit itself this is a no-op apart from the MediaQuery.
class HeadUnitFrame extends StatelessWidget {
  const HeadUnitFrame({
    super.key,
    required this.child,
    this.forceRatio = true,
    this.size = kHeadUnitSize,
  });

  final Widget child;

  /// Report devicePixelRatio 1.0 to the subtree.
  final bool forceRatio;
  final Size size;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: FittedBox(
          child: SizedBox.fromSize(
            size: size,
            child: MediaQuery(
              data: mq.copyWith(
                size: size,
                devicePixelRatio: forceRatio ? 1.0 : mq.devicePixelRatio,
                padding: EdgeInsets.zero,
                viewPadding: EdgeInsets.zero,
                viewInsets: EdgeInsets.zero,
                textScaler: TextScaler.noScaling,
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
