import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:pull_down_button/pull_down_button.dart';
import 'package:xlist/services/grid_density.dart';

class GridDensityMenu extends StatelessWidget implements PullDownMenuEntry {
  const GridDensityMenu({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = Get.find<GridDensity>();
    return Obx(() => Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              const Text('网格密度', style: TextStyle(fontSize: 13)),
              Text('每行 ${settings.columns.value} 个',
                  style: const TextStyle(fontSize: 13)),
            ]),
            Row(children: [
              const Icon(CupertinoIcons.square_grid_2x2, size: 16),
              Expanded(
                  child: Material(
                      type: MaterialType.transparency,
                      child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 7),
                            overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 22),
                            showValueIndicator: ShowValueIndicator.never,
                          ),
                          child: SizedBox(
                              height: 44,
                              child: Slider(
                                min: 2,
                                max: 6,
                                divisions: 4,
                                allowedInteraction:
                                    SliderInteraction.tapAndSlide,
                                semanticFormatterCallback: (value) =>
                                    '每行 ${value.round()} 个',
                                value: settings.columns.value.toDouble(),
                                onChanged: (value) => settings
                                    .setColumns(value.round())
                                    .catchError((_) {
                                  SmartDialog.showToast('网格设置保存失败，请重试');
                                }),
                              ))))),
              const Icon(CupertinoIcons.circle_grid_3x3, size: 16),
            ]),
          ]),
        ));
  }
}
