/*
 * This file is part of PiliPlus
 *
 * PiliPlus is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * PiliPlus is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with PiliPlus.  If not, see <https://www.gnu.org/licenses/>.
 */

/// 本地纯规则广告片段检测。
///
/// 移植自 BiliPai 的 `LocalSponsorDetector.kt`（纯规则实现，不依赖 tflite /
/// onnxruntime / 任何第三方空降助手服务器）。输入全部来自视频播放时本来就会
/// 拿到的数据：
///
/// - 章节（playurl 的 `view_points`）
/// - AI 总结大纲（`/x/web-interface/view/conclusion/get`）
/// - 热门评论 / 置顶评论里的时间戳与"空降"提示
/// - 字幕（CC 字幕的 from/to/content）
/// - 弹幕（按分段拉取，"空降"弹幕与"恰饭/欢迎回来"簇）
///
/// 与上游的差异：上游会额外产出片头/片尾/三连提示/下期预告等类别，本移植只
/// 保留**可自动跳过**的广告类片段（含评论、弹幕给出的"正片从这里开始"空降点），
/// 因为片头片尾属于用户观看习惯问题，不该由广告拦截逻辑代劳。
library;

import 'dart:math' as math;

import 'package:PiliPlus/models_new/reply/reply.dart';
import 'package:PiliPlus/models_new/reply/upper.dart';
import 'package:PiliPlus/models_new/video/video_ai_conclusion/data.dart';
import 'package:PiliPlus/models_new/video/video_play_info/view_point.dart';
import 'package:collection/collection.dart' show IterableExtension;

/// 进度条上标记本地识别结果的绿色（不带 alpha，用时自己补 0xFF）
const int localSkipColorValue = 0xFF4CAF50;

/// 片段来源，用于界面提示与置信度加权
enum LocalSkipSource { chapter, ai, comment, subtitle, danmaku }

extension LocalSkipSourceLabel on LocalSkipSource {
  String get label => switch (this) {
    LocalSkipSource.chapter => '章节',
    LocalSkipSource.ai => 'AI总结',
    LocalSkipSource.comment => '评论',
    LocalSkipSource.subtitle => '字幕',
    LocalSkipSource.danmaku => '弹幕',
  };
}

/// 一段被判定为广告/恰饭的时间区间
class LocalSkipSegment {
  const LocalSkipSegment({
    required this.startMs,
    required this.endMs,
    required this.source,
    required this.confidence,
    required this.note,
  });

  final int startMs;
  final int endMs;
  final LocalSkipSource source;
  final double confidence;
  final String note;

  int get durationMs => endMs - startMs;

  bool contains(int ms) => ms >= startMs && ms < endMs;

  /// 随缓存一起落盘，供离线播放时复用（不依赖网络重新识别）
  Map<String, dynamic> toJson() => {
    'startMs': startMs,
    'endMs': endMs,
    'source': source.index,
    'confidence': confidence,
    'note': note,
  };

  static LocalSkipSegment? _fromCacheItem(dynamic item) {
    if (item is! Map<String, dynamic>) return null;
    final start = item['startMs'];
    final end = item['endMs'];
    if (start is! int || end is! int) return null;
    final sourceIndex = item['source'];
    final source = sourceIndex is int &&
            sourceIndex >= 0 &&
            sourceIndex < LocalSkipSource.values.length
        ? LocalSkipSource.values[sourceIndex]
        : LocalSkipSource.danmaku;
    return LocalSkipSegment(
      startMs: start,
      endMs: end,
      source: source,
      confidence: (item['confidence'] as num?)?.toDouble() ?? 0.8,
      note: item['note'] as String? ?? '',
    );
  }

  static List<LocalSkipSegment> fromCache(dynamic value) {
    if (value is! List) return const [];
    return value
        .map(_fromCacheItem)
        .whereType<LocalSkipSegment>()
        .toList(growable: false);
  }

  @override
  String toString() =>
      'LocalSkipSegment(${startMs}ms-${endMs}ms, ${source.name}, '
      '${confidence.toStringAsFixed(2)}, $note)';
}

/// 弹幕：时间戳 + 文本
class LocalDanmakuCue {
  const LocalDanmakuCue({required this.timeMs, required this.text});

