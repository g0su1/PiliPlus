import 'package:PiliPlus/services/local_sponsor/local_sponsor_detector.dart';
import 'package:PiliPlus/services/local_sponsor/local_sponsor_service.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';

/// 本地跳广的浮层提示，一共三态：
///
/// - [showAnalyzing]：刚打开视频、识别请求已发出时立即出现，常驻到结果回来
/// - [showResult]：识别完成，检测到广告 / 未识别到广告，5 秒后自动消失
/// - 点「×」随时关闭
///
/// 走 [SmartDialog] 的穿透模式，浮层之外的点击照常落到播放器上，不会挡住
/// 双击、亮度手势之类的操作。「未识别到广告」和「监测中」只在设置里打开
/// 「展示本地跳广分析弹窗」后出现。
abstract final class LocalSkipTip {
  static const String _tag = 'localSkipTip';

  /// 识别开始：立即弹「监测中」，不自动关闭，等结果把它替换掉
  static void showAnalyzing() {
    if (!Pref.localSkipDebug) return;
    SmartDialog.show(
      tag: _tag,
      keepSingle: true,
      usePenetrate: true,
      clickMaskDismiss: false,
      alignment: const Alignment(0, -0.62),
      builder: (_) => const _Card(
        icon: Icons.hourglass_top_rounded,
        iconColor: Color(0xFF64B5F6),
        title: '监测中',
        subtitle: '正在分析章节、评论、字幕与弹幕…',
      ),
    );
  }

  /// 识别完成：有结果就报区间，没结果时只在分析弹窗模式下提示
  static void showResult(
    List<LocalSkipSegment> segments, {
    LocalSkipReport? report,
  }) {
    if (segments.isEmpty) {
      if (!Pref.localSkipDebug) return;
      SmartDialog.show(
        tag: _tag,
        keepSingle: true,
        usePenetrate: true,
        clickMaskDismiss: false,
        alignment: const Alignment(0, -0.62),
        displayTime: const Duration(seconds: 5),
        builder: (_) => _Card(
          icon: Icons.search_off_rounded,
          iconColor: const Color(0xFFFFB74D),
          title: '未识别到广告',
          subtitle: report?.summary ?? '该视频没有可用的本地识别结果',
        ),
      );
      return;
    }

    SmartDialog.show(
      tag: _tag,
      keepSingle: true,
      usePenetrate: true,
      clickMaskDismiss: false,
      alignment: const Alignment(0, -0.62),
      displayTime: const Duration(seconds: 5),
      builder: (_) => _Card(
        icon: Icons.skip_next_rounded,
        iconColor: const Color(0xFF4CAF50),
        title: '检测到广告 ${_rangeText(segments)}',
        subtitle: '已加入空降助手，将自动跳过',
      ),
    );
  }

  static void dismiss() => SmartDialog.dismiss(tag: _tag);

  /// `0:30-1:08` / `1:02:05-1:03:10`，小时只在超过 1 小时时出现
  static String _rangeText(List<LocalSkipSegment> segments) {
    final ranges = segments
        .take(2)
        .map((e) => '${_fmt(e.startMs)}-${_fmt(e.endMs)}')
        .join('，');
    return segments.length > 2 ? '$ranges 等 ${segments.length} 段' : ranges;
  }

  static String _fmt(int ms) {
    final total = ms ~/ 1000;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final ss = s.toString().padLeft(2, '0');
    if (h > 0) return '$h:${m.toString().padLeft(2, '0')}:$ss';
    return '$m:$ss';
  }
}

class _Card extends StatelessWidget {
  const _Card({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Material(
        type: MaterialType.transparency,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 380),
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          decoration: BoxDecoration(
            color: const Color(0xE626282B),
            borderRadius: BorderRadius.circular(12),
            boxShadow: const [
              BoxShadow(color: Color(0x40000000), blurRadius: 12),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: iconColor),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xB3FFFFFF),
                        fontSize: 11,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const IconButton(
                onPressed: LocalSkipTip.dismiss,
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: Color(0xB3FFFFFF),
                ),
                visualDensity: VisualDensity.compact,
                tooltip: '关闭',
              ),
            ],
          ),
        ),
      ),
    );
  }
}
