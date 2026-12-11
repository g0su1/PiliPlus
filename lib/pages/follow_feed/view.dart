import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/common/widgets/progress_bar/segment_progress_bar.dart';
import 'package:PiliPlus/common/widgets/custom_icon.dart';
import 'package:PiliPlus/common/widgets/route_aware_mixin.dart';
import 'package:PiliPlus/common/widgets/loading_widget/http_error.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/search.dart';
import 'package:PiliPlus/pages/follow_feed/controller.dart';
import 'package:PiliPlus/pages/follow_feed/danmaku.dart';
import 'package:PiliPlus/pages/follow_feed/fullscreen.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/num_utils.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:material_ui/material_ui.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:get/get.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// 推荐 + 热门混合的竖向翻页流（由视频播放页的竖屏按钮进入）
///
/// 第一条固定是进入前正在看的视频，继续播而不是换视频；
/// 上滑之后才是随机推荐的视频。
class FollowFeedPage extends StatefulWidget {
  const FollowFeedPage({super.key, this.seed, this.startAt, this.onExit});

  /// 进入前正在播放的视频
  final FeedVideo? seed;

  /// 原播放器进度
  final Duration? startAt;

  /// 退出竖屏时把当前这条与进度交回给进入前的播放器，让它接着播
  final void Function(FollowFeedItem item, Duration position, bool playing)? onExit;

  @override
  State<FollowFeedPage> createState() => _FollowFeedPageState();
}