  final int timeMs;
  final String text;
}

/// 字幕：起止时间 + 文本
class LocalSubtitleCue {
  const LocalSubtitleCue({
    required this.startMs,
    required this.endMs,
    required this.text,
  });

  final int startMs;
  final int endMs;
  final String text;
}

/// 评论：只保留规则用得到的字段
class LocalCommentInfo {
  const LocalCommentInfo({
    required this.rpid,
    required this.like,
    required this.message,
    this.isTop = false,
  });

  final int rpid;
  final int like;
  final String message;
  final bool isTop;

  factory LocalCommentInfo.fromReply(
    ReplyItemModel item, {
    bool isTop = false,
  }) => LocalCommentInfo(
    rpid: item.rpid ?? 0,
    like: item.like ?? 0,
    message: item.content?.message ?? '',
    isTop: isTop || item.upAction?.like == true,
  );

  factory LocalCommentInfo.fromUpper(Upper item) => LocalCommentInfo(
    rpid: item.rpid ?? 0,
    like: item.like ?? 0,
    message: item.content?.message ?? '',
    isTop: true,
  );
}

/// 评论里的"空降坐标"，弹幕检测要拿它做交叉验证
class LocalCommentJumpHint {
  const LocalCommentJumpHint({
    required this.targetSec,
    required this.likes,
    required this.isTop,
    required this.snippet,
  });

  final double targetSec;
  final int likes;
  final bool isTop;
  final String snippet;
}

enum _Cat { sponsor, intro, outro, interaction, preview }

// ── 正则 ────────────────────────────────────────────────────────────────
//
// 时间戳只认 冒号 形式（B站评论区/弹幕的习惯），且要求前后不粘连数字或冒号，
// 否则 "1080:30" 之类的分辨率、URL 里的端口会被误判。

final _timestampToken = RegExp(
  r'(?<![\d:])(\d{1,3})[：:](\d{2})(?:[：:](\d{2}))?(?![\d:])',
);

final _rangeSeparator = RegExp(
  r'(?<![\d:])(\d{1,3})[：:](\d{2})(?:[：:](\d{2}))?\s*'
  r'(?:-|~|～|—|–|至|到|->|→)\s*'
  r'(\d{1,3})[：:](\d{2})(?:[：:](\d{2}))?(?![\d:])',
);

final _sponsorLabel = RegExp(
  r'(恰饭|硬广|软广|商单|金主|赞助|商业推广|品牌合作|广告时间|推广时间|好物推荐|带货|sponsor|paid\s*promotion|ad\s*break)',
  caseSensitive: false,
);

final _shortSponsorLabel = RegExp(r'(广告|推广)', caseSensitive: false);

final _interactionLabel = RegExp(r'(一键三连|求三连|求关注|求点赞|互动提醒|三连提示)');
final _previewLabel = RegExp(r'(下期预告|本集预告|前情回顾|内容回顾|精彩回顾)');

final _introLabel = RegExp(
  r'(片头|片头动画|开场动画|开场白|前情提要|intro|opening|\bop\b)',
  caseSensitive: false,
);

final _outroLabel = RegExp(
  r'(片尾|片尾动画|结束画面|鸣谢|致谢|尾声|outro|ending|\bed\b)',
  caseSensitive: false,
);

final _jumpKeyword = RegExp(r'(空降|指路|正片|跳过|恰饭|广告|商单|片头|片尾|回来)');
final _introContext = RegExp(r'(片头|op|开场|前戏|正片|废话|片头曲)', caseSensitive: false);
final _sponsorContext = RegExp(
  r'(恰饭|广告|商单|推广|赞助|金主|硬广|软广)',
  caseSensitive: false,
);

final _subtitleOpener = RegExp(
  r'(本期视频由|本视频由|感谢.{0,12}(赞助|支持|金主|爸爸)|本[期集].{0,5}(商业合作|品牌合作)|本[期集]的赞助商|本[期集].{0,8}(由|为).{0,12}(赞助|冠名)|插播一条|先给大家安利|先向大家推荐|分享一个好物|来聊聊.{0,8}这款)',
);

