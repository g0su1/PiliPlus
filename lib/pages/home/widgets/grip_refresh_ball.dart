import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:PiliPlus/utils/feed_back.dart';
import 'package:flutter/foundation.dart' show clampDouble;
import 'package:material_ui/material_ui.dart';

/// 直径 0.8cm：按 Android 160dp/inch 基准换算为逻辑像素
const double kGripRefreshBallDiameter = 0.8 / 2.54 * 160;
const double kGripRefreshBallOpacity = 0.8;
const double kGripRefreshBallScrollOpacity = 0.35;

/// 球外缘与屏幕左右边缘的距离
const double kGripRefreshBallEdgeInset = 4.0;

class _PointerTrack {
  _PointerTrack({
    required this.startLocalY,
    required this.oneHand,
    required this.isLeft,
    required this.onBall,
  });

  final double startLocalY;
  bool oneHand;
  final bool isLeft;
  final bool onBall;
  double maxDeltaY = 0;
}

/// 基于触摸坐标、屏幕尺寸与最近一次触控边距推断单手握姿，
/// 在屏幕边缘渲染刷新悬浮球；球常驻首页，上下滑动时降低透明度。
/// 纵向位置由「同一高度带连续滑动 3 次」触发更新，换手立即镜像。
class GripRefreshBall extends StatefulWidget {
  const GripRefreshBall({
    super.key,
    required this.enabled,
    required this.onRefresh,
    required this.child,
  });

  final bool enabled;
  final VoidCallback onRefresh;
  final Widget child;

  @override
  State<GripRefreshBall> createState() => _GripRefreshBallState();
}

class _GripRefreshBallState extends State<GripRefreshBall> {
  /// 同一高度带连续滑动多少次才把球移到该位置
  static const int kSwipeStreakThreshold = 3;

  /// 判定为「同一位置」的纵向容差（占屏高比例）
  static const double kSamePositionTolerance = 0.18;

  /// 判定为一次有效滑动的最小垂直位移（逻辑像素）
  static const double kSwipeMinDistance = 24;

  /// 单手握持判定阈值：最近触控边距不超过屏宽的比例
  static const double kOneHandEdgeRatio = 0.30;

  /// 已记忆的球心（屏幕坐标系）；null 时停靠在右侧中部默认位置
  Offset? _anchorCenter;
  bool? _isLeftHand;

  /// 连续同位置滑动的样本与基准高度比例
  double? _streakAnchorRatio;
  final List<double> _streakSamples = [];

  /// 上下滑动期间降低透明度
  bool _isScrolling = false;
  Timer? _scrollIdleTimer;

  /// 当前按下的触控轨迹，用于区分单手/多指与有效滑动
  final Map<int, _PointerTrack> _tracks = {};

  /// 本组件左上角在屏幕坐标系中的位置
  Offset? _origin;

  void _updateOrigin() {
    final box = context.findRenderObject() as RenderBox?;
    _origin = box?.localToGlobal(Offset.zero);
  }

  bool _isOnBall(Offset screenPoint) {
    final center = _anchorCenter ?? _defaultCenter(context);
    return (screenPoint - center).distance <=
        kGripRefreshBallDiameter / 2 + 8;
  }

  void _resetStreak() {
    _streakAnchorRatio = null;
    _streakSamples.clear();
  }

  Offset _defaultCenter(BuildContext context) => _computeCenter(
        size: MediaQuery.sizeOf(context),
        padding: MediaQuery.viewPaddingOf(context),
        isLeft: false,
        y: _defaultMiddleY(context),
      );

  double _defaultMiddleY(BuildContext context) {
    const radius = kGripRefreshBallDiameter / 2;
    final padding = MediaQuery.viewPaddingOf(context);
    final topLimit = padding.top + radius + 8;
    final bottomLimit = MediaQuery.sizeOf(context).height - padding.bottom - radius - 8;
    return (topLimit + math.max(topLimit, bottomLimit)) / 2;
  }

  Offset _computeCenter({
    required Size size,
    required EdgeInsets padding,
    required bool isLeft,
    required double y,
  }) {
    const radius = kGripRefreshBallDiameter / 2;
    final x = isLeft
        ? kGripRefreshBallEdgeInset + radius
        : size.width - kGripRefreshBallEdgeInset - radius;
    final topLimit = padding.top + radius + 8;
    final bottomLimit = size.height - padding.bottom - radius - 8;
    return Offset(
      x,
      clampDouble(y, topLimit, math.max(topLimit, bottomLimit)),
    );
  }