class _FollowFeedPageState extends State<FollowFeedPage>
    with
        AutomaticKeepAliveClientMixin,
        RouteAware,
        RouteAwareMixin,
        WidgetsBindingObserver {
  late final FollowFeedController _controller;
  final _pageController = PageController();

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _controller = Get.put(
      FollowFeedController(seed: widget.seed, startAt: widget.startAt),
    );
    _controller.onExit = widget.onExit;
    // 通知栏上一首/下一首要能带动翻页
    _controller.onRequestPage = (index) {
      if (mounted && _pageController.hasClients) {
        _pageController.jumpToPage(index);
      } else {
        _controller.onPageChanged(index);
      }
    };
    WidgetsBinding.instance.addObserver(this);
  }

  // 视频详情、UP 主页等页面盖在上面时暂停（自己的横屏全屏页除外）
  @override
  void didPushNext() {
    if (!_controller.inFullscreen) _controller.setBlocked('route', true);
  }

  @override
  void didPopNext() => _controller.setBlocked('route', false);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 与视频页一致：只有 paused/detached 才算进后台，
    // 且开了「后台播放」就不暂停，交给常驻通知继续播
    final background = const <AppLifecycleState>[
      .paused,
      .detached,
    ].contains(state);
    _controller.setBlocked(
      'background',
      background && !Pref.continuePlayInBackground,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.onRequestPage = null;
    _pageController.dispose();
    Get.delete<FollowFeedController>();
    super.dispose();
  }

  Future<void> _enterFullscreen() async {
    await FollowFeedFullscreenPage.open(_controller);
    if (!mounted) return;
    // 全屏页给弹幕绑了新的渲染控制器，回来后让竖屏这层重新挂一次
    _controller.dm?.reset();
    _controller.dmTicket.value++;
    // 全屏里可能翻过页，回到竖屏时停在同一条
    if (_pageController.hasClients) {
      _pageController.jumpToPage(_controller.currentIndex.value);
    }
  }

  Future<void> _onRefresh() async {
    if (_pageController.hasClients) _pageController.jumpToPage(0);
    await _controller.refreshFeed();
  }

  /// 右侧按钮列，第二个参数只用来建立 Obx 依赖（计数不是 Rx）
  Widget _buildSideBar(BuildContext context, int _) {
    final stat = _controller.currentItem?.stat;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ActionBtn(
          tooltip: '点赞（长按三连）',
          icon: FontAwesomeIcons.thumbsUp,
          activeIcon: FontAwesomeIcons.solidThumbsUp,
          active: _controller.hasLike.value,
          label: stat == null ? null : NumUtils.numFormat(stat.like),
          onTap: _controller.actionLikeVideo,
          onLongPress: _controller.actionTriple,
        ),
        const SizedBox(height: 14),
        _ActionBtn(
          tooltip: '投币',
          icon: FontAwesomeIcons.b,
          active: _controller.hasCoin,
          label: stat == null ? null : NumUtils.numFormat(stat.coin),
          onTap: _controller.actionCoinVideo,
        ),
        const SizedBox(height: 14),
        _ActionBtn(
          tooltip: '收藏',
          icon: FontAwesomeIcons.star,
          activeIcon: FontAwesomeIcons.solidStar,
          active: _controller.hasFav.value,
          label: stat == null ? null : NumUtils.numFormat(stat.favorite),
          onTap: () => _controller.showFavBottomSheet(context),
          onLongPress: () =>
              _controller.showFavBottomSheet(context, isLongPress: true),
        ),
        const SizedBox(height: 14),
        _SideBtn(
          tooltip: '弹幕',
          onTap: _controller.toggleDanmaku,
          icon: Obx(
            () => Icon(
              _controller.dmEnabled.value
                  ? CustomIcons.dm_on
                  : CustomIcons.dm_off,
              size: 24,
              color: _controller.dmEnabled.value ? Colors.white : Colors.white70,
            ),
          ),
        ),
        const SizedBox(height: 14),
        _SideBtn(
          tooltip: '弹幕设置',
          onTap: () => _controller.showDanmakuSetting(context),
          icon: const Icon(CustomIcons.dm_settings, size: 24, color: Colors.white),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final padding = MediaQuery.paddingOf(context);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: Obx(() => _buildBody(_controller.state.value)),
          ),
          // 弹幕铺在视频之上、信息层之下
          Positioned.fill(
            child: Obx(() {
              final ticket = _controller.dmTicket.value;
              final dm = _controller.dm;
              if (dm == null) return const SizedBox.shrink();
              return FeedDanmakuLayer(
                key: ValueKey(ticket),
                danmaku: dm,
                size: MediaQuery.sizeOf(context),
                enabled: _controller.dmEnabled,
                opacity: _controller.dmOpacity,
              );
            }),
          ),
          // 右侧竖排：点赞/投币/收藏在上，弹幕开关与设置在下方
          Positioned(
            right: 10,
            bottom: padding.bottom + 96,
            child: Obx(() {
              if (!_controller.uiVisible.value) {
                return const SizedBox.shrink();
              }
              // 计数字段不是 Rx，把信号读进来让它在操作后跟着刷新
              return _buildSideBar(context, _controller.statTicket.value);
            }),
          ),
          Positioned(
            top: padding.top,
            left: 4,
            right: 4,
            child: Obx(
              () => _controller.uiVisible.value
                  ? Row(
                      children: [
                        IconButton(
                          tooltip: '返回',
                          onPressed: Get.back,
                          icon: const Icon(
                            Icons.arrow_back,
                            color: Colors.white,
                          ),
                        ),
                        const Expanded(
                          child: Text(
                            '推荐',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              shadows: _textShadow,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '刷新',
                          onPressed: _onRefresh,
                          icon: const Icon(Icons.refresh, color: Colors.white),
                        ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(LoadingState<void> state) {
    return switch (state) {
      Loading() => const Center(
        child: CircularProgressIndicator(color: Colors.white),
      ),
      Error(:final errMsg) => _ErrorView(
        message: errMsg,
        onRetry: _controller.refreshFeed,
      ),
      Success() =>
        _controller.items.isEmpty
            ? _ErrorView(
                message: '暂时没有可用的推荐视频',
                onRetry: _controller.refreshFeed,
              )
            : PageView.builder(
                controller: _pageController,
                scrollDirection: Axis.vertical,
                itemCount: _controller.items.length,
                onPageChanged: _controller.onPageChanged,
                itemBuilder: (context, index) => _FeedPage(
                  controller: _controller,
                  index: index,
                  onFullscreen: _enterFullscreen,
                ),
              ),
    };
  }
}

const _textShadow = [Shadow(blurRadius: 6, color: Colors.black54)];

/// 右侧竖排圆角按钮：弹幕开关、弹幕设置
class _SideBtn extends StatelessWidget {
  const _SideBtn({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final Widget icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: icon,
      style: IconButton.styleFrom(
        backgroundColor: Colors.black38,
        minimumSize: const Size(44, 44),
      ),
    );
  }
}

/// 右侧互动按钮：圆形底 + 图标，下面跟一个计数，选中态换实心图标并变粉
class _ActionBtn extends StatelessWidget {
  const _ActionBtn({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.activeIcon,
    this.active = false,
    this.label,
    this.onLongPress,
  });

  final String tooltip;
  final IconData icon;
  final IconData? activeIcon;
  final bool active;
  final String? label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// 选中态用 B 站粉，和正常模式的高亮观感一致
  static const _activeColor = Color(0xFFFB7299);

  @override
  Widget build(BuildContext context) {
    final color = active ? _activeColor : Colors.white;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: tooltip,
          child: Material(
            color: Colors.black38,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              onLongPress: onLongPress,
              child: SizedBox.square(
                dimension: 44,
                child: Center(
                  child: Icon(
                    active ? (activeIcon ?? icon) : icon,
                    size: 22,
                    color: color,
                  ),
                ),
              ),
            ),
          ),
        ),
        if (label case final text?)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              text,
              style: TextStyle(
                color: color,
                fontSize: 11,
                shadows: _textShadow,
              ),
            ),
          ),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String? message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: ThemeData.dark(),
      child: CustomScrollView(
        slivers: [
          HttpError(errMsg: message, onReload: onRetry),
        ],
      ),
    );
  }
}

class _FeedPage extends StatelessWidget {
  const _FeedPage({
    required this.controller,
    required this.index,
    required this.onFullscreen,
  });

  final FollowFeedController controller;
  final int index;
  final VoidCallback onFullscreen;

  FollowFeedItem get item => controller.items[index];

  Future<void> _openDetail() async {
    final item = this.item;
    final cid = item.cid ?? await SearchHttp.ab2c(bvid: item.bvid);
    if (cid == null) return;
    await PageUtils.toVideoPage(
      bvid: item.bvid,
      cid: cid,
      cover: item.video.cover,
      title: item.video.title,
      isVertical: item.isVertical ?? false,
    );
  }

  Future<void> _openAuthor() async {
    final mid = item.video.ownerMid;
    if (mid == null) return;
    await Get.toNamed('/member?mid=$mid');
  }

  @override
  Widget build(BuildContext context) {
    final item = this.item;
    final video = item.video;
    final bottom = MediaQuery.paddingOf(context).bottom;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // 单击隐藏/显示界面元素（画面本身不缩放不位移），双击暂停/播放。
      // 两者同时注册时单击要等双击超时才触发，这是为了不丢双击暂停；
      // 按钮自己会消费点击，点按钮不会把界面收起来。
      onTap: controller.toggleUi,
      onDoubleTap: controller.togglePlay,
      // 长按 2 倍速，松手恢复
      onLongPressStart: (_) => controller.startBoost(),
      onLongPressEnd: (_) => controller.endBoost(),
      onLongPressCancel: controller.endBoost,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 封面先垫底，视频首帧出来后会盖住；占位强制黑色避免露出灰白
          if (video.cover case final cover?)
            LayoutBuilder(
              builder: (context, constraints) => Center(
                child: NetworkImgLayer(
                  src: cover,
                  width: constraints.maxWidth,
                  height: constraints.maxWidth * 9 / 16,
                  borderRadius: BorderRadius.zero,
                  getPlaceHolder: () => const SizedBox(
                    width: double.infinity,
                    height: double.infinity,
                  ),
                ),
              ),
            ),
          Obx(() {
            final videoController = controller.videoController;
            if (!controller.playerReady.value ||
                videoController == null ||
                controller.currentIndex.value != index) {
              return const SizedBox.shrink();
            }
            return FittedBox(
              fit: BoxFit.contain,
              child: SimpleVideo(controller: videoController),
            );
          }),
          Obx(() {
            if (controller.currentIndex.value != index) {
              return const SizedBox.shrink();
            }
            if (controller.playError.value case final err?) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    err,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70),
                  ),
                ),
              );
            }
            if (!controller.isPlaying.value &&
                controller.position.value > Duration.zero) {
              return const Center(
                child: Icon(
                  Icons.play_arrow_rounded,
                  size: 72,
                  color: Colors.white70,
                ),
              );
            }
            return const SizedBox.shrink();
          }),
          // 长按加速提示
          Positioned(
            top: MediaQuery.paddingOf(context).top + 64,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Obx(
                () => controller.boosting.value
                    ? Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.fast_forward_rounded,
                                size: 16,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '${FollowFeedController.boostRate.toStringAsFixed(1)}x 加速中',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
          // 横屏视频画面正下方的「全屏」按钮
          LayoutBuilder(
            builder: (context, constraints) => Stack(
              children: [
                Obx(() {
                  if (controller.currentIndex.value != index ||
                      !controller.isLandscapeVideo ||
                      !controller.uiVisible.value) {
                    return const SizedBox.shrink();
                  }
                  final (w, h) = controller.videoSize.value;
                  final frameHeight = constraints.maxWidth * h / w;
                  return Positioned(
                    top: (constraints.maxHeight + frameHeight) / 2 + 12,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: OutlinedButton.icon(
                        onPressed: onFullscreen,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white54),
                          backgroundColor: Colors.black26,
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.fullscreen, size: 18),
                        label: const Text('全屏'),
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 260,
            child: Obx(
              () => controller.uiVisible.value
                  ? const IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Colors.black87],
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: bottom + 28,
            child: Obx(
              () => controller.uiVisible.value
                  ? _buildInfo(item)
                  : const SizedBox.shrink(),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: bottom,
            child: Obx(
              () => controller.uiVisible.value
                  ? _buildProgress(controller.currentIndex.value)
                  : const SizedBox.shrink(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfo(FollowFeedItem item) {
    final video = item.video;
    const style = TextStyle(color: Colors.white, shadows: _textShadow);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          onTap: _openAuthor,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  '@${video.ownerName ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style.copyWith(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text(
          video.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: style.copyWith(fontSize: 15, height: 1.4),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Text(
              [
                if (video.view case final view?)
                  '${NumUtils.numFormat(view)}播放',
                if (video.danmu case final danmu?)
                  '${NumUtils.numFormat(danmu)}弹幕',
                ?video.durationText,
              ].join('  ·  '),
              style: style.copyWith(fontSize: 12, color: Colors.white70),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: _openDetail,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                visualDensity: VisualDensity.compact,
              ),
              icon: const Icon(Icons.open_in_full, size: 16),
              label: const Text('详情'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildProgress(int currentIndex) {
    if (currentIndex != index) return const SizedBox(height: 20);
    final total = controller.duration.value;
    final pos = controller.position.value;
    final max = total.inMilliseconds.toDouble();
    return SizedBox(
      height: 20,
      child: Row(
        children: [
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                SliderTheme(
                  data: const SliderThemeData(
                    trackHeight: 2,
                    thumbShape: RoundSliderThumbShape(enabledThumbRadius: 5),
                    overlayShape: RoundSliderOverlayShape(overlayRadius: 10),
                    activeTrackColor: Colors.white,
                    inactiveTrackColor: Colors.white24,
                    thumbColor: Colors.white,
                  ),
                  child: Slider(
                    value: max <= 0
                        ? 0
                        : pos.inMilliseconds.clamp(0, max).toDouble(),
                    max: max <= 0 ? 1 : max,
                    onChanged: max <= 0
                        ? null
                        : (v) => controller.seek(
                            Duration(milliseconds: v.round()),
                          ),
                  ),
                ),
                // 本地跳广识别到的广告段，在进度条对应位置染绿
                Obx(() {
                  final segments = controller.localSkipProgress;
                  if (segments.isEmpty) return const SizedBox.shrink();
                  return Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _LocalSkipMarkPainter(
                          segments: [...segments],
                        ),
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Text(
              '${DurationUtils.formatDuration(pos.inSeconds)}'
              ' / ${DurationUtils.formatDuration(total.inSeconds)}',
              style: const TextStyle(color: Colors.white70, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }
}

/// 在竖屏进度条上画本地跳广的绿色区间。
///
/// 只负责画线，不参与布局、不吃手势，所以不会影响 Slider 本身的拖动。
class _LocalSkipMarkPainter extends CustomPainter {
  _LocalSkipMarkPainter({required this.segments});

  final List<Segment> segments;

  /// Slider 轨道两侧留给滑块的空白，对齐用
  static const double _inset = 12;
  static const double _lineHeight = 2.5;

  @override
  void paint(Canvas canvas, Size size) {
    final usable = size.width - _inset * 2;
    if (usable <= 0) return;
    final top = (size.height - _lineHeight) / 2;
    const radius = Radius.circular(_lineHeight / 2);
    for (final segment in segments) {
      final left = _inset + segment.start.clamp(0.0, 1.0) * usable;
      final right = _inset + segment.end.clamp(0.0, 1.0) * usable;
      if (right - left < 1) continue;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(left, top, right, top + _lineHeight),
          radius,
        ),
        Paint()..color = segment.color,
      );
    }
  }

  @override
  bool shouldRepaint(_LocalSkipMarkPainter oldDelegate) =>
      oldDelegate.segments.length != segments.length ||
      !identical(oldDelegate.segments, segments);
}