final _subtitleBody = RegExp(
  r'(评论区置顶|置顶链接|下方链接|点击链接|小程序|领券|优惠券|专属优惠|优惠码|专属链接|活动链接|折扣|限时|下单|旗舰店|补贴|好物|性价比|官网|京东|淘宝|天猫|拼多多)',
);

final _subtitleReturn = RegExp(
  r'(言归正传|回到正题|回归正题|回到(视频|本期|这期)主题|话不多说|下面正式开始|进入正题|继续正片|我们继续|接着说|接着往下)',
);

final _danmakuAdStart = RegExp(r'(恰饭|硬广|软广|商单|金主|广告时间|防不胜防|猝不及防|来了来了|开始恰饭)');
final _danmakuAdEnd = RegExp(r'(欢迎回来|空降成功|感谢指路|恰完了|正片开始|广告结束)');
final _danmakuJumpHint = RegExp(r'(空降|指路|正片|回来|跳过|恰完)');

/// 严格模式：中插口播广告的弹幕信号。
///
/// 知识区/历史区视频的观众很少发「空降 xx:xx」，而是直接调侃「感谢甲方爸爸」
/// 「小吏只有在广告阶段才露真脸」，这些说法原来的词表一个都不认识。
/// 这里只收带广告语义的组合词（不收裸「广告」「爸爸」这类容易误伤的词）。
final _strictAdStart = RegExp(
  r'(甲方|打钱|广告阶段|恰饭|硬广|软广|商单|金主|赞助|商业合作|'
  r'推广|植入|口播|支持一把|下单|领券|优惠码|专属链接)',
);
final _strictAdEnd = RegExp(
  r'(欢迎回来|空降成功|感谢指路|恰完了|正片开始|广告结束|'
  r'没钱了|言归正传|回到正片|继续正片)',
);
final _strictAdStrong = RegExp(
  r'(甲方|打钱|广告阶段|恰饭|硬广|软广|商单|金主|赞助|商业合作|植入|口播)',
);

String _snippet(String text, [int limit = 28]) {
  final t = text.trim();
  return t.length <= limit ? t : t.substring(0, limit);
}

/// mm:ss 或 hh:mm:ss → 秒；分/秒越界视为无效
double? _parseClock(String a, String b, [String? c]) {
  final first = int.tryParse(a);
  final second = int.tryParse(b);
  if (first == null || second == null) return null;
  if (c == null || c.isEmpty) {
    if (second > 59) return null;
    return (first * 60 + second).toDouble();
  }
  final third = int.tryParse(c);
  if (third == null || second > 59 || third > 59) return null;
  return (first * 3600 + second * 60 + third).toDouble();
}

/// 从一段文字里取第一个可信的时间戳（弹幕/评论的"空降点"）
double? _firstTimestampSec(String text) {
  for (final m in _timestampToken.allMatches(text)) {
    final sec = _parseClock(
      m.group(1)!,
      m.group(2)!,
      m.group(3),
    );
    if (sec != null && sec > 0) return sec;
  }
  return null;
}

_Cat? _classify(
  String raw,
  double startSec,
  double durationSec, {
  bool strictShort = true,
}) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  if (_sponsorLabel.hasMatch(text)) return _Cat.sponsor;
  if (_shortSponsorLabel.hasMatch(text) && (!strictShort || text.length <= 16)) {
    return _Cat.sponsor;
  }
  if (_interactionLabel.hasMatch(text)) return _Cat.interaction;
  if (_previewLabel.hasMatch(text)) return _Cat.preview;
  final nearStart =
      durationSec <= 0 || startSec <= math.max(240, durationSec * 0.35);
  if (nearStart && _introLabel.hasMatch(text)) return _Cat.intro;
  final nearEnd = durationSec <= 0 || startSec >= durationSec * 0.55;
  if (nearEnd && _outroLabel.hasMatch(text)) return _Cat.outro;
  return null;
}

