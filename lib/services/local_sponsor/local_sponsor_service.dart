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

import 'dart:math' as math;

import 'package:PiliPlus/grpc/dm.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/reply.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models_new/video/video_ai_conclusion/data.dart';
import 'package:PiliPlus/models_new/video/video_play_info/data.dart';
import 'package:PiliPlus/models_new/video/video_play_info/subtitle.dart';
import 'package:PiliPlus/models_new/video/video_play_info/view_point.dart';
import 'package:PiliPlus/services/local_sponsor/local_sponsor_detector.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/danmaku_utils.dart';
import 'package:PiliPlus/utils/extension/string_ext.dart';
import 'package:collection/collection.dart' show IterableExtension;
import 'package:flutter/foundation.dart' show kDebugMode, debugPrint;

/// 最近一次识别的数据源统计，用于排查「为什么没识别到广告」。
///
/// 各字段是**数据源拿到的原始条数**，from* 是对应规则真正产出片段的数量——
/// 两者一对照就能看出是接口没数据还是规则没过阈值。
class LocalSkipReport {
  const LocalSkipReport({
    required this.key,
    required this.chapterTotal,
    required this.aiItems,
    required this.commentItems,
    required this.subtitleCues,
    required this.danmakuCues,
    required this.fromChapter,
    required this.fromAi,
    required this.fromComment,
    required this.fromSubtitle,
    required this.fromDanmaku,
    required this.fromStrict,
    required this.segments,
  });

  final String key;
  final int chapterTotal;
  final int aiItems;
  final int commentItems;
  final int subtitleCues;
  final int danmakuCues;
  final int fromChapter;
  final int fromAi;
  final int fromComment;
  final int fromSubtitle;
  final int fromDanmaku;
  final int fromStrict;
  final int segments;

  String get summary =>
      '章节$chapterTotal($fromChapter) AI$aiItems($fromAi) '
      '评论$commentItems($fromComment) 字幕$subtitleCues($fromSubtitle) '
      '弹幕$danmakuCues($fromDanmaku)'
      '${fromStrict > 0 ? ' 严格$fromStrict' : ''} → $segments段';
}

/// 本地跳广：取数据 + 跑规则 + 内存缓存。
///
/// 所有数据源都是"有就用、没有就算了"——任何一个接口失败都不影响其它源，
/// 最差情况是和没开这个功能一样（不返回片段）。
abstract final class LocalSponsorService {
  static const int _cacheLimit = 24;
  static const Duration _cacheTtl = Duration(minutes: 10);

  static final Map<String, _CacheEntry> _cache = {};

  /// 最近一次识别报告，界面在诊断模式下读它
  static LocalSkipReport? lastReport;

  static void clearCache() => _cache.clear();

