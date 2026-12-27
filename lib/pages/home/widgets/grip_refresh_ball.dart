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

enum _GripZone { top, middle, bottom }

/// 基于触摸坐标、屏幕尺寸与最近一次触控边距推断单手握姿，
/// 在屏幕边缘渲染刷新悬浮球；位置锁定，仅换手或连续靠上/靠下才更新。
/// 球常驻首页，上下滑动时降低透明度。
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
  /// 连续靠上/靠下多少次才调整纵向档位
  static const int kVerticalStreakThreshold = 3;

  /// 单手握持判定阈值：最近触控边距不超过屏宽的比例
  static const double kOneHandEdgeRatio = 0.30;

  /// 已记忆的球心（屏幕坐标系）；null 时停靠在右侧中部默认位置
  Offset? _anchorCenter;
  bool? _isLeftHand;
  _GripZone _zone = .middle;
  int _upperStreak = 0;
  int _lowerStreak = 0;

  /// 上下滑动期间降低透明度
  bool _isScrolling = false;
  Timer? _scrollIdleTimer;

  /// 当前按下的触控点，用于区分单手与多指
  final Set<int> _activePointers = {};

  /// 本组件左上角在屏幕坐标系中的位置
  Offset? _origin;

  void _updateOrigin() {
    final box = context.findRenderObject() as RenderBox?;
    _origin = box?.localToGlobal(Offset.zero);
  }

  bool _isOnBall(Offset localPoint) {
    final center = _anchorCenter ?? _defaultCenter(context);
    final origin = _origin;
    if (origin == null) return false;
    return (localPoint + origin - center).distance <=
        kGripRefreshBallDiameter / 2 + 8;
  }

  _GripZone _zoneOf(double ratio) {
    if (ratio < 0.32) return .top;
    if (ratio > 0.72) return .bottom;
    return .middle;
  }

  Offset _defaultCenter(BuildContext context) => _computeCenter(
    size: MediaQuery.sizeOf(context),
    padding: MediaQuery.viewPaddingOf(context),
    isLeft: false,
    zone: .middle,
  );

  Offset _computeCenter({
    required Size size,
    required EdgeInsets padding,
    required bool isLeft,
    required _GripZone zone,
  }) {
    const radius = kGripRefreshBallDiameter / 2;
    final x = isLeft
        ? kGripRefreshBallEdgeInset + radius
        : size.width - kGripRefreshBallEdgeInset - radius;
    final topLimit = padding.top + radius + 8;
    final bottomLimit = size.height - padding.bottom - radius - 8;
    final usable = math.max(0.0, bottomLimit - topLimit);
    final y = clampDouble(
      switch (zone) {
        .top => topLimit + usable * 0.15,
        .middle => topLimit + usable * 0.55,
        .bottom => topLimit + usable * 0.88,
      },
      topLimit,
      bottomLimit,
    );
    return Offset(x, y);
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
    _activePointers.add(event.pointer);
    _updateOrigin();
    // 点击悬浮球本身时不重新定位，避免抬起时球移位导致点击丢失
    if (_isOnBall(event.localPosition)) return;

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

    // 单手握持判定：单指且触摸落在靠边区域（屏宽 30% 内）
    if (_activePointers.length > 1 ||
        nearestEdgeMargin > size.width * kOneHandEdgeRatio) {
      return;
    }

    final isLeft = leftMargin <= rightMargin;
    final touchZone = _zoneOf(point.dy / size.height);

    if (_isLeftHand == null) {
      // 首次单手握持：确定左右手与初始纵向档位，球贴边停靠
      _isLeftHand = isLeft;
      _zone = touchZone;
      _upperStreak = 0;
      _lowerStreak = 0;
      _anchorCenter = _computeCenter(
        size: size,
        padding: padding,
        isLeft: isLeft,
        zone: _zone,
      );
    } else if (_isLeftHand != isLeft) {
      // 检测到换手：镜像到另一侧，保持原纵向档位
      _isLeftHand = isLeft;
      _upperStreak = 0;
      _lowerStreak = 0;
      _anchorCenter = _computeCenter(
        size: size,
        padding: padding,
        isLeft: isLeft,
        zone: _zone,
      );
    } else {
      // 同手：位置不动，只累计连续靠上/靠下的握姿
      if (touchZone == .top) {
        _upperStreak++;
        _lowerStreak = 0;
      } else if (touchZone == .bottom) {
        _lowerStreak++;
        _upperStreak = 0;
      } else {
        _upperStreak = 0;
        _lowerStreak = 0;
      }
      final targetZone = _upperStreak >= kVerticalStreakThreshold
          ? _GripZone.top
          : _lowerStreak >= kVerticalStreakThreshold
              ? _GripZone.bottom
              : null;
      if (targetZone != null) {
        _upperStreak = 0;
        _lowerStreak = 0;
        if (targetZone != _zone) {
          _zone = targetZone;
          _anchorCenter = _computeCenter(
            size: size,
            padding: padding,
            isLeft: isLeft,
            zone: _zone,
          );
        }
      }
    }

    // 位置可能在首次/换手/连续倾向时更新，触发一次轻量重建
    if (mounted) setState(() {});
  }

  void _handlePointerUp(PointerUpEvent event) =>
      _activePointers.remove(event.pointer);

  void _handlePointerCancel(PointerCancelEvent event) =>
      _activePointers.remove(event.pointer);

  @override
  void didUpdateWidget(GripRefreshBall oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      // 关闭开关时重置记忆，下次开启按当前握姿重新定位
      _anchorCenter = null;
      _isLeftHand = null;
      _zone = .middle;
      _upperStreak = 0;
      _lowerStreak = 0;
      _isScrolling = false;
      _scrollIdleTimer?.cancel();
      _activePointers.clear();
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
