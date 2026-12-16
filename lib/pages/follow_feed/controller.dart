import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:PiliPlus/common/widgets/local_skip_tip.dart';
import 'package:PiliPlus/common/widgets/progress_bar/segment_progress_bar.dart';
import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/search.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/audio_normalization.dart';
import 'package:PiliPlus/models/common/video/video_type.dart';
import 'package:PiliPlus/models/home/rcmd/result.dart';
import 'package:PiliPlus/models/model_hot_video_item.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/models_new/video/video_detail/data.dart';
import 'package:PiliPlus/models_new/video/video_detail/stat_detail.dart';
import 'package:PiliPlus/pages/common/common_intro_controller.dart';
import 'package:PiliPlus/pages/follow_feed/danmaku.dart';
import 'package:PiliPlus/pages/video/introduction/ugc/widgets/triple_mixin.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_setting_sheet.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/services/local_sponsor/local_sponsor_detector.dart';
import 'package:PiliPlus/services/local_sponsor/local_sponsor_service.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/danmaku_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/global_data.dart';
import 'package:PiliPlus/utils/id_utils.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/screen_keep_on.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:get/get.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// 竖屏流里的一条视频：统一封装推荐流与热门流的字段差异
class FeedVideo {
  FeedVideo({
    required this.bvid,
    required this.title,
    required this.cover,
    this.cid,
    this.ownerName,
    this.ownerMid,
    this.view,
    this.danmu,
    this.durationText,
  });

  final String bvid;
  final String title;
  final String? cover;
  final int? cid;
  final String? ownerName;
  final int? ownerMid;
  final int? view;
  final int? danmu;
  final String? durationText;

  factory FeedVideo.fromRecommend(RcmdVideoItemAppModel item) => FeedVideo(
        bvid: item.bvid!,
        title: item.title,
        cover: item.cover,
        cid: item.cid,
        ownerName: item.owner.name,
        ownerMid: item.owner.mid,
        view: item.stat.view,
        danmu: item.stat.danmu,
        durationText: item.duration > 0
            ? DurationUtils.formatDuration(item.duration)
            : null,
      );

  factory FeedVideo.fromHot(HotVideoItemModel item) => FeedVideo(
        bvid: item.bvid!,
        title: item.title,
        cover: item.cover,
        cid: item.cid,
        ownerName: item.owner.name,
        ownerMid: item.owner.mid,
        view: item.stat.view,
        danmu: item.stat.danmu,
        durationText: item.duration > 0
            ? DurationUtils.formatDuration(item.duration)
            : null,
      );

  /// 由播放页的视频详情构造，作为竖屏流的第一条（继续播放当前视频）
  factory FeedVideo.fromDetail(VideoDetailData detail) => FeedVideo(
        bvid: detail.bvid!,
        title: detail.title ?? '',
        cover: detail.pic,
        cid: detail.cid,
        ownerName: detail.owner?.name,
        ownerMid: detail.owner?.mid,
        view: detail.stat?.view,
        danmu: detail.stat?.danmaku,
        durationText: (detail.duration ?? 0) > 0
            ? DurationUtils.formatDuration(detail.duration)
            : null,
      );
}

/// 竖屏流中可直接播放的一条投稿
class FollowFeedItem {
  FollowFeedItem({required this.video});

  final FeedVideo video;

  String get bvid => video.bvid;

  int? cid;
  bool? isVertical;

  /// 视频总时长（毫秒），解析播放地址时取得
  int? totalMs;

  /// 服务端历史播放进度（毫秒），解析播放地址时取得
  int? resumeAtMs;

  /// 解析好的播放地址，翻到该页前预取
  ({String video, String? audio, Volume? volume})? source;
  Future<String?>? _resolving;

  /// 稿件统计（点赞/投币/收藏数），进到这一条时拉取一次
  StatDetail? stat;

  /// 版权类型：2 为转载，转载稿只能投一个币
  int? copyright;

  /// 本条的互动状态，翻走再回来不用重新查
  bool? liked;
  int? coinCount;
  bool? faved;

  /// 互动状态是否已经从服务端拉过
  bool interactionLoaded = false;
}