/// 纯规则检测入口
abstract final class LocalSponsorRules {
  /// 章节标题里的"恰饭""广告"等标注
  static List<LocalSkipSegment> fromChapters(
    List<ViewPoint>? chapters,
    double durationSec,
  ) {
    if (chapters == null || chapters.isEmpty) return const [];
    final effective = durationSec > 0
        ? durationSec
        : chapters
              .map((e) => (e.to ?? 0).toDouble())
              .fold<double>(0, math.max);
    final result = <LocalSkipSegment>[];
    for (final vp in chapters) {
      final start = (vp.from ?? 0).toDouble();
      final end = (vp.to ?? 0).toDouble();
      if (end <= start + 1) continue;
      final title = vp.content ?? '';
      final cat = _classify(title, start, effective);
      if (cat != _Cat.sponsor) continue;
      result.add(
        LocalSkipSegment(
          startMs: (start * 1000).round(),
          endMs: (end * 1000).round(),
          source: LocalSkipSource.chapter,
          // 章节标题只是标题，不能证明整段都可跳过
          confidence: 0.72,
          note: '章节: ${_snippet(title)}',
        ),
      );
    }
    return result;
  }

  /// AI 大纲里的分点总数，只用于诊断统计
  static int aiPointCount(AiConclusionData? data) {
    final outline = data?.modelResult?.outline;
    if (outline == null) return 0;
    var count = 0;
    for (final item in outline) {
      count += item.partOutline?.length ?? 0;
    }
    return count;
  }

  /// AI 总结大纲里的分段标题
  static List<LocalSkipSegment> fromAiConclusion(
    AiConclusionData? data,
    double durationSec,
  ) {
    final outline = data?.modelResult?.outline;
    if (outline == null || outline.isEmpty) return const [];

    final points = <({double sec, String title})>[];
    for (final item in outline) {
      final parts = item.partOutline;
      if (parts == null || parts.isEmpty) continue;
      for (final part in parts) {
        final sec = (part.timestamp ?? 0).toDouble();
        final content = (part.content ?? '').trim();
        final title = content.isEmpty ? (item.title ?? '').trim() : content;
        if (sec < 0 || title.isEmpty) continue;
        points.add((sec: sec, title: title));
      }
    }
    if (points.isEmpty) return const [];
    points.sort((a, b) => a.sec.compareTo(b.sec));

    final effective = durationSec > 0 ? durationSec : points.last.sec + 20;
    final result = <LocalSkipSegment>[];
    for (var i = 0; i < points.length; i++) {
      final point = points[i];
      final next = i + 1 < points.length ? points[i + 1].sec : effective;
      final endSec = math.min(next, effective);
      if (endSec - point.sec < 5) continue;
      final cat = _classify(point.title, point.sec, effective);
      if (cat != _Cat.sponsor) continue;
      // 粗粒度大纲可能把一整段正片误判进来，广告段超过 210s 不可信
      if (endSec - point.sec > 210) continue;
      result.add(
        LocalSkipSegment(
          startMs: (point.sec * 1000).round(),
          endMs: (endSec * 1000).round(),
          source: LocalSkipSource.ai,
          confidence: 0.85,
          note: 'AI总结: ${_snippet(point.title)}',
        ),
      );
    }
    return result;
  }

