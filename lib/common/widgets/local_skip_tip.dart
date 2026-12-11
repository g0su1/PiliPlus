import 'package:PiliPlus/services/local_sponsor/local_sponsor_detector.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';

/// 本地跳广识别结果的浮层提示。
///
/// 只在识别到广告时出现一次，5 秒后自动消失，也可以点「×」立刻关掉。
/// 走 [SmartDialog] 的穿透模式，浮层之外的点击照常落到播放器上，
/// 不会因为这一小块提示挡住双击、亮度手势之类的操作。
abstract final class LocalSkipTip {
  static const String _tag = 'localSkipTip';

  static void show(List<LocalSkipSegment> segments) {
    if (segments.isEmpty) return;
    SmartDialog.show(
      tag: _tag,
      // 同一视频反复触发时只保留一个，避免叠成一摞
      keepSingle: true,
      // 穿透：不铺遮罩、不格挡下层手势
      usePenetrate: true,
      clickMaskDismiss: false,
      alignment: const Alignment(0, -0.62),
      displayTime: const Duration(seconds: 5),
      builder: (_) => _TipCard(segments: segments),
    );
  }

  static void dismiss() => SmartDialog.dismiss(tag: _tag);
}

class _TipCard extends StatelessWidget {
  const _TipCard({required this.segments});

  final List<LocalSkipSegment> segments;

  String get _rangeText {
    final ranges = segments
        .take(2)
        .map(
          (e) =>
              '${DurationUtils.formatDuration(e.startMs ~/ 1000)}'
              '-${DurationUtils.formatDuration(e.endMs ~/ 1000)}',
        )
        .join('，');
    return segments.length > 2 ? '$ranges 等 ${segments.length} 段' : ranges;
  }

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
              const Icon(
                Icons.skip_next_rounded,
                size: 20,
                color: Color(0xFF4CAF50),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '识别到广告，$_rangeText',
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
                    const Text(
                      '已加入空降助手，将自动跳过',
                      style: TextStyle(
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
