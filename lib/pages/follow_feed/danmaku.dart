import 'dart:convert';

import 'package:PiliPlus/grpc/bilibili/community/service/dm/v1.pb.dart';
import 'package:PiliPlus/grpc/dm.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/pages/danmaku/danmaku_model.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_options.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/danmaku_utils.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:archive/archive.dart' show getCrc32;
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 竖屏流的弹幕：按 cid + 分段拉取，跟随播放器进度投放。
///
/// 逻辑与视频页的 PlDanmakuController 一致（分段缓存、按 0.1s 分桶、
/// 合并重复、彩色/权重过滤），但去掉了对 PlPlayerController 的依赖——
/// 它是全站单例，竖屏流用的是自己的 Player 实例。
class FeedDanmaku {
  FeedDanmaku(this.cid);

  final int cid;

  /// 第 0.1 秒 → 该时间点要投放的弹幕
  final Map<int, List<DanmakuElem>> _segs = {};
  final Set<int> _requested = {};

  DanmakuController<DanmakuExtra>? _ctrl;
  int _latestPos = -1;
  bool _playing = true;
  bool _disposed = false;

  DanmakuController<DanmakuExtra>? get controller => _ctrl;

  late final bool _isLogin = Accounts.main.isLogin;
  late final String _midHash = getCrc32(
    ascii.encode(Accounts.main.mid.toString()),
    0,
  ).toRadixString(16);

  /// DanmakuScreen 建好控制器后回调进来
  void attach(DanmakuController<DanmakuExtra> ctrl) {
    if (_disposed) return;
    _ctrl = ctrl;
    if (!_playing) ctrl.pause();
    // 新控制器没有历史弹幕，把已有分段丢给进度驱动重新投放
    _latestPos = -1;
  }

  /// 换一个渲染层接管（横屏全屏关闭后，竖屏层要重新 attach 新控制器）
  void reset() {
    _ctrl = null;
    _latestPos = -1;
  }

  void setPlaying(bool playing) {
    if (_playing == playing) return;
    _playing = playing;
    final ctrl = _ctrl;
    if (ctrl == null) return;
    if (playing) {
      ctrl.resume();
    } else {
      ctrl.pause();
    }
  }

  Future<void> query(int segmentIndex) async {
    if (_disposed || _requested.contains(segmentIndex)) return;
    _requested.add(segmentIndex);
    final res = await DmGrpc.dmSegMobile(
      cid: cid,
      segmentIndex: segmentIndex + 1,
    );
    if (_disposed) return;
    if (res case Success(:final response)) {
      _handle(response.elems);
    } else {
      // 失败后允许重试
      _requested.remove(segmentIndex);
    }
  }

  void _handle(List<DanmakuElem> elems) {
    if (elems.isEmpty) return;
    final merge = Pref.mergeDanmaku;
    final uniques = <String, DanmakuElem>{};
    for (final element in elems) {
      if (_isLogin) {
        element.isSelf = element.midHash == _midHash;
      }
      if (!element.isSelf && merge) {
        final elem = uniques[element.content];
        if (elem == null) {
          uniques[element.content] = element..count = 1;
        } else {
          elem.count++;
          continue;
        }
      }
      final pos = element.progress ~/ 100;
      (_segs[pos] ??= []).add(element);
    }
  }

  /// 播放进度驱动投放，节流方式与 PlDanmaku.videoPositionListen 相同
  void onPosition(Duration position) {
    if (_disposed || !_playing) return;
    final ctrl = _ctrl;
    if (ctrl == null) return;

    var current = position.inMilliseconds;
    current -= current % 100;
    if (current == _latestPos) return;
    _latestPos = current;

    final segment = DmUtils.calcSegment(current);
    if (!_requested.contains(segment)) {
      query(segment);
      return;
    }

    final list = _segs[current ~/ 100];
    if (list == null) return;
    final blockColorful = DanmakuOptions.blockColorful;
    final weight = DanmakuOptions.danmakuWeight;
    final showVip = Pref.showVipDanmaku;
    for (final e in list) {
      if (e.weight < weight) continue;
      if (e.mode == 7) {
        try {
          ctrl.addDanmaku(
            SpecialDanmakuContentItem.fromList(
              DmUtils.decimalToColor(e.color),
              e.fontsize.toDouble(),
              jsonDecode(e.content.replaceAll('\n', '\\n')),
              extra: VideoDanmaku(
                id: e.id.toInt(),
                mid: e.midHash,
                like: e.likeCount.toInt(),
              ),
            ),
          );
        } catch (_) {}
        continue;
      }
      ctrl.addDanmaku(
        DanmakuContentItem(
          e.content,
          color: blockColorful ? Colors.white : DmUtils.decimalToColor(e.color),
          type: DmUtils.getPosition(e.mode),
          isColorful: showVip && e.colorful == DmColorfulType.VipGradualColor,
          count: e.count > 1 ? e.count : null,
          selfSend: e.isSelf,
          extra: VideoDanmaku(
            id: e.id.toInt(),
            mid: e.midHash,
            like: e.likeCount.toInt(),
          ),
        ),
      );
    }
  }

  void dispose() {
    _disposed = true;
    _segs.clear();
    _requested.clear();
    _ctrl = null;
  }
}

/// 竖屏页/全屏页的弹幕渲染层：铺满整屏，透明度跟随开关
class FeedDanmakuLayer extends StatelessWidget {
  const FeedDanmakuLayer({
    super.key,
    required this.danmaku,
    required this.size,
    required this.enabled,
    required this.opacity,
  });

  final FeedDanmaku danmaku;
  final Size size;
  final RxBool enabled;
  final RxDouble opacity;

  @override
  Widget build(BuildContext context) {
    // 这个实例在 build 里只创建一次，Obx 重建时引用不变，
    // DanmakuScreen 的 State 因此不会被销毁重建
    final screen = DanmakuScreen<DanmakuExtra>(
      createdController: danmaku.attach,
      option: DanmakuOptions.get(notFullscreen: true, speed: 1.0),
      size: size,
    );
    return IgnorePointer(
      child: Obx(
        () => AnimatedOpacity(
          opacity: enabled.value ? opacity.value : 0,
          duration: const Duration(milliseconds: 100),
          child: screen,
        ),
      ),
    );
  }
}