  /// 评论：显式区间 + "空降"坐标聚类
  static ({List<LocalSkipSegment> segments, List<LocalCommentJumpHint> hints})
  fromComments(
    List<LocalCommentInfo> replies,
    List<LocalCommentInfo> topReplies,
    double durationSec,
  ) {
    final merged = <int, LocalCommentInfo>{};
    for (final reply in [...topReplies, ...replies]) {
      final key = reply.rpid != 0 ? reply.rpid : reply.hashCode;
      merged.putIfAbsent(key, () => reply);
    }
    if (merged.isEmpty) {
      return (segments: const [], hints: const []);
    }

    final topIds = topReplies.map((e) => e.rpid).toSet();
    final segments = <LocalSkipSegment>[];
    final hints = <LocalCommentJumpHint>[];

    for (final reply in merged.values) {
      final message = reply.message.trim();
      if (message.isEmpty) continue;
      final isTop = reply.isTop || topIds.contains(reply.rpid);
      final lines = message
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty);

      for (final line in lines) {
        final hasKeyword = _jumpKeyword.hasMatch(line);
        final ranges = _rangeSeparator.allMatches(line).toList();
        if (!hasKeyword && ranges.isEmpty) continue;

        if (ranges.isNotEmpty) {
          for (final match in ranges) {
            final startSec = _parseClock(
              match.group(1)!,
              match.group(2)!,
              match.group(3),
            );
            final endSec = _parseClock(
              match.group(4)!,
              match.group(5)!,
              match.group(6),
            );
            if (startSec == null || endSec == null) continue;
            if (endSec <= startSec + 3) continue;
            if (durationSec > 0 && endSec > durationSec + 2) continue;

            final cat = _classify(
              line,
              startSec,
              durationSec,
              strictShort: false,
            );
            final looksSponsor =
                _sponsorContext.hasMatch(line) || line.contains('跳过');
            final looksIntro = _introContext.hasMatch(line) && startSec <= 30;
            if (cat != _Cat.sponsor && !looksSponsor && !looksIntro) continue;

            final clampedEnd = durationSec > 0
                ? math.min(endSec, durationSec)
                : endSec;
            final confidence = (0.84 +
                    (isTop ? 0.08 : (reply.like >= 50 ? 0.05 : 0)))
                .clamp(0.0, 0.95)
                .toDouble();
            segments.add(
              LocalSkipSegment(
                startMs: (startSec * 1000).round(),
                endMs: (clampedEnd * 1000).round(),
                source: LocalSkipSource.comment,
                confidence: confidence,
                note: '评论指路: ${_snippet(line)}',
              ),
            );
          }
          continue;
        }

        if (!hasKeyword) continue;
        final tokens = _timestampToken.allMatches(line).toList();
        if (tokens.length != 1) continue;
        final targetSec = _firstTimestampSec(line);
        if (targetSec == null || targetSec < 5) continue;
        if (durationSec > 0 && targetSec >= durationSec - 2) continue;
        hints.add(
          LocalCommentJumpHint(
            targetSec: targetSec,
            likes: reply.like,
            isTop: isTop,
            snippet: _snippet(line),
          ),
        );
      }
    }

    // 同一目标 ±4s 归为一簇，簇内条数/点赞决定可信度
    final clusters = <List<LocalCommentJumpHint>>[];
    final sorted = [...hints]..sort((a, b) => a.targetSec.compareTo(b.targetSec));
    for (final hint in sorted) {
      final cluster = clusters.firstWhereOrNull(
        (e) => (e.first.targetSec - hint.targetSec).abs() <= 4,
      );
      if (cluster == null) {
        clusters.add([hint]);
      } else {
        cluster.add(hint);
      }
    }

    for (final cluster in clusters) {
      final best = cluster.reduce(
        (a, b) =>
            (a.isTop ? 10000 : 0) + a.likes >= (b.isTop ? 10000 : 0) + b.likes
            ? a
            : b,
      );
      final targetSec =
          cluster.fold<double>(0, (sum, e) => sum + e.targetSec) /
          cluster.length;
      final hasConsensus =
          cluster.length >= 2 || best.isTop || best.likes >= 50;
      // 单条无人附和的"空降"不直接静默跳掉一段画面，至少要有人附和
      if (!hasConsensus) continue;
      final earlyWindow =
          targetSec <= 150 &&
          (durationSec <= 0 || targetSec <= durationSec * 0.35);
      if (!earlyWindow) continue;
      segments.add(
        LocalSkipSegment(
          startMs: 0,
          endMs: (targetSec * 1000).round(),
          source: LocalSkipSource.comment,
          confidence: 0.85,
          note: '评论空降(${cluster.length}条): ${best.snippet}',
        ),
      );
    }

