import 'package:PiliPlus/common/widgets/button/icon_button.dart';
import 'package:PiliPlus/common/widgets/ms_slider.dart';
import 'package:PiliPlus/pages/danmaku/danmaku_model.dart';
import 'package:PiliPlus/pages/video/introduction/ugc/widgets/menu_row.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_options.dart';
import 'package:PiliPlus/utils/extension/num_ext.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 弹出设置面板的方式，视频页用自己的 showBottomSheet（带深色主题覆盖），
/// 竖屏流直接用 PageUtils.showVideoBottomSheet
typedef DanmakuSheetOpener =
    Future<void>? Function(StatefulWidgetBuilder builder);

/// 视频页与竖屏流共用的弹幕设置面板。
///
/// 参数化掉原 HeaderMixin 里对 PlPlayerController 的依赖：
/// 控制器、倍速、不透明度、屏蔽数量都由调用方注入，设置项本身仍是全局
/// [DanmakuOptions]，所以两处改的是同一份配置。
Future<void>? showDanmakuSettingSheet({
  required DanmakuSheetOpener showSheet,
  required DanmakuController<DanmakuExtra>? Function() getController,
  required bool isFullScreen,
  required double speed,
  required RxDouble opacity,
  bool isLive = false,
  int? filterCount,
  VoidCallback? onOpenBlock,
}) {
  // 屏蔽类型
  const blockTypesList = [
    (value: 2, label: '滚动'),
    (value: 5, label: '顶部'),
    (value: 4, label: '底部'),
    (value: 6, label: '彩色'),
    (value: 7, label: '高级'),
  ];

  return showSheet((context, setState) {
    final theme = Theme.of(context);

    void setOptions() => getController()?.updateOption(
      DanmakuOptions.get(notFullscreen: !isFullScreen, speed: speed),
    );

    const EdgeInsets sliderPadding = .symmetric(vertical: 16);

    final sliderTheme = SliderThemeData(
      trackHeight: 10,
      padding: const .symmetric(horizontal: 6),
      trackShape: const MSliderTrackShape(),
      thumbColor: theme.colorScheme.primary,
      activeTrackColor: theme.colorScheme.primary,
      inactiveTrackColor: theme.colorScheme.onInverseSurface,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.0),
    );

    void updateLineHeight(double val) {
      DanmakuOptions.danmakuLineHeight = val.toPrecision(1);
      setState(() {});
      setOptions();
    }

    void updateDuration(double val) {
      DanmakuOptions.danmakuDuration = val.toPrecision(1);
      setState(() {});
      setOptions();
    }

    void updateStaticDuration(double val) {
      DanmakuOptions.danmakuStaticDuration = val.toPrecision(1);
      setState(() {});
      setOptions();
    }

    void updateFontSizeFS(double val) {
      DanmakuOptions.danmakuFontScaleFS = val.toPrecision(2);
      setState(() {});
      if (isFullScreen) {
        setOptions();
      }
    }

    void updateFontSize(double val) {
      DanmakuOptions.danmakuFontScale = val.toPrecision(2);
      setState(() {});
      if (!isFullScreen) {
        setOptions();
      }
    }

    void updateStrokeWidth(double val) {
      DanmakuOptions.danmakuStrokeWidth = val;
      setState(() {});
      setOptions();
    }

    void updateFontWeight(double val) {
      DanmakuOptions.danmakuFontWeight = val.toInt();
      setState(() {});
      setOptions();
    }

    void updateOpacity(double val) {
      opacity.value = val.toPrecision(2);
      setState(() {});
    }

    void updateShowArea(double val) {
      DanmakuOptions.danmakuShowArea = val.toPrecision(1);
      setState(() {});
      setOptions();
    }

    void updateDanmakuWeight(double val) {
      DanmakuOptions.danmakuWeight = val.toInt();
      setState(() {});
    }

    void onUpdateBlockType(int blockType, bool blocked) {
      if (blocked) {
        DanmakuOptions.blockTypes.remove(blockType);
      } else {
        DanmakuOptions.blockTypes.add(blockType);
      }
      DanmakuOptions.blockColorful = DanmakuOptions.blockTypes.contains(6);
      setState(() {});
      setOptions();
    }

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Material(
        clipBehavior: Clip.hardEdge,
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.all(Radius.circular(12)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: SliderTheme(
            data: sliderTheme,
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                const SizedBox(
                  height: 45,
                  child: Center(
                    child: Text('弹幕设置', style: TextStyle(fontSize: 14)),
                  ),
                ),
                const SizedBox(height: 10),
                if (!isLive) ...[
                  Row(
                    mainAxisAlignment: .spaceBetween,
                    children: [
                      Text('智能云屏蔽 ${DanmakuOptions.danmakuWeight} 级'),
                      if (onOpenBlock != null && filterCount != null)
                        TextButton(
                          style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: onOpenBlock,
                          child: Text("屏蔽管理($filterCount)"),
                        ),
                    ],
                  ),
                  Padding(
                    padding: sliderPadding,
                    child: Slider(
                      min: 0,
                      max: 11,
                      value: DanmakuOptions.danmakuWeight.toDouble(),
                      divisions: 11,
                      label: DanmakuOptions.danmakuWeight.toString(),
                      onChanged: updateDanmakuWeight,
                    ),
                  ),
                ],
                const Text('按类型屏蔽'),
                SingleChildScrollView(
                  scrollDirection: .horizontal,
                  padding: const .symmetric(vertical: 10),
                  child: Row(
                    spacing: 10,
                    children: blockTypesList.map(
                      (e) {
                        final blocked = DanmakuOptions.blockTypes.contains(
                          e.value,
                        );
                        return ActionRowLineItem(
                          onTap: () => onUpdateBlockType(e.value, blocked),
                          text: e.label,
                          selectStatus: blocked,
                        );
                      },
                    ).toList(),
                  ),
                ),
                const Text('其他'),
                SingleChildScrollView(
                  scrollDirection: .horizontal,
                  padding: const .symmetric(vertical: 10),
                  child: Row(
                    spacing: 10,
                    children: [
                      ActionRowLineItem(
                        selectStatus: DanmakuOptions.danmakuMassiveMode,
                        onTap: () {
                          DanmakuOptions.danmakuMassiveMode =
                              !DanmakuOptions.danmakuMassiveMode;
                          setState(() {});
                          setOptions();
                        },
                        text: '海量弹幕',
                      ),
                      ActionRowLineItem(
                        selectStatus: DanmakuOptions.danmakuStatic2Scroll,
                        onTap: () {
                          DanmakuOptions.danmakuStatic2Scroll =
                              !DanmakuOptions.danmakuStatic2Scroll;
                          setState(() {});
                          setOptions();
                        },
                        text: '固定转滚动',
                      ),
                      ActionRowLineItem(
                        selectStatus: DanmakuOptions.danmakuFixedV,
                        onTap: () {
                          DanmakuOptions.danmakuFixedV =
                              !DanmakuOptions.danmakuFixedV;
                          setState(() {});
                          setOptions();
                        },
                        text: '滚动弹幕固定速度',
                      ),
                    ],
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '显示区域 ${(DanmakuOptions.danmakuShowArea * 100).toStringAsFixed(1)}%',
                    ),
                    _resetBtn(theme, '50.0%', () => updateShowArea(0.5)),
                  ],
                ),
                Padding(
                  padding: sliderPadding,
                  child: Slider(
                    min: 0.1,
                    max: 1,
                    value: DanmakuOptions.danmakuShowArea,
                    divisions: 9,
                    label: '${DanmakuOptions.danmakuShowArea * 100}%',
                    onChanged: updateShowArea,
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('不透明度 ${(opacity.value * 100).toStringAsFixed(1)}%'),
                    _resetBtn(theme, '100.0%', () => updateOpacity(1.0)),
                  ],
                ),
                Padding(
                  padding: sliderPadding,
                  child: Slider(
                    min: 0,
                    max: 1,
                    value: opacity.value,
                    divisions: 100,
                    label: '${(opacity.value * 100).toStringAsFixed(1)}%',
                    onChanged: updateOpacity,
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '字体粗细 ${DanmakuOptions.danmakuFontWeight + 1}（可能无法精确调节）',
                    ),
                    _resetBtn(theme, 6, () => updateFontWeight(5)),
                  ],
                ),
                Padding(
                  padding: sliderPadding,
                  child: Slider(
                    min: 0,
                    max: 8,
                    value: DanmakuOptions.danmakuFontWeight.toDouble(),
                    divisions: 8,
                    label: '${DanmakuOptions.danmakuFontWeight + 1}',
                    onChanged: updateFontWeight,
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('描边粗细 ${DanmakuOptions.danmakuStrokeWidth}'),
                    _resetBtn(theme, 1.5, () => updateStrokeWidth(1.5)),
                  ],
                ),
                Padding(
                  padding: sliderPadding,
                  child: Slider(
                    min: 0,
                    max: 5,
                    value: DanmakuOptions.danmakuStrokeWidth,
                    divisions: 10,
                    label: DanmakuOptions.danmakuStrokeWidth.toString(),
                    onChanged: updateStrokeWidth,
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '字体大小 ${(DanmakuOptions.danmakuFontScale * 100).toStringAsFixed(1)}%',
                    ),
                    _resetBtn(theme, '100.0%', () => updateFontSize(1.0)),
                  ],
                ),
                Padding(
                  padding: sliderPadding,
                  child: Slider(
                    min: 0.5,
                    max: 2.5,
                    value: DanmakuOptions.danmakuFontScale,
                    divisions: 200,
                    label:
                        '${(DanmakuOptions.danmakuFontScale * 100).toStringAsFixed(1)}%',
                    onChanged: updateFontSize,
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '全屏字体大小 ${(DanmakuOptions.danmakuFontScaleFS * 100).toStringAsFixed(1)}%',
                    ),
                    _resetBtn(theme, '120.0%', () => updateFontSizeFS(1.2)),
                  ],
                ),
                Padding(
                  padding: sliderPadding,
                  child: Slider(
                    min: 0.5,
                    max: 2.5,
                    value: DanmakuOptions.danmakuFontScaleFS,
                    divisions: 200,
                    label:
                        '${(DanmakuOptions.danmakuFontScaleFS * 100).toStringAsFixed(1)}%',
                    onChanged: updateFontSizeFS,
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('滚动弹幕时长 ${DanmakuOptions.danmakuDuration} 秒'),
                    _resetBtn(theme, 7.0, () => updateDuration(7.0)),
                  ],
                ),
                Padding(
                  padding: sliderPadding,
                  child: Slider(
                    min: 1,
                    max: 50,
                    value: DanmakuOptions.danmakuDuration,
                    divisions: 49,
                    label: DanmakuOptions.danmakuDuration.toString(),
                    onChanged: updateDuration,
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '静态弹幕时长 ${DanmakuOptions.danmakuStaticDuration} 秒',
                    ),
                    _resetBtn(theme, 4.0, () => updateStaticDuration(4.0)),
                  ],
                ),
                Padding(
                  padding: sliderPadding,
                  child: Slider(
                    min: 1,
                    max: 50,
                    value: DanmakuOptions.danmakuStaticDuration,
                    divisions: 49,
                    label: DanmakuOptions.danmakuStaticDuration.toString(),
                    onChanged: updateStaticDuration,
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('弹幕行高 ${DanmakuOptions.danmakuLineHeight}'),
                    _resetBtn(theme, 1.6, () => updateLineHeight(1.6)),
                  ],
                ),
                Padding(
                  padding: sliderPadding,
                  child: Slider(
                    min: 1.0,
                    max: 3.0,
                    value: DanmakuOptions.danmakuLineHeight,
                    onChanged: updateLineHeight,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  })?.whenComplete(() => DanmakuOptions.save(opacity.value));
}

Widget _resetBtn(ThemeData theme, Object def, VoidCallback onPressed) {
  return iconButton(
    tooltip: '默认值: $def',
    icon: const Icon(Icons.refresh),
    onPressed: onPressed,
    iconColor: theme.colorScheme.outline,
    size: 24,
    iconSize: 24,
  );
}
