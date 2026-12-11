import 'package:wakelock_plus/wakelock_plus.dart';

/// 屏幕常亮的全局协调器。
///
/// 播放器要求常亮时不能直接调 [WakelockPlus.enable] / [WakelockPlus.disable]：
/// app 里同时存在多个播放器（视频详情、竖屏流），任何一个被暂停或因页面
/// 切换而 dispose，都会把别人要的常亮一起取消。这里按「持有者」做引用计数，
/// 只要还有一个持有者在，屏幕就保持常亮，最后一个释放时才真正关闭。
///
/// 持有者用字符串标识，调用方务必保证 acquire / release 成对：
/// 推荐 `'<模块>:$identityHashCode(对象)'`，避免同一模块多实例互相顶掉。
abstract final class ScreenKeepOn {
  static final Set<String> _holders = <String>{};

  /// 当前是否有人持有常亮（调试用）
  static bool get isActive => _holders.isNotEmpty;

  static bool holds(String holder) => _holders.contains(holder);

  /// 申请常亮。重复申请同一个 holder 是幂等的。
  static void acquire(String holder) {
    if (!_holders.add(holder)) return;
    if (_holders.length == 1) {
      WakelockPlus.enable();
    }
  }

  /// 释放常亮。释放未持有的 holder 会被忽略。
  static void release(String holder) {
    if (!_holders.remove(holder)) return;
    if (_holders.isEmpty) {
      WakelockPlus.disable();
    }
  }

  /// 兜底：不管谁还持有，直接全部释放（比如进入后台、热重启）
  static void releaseAll() {
    if (_holders.isEmpty) return;
    _holders.clear();
    WakelockPlus.disable();
  }
}