  /// 解析一个视频的广告片段。结果按 bvid/cid 缓存，切页/重进不再重复请求。
  static Future<List<LocalSkipSegment>> resolve({
    required String bvid,
    required int cid,
    required int aid,
    int? upMid,
    double durationSec = 0,
    List<ViewPoint>? chapters,
    List<Subtitle>? subtitles,
    bool withAi = true,
    bool withComments = true,
    bool withSubtitles = true,
    bool withDanmaku = true,
    bool withChapters = true,
    int maxDanmakuSegments = 4,
    bool strict = false,
  }) async {
    if (bvid.isEmpty || cid <= 0) return const [];
    // 严格模式拉全段弹幕、且多一路联合判定，结果与原规则不同，缓存必须分开
    final key = '$bvid/$cid/${strict ? 'strict' : 'normal'}';
    final cached = _cache[key];
    if (cached != null && !cached.isExpired) {
      lastReport = cached.report;
      return cached.segments;
    }

    // 播放地址（playurl）里没有章节和字幕轨道，竖屏流那边没别的地方能拿到，
    // 这里补一次 playInfo；正常模式调用方会直接把章节传进来，不会重复请求
    var chapterList = chapters;
    var subtitleList = subtitles;
    if (withChapters && (chapterList == null || chapterList.isEmpty) && cid > 0) {
      final info = await _fetchPlayInfo(bvid, cid);
      if (info != null) {
        chapterList = info.viewPoints;
        subtitleList ??= info.subtitle?.subtitles;
      }
    }

    // 数据源并发拉，任意一个失败只丢自己那份
    final commentsFuture = _fetchComments(aid, withComments);
    final subtitlesFuture = _fetchSubtitles(subtitleList, withSubtitles);
    final aiFuture = _fetchAiSummary(bvid, cid, upMid, withAi);
    final danmakuFuture = _fetchDanmaku(
      cid,
      durationSec,
      withDanmaku,
      maxDanmakuSegments,
      strict,
    );

    final comments = await commentsFuture;
    final danmaku = await danmakuFuture;
    final cues = await subtitlesFuture;
    final ai = await aiFuture;

    final commentResult = LocalSponsorRules.fromComments(
      comments.replies,
      comments.tops,
      durationSec,
    );

    // 各源分开算，诊断模式下要能看出是哪一路没贡献
    final fromChapter = LocalSponsorRules.fromChapters(chapterList, durationSec);
    final fromAi = LocalSponsorRules.fromAiConclusion(ai, durationSec);
    final fromComment = commentResult.segments;
    final fromSubtitle = LocalSponsorRules.fromSubtitles(cues, durationSec);
    final fromDanmaku = LocalSponsorRules.fromDanmaku(
      danmaku,
      durationSec,
      commentResult.hints,
    );
    // 严格模式：在原规则之上，用扩词表 + 结束信号反向定位联合确认中插广告
    final fromStrict = strict
        ? LocalSponsorRules.fromDanmakuStrict(danmaku, durationSec)
        : const <LocalSkipSegment>[];

    final detected = <LocalSkipSegment>[
      ...fromChapter,
      ...fromAi,
      ...fromComment,
      ...fromSubtitle,
      ...fromDanmaku,
      ...fromStrict,
    ];

    final segments = LocalSponsorRules.merge(detected, durationSec: durationSec);

    final report = LocalSkipReport(
      key: key,
      chapterTotal: chapterList?.length ?? 0,
      aiItems: LocalSponsorRules.aiPointCount(ai),
      commentItems: comments.replies.length + comments.tops.length,
      subtitleCues: cues.length,
      danmakuCues: danmaku.length,
      fromChapter: fromChapter.length,
      fromAi: fromAi.length,
      fromComment: fromComment.length,
      fromSubtitle: fromSubtitle.length,
      fromDanmaku: fromDanmaku.length,
      fromStrict: fromStrict.length,
      segments: segments.length,
    );
    lastReport = report;

    if (kDebugMode) {
      debugPrint('local sponsor $bvid/$cid: ${report.summary}');
    }

    _cache[key] = _CacheEntry(segments, report);
    while (_cache.length > _cacheLimit) {
      _cache.remove(_cache.keys.first);
    }
    return segments;
  }

  // ── 数据源 ───────────────────────────────────────────────────────────

  static Future<PlayInfoData?> _fetchPlayInfo(String bvid, int cid) async {
    try {
      final res = await VideoHttp.playInfo(bvid: bvid, cid: cid);
      if (res case Success(:final response)) return response;
    } catch (e) {
      if (kDebugMode) debugPrint('local sponsor: playInfo $e');
    }
    return null;
  }

