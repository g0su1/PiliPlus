import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:PiliPlus/common/widgets/view_safe_area.dart';
import 'package:PiliPlus/http/dynamics.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/msg.dart';
import 'package:PiliPlus/models/common/dynamic/dynamic_badge_mode.dart';
import 'package:PiliPlus/models/common/dynamic/dynamics_type.dart';
import 'package:PiliPlus/models/common/home_tab_type.dart';
import 'package:PiliPlus/models/common/msg/msg_unread_type.dart';
import 'package:PiliPlus/models/common/nav_bar_config.dart';
import 'package:PiliPlus/models/dynamics/result.dart';
import 'package:PiliPlus/pages/dynamics/controller.dart';
import 'package:PiliPlus/pages/home/controller.dart';
import 'package:PiliPlus/pages/mine/view.dart';
import 'package:PiliPlus/services/account_service.dart';
import 'package:PiliPlus/utils/extension/get_ext.dart';
import 'package:PiliPlus/utils/extension/iterable_ext.dart';
import 'package:PiliPlus/utils/feed_back.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/update.dart';
import 'package:collection/collection.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

class MainController extends GetxController
    with GetSingleTickerProviderStateMixin, AccountMixin {
  @override
  final AccountService accountService = Get.find<AccountService>();

  List<NavigationBarType> navigationBars = <NavigationBarType>[];

  RxDouble? barOffset;
  RxBool? showBottomBar;
  late final bool hideBottomBar;
  late final barHideType = Pref.barHideType;
  bool useBottomNav = true;
  late dynamic controller;
  final RxInt selectedIndex = 0.obs;

  final RxInt dynCount = 0.obs;
  late DynamicBadgeMode dynamicBadgeMode;
  late bool checkDynamic = Pref.checkDynamic;
  late int dynamicPeriod = Pref.dynamicPeriod * 60 * 1000;
  late int _lastCheckDynamicAt = 0;
  late bool hasDyn = false;
  late final dynamicController = Get.putOrFind(DynamicsController.new);

  /// 当前关注的动态子 tab 类型（跟随动态页 tab 切换或默认 tab 设置）
  late DynamicsTabType currentDynType = Pref.defaultDynamicType;
  Map<String, String> _dynBaselines = {};
  int _dynQuerySeq = 0;

  late bool hasHome = false;
  late final homeController = Get.putOrFind(HomeController.new);

  late final disableLikeMsg = Pref.disableLikeMsg;
  late DynamicBadgeMode msgBadgeMode = Pref.msgBadgeMode;
  late Set<MsgUnReadType> msgUnReadTypes = Pref.msgUnReadTypeV2;
  late final RxnString msgUnReadCount = RxnString(null);
  late int lastCheckUnreadAt = 0;

  final enableMYBar = Pref.enableMYBar;
  final floatingNavBar = Pref.floatingNavBar;
  final useSideBar = Pref.useSideBar;
  final hideSideBarLabel = Pref.hideSideBarLabel;
  final mainTabBarView = Pref.mainTabBarView;
  late final optTabletNav = Pref.optTabletNav;

  late bool directExitOnBack = Pref.directExitOnBack;

  static const _period = 5 * 60 * 1000;
  late int _lastSelectTime = 0;

  @override
  void onInit() {
    super.onInit();
    if (Pref.autoUpdate) {
      Update.checkUpdate();
    }

    setNavBarConfig();
    _loadDynBaselines();
    dynamicController.tabController.addListener(_onDynTabChanged);

    controller = mainTabBarView
        ? TabController(
            vsync: this,
            initialIndex: selectedIndex.value,
            length: navigationBars.length,
          )
        : PageController(initialPage: selectedIndex.value);

    hideBottomBar =
        !useSideBar && navigationBars.length > 1 && Pref.hideBottomBar;
    if (hideBottomBar) {
      switch (barHideType) {
        case .instant:
          showBottomBar = RxBool(true);
        case .sync:
          barOffset ??= RxDouble(0.0);
      }
    }

    dynamicBadgeMode = Pref.dynamicBadgeMode;

    hasDyn = navigationBars.contains(NavigationBarType.dynamics);
    if (dynamicBadgeMode != DynamicBadgeMode.hidden) {
      if (hasDyn && navigationBars[selectedIndex.value] != .dynamics) {
        if (checkDynamic) {
          _lastCheckDynamicAt = DateTime.now().millisecondsSinceEpoch;
        }
        getUnreadDynamic();
      }
    }

    hasHome = navigationBars.contains(NavigationBarType.home);
    if (msgBadgeMode != DynamicBadgeMode.hidden) {
      if (hasHome) {
        lastCheckUnreadAt = DateTime.now().millisecondsSinceEpoch;
        queryUnreadMsg();
      }
    }
  }

  Future<int> _msgUnread() async {
    if (msgUnReadTypes.contains(MsgUnReadType.pm)) {
      final res = await MsgHttp.msgUnread();
      if (res case Success(:final response)) {
        return response.followUnread +
            response.unfollowUnread +
            response.bizMsgFollowUnread +
            response.bizMsgUnfollowUnread +
            response.unfollowPushMsg +
            response.customUnread;
      }
    }
    return 0;
  }

  Future<int> _msgFeedUnread() async {
    int count = 0;
    final remainTypes = Set<MsgUnReadType>.from(msgUnReadTypes)
      ..remove(MsgUnReadType.pm);
    if (remainTypes.isNotEmpty) {
      final res = await MsgHttp.msgFeedUnread();
      if (res case Success(:final response)) {
        for (final item in remainTypes) {
          switch (item) {
            case MsgUnReadType.pm:
              break;
            case MsgUnReadType.reply:
              count += response.reply;
              break;
            case MsgUnReadType.at:
              count += response.at;
              break;
            case MsgUnReadType.like:
              if (!disableLikeMsg) count += response.like;
              break;
            case MsgUnReadType.sysMsg:
              count += response.sysMsg;
              break;
          }
        }
      }
    }
    return count;
  }

  void clearUnreadMsg() {
    msgUnReadCount.value = null;
  }

  Future<void> queryUnreadMsg([bool isChangeType = false]) async {
    if (!accountService.isLogin.value ||
        !hasHome ||
        msgUnReadTypes.isEmpty ||
        msgBadgeMode == DynamicBadgeMode.hidden) {
      clearUnreadMsg();
      return;
    }

    final res = await Future.wait([_msgUnread(), _msgFeedUnread()]);

    final count = res.sum;

    final countStr = count == 0
        ? null
        : count > 99
        ? '99+'
        : count.toString();
    if (msgUnReadCount.value == countStr) {
      if (isChangeType) {
        msgUnReadCount.refresh();
      }
    } else {
      msgUnReadCount.value = countStr;
    }
  }

  void getUnreadDynamic() {
    if (dynamicBadgeMode == DynamicBadgeMode.hidden ||
        !accountService.isLogin.value ||
        !hasDyn) {
      return;
    }
    // 按当前关注的子 tab 类型查询该类型未读：投稿只统计投稿，不混番剧/专栏
    _queryUnreadDynFor(currentDynType);
  }

  void _loadDynBaselines() {
    final raw = GStorage.setting.get(SettingBoxKey.dynReadBaselines);
    if (raw is String && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _dynBaselines = {
            for (final e in decoded.entries) e.key.toString(): e.value.toString(),
          };
        }
      } catch (_) {}
    }
  }

  void _persistBaselines() {
    GStorage.setting.put(
      SettingBoxKey.dynReadBaselines,
      jsonEncode(_dynBaselines),
    );
  }

  String? _itemId(DynamicItemModel item) {
    final id = item.idStr?.toString();
    if (id != null && id.isNotEmpty) return id;
    return item.basic?.commentIdStr;
  }

  /// 将某子类型的已读基线推进到当前列表顶部（用户已在该子 tab 浏览过）
  void _markDynTypeReadFromList(DynamicsTabType type) {
    if (type != currentDynType) return;
    final list = dynamicController.controller?.loadingState.value.data;
    if (list != null && list.isNotEmpty) {
      final id = _itemId(list.first);
      if (id != null && id.isNotEmpty) {
        _dynBaselines[type.name] = id;
        _persistBaselines();
      }
    }
  }

  void _onDynTabChanged() {
    final tabCtr = dynamicController.tabController;
    if (tabCtr.indexIsChanging) return;
    final index = tabCtr.index;
    if (index < 0 || index >= DynamicsTabType.values.length) return;
    final type = DynamicsTabType.values[index];
    if (type == currentDynType) return;
    currentDynType = type;
    if (_isOnDynamicsTab) {
      // 正在动态页查看该子 tab：视为已读当前列表，底栏不再亮角标
      _markDynTypeReadFromList(type);
      setDynCount();
    } else {
      getUnreadDynamic();
    }
  }

  bool get _isOnDynamicsTab =>
      hasDyn &&
      selectedIndex.value < navigationBars.length &&
      navigationBars[selectedIndex.value] == NavigationBarType.dynamics;

  Future<void> _queryUnreadDynFor(DynamicsTabType type) async {
    final seq = ++_dynQuerySeq;
    final useType =
        type == DynamicsTabType.up && dynamicController.hostMid <= 0
        ? DynamicsTabType.all
        : type;
    final res = await DynamicsHttp.followDynamic(
      type: useType,
      hostMid: useType == DynamicsTabType.up ? dynamicController.hostMid : null,
    );
    if (seq != _dynQuerySeq) return;
    final data = res.dataOrNull;
    if (data == null) return; // 拉取失败不清空原角标，避免误消失

    final items = data.items ?? [];
    final ids = [
      for (final e in items)
        if (_itemId(e) case final id? when id.isNotEmpty) id,
    ];
    if (ids.isEmpty) {
      setDynCount(0);
      return;
    }

    final savedBaseline = _dynBaselines[type.name];
    int count;
    if (savedBaseline == null) {
      // 首次/升级后尚无本地基线：优先用服务端新动态数，并落盘基线
      count = data.updateNum ?? 0;
      _dynBaselines[type.name] = ids.first;
      _persistBaselines();
    } else {
      final idx = ids.indexOf(savedBaseline);
      // 找到基线：基线之前的条数即该类型未读；未找到：首屏新内容超过基线
      count = idx >= 0 ? idx : ids.length;
    }

    // 用户正停留在动态页时，当前类型已读，底栏不显示数字
    if (_isOnDynamicsTab) {
      setDynCount(0);
    } else {
      setDynCount(count);
    }
  }

  void setDynCount([int count = 0]) {
    if (!hasDyn) return;
    dynCount.value = count;
  }

  void checkUnreadDynamic() {
    if (!hasDyn ||
        !accountService.isLogin.value ||
        dynamicBadgeMode == DynamicBadgeMode.hidden ||
        !checkDynamic) {
      return;
    }
    int now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastCheckDynamicAt >= dynamicPeriod) {
      _lastCheckDynamicAt = now;
      getUnreadDynamic();
    }
  }

  void setNavBarConfig() {
    List<int>? navBarSort =
        (GStorage.setting.get(SettingBoxKey.navBarSort) as List?)?.fromCast();
    late List<NavigationBarType> navigationBars;
    if (navBarSort == null || navBarSort.isEmpty) {
      navigationBars = NavigationBarType.values;
    } else {
      // 过滤旧版本保存的越界 index（如已移除的 followFeed=3），避免 elementAt 崩溃
      navigationBars = navBarSort
          .where((i) => i >= 0 && i < NavigationBarType.values.length)
          .map(NavigationBarType.values.elementAt)
          .toList();
      if (navigationBars.isEmpty) navigationBars = NavigationBarType.values;
    }
    this.navigationBars = navigationBars;
    final defPage = Pref.defaultHomePage;
    selectedIndex.value = math.max(0, navigationBars.indexOf(defPage));
  }

  void checkDefaultSearch([bool shouldCheck = false]) {
    if (hasHome && homeController.enableSearchWord) {
      if (shouldCheck &&
          navigationBars[selectedIndex.value] != NavigationBarType.home) {
        return;
      }
      int now = DateTime.now().millisecondsSinceEpoch;
      if (now - homeController.lateCheckSearchAt >= _period) {
        homeController
          ..lateCheckSearchAt = now
          ..querySearchDefault();
      }
    }
  }

  void checkUnread([bool shouldCheck = false]) {
    if (accountService.isLogin.value &&
        hasHome &&
        msgBadgeMode != DynamicBadgeMode.hidden) {
      if (shouldCheck &&
          navigationBars[selectedIndex.value] != NavigationBarType.home) {
        return;
      }
      int now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastCheckUnreadAt >= _period) {
        lastCheckUnreadAt = now;
        queryUnreadMsg();
      }
    }
  }

  int? _mineIndex;
  void toMinePage() {
    _mineIndex ??= navigationBars.indexOf(NavigationBarType.mine);
    if (_mineIndex != -1) {
      setIndex(_mineIndex!);
    } else {
      Get.to(
        const Material(
          child: ViewSafeArea(
            top: true,
            child: MinePage(showBackBtn: true),
          ),
        ),
      );
    }
  }

  void setIndex(int value) {
    feedBack();

    final currentNav = navigationBars[value];
    final prevNav = navigationBars[selectedIndex.value];
    if (value != selectedIndex.value) {
      selectedIndex.value = value;
      if (mainTabBarView) {
        controller.animateTo(value);
      } else {
        controller.jumpToPage(value);
      }
      if (prevNav == NavigationBarType.dynamics &&
          currentNav != NavigationBarType.dynamics) {
        // 离开动态页：把正在查看的子类型基线推进到当前列表顶部，再按该类型重算未读
        _markDynTypeReadFromList(currentDynType);
        getUnreadDynamic();
      }
      if (currentNav == NavigationBarType.home) {
        checkDefaultSearch();
        checkUnread();
      } else if (currentNav == NavigationBarType.dynamics) {
        setDynCount();
      }
    } else {
      int now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastSelectTime < 500) {
        EasyThrottle.throttle(
          'topOrRefresh',
          const Duration(milliseconds: 500),
          () => switch (currentNav) {
            .home => homeController.showRefresh(),
            .dynamics => dynamicController.showRefresh(),
            .mine => null,
          },
        );
      } else {
        if (currentNav == NavigationBarType.home) {
          homeController.toTopOrRefresh();
        } else if (currentNav == NavigationBarType.dynamics) {
          dynamicController.toTopOrRefresh();
        }
      }
      _lastSelectTime = now;
    }
  }

  void setSearchBar() {
    if (hasHome) {
      homeController.showTopBar?.value = true;
    }
  }

  bool refreshRecommendations() {
    if (navigationBars[selectedIndex.value] == NavigationBarType.home &&
        homeController.tabs[homeController.tabController.index] ==
            HomeTabType.rcmd) {
      homeController.showRefresh();
      return true;
    }
    return false;
  }

  @override
  void onClose() {
    dynamicController.tabController.removeListener(_onDynTabChanged);
    barOffset?.close();
    controller.dispose();
    super.onClose();
  }

  @override
  void onChangeAccount(bool isLogin) {
    if (isLogin) {
      queryUnreadMsg();
      getUnreadDynamic();
    } else {
      setDynCount();
    }
  }
}
