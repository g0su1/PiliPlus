import 'package:PiliPlus/common/widgets/button/icon_button.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_setting_sheet.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/theme_utils.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

mixin HeaderMixin<T extends StatefulWidget> on State<T> {
  PlPlayerController get plPlayerController;

  bool get isFullScreen => plPlayerController.isFullScreen.value;

  ThemeData? get theme {
    if (plPlayerController.darkVideoPage) {
      return ThemeUtils.darkTheme;
    }
    return null;
  }

  Future<void>? showBottomSheet(
    StatefulWidgetBuilder builder, {
    ValueGetter<EdgeInsets>? padding,
  }) {
    final theme = this.theme;
    return PageUtils.showVideoBottomSheet(
      context,
      maxWidth: 512,
      padding: padding,
      child: theme != null
          ? Theme(
              data: theme,
              child: StatefulBuilder(builder: builder),
            )
          : StatefulBuilder(builder: builder),
    );
  }

  Widget resetBtn(ThemeData theme, Object def, VoidCallback onPressed) {
    return iconButton(
      tooltip: '默认值: $def',
      icon: const Icon(Icons.refresh),
      onPressed: onPressed,
      iconColor: theme.colorScheme.outline,
      size: 24,
      iconSize: 24,
    );
  }

  /// 弹幕设置：面板实现在 danmaku_setting_sheet.dart，与竖屏流共用
  void showSetDanmaku({bool isLive = false}) {
    final controller = plPlayerController;
    showDanmakuSettingSheet(
      showSheet: showBottomSheet,
      getController: () => controller.danmakuController,
      isFullScreen: isFullScreen,
      speed: controller.playbackSpeed,
      opacity: controller.danmakuOpacity,
      isLive: isLive,
      filterCount: controller.filters.count,
      onOpenBlock: () => Get
        ..back()
        ..toNamed('/danmakuBlock', arguments: controller),
    );
  }
}