  static Future<({List<LocalCommentInfo> tops, List<LocalCommentInfo> replies})>
  _fetchComments(int aid, bool enabled) async {
    if (!enabled || aid <= 0) {
      return (tops: <LocalCommentInfo>[], replies: <LocalCommentInfo>[]);
    }
    try {
      final res = await ReplyHttp.replyList(
        isLogin: Accounts.main.isLogin,
        oid: aid,
        nextOffset: '',
        type: 1,
        page: 1,
        // 1 → mode=3，按热度排序，"空降"指路基本都在热评里
        sort: 1,
      );
      if (res case Success(:final response)) {
        final tops = <LocalCommentInfo>[
          if (response.top?.upper case final upper?)
            LocalCommentInfo.fromUpper(upper),
          if (response.upper case final upper?)
            LocalCommentInfo.fromUpper(upper),
        ];
        final replies = <LocalCommentInfo>[
          ...?response.topReplies?.map(
            (e) => LocalCommentInfo.fromReply(e, isTop: true),
          ),
          ...?response.replies?.map(LocalCommentInfo.fromReply),
        ];
        return (tops: tops, replies: replies);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('local sponsor: comments $e');
    }
    return (tops: <LocalCommentInfo>[], replies: <LocalCommentInfo>[]);
  }

  static Future<List<LocalSubtitleCue>> _fetchSubtitles(
    List<Subtitle>? subtitles,
    bool enabled,
  ) async {
    if (!enabled || subtitles == null || subtitles.isEmpty) return const [];
    final track = subtitles.firstWhereOrNull(
          (e) => e.lan.startsWith('zh') && (e.subtitleUrl ?? '').isNotEmpty,
        ) ??
        subtitles.firstWhereOrNull((e) => (e.subtitleUrl ?? '').isNotEmpty);
    final url = track?.subtitleUrl;
    if (url == null || url.isEmpty) return const [];
    try {
      final res = await Request().get(url.http2https);
      final body = res.data?['body'];
      if (body is! List) return const [];
      final cues = <LocalSubtitleCue>[];
      for (final item in body) {
        if (item is! Map) continue;
        final from = (item['from'] as num?)?.toDouble() ?? 0;
        final to = (item['to'] as num?)?.toDouble() ?? 0;
        final content = item['content'] as String? ?? '';
        if (to <= from) continue;
        cues.add(
          LocalSubtitleCue(
            startMs: (from * 1000).round(),
            endMs: (to * 1000).round(),
            text: content,
          ),
        );
      }
      return cues;
    } catch (e) {
      if (kDebugMode) debugPrint('local sponsor: subtitle $e');
    }
    return const [];
  }

  static Future<AiConclusionData?> _fetchAiSummary(
    String bvid,
    int cid,
    int? upMid,
    bool enabled,
  ) async {
    if (!enabled || cid <= 0 || !Accounts.main.isLogin) return null;
    try {
      final res = await VideoHttp.aiConclusion(
        bvid: bvid,
        cid: cid,
        upMid: upMid,
      );
      if (res case Success(:final response)) return response;
    } catch (e) {
      if (kDebugMode) debugPrint('local sponsor: ai $e');
    }
    return null;
  }

  static Future<List<LocalDanmakuCue>> _fetchDanmaku(
    int cid,
    double durationSec,
    bool enabled,
    int maxSegments,
    bool strict,
  ) async {
    if (!enabled || cid <= 0) return const [];
    final total = durationSec > 0
        ? (durationSec * 1000 / DmUtils.segLength).ceil()
        : 1;

    final picks = <int>{};
    if (strict) {
      // 严格模式扫描全部分段：实测中插广告常落在 13~20 分钟，
      // 原来的「首段 + 均分 4 段」会漏掉一半以上的弹幕
      for (var i = 0; i < total; i++) {
        picks.add(i);
      }
    } else {
      // 原有策略：首段必取（片头广告最集中），末段必取，其余在中间均分
      final limit = math.max(1, maxSegments);
      picks.add(0);
      if (total > 1) {
        final span = total - 1;
        if (limit > 1) {
          for (var i = 1; i < limit; i++) {
            picks.add((span * i / (limit - 1)).round());
          }
        }
      }
    }

    try {
      final responses = await Future.wait(
        picks.map((index) => DmGrpc.dmSegMobile(cid: cid, segmentIndex: index + 1)),
      );
      final cues = <LocalDanmakuCue>[];
      for (final res in responses) {
        if (res case Success(:final response)) {
          for (final elem in response.elems) {
            final text = elem.content;
            if (text.isEmpty) continue;
            cues.add(LocalDanmakuCue(timeMs: elem.progress, text: text));
          }
        }
      }
      return cues;
    } catch (e) {
      if (kDebugMode) debugPrint('local sponsor: danmaku $e');
    }
    return const [];
  }
}

class _CacheEntry {
  _CacheEntry(this.segments, this.report)
    : expiresAt = DateTime.now().add(LocalSponsorService._cacheTtl);

  final List<LocalSkipSegment> segments;
  final LocalSkipReport report;
  final DateTime expiresAt;

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}