    return (segments: segments, hints: hints);
  }

  /// 字幕：赞助开场白 + 推广内容窗口，到下一位"言归正传"为止
  static List<LocalSkipSegment> fromSubtitles(
    List<LocalSubtitleCue> cues,
    double durationSec,
  ) {
    if (cues.isEmpty) return const [];
    final sorted = [...cues]..sort((a, b) => a.startMs.compareTo(b.startMs));

    final results = <LocalSkipSegment>[];
    var i = 0;
    while (i < sorted.length) {
      final cue = sorted[i];
      final hasOpener = _subtitleOpener.hasMatch(cue.text);
      final hasBody = _subtitleBody.hasMatch(cue.text);
      if (!hasOpener && !hasBody) {
        i++;
        continue;
      }

      final startSec = cue.startMs / 1000;
      var endSec = cue.endMs / 1000;
      var lastPromoSec = endSec;
      var promoCount = 1;
      var explicitOpener = hasOpener;
      var returnedToTopic = false;
      var hasFollowup = false;
      var nonPromoStreak = 0;
      var j = i + 1;

      while (j < sorted.length) {
        final next = sorted[j];
        final nextStart = next.startMs / 1000;
        final nextEnd = next.endMs / 1000;
        if (nextStart - startSec > 165) break;

        if (_subtitleReturn.hasMatch(next.text)) {
          endSec = nextStart;
          returnedToTopic = true;
          break;
        }
        final nextOpener = _subtitleOpener.hasMatch(next.text);
        final nextBody = _subtitleBody.hasMatch(next.text);
        if (nextOpener || nextBody) {
          if (nextOpener) explicitOpener = true;
          if (nextBody) hasFollowup = true;
          promoCount++;
          nonPromoStreak = 0;
          lastPromoSec = nextEnd;
          endSec = nextEnd;
        } else {
          nonPromoStreak++;
          if (nextStart - lastPromoSec >= 12 || nonPromoStreak >= 4) {
            endSec = lastPromoSec;
            break;
          }
        }
        j++;
      }

      final length = endSec - startSec;
      final minimum = (hasOpener && hasFollowup && returnedToTopic) ? 4.0 : 8.0;
      if (length >= minimum &&
          length <= 165 &&
          (explicitOpener || promoCount >= 2)) {
        results.add(
          LocalSkipSegment(
            startMs: (startSec * 1000).round(),
            endMs: (endSec * 1000).round(),
            source: LocalSkipSource.subtitle,
            confidence: (explicitOpener && promoCount >= 2) ? 0.78 : 0.65,
            note: '字幕识别: ${_snippet(cue.text, 24)}',
          ),
        );
        i = j;
        continue;
      }
      i++;
    }
    return results;
  }

  /// 弹幕："空降 xx:xx" 指向同一目标点的簇 + "恰饭/欢迎回来"起止簇
  static List<LocalSkipSegment> fromDanmaku(
    List<LocalDanmakuCue> danmakus,
    double durationSec,
    List<LocalCommentJumpHint> commentHints,
  ) {
    if (danmakus.isEmpty) return const [];
    final sorted = danmakus
        .where((e) => e.text.trim().isNotEmpty)
        .toList()
      ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    if (sorted.isEmpty) return const [];

    final result = <LocalSkipSegment>[];

    // 1) 空降弹幕：发布时刻 → 目标时刻，区间即广告/片头
    final jumps = <({double postSec, double targetSec, String text})>[];
    for (final cue in sorted) {
      if (!_danmakuJumpHint.hasMatch(cue.text)) continue;
      final targetSec = _firstTimestampSec(cue.text);
      if (targetSec == null) continue;
      final postSec = cue.timeMs / 1000;
      if (targetSec <= postSec + 5 || targetSec - postSec > 180) continue;
      if (durationSec > 0 && targetSec > durationSec + 1) continue;
      jumps.add((postSec: postSec, targetSec: targetSec, text: cue.text.trim()));
    }

    final targetClusters =
        <List<({double postSec, double targetSec, String text})>>[];
    for (final jump in jumps..sort((a, b) => a.targetSec.compareTo(b.targetSec))) {
      final cluster = targetClusters.firstWhereOrNull(
        (e) => (e.first.targetSec - jump.targetSec).abs() <= 4,
      );
      if (cluster == null) {
        targetClusters.add([jump]);
      } else {
        cluster.add(jump);
      }
    }

    final adStarts = sorted
        .where((e) => _danmakuAdStart.hasMatch(e.text))
        .map((e) => e.timeMs / 1000)
        .toList();
    final adEnds = sorted
        .where((e) => _danmakuAdEnd.hasMatch(e.text))
        .map((e) => e.timeMs / 1000)
        .toList();

    for (final cluster in targetClusters) {
      final targetSec =
          cluster.fold<double>(0, (sum, e) => sum + e.targetSec) /
          cluster.length;
      final earliestPost = cluster.map((e) => e.postSec).reduce(math.min);
      final matchedAdStart = adStarts.firstWhereOrNull(
        (t) => t >= targetSec - 165 && t <= earliestPost + 4,
      );
      final startSec = matchedAdStart == null
          ? earliestPost
          : math.min(earliestPost, matchedAdStart);
      if (cluster.length < 2 && matchedAdStart == null) continue;
      if (targetSec - startSec < 6) continue;
      result.add(
        LocalSkipSegment(
          startMs: (startSec * 1000).round(),
          endMs: (targetSec * 1000).round(),
          source: LocalSkipSource.danmaku,
          confidence: cluster.length >= 3 ? 0.88 : 0.78,
          note: '弹幕空降(${cluster.length}条): ${_snippet(cluster.first.text, 24)}',
        ),
      );
    }

    // 2) "恰饭"起 + "欢迎回来"止的弹幕簇，用评论空降点做交叉验证
    final startClusters = <List<double>>[];
    for (final t in adStarts) {
      final cluster = startClusters.firstWhereOrNull(
        (e) => (e.first - t).abs() <= 10,
      );
      if (cluster == null) {
        startClusters.add([t]);
      } else {
        cluster.add(t);
      }
    }
    for (final cluster in startClusters) {
      if (cluster.length < 2) continue;
      final startSec = cluster.reduce(math.min);
      final endFromDanmaku = adEnds.firstWhereOrNull(
        (t) => t >= startSec + 8 && t <= startSec + 160,
      );
      final endFromComment = commentHints.firstWhereOrNull(
        (e) => e.targetSec >= startSec + 8 && e.targetSec <= startSec + 160,
      );
      final endSec = endFromDanmaku ?? endFromComment?.targetSec;
      if (endSec == null) continue;
      final duplicated = result.any(
        (e) =>
            (e.startMs - startSec * 1000).abs() <= 6000 &&
            (e.endMs - endSec * 1000).abs() <= 6000,
      );
      if (duplicated) continue;
      result.add(
        LocalSkipSegment(
          startMs: (startSec * 1000).round(),
          endMs: (endSec * 1000).round(),
          source: LocalSkipSource.danmaku,
          confidence: endFromDanmaku != null ? 0.74 : 0.86,
          note: endFromComment != null ? '弹幕恰饭簇 + 评论指路' : '弹幕恰饭/欢迎回来簇',
        ),
      );
    }

    return result;
  }

  /// 严格模式：把「扩词表的广告起始信号」「结束信号反向定位」「放宽的簇窗口」
  /// 三者联合起来判断一段广告，而不是各自独立产段。
  ///
  /// 判定链：起始弹幕（±25s 聚簇，且含强广告词或成簇 ≥2 条）
  ///         → 其后 8~240s 内出现「欢迎回来 / 正片开始」等结束弹幕
  ///         → 确认这段是中插口播广告。
  ///
  /// 只有终点或只有起点都不产段，避免把剧情对白里的「回来了」误当广告结束。
  static List<LocalSkipSegment> fromDanmakuStrict(
    List<LocalDanmakuCue> danmakus,
    double durationSec,
  ) {
    if (danmakus.isEmpty) return const [];
    final sorted = <LocalDanmakuCue>[
      ...danmakus.where((e) => e.text.trim().isNotEmpty),
    ]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    if (sorted.isEmpty) return const [];

    final starts = <({double sec, String text})>[];
    final ends = <double>[];
    for (final cue in sorted) {
      final sec = cue.timeMs / 1000;
      if (durationSec > 0 && sec > durationSec + 2) continue;
      final text = cue.text.trim();
      if (_strictAdStart.hasMatch(text)) starts.add((sec: sec, text: text));
      if (_strictAdEnd.hasMatch(text)) ends.add(sec);
    }
    if (starts.isEmpty || ends.isEmpty) return const [];

    // 严格模式专用窗口：25s。原来 10s 太窄，「甲方爸爸」和「广告阶段」
    // 相隔 16 秒就被拆成两簇，谁都不成簇。
    final clusters = <List<({double sec, String text})>>[];
    for (final hit in starts) {
      final cluster = clusters.firstWhereOrNull(
        (e) => (e.first.sec - hit.sec).abs() <= 25,
      );
      if (cluster == null) {
        clusters.add([hit]);
      } else {
        cluster.add(hit);
      }
    }

    // 相邻簇若都含强广告词且间隔不超过 40s，视为同一段口播广告。
    // 实测「赶紧打钱」13:31 与「感谢甲方爸爸」14:01 相差 30s，
    // 不合并的话只会跳到广告后半段，前半段还得听。
    for (var i = clusters.length - 1; i > 0; i--) {
      final prev = clusters[i - 1];
      final curr = clusters[i];
      final gap =
          curr.map((e) => e.sec).reduce(math.min) -
          prev.map((e) => e.sec).reduce(math.min);
      if (gap > 40) continue;
      if (!prev.any((e) => _strictAdStrong.hasMatch(e.text))) continue;
      if (!curr.any((e) => _strictAdStrong.hasMatch(e.text))) continue;
      clusters[i - 1] = [...prev, ...curr];
      clusters.removeAt(i);
    }

    final result = <LocalSkipSegment>[];
    // 从结束信号反查最近的起始簇：一个结束点最多确认一段广告
    for (final endSec in ends) {
      final candidates = <List<({double sec, String text})>>[];
      for (final cluster in clusters) {
        final start = cluster.map((e) => e.sec).reduce(math.min);
        if (start >= endSec - 240 && start <= endSec - 8) {
          candidates.add(cluster);
        }
      }
      if (candidates.isEmpty) continue;
      // 离结束点最近的簇优先，避免把很早以前的一句「广告」也算进来
      candidates.sort(
        (a, b) => b
            .map((e) => e.sec)
            .reduce(math.max)
            .compareTo(a.map((e) => e.sec).reduce(math.max)),
      );
      final cluster = candidates.first;
      final startSec = cluster.map((e) => e.sec).reduce(math.min);
      final strong = cluster.any((e) => _strictAdStrong.hasMatch(e.text));
      // 强广告词单独出现即可；弱信号必须成簇，防止「链接」这类词误伤
      if (!strong && cluster.length < 2) continue;

      final duplicated = result.any(
        (e) =>
            (e.startMs - startSec * 1000).abs() <= 6000 &&
            (e.endMs - endSec * 1000).abs() <= 6000,
      );
      if (duplicated) continue;

      result.add(
        LocalSkipSegment(
          startMs: (startSec * 1000).round(),
          endMs: (endSec * 1000).round(),
          source: LocalSkipSource.danmaku,
          confidence: strong ? 0.82 : 0.78,
          note: '严格模式·弹幕联合: ${_snippet(cluster.first.text, 22)}',
        ),
      );
    }
    return result;
  }

  /// 合并重叠/相邻片段，多源互相印证时抬高置信度
  static List<LocalSkipSegment> merge(
    List<LocalSkipSegment> input, {
    double durationSec = 0,
    int minDurationMs = 4000,
  }) {
    if (input.isEmpty) return const [];
    final capMs = durationSec > 0 ? (durationSec * 1000).round() : null;
    final sorted = [...input]..sort((a, b) => a.startMs.compareTo(b.startMs));
    final result = <LocalSkipSegment>[];

    for (final raw in sorted) {
      final end = capMs == null ? raw.endMs : math.min(raw.endMs, capMs);
      final start = math.max(0, raw.startMs);
      if (end - start < minDurationMs) continue;
      final seg = LocalSkipSegment(
        startMs: start,
        endMs: end,
        source: raw.source,
        confidence: raw.confidence,
        note: raw.note,
      );
      if (result.isNotEmpty && seg.startMs <= result.last.endMs + 1500) {
        final last = result.removeLast();
        final corroborated = last.source != seg.source;
        result.add(
          LocalSkipSegment(
            startMs: last.startMs,
            endMs: math.max(last.endMs, seg.endMs),
            source: last.confidence >= seg.confidence ? last.source : seg.source,
            confidence: math.min(
              0.95,
              math.max(last.confidence, seg.confidence) +
                  (corroborated ? 0.12 : 0),
            ),
            note: corroborated
                ? '${last.note} · ${seg.source.label}印证'
                : (last.confidence >= seg.confidence ? last.note : seg.note),
          ),
        );
      } else {
        result.add(seg);
      }
    }
    return result;
  }
}