  bool _onUserScroll(UserScrollNotification notification) {
    if (notification.metrics.axis != .vertical ||
        notification.direction == .idle) {
      return false;
    }
    if (!_isScrolling && mounted) {
      setState(() => _isScrolling = true);
    }
    _scrollIdleTimer?.cancel();
    _scrollIdleTimer = Timer(const Duration(milliseconds: 350), () {
      if (mounted && _isScrolling) {
        setState(() => _isScrolling = false);
      }
    });
    return false;
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.enabled || event.kind != PointerDeviceKind.touch) return;
    _updateOrigin();
    final origin = _origin;
    if (origin == null) return;

    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.viewPaddingOf(context);
    final point = event.localPosition + origin;
    final leftMargin = point.dx;
    final rightMargin = size.width - point.dx;
    final nearestEdgeMargin = math.min(
      math.min(leftMargin, rightMargin),
      math.min(point.dy, size.height - point.dy),
    );
    final onBall = _isOnBall(point);
    final oneHand = _tracks.isEmpty &&
        !onBall &&
        nearestEdgeMargin <= size.width * kOneHandEdgeRatio;

    // 多指落下时，取消所有活跃轨迹的单手资格
    if (!oneHand) {
      for (final track in _tracks.values) {
        track.oneHand = false;
      }
    }

    final isLeft = leftMargin <= rightMargin;
    _tracks[event.pointer] = _PointerTrack(
      startLocalY: event.localPosition.dy,
      oneHand: oneHand,
      isLeft: isLeft,
      onBall: onBall,
    );

    // 首次单手握持或换手：立即把球镜像到对应侧，纵向位置保持不动
    if (oneHand && _isLeftHand != isLeft) {
      _isLeftHand = isLeft;
      _resetStreak();
      _anchorCenter = _computeCenter(
        size: size,
        padding: padding,
        isLeft: isLeft,
        y: _anchorCenter?.dy ?? _defaultMiddleY(context),
      );
      if (mounted) setState(() {});
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    final track = _tracks[event.pointer];
    if (track == null) return;
    final delta = (event.localPosition.dy - track.startLocalY).abs();
    if (delta > track.maxDeltaY) {
      track.maxDeltaY = delta;
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    final track = _tracks.remove(event.pointer);
    if (track == null || !track.oneHand || track.onBall) return;
    if (track.maxDeltaY < kSwipeMinDistance) return;

    final origin = _origin;
    if (origin == null) return;
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.viewPaddingOf(context);
    final y = (event.localPosition + origin).dy;
    final ratio = y / size.height;

    if (_streakAnchorRatio == null ||
        (ratio - _streakAnchorRatio!).abs() > kSamePositionTolerance) {
      _streakAnchorRatio = ratio;
      _streakSamples
        ..clear()
        ..add(y);
    } else {
      _streakSamples.add(y);
    }

    if (_streakSamples.length >= kSwipeStreakThreshold) {
      final targetY =
          _streakSamples.reduce((a, b) => a + b) / _streakSamples.length;
      _anchorCenter = _computeCenter(
        size: size,
        padding: padding,
        isLeft: _isLeftHand ?? track.isLeft,
        y: targetY,
      );
      _resetStreak();
      if (mounted) setState(() {});
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) =>
      _tracks.remove(event.pointer);

  @override
  void didUpdateWidget(GripRefreshBall oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      // 关闭开关时重置记忆，下次开启按当前握姿重新定位
      _anchorCenter = null;
      _isLeftHand = null;
      _resetStreak();
      _isScrolling = false;
      _scrollIdleTimer?.cancel();
      _tracks.clear();
    }
  }

  @override
  void dispose() {
    _scrollIdleTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final center = _anchorCenter ?? _defaultCenter(context);
    final origin = _origin ?? Offset.zero;
    const radius = kGripRefreshBallDiameter / 2;
    final colorScheme = ColorScheme.of(context);
    return NotificationListener<UserScrollNotification>(
      onNotification: _onUserScroll,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _handlePointerDown,
        onPointerMove: _handlePointerMove,
        onPointerUp: _handlePointerUp,
        onPointerCancel: _handlePointerCancel,
        child: Stack(
          children: [
            widget.child,
            if (widget.enabled)
              Positioned(
                left: center.dx - origin.dx - radius,
                top: center.dy - origin.dy - radius,
                width: kGripRefreshBallDiameter,
                height: kGripRefreshBallDiameter,
                child: AnimatedOpacity(
                  opacity: _isScrolling
                      ? kGripRefreshBallScrollOpacity
                      : kGripRefreshBallOpacity,
                  duration: const Duration(milliseconds: 150),
                  child: Semantics(
                    button: true,
                    label: '刷新',
                    child: Material(
                      color: colorScheme.secondaryContainer,
                      shape: const CircleBorder(),
                      elevation: 3,
                      shadowColor: colorScheme.shadow,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () {
                          feedBack();
                          widget.onRefresh();
                        },
                        child: Icon(
                          Icons.refresh,
                          size: kGripRefreshBallDiameter * 0.42,
                          color: colorScheme.onSecondaryContainer,
                        ),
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