class FollowFeedController extends GetxController
    with
        GetSingleTickerProviderStateMixin,
        TripleMixin,
        FavMixin,
        AudioNormalizationMixin {
  FollowFeedController({this.seed, this.startAt});

  /// 进入竖屏流前正在播放的视频，固定作为第一条，继续播放而不是换视频
  final FeedVideo? seed;

  /// 原播放器进度，第一条从中断处接着播
  final Duration? startAt;

  /// 只取 1080P 及以下，竖屏刷视频不需要更高清晰度，也省流量
  static const int _maxQn = 80;

  /// AVC 兼容性最好
  static const int _avcCodecId = 7;

  final RxList<FollowFeedItem> items = <FollowFeedItem>[].obs;
  final Rx<LoadingState<void>> state = LoadingState<void>.loading().obs;
  final RxInt currentIndex = 0.obs;
  final RxnString playError = RxnString();

  /// 推荐流游标（freshIdx）与热门流页码
  int _recommendIdx = 0;
  int _hotPage = 0;
  bool _hasMore = true;
  bool _isLoadingMore = false;

  /// 已出现过的 bvid，跨页去重
  final Set<String> _seen = <String>{};

  Player? player;
  VideoController? videoController;
  final RxBool playerReady = false.obs;
  final RxBool isPlaying = false.obs;
  final Rx<Duration> position = Duration.zero.obs;
  final Rx<Duration> duration = Duration.zero.obs;

  /// 本地跳广：当前这条识别出的广告片段（跳过判定用）
  List<LocalSkipSegment> _localSegments = const <LocalSkipSegment>[];

  /// 本地跳广：进度条上要染绿的比例区间
  final RxList<Segment> localSkipProgress = <Segment>[].obs;

  /// 换条视频就 +1，异步结果回来时对不上说明已经翻页，直接丢掉免得串台
  int _localSkipToken = 0;
  int _lastLocalSkipMs = -1;

  /// 当前视频的像素尺寸，用来判断是不是横屏视频
  final Rx<(int, int)> videoSize = (0, 0).obs;
  bool get isLandscapeVideo => videoSize.value.$1 > videoSize.value.$2;

  /// 弹幕开关与不透明度，与视频页共用同一份设置
  late final RxBool dmEnabled = Pref.enableShowDanmaku.obs;
  late final RxDouble dmOpacity = Pref.danmakuOpacity.obs;

  /// 当前视频的弹幕，切页时重建
  FeedDanmaku? dm;

  /// 弹幕层重建信号：换一条视频就 +1，让 DanmakuScreen 绑上新的控制器
  final RxInt dmTicket = 0.obs;

  void toggleDanmaku() {
    final value = !dmEnabled.value;
    dmEnabled.value = value;
    GStorage.setting.put(SettingBoxKey.enableShowDanmaku, value);
    if (value) {
      // 重新打开时补拉当前分段，并从当前位置立刻投放
      dm
        ?..query(DmUtils.calcSegment(position.value.inMilliseconds))
        ..onPosition(position.value);
    }
  }

  /// 弹幕设置：面板与视频页共用 danmaku_setting_sheet.dart
  void showDanmakuSetting(BuildContext context) {
    showDanmakuSettingSheet(
      showSheet: (builder) => PageUtils.showVideoBottomSheet(
        context,
        maxWidth: 512,
        child: StatefulBuilder(builder: builder),
      ),
      getController: () => dm?.controller,
      isFullScreen: false,
      speed: 1,
      opacity: dmOpacity,
    );
  }

  void _attachDanmaku(int index, Duration? start) {
    dm?.dispose();
    dm = null;
    final cid = index >= 0 && index < items.length ? items[index].cid : null;
    if (cid != null) {
      dm = FeedDanmaku(cid)
        ..setPlaying(_canAutoPlay)
        ..query(DmUtils.calcSegment(start?.inMilliseconds ?? 0));
    }
    dmTicket.value++;
  }

  /// 横屏全屏页打开时，竖屏页被盖住也不暂停
  bool inFullscreen = false;
  List<StreamSubscription>? _subscriptions;

  /// 防止快速翻页时旧请求覆盖新的播放
  int _playToken = 0;

  /// 当前已经 open 的那一条，避免同一条重复 open 导致从头开始
  int _playingIndex = -1;

  /// 进入前那条视频的原进度只用于首条，之后按历史进度续播
  bool _startAtConsumed = false;

  /// 系统播放通知里上一首/下一首需要驱动 PageView，由页面注入
  void Function(int index)? onRequestPage;

  /// 退出竖屏时把当前这条与进度交回给进入前的播放器（视频页）
  void Function(FollowFeedItem item, Duration position, bool playing)? onExit;

  /// 竖屏流在系统通知里的媒体 id
  static const String _feedTag = 'follow_feed';

  /// 屏幕常亮的持有者标识（竖屏页同时只存在一个控制器）
  static const String _feedWakeLockHolder = 'follow_feed';

  /// 暂停播放的原因：被别的页面盖住、app 进入后台
  final Set<String> _blockers = {};

  /// 用户单击暂停后，恢复可见时不自动续播
  bool _userPaused = false;

  bool get _canAutoPlay => _blockers.isEmpty && !_userPaused;

  /// 是否持有系统通知的控制权（被别的页面盖住时让出）
  bool _handlerBound = false;

  void setBlocked(String reason, bool blocked) {
    final changed = blocked ? _blockers.add(reason) : _blockers.remove(reason);
    if (!changed) return;
    // 被视频详情等页面盖住时交出通知，回来再取回，避免抢其它播放器的通知按钮
    if (reason == 'route') {
      if (blocked) {
        _releaseServiceHandler();
      } else {
        _bindServiceHandler();
        _showInNotification(_playingIndex);
      }
    }
    if (_canAutoPlay) {
      player?.play();
    } else {
      player?.pause();
    }
  }

  @override
  void onInit() {
    super.onInit();
    _initPlayer();
    refreshFeed();
  }

  Future<void> _initPlayer() async {
    final player = await Player.create(
      configuration: PlayerConfiguration(
        options: {
          if (Platform.isAndroid) 'ao': Pref.audioOutput,
        },
      ),
    );
    // 与主播放器一致：应用「播放器音量」设置，否则竖屏流按 100% 音量播，
    // 在用户把音量调低时会突然变大
    await setVolumeCapped(
      player,
      PlatformUtils.isMobile ? Pref.playerVolume / 100 : Pref.desktopVolume,
    );
    final videoController = await VideoController.create(player);
    if (isClosed) {
      player.dispose();
      return;
    }
    player
      ..setMediaHeader(userAgent: BrowserUa.pc, referer: HttpString.baseUrl)
      ..setPlaylistMode(.single);
    // 切换媒体时尽量复用音频输出与解码链（格式一致才生效），
    // 少了 AO 重建这一步，新视频前几帧的音频抖动/爆音会小很多
    try {
      player.setProperty('gapless-audio', 'weak');
    } catch (_) {
      // 平台不支持该属性时忽略，不影响播放
    }
    _subscriptions = [
      player.stream.playing.listen((e) {
        isPlaying.value = e;
        dm?.setPlaying(e);
        // 播放期间保持屏幕常亮。系统息屏是先降亮度再锁屏，
        // 拿到 KEEP_SCREEN_ON 后这两个动作都不会发生；
        // 暂停、被别的页面盖住或退出时立刻释放，避免白耗电
        if (e) {
          ScreenKeepOn.acquire(_feedWakeLockHolder);
        } else {
          ScreenKeepOn.release(_feedWakeLockHolder);
        }
        _reportPlaybackState();
      }),
      player.stream.position.listen((e) {
        position.value = e;
        // 关掉弹幕就不驱动，省掉按段拉取的请求
        if (dmEnabled.value) dm?.onPosition(e);
        _checkLocalSkip(e);
        _reportPlaybackState();
      }),
      player.stream.duration.listen((e) {
        duration.value = e;
        _refreshLocalProgress();
      }),
      player.stream.size.listen((e) => videoSize.value = e),
    ];
    this.player = player;
    this.videoController = videoController;
    playerReady.value = true;
    _bindServiceHandler();
    if (items.isNotEmpty) {
      _playAt(currentIndex.value);
    }
  }

  /// 接入 audio_service 的常驻通知：后台播放、通知栏上一首/下一首
  void _bindServiceHandler() {
    final handler = videoPlayerServiceHandler;
    if (handler == null) return;
    Future<void>? play() {
      _userPaused = false;
      return player?.play();
    }

    Future<void>? pause() {
      _userPaused = true;
      return player?.pause();
    }

    handler
      ..isPlaying = (() => isPlaying.value)
      ..onPlay = play
      ..onPause = pause
      ..onSeek = ((pos) => player?.seek(pos))
      ..onSkipToNext = (() => _step(1))
      ..onSkipToPrevious = (() => _step(-1));
    _handlerBound = true;
  }

  void _unbindServiceHandler() {
    _handlerBound = false;
    final handler = videoPlayerServiceHandler;
    if (handler == null) return;
    handler
      ..isPlaying = null
      ..onPlay = null
      ..onPause = null
      ..onSeek = null
      ..onSkipToNext = null
      ..onSkipToPrevious = null;
  }

  void _releaseServiceHandler() {
    _unbindServiceHandler();
    videoPlayerServiceHandler?.onFeedItemDispose(_feedTag);
  }

  void _step(int delta) {
    final next = currentIndex.value + delta;
    if (next < 0 || next >= items.length) return;
    final request = onRequestPage;
    if (request != null) {
      request(next);
    } else {
      onPageChanged(next);
    }
  }

  void _reportPlaybackState() {
    if (!_handlerBound) return;
    final handler = videoPlayerServiceHandler;
    final player = this.player;
    if (handler == null || player == null) return;
    final state = player.state;
    handler.onUpdateState(
      state.completed
          ? PlayerStatus.completed
          : state.playing
          ? PlayerStatus.playing
          : PlayerStatus.paused,
      state.buffering,
      false,
      position: state.position,
      speed: state.rate > 0 ? state.rate : 1,
    );
  }

  /// 通知栏展示当前这一条
  void _showInNotification(int index) {
    if (!_handlerBound) return;
    if (index < 0 || index >= items.length) return;
    final handler = videoPlayerServiceHandler;
    if (handler == null) return;
    final item = items[index];
    final totalMs = item.totalMs;
    handler.onFeedItemChange(
      id: _feedTag,
      title: item.video.title,
      artist: item.video.ownerName,
      cover: item.video.cover,
      duration: totalMs != null && totalMs > 0
          ? Duration(milliseconds: totalMs)
          : null,
    );
  }

  Future<void> refreshFeed() async {
    _cacheProgressAt(_playingIndex);
    _playingIndex = -1;
    _recommendIdx = 0;
    _hotPage = 0;
    _hasMore = true;
    _seen.clear();
    final seed = this.seed;
    // 预置到已见集合，随机列表里不会再出现当前这条
    if (seed != null) _seen.add(seed.bvid);
    state.value = LoadingState<void>.loading();
    final res = await _fetch();
    if (res case Error(:final errMsg)) {
      // 首条就是当前视频，推荐流拉取失败也不影响继续播放
      if (seed == null) {
        state.value = Error(errMsg);
        return;
      }
      items.assignAll([FollowFeedItem(video: seed)]);
    } else {
      items.assignAll([
        if (seed != null) FollowFeedItem(video: seed),
        ...(res as Success<List<FollowFeedItem>>).response,
      ]);
    }
    state.value = const Success(null);
    currentIndex.value = 0;
    if (items.isEmpty) {
      await player?.stop();
    } else {
      _playAt(0);
    }
  }

  Future<void> loadMore() async {
    if (!_hasMore || _isLoadingMore) return;
    _isLoadingMore = true;
    final res = await _fetch();
    if (res case Success(:final response)) {
      items.addAll(response);
    }
    _isLoadingMore = false;
  }

  /// 判定"看过"的下限：播放过 1 秒以上就不再推荐，太短多半是误触
  static const int _watchedMs = 1000;

  /// 一轮过滤后剩不下几条时会再拉，最多拉这么多轮
  static const int _fetchRounds = 4;

  /// 手头攒够这么多条就够刷了，不用继续拉
  static const int _minItems = 6;

  /// 本地已有播放记录的视频视为看过，不再推荐
  bool _isWatched(FeedVideo video) {
    final cid = video.cid;
    if (cid == null) return false;
    final pos = GStorage.watchProgress.get(cid.toString());
    return pos != null && pos >= _watchedMs;
  }

  /// 推荐流 + 热门流混合，去重、剔除看过的，然后打乱
  ///
  /// 剔除后可能剩不下几条，必要时多拉几轮，避免首页只剩当前这条
  Future<LoadingState<List<FollowFeedItem>>> _fetch() async {
    final picked = <FollowFeedItem>[];
    for (var round = 0; round < _fetchRounds; round++) {
      final res = await _fetchOnce();
      switch (res) {
        case Error(:final errMsg):
          if (picked.isEmpty) return Error(errMsg);
          return Success(picked);
        case Success(:final response):
          picked.addAll(response);
          if (picked.length >= _minItems || response.isEmpty || !_hasMore) {
            return Success(picked);
          }
        case Loading():
          break;
      }
    }
    return Success(picked);
  }

  Future<LoadingState<List<FollowFeedItem>>> _fetchOnce() async {
    final results = await Future.wait([
      VideoHttp.rcmdVideoListApp(freshIdx: _recommendIdx),
      VideoHttp.hotVideoList(pn: _hotPage + 1, ps: 20),
    ]);

    final recommend = results[0];
    final hot = results[1];
    if (recommend is Error && hot is Error) {
      return Error(recommend.errMsg ?? '获取视频列表失败');
    }

    final videos = <FeedVideo>[];
    if (recommend case Success<List<RcmdVideoItemAppModel>>(:final response)) {
      _recommendIdx++;
      for (final item in response) {
        if (item.bvid == null || item.goto == 'bangumi') continue;
        videos.add(FeedVideo.fromRecommend(item));
      }
    }
    if (hot case Success<List<HotVideoItemModel>>(:final response)) {
      _hotPage++;
      for (final item in response) {
        if (item.bvid == null) continue;
        videos.add(FeedVideo.fromHot(item));
      }
    }

    // 跨页去重 + 剔除看过的，最后打乱
    final fresh = <FeedVideo>[];
    var unseen = 0;
    for (final video in videos) {
      // 看过的也记进 _seen，免得每一轮反复拉回来
      if (!_seen.add(video.bvid)) continue;
      unseen++;
      if (!_isWatched(video)) fresh.add(video);
    }
    // 还有没有更多，看的是去重后的新条目，不是过滤后的
    _hasMore = unseen > 0;
    fresh.shuffle(Random());
    return Success(
      fresh.map((e) => FollowFeedItem(video: e)).toList(growable: true),
    );
  }

  void onPageChanged(int index) {
    if (_playingIndex >= 0 && _playingIndex != index) {
      _cacheProgressAt(_playingIndex);
    }
    currentIndex.value = index;
    _playAt(index);
    if (index >= items.length - 3) {
      loadMore();
    }
  }

  /// 把当前播放进度写回本地，下次刷到这条（或进入视频页）可以接着看
  void _cacheProgressAt(int index) {
    if (index < 0 || index >= items.length) return;
    final cid = items[index].cid;
    // 优先取播放器真实位置，position.value 可能比实际滞后
    final pos = player?.state.position ?? position.value;
    if (cid == null || pos <= Duration.zero) return;
    GStorage.watchProgress.put(cid.toString(), pos.inMilliseconds);
  }

  /// 这一条该从哪里起播：首条沿用原播放器进度，其余查历史播放位置
  Duration? _startFor(int index) {
    if (index == 0 && !_startAtConsumed) {
      _startAtConsumed = true;
      final startAt = this.startAt;
      if (startAt != null && startAt > Duration.zero) {
        final total = items[index].totalMs;
        // 原播放器已经播到结尾的，规规矩矩从头开始
        final finished =
            total != null && total > 0 && startAt.inMilliseconds >= total - 400;
        if (!finished) return startAt;
      }
    }
    final item = items[index];
    final cid = item.cid;
    final resumeMs = cid == null
        ? item.resumeAtMs
        : GStorage.watchProgress.get(cid.toString()) ?? item.resumeAtMs;
    if (resumeMs == null || resumeMs <= 0) return null;
    final total = item.totalMs;
    // 上次已经看到结尾的，规规矩矩从头开始
    if (total != null && total > 0 && resumeMs >= total - 400) return null;
    return Duration(milliseconds: resumeMs);
  }

  /// 本地纯规则识别当前这条视频的广告片段。
  ///
  /// 识别只是把数据算出来，跳过行为由 [_checkLocalSkip] 在播放位置回调里完成，
  /// 与视频页那边复用同一套 [LocalSponsorService] 与 [LocalSkipTip]。
  void _queryLocalSkip(int index) {
    final token = ++_localSkipToken;
    _localSegments = const <LocalSkipSegment>[];
    localSkipProgress.clear();
    if (!Pref.enableLocalSkip) return;
    final item = items[index];
    final cid = item.cid;
    if (cid == null || cid <= 0) return;

    // 分析弹窗模式下先立刻告诉用户"在分析"
    final analyze = Pref.localSkipDebug;
    if (analyze) LocalSkipTip.showAnalyzing();

    LocalSponsorService.resolve(
      bvid: item.bvid,
      cid: cid,
      // 竖屏流拿不到 aid，评论那一路数据缺失，其余几路照常
      aid: 0,
      durationSec: (item.totalMs ?? 0) / 1000,
      withAi: Accounts.main.isLogin,
      // 竖屏切换频繁，普通模式弹幕只取最像的两段；严格模式会扫描全段
      maxDanmakuSegments: 2,
      strict: Pref.localSkipStrict,
    ).then((segments) {
      if (isClosed) return;
      if (token != _localSkipToken) {
        if (analyze) LocalSkipTip.dismiss();
        return;
      }
      if (segments.isEmpty) {
        LocalSkipTip.showResult(
          segments,
          report: LocalSponsorService.lastReport,
        );
        return;
      }
      _localSegments = segments;
      _refreshLocalProgress();
      LocalSkipTip.showResult(segments, report: LocalSponsorService.lastReport);
    }).catchError((Object e) {
      // 失败也要收掉"监测中"，不能让它一直挂着
      LocalSkipTip.showResult(const [], report: null);
      if (kDebugMode) debugPrint('local skip failed: $e');
    });
  }

  void _refreshLocalProgress() {
    final total = duration.value.inMilliseconds;
    if (total <= 0 || _localSegments.isEmpty) {
      localSkipProgress.clear();
      return;
    }
    localSkipProgress.assignAll(
      _localSegments.map(
        (e) => Segment(
          start: (e.startMs / total).clamp(0.0, 1.0),
          end: (e.endMs / total).clamp(0.0, 1.0),
          color: const Color(0xFF00D400),
        ),
      ),
    );
  }

  /// 播放位置进入广告片段就跳过，语义上等同于空降助手的「总是跳过」
  void _checkLocalSkip(Duration pos) {
    if (_localSegments.isEmpty) return;
    final ms = pos.inMilliseconds;
    if (ms == _lastLocalSkipMs) return;
    _lastLocalSkipMs = ms;
    for (final seg in _localSegments) {
      if (ms >= seg.startMs && ms < seg.endMs - 400) {
        player?.seek(Duration(milliseconds: seg.endMs));
        break;
      }
    }
  }

  Future<void> _playAt(int index) async {
    final player = this.player;
    if (player == null || index >= items.length) return;
    // 这一条已经在播（例如从横屏全屏返回、PageView 复用当前页），
    // 再 open 一次会退回开头，这里只恢复播放
    if (_playingIndex == index && playError.value == null) {
      if (_canAutoPlay && !player.state.playing) player.play();
      return;
    }
    final token = ++_playToken;
    playError.value = null;
    _playingIndex = -1;
    // 换条视频时别把加速带到下一条
    await endBoost();
    // 先暂停而不是 stop()：解析地址有网络耗时，不暂停上一条会一直出声；
    // 但 stop() 会把 mpv 的音频输出整个关掉，下次 open 要重建 AO、重新填缓冲，
    // 切换瞬间的前几帧就容易抖。pause 只停送数据，AO 还热着。
    await player.pause();

    final item = items[index];
    final err = await _resolve(item);
    if (token != _playToken || isClosed) return;
    if (err != null) {
      playError.value = err;
      return;
    }
    final source = item.source!;
    String url = source.video;
    final extras = <String, String>{};
    // 与 PlPlayerController 相同：用 edl 把 DASH 的音视频流合并成一个媒体
    if (source.audio case final audio?) {
      url =
          'edl://!no_chapters;%${url.length}%$url;'
          '!new_stream;!no_chapters;%${audio.length}%$audio';
      // 与主播放器一致：开启「音量均衡」时对 DASH 音轨套 lavfi-complex 归一化，
      // 否则竖屏流播的是原始响度，会比详情页突然大
      audioFilterExtras(source.volume, map: extras);
    }
    _userPaused = false;
    _playingIndex = index;
    // 互动状态跟着换成这一条，统计数字异步补齐，不挡起播
    _applyInteraction(item);
    _loadInteraction(item);
    _showInNotification(index);
    final start = _startFor(index);
    // 清空上一条的进度显示放在 open 之后由流事件填，这里只重置画面状态
    position.value = Duration.zero;
    duration.value = Duration.zero;
    videoSize.value = (0, 0);
    // start 交给 mpv 解码前定位，比 open 之后再 seek 可靠；
    // 直接把新媒体 open 上去覆盖旧的，不经过 stop 那条关音频输出的路
    await player.open(
      Media(url, start: start, extras: extras.isEmpty ? null : extras),
      play: _canAutoPlay,
    );
    // 弹幕跟着这一条一起换，从实际起播位置所在分段开始拉
    _attachDanmaku(index, start);
    // 本地跳广：换条视频就重新识别一次
    _queryLocalSkip(index);

    // 顺手预取后面两条的播放地址：地址在手时切页只需 open，
    // 解析耗时被吃掉，切换时的空档和音频抖动都会小很多
    for (var i = index + 1; i <= index + 2 && i < items.length; i++) {
      _resolve(items[i]);
    }
  }

  /// 获取 cid 与播放地址，失败时返回错误信息
  Future<String?> _resolve(FollowFeedItem item) {
    if (item.source != null) return Future.value();
    return item._resolving ??= _doResolve(item).whenComplete(
      () => item._resolving = null,
    );
  }

  Future<String?> _doResolve(FollowFeedItem item) async {
    if (item.cid == null) {
      final page = await SearchHttp.ab2cWithDimension(bvid: item.bvid);
      if (page == null) return '获取视频信息失败';
      item
        ..cid = page.cid
        ..isVertical = page.dimension?.isVertical;
    }
    final res = await VideoHttp.videoUrl(
      bvid: item.bvid,
      cid: item.cid!,
      qn: _maxQn,
      tryLook: false,
      videoType: VideoType.ugc,
    );
    switch (res) {
      case Success(:final response):
        final source = _pickSource(response);
        if (source == null) return '没有可播放的视频流';
        item
          ..source = source
          ..totalMs = response.timeLength
          ..resumeAtMs = response.lastPlayTime;
        return null;
      case Error(:final errMsg):
        return errMsg ?? '获取播放地址失败';
      case Loading():
        return '获取播放地址失败';
    }
  }

  static ({String video, String? audio, Volume? volume})? _pickSource(
    PlayUrlModel data,
  ) {
    final dash = data.dash;
    if (dash?.video case final videos? when videos.isNotEmpty) {
      final candidates = videos.where((e) => e.quality.code <= _maxQn);
      final pool = candidates.isEmpty ? videos : candidates;
      final avc = pool.where((e) => e.codecid == _avcCodecId);
      final video = (avc.isEmpty ? pool : avc).reduce(
        (a, b) => a.quality.code >= b.quality.code ? a : b,
      );
      final audios = dash!.audio;
      final audio = audios == null || audios.isEmpty
          ? null
          : audios.reduce((a, b) => a.id >= b.id ? a : b);
      return (
        video: VideoUtils.getCdnUrl(video.playUrls),
        audio: audio == null
            ? null
            : VideoUtils.getCdnUrl(audio.playUrls, isAudio: true),
        volume: data.volume,
      );
    }
    if (data.durl case final durl? when durl.isNotEmpty) {
      return (
        video: VideoUtils.getCdnUrl(durl.first.playUrls),
        audio: null,
        volume: data.volume,
      );
    }
    return null;
  }

  void togglePlay() {
    _userPaused = isPlaying.value;
    player?.playOrPause();
  }

  void seek(Duration to) => player?.seek(to);

  // ── 互动：点赞 / 投币 / 收藏 ──────────────────────────────
  //
  // 操作与状态都复用正常模式的 TripleMixin / FavMixin，
  // 连收藏夹选择面板、投币面板都是同一套页面，
  // 这里只多一层「把当前这一条的缓存状态同步到 UI 用的 Rx」的逻辑。

  /// 界面元素（按钮、文字、进度条）是否显示；画面本身不缩放不位移
  final RxBool uiVisible = true.obs;

  void toggleUi() {
    uiVisible.value = !uiVisible.value;
  }

  /// item 上的计数字段不是 Rx，操作完换一下这个信号让界面重读
  final RxInt statTicket = 0.obs;

  /// 当前正在播的那一条，供界面读统计数字
  FollowFeedItem? get currentItem {
    final index = currentIndex.value;
    return index >= 0 && index < items.length ? items[index] : null;
  }

  @override
  bool get isLogin => Accounts.main.isLogin;

  @override
  int get copyright => currentItem?.copyright ?? 1;

  @override
  (Object, int) get getFavRidType {
    final item = currentItem;
    return (item == null ? 0 : IdUtils.bv2av(item.bvid), 2);
  }

  /// 当前这一条的统计，供 FavMixin 的收藏计数更新
  StatDetail? getStat() => currentItem?.stat;

  @override
  void updateFavCount(int count) {
    if (currentItem?.stat case final stat?) stat.favorite += count;
  }

  /// hasLike / coinNum / hasFav 是 controller 级单例，切页要换成当前条的值
  void _applyInteraction(FollowFeedItem item) {
    hasLike.value = item.liked ?? false;
    coinNum.value = item.coinCount ?? 0;
    hasFav.value = item.faved ?? false;
  }

  /// 拉这一条的统计数字与互动状态，结果缓存到 item
  Future<void> _loadInteraction(FollowFeedItem item) async {
    if (item.stat == null) {
      if (await VideoHttp.videoIntro(bvid: item.bvid)
          case Success(:final response)) {
        if (isClosed) return;
        item
          ..stat = response.stat
          ..copyright = response.copyright;
        statTicket.value++;
      }
    }
    if (item.interactionLoaded || !isLogin || isClosed) return;
    if (await VideoHttp.videoRelation(bvid: item.bvid)
        case Success(:final response)) {
      if (isClosed) return;
      item
        ..liked = response.like ?? false
        ..coinCount = (response.coin ?? 0).toInt()
        ..faved = response.favorite ?? false
        ..interactionLoaded = true;
      // 期间可能已经翻到别的条目，只同步还是当前条的情况
      if (identical(currentItem, item)) _applyInteraction(item);
      statTicket.value++;
    }
  }

  @override
  Future<void> actionLikeVideo() async {
    final item = currentItem;
    if (item == null) return;
    if (!isLogin) {
      SmartDialog.showToast('账号未登录');
      return;
    }
    final newVal = !hasLike.value;
    final res = await VideoHttp.likeVideo(bvid: item.bvid, type: newVal);
    if (res case Success(:final response)) {
      SmartDialog.showToast(newVal ? response : '取消赞');
      item.liked = newVal;
      hasLike.value = newVal;
      if (item.stat case final stat?) stat.like += newVal ? 1 : -1;
      statTicket.value++;
    } else {
      res.toast();
    }
  }

  @override
  Future<void> onPayCoin(int coin, bool coinWithLike) async {
    final item = currentItem;
    if (item == null) return;
    final res = await VideoHttp.coinVideo(
      bvid: item.bvid,
      multiply: coin,
      selectLike: coinWithLike ? 1 : 0,
    );
    if (res.isSuccess) {
      SmartDialog.showToast('投币成功');
      coinNum.value += coin;
      item.coinCount = coinNum.value.toInt();
      GlobalData().afterCoin(coin);
      if (item.stat case final stat?) stat.coin += coin;
      if (coinWithLike && !hasLike.value) {
        hasLike.value = true;
        item.liked = true;
        if (item.stat case final stat?) stat.like++;
      }
      statTicket.value++;
    } else {
      res.toast();
    }
  }

  @override
  Future<void> actionTriple() async {
    final item = currentItem;
    if (item == null) return;
    if (!isLogin) {
      SmartDialog.showToast('账号未登录');
      return;
    }
    if (hasLike.value && hasCoin && hasFav.value) {
      SmartDialog.showToast('已三连');
      return;
    }
    final res = await VideoHttp.ugcTriple(bvid: item.bvid);
    if (res case Success(:final response)) {
      final stat = item.stat;
      if (response.like == true && !hasLike.value) {
        hasLike.value = true;
        item.liked = true;
        stat?.like++;
      }
      if (response.coin == true && !hasCoin) {
        coinNum.value = 2;
        item.coinCount = 2;
        GlobalData().afterCoin(2);
        stat?.coin += 2;
      }
      if (response.fav == true && !hasFav.value) {
        hasFav.value = true;
        item.faved = true;
        stat?.favorite++;
      }
      statTicket.value++;
      SmartDialog.showToast(hasCoin ? '三连成功' : '投币失败');
    } else {
      res.toast();
    }
  }

  /// 长按加速的倍速
  static const double boostRate = 2.0;

  /// 是否处于长按加速中
  final RxBool boosting = false.obs;

  /// 加速前的倍速，松手原样还回去
  double _rateBeforeBoost = 1.0;

  Future<void> startBoost() async {
    final player = this.player;
    if (player == null || boosting.value) return;
    _rateBeforeBoost = player.state.rate > 0 ? player.state.rate : 1.0;
    boosting.value = true;
    HapticFeedback.mediumImpact();
    await player.setRate(boostRate);
  }

  Future<void> endBoost() async {
    if (!boosting.value) return;
    boosting.value = false;
    final player = this.player;
    if (player == null) return;
    await player.setRate(_rateBeforeBoost);
  }

  @override
  void onClose() {
    final index = _playingIndex;
    // 先取播放器真实状态，dispose 之后就读不到了
    final pos = player?.state.position ?? position.value;
    final playing = player?.state.playing ?? isPlaying.value;
    _cacheProgressAt(index);
    _releaseServiceHandler();
    _playToken++;
    dm?.dispose();
    dm = null;
    dmTicket.value++;
    for (final e in _subscriptions ?? const <StreamSubscription>[]) {
      e.cancel();
    }
    // 页面退出后没人再需要竖屏流的常亮，显式释放一次兜底
    ScreenKeepOn.release(_feedWakeLockHolder);
    player?.dispose();
    // 释放自己的音源之后再把进度交给视频页，避免两个播放器短暂同时出声
    if (index >= 0 && index < items.length && pos > Duration.zero) {
      onExit?.call(items[index], pos, playing);
    }
    super.onClose();
  }
}
