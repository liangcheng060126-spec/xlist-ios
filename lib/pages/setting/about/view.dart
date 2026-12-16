import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import 'package:xlist/gen/index.dart';
import 'package:xlist/pages/setting/about/controller.dart';
import 'package:xlist/services/browser_service.dart';

class AboutPage extends GetView<AboutController> {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final background = dark ? const Color(0xFF121218) : const Color(0xFFF4F4FA);
    return CupertinoPageScaffold(
      backgroundColor: background,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: background,
        border: null,
        middle: Text('about'.tr),
        leading: CupertinoNavigationBarBackButton(onPressed: () => Get.back()),
      ),
      child: SafeArea(
        child: Obx(() => AboutContent(
              version: controller.version.value,
              onOpenSource: () =>
                  BrowserService.to.open('https://github.com/xlist-io/xlist'),
            )),
      ),
    );
  }
}

class AboutContent extends StatelessWidget {
  const AboutContent(
      {super.key, required this.version, required this.onOpenSource});
  final String version;
  final VoidCallback onOpenSource;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final primary = theme.primaryColor;
    final muted = dark ? const Color(0xFFACACBE) : const Color(0xFF78788D);
    final card = dark ? const Color(0xFF20202A) : Colors.white;
    final versionLabel = version.isEmpty ? '读取中…' : 'v$version';
    return SizedBox.expand(
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
            sliver: SliverToBoxAdapter(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: const EdgeInsets.fromLTRB(24, 30, 24, 28),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(28),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: dark
                                ? [
                                    const Color(0xFF282738),
                                    const Color(0xFF202A32)
                                  ]
                                : [
                                    const Color(0xFFEBE9FF),
                                    const Color(0xFFE8F5FA)
                                  ],
                          ),
                        ),
                        child: Column(children: [
                          Container(
                            width: 104,
                            height: 104,
                            decoration: BoxDecoration(
                              color: card,
                              borderRadius: BorderRadius.circular(26),
                              boxShadow: [
                                BoxShadow(
                                    color: primary.withOpacity(0.10),
                                    blurRadius: 24,
                                    offset: const Offset(0, 8))
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(26),
                              child: Transform.scale(
                                  scale: 1.6,
                                  child: Assets.common.logoTransparent
                                      .image(semanticLabel: 'Xlist 标志')),
                            ),
                          ),
                          const SizedBox(height: 22),
                          Text('Xlist 重构版',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.3)),
                          const SizedBox(height: 8),
                          Text('文件浏览 · 媒体播放',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium
                                  ?.copyWith(color: muted)),
                          const SizedBox(height: 20),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 8),
                            decoration: BoxDecoration(
                                color: card.withOpacity(0.8),
                                borderRadius: BorderRadius.circular(20)),
                            child: Text('by梦竹',
                                style: theme.textTheme.titleSmall?.copyWith(
                                    color: primary,
                                    fontWeight: FontWeight.w600)),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 28),
                      Padding(
                        padding: const EdgeInsets.only(left: 4, bottom: 12),
                        child: Text('应用信息',
                            style: theme.textTheme.labelLarge
                                ?.copyWith(color: muted)),
                      ),
                      Material(
                        color: card,
                        borderRadius: BorderRadius.circular(22),
                        clipBehavior: Clip.antiAlias,
                        child: Column(children: [
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 18, vertical: 7),
                            leading: _InfoIcon(
                                icon: CupertinoIcons.info, color: primary),
                            title: const Text('版本'),
                            trailing: Text(versionLabel,
                                style: theme.textTheme.bodyMedium
                                    ?.copyWith(color: muted)),
                          ),
                          Divider(
                              height: 1,
                              indent: 70,
                              endIndent: 18,
                              color: muted.withOpacity(0.14)),
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 18, vertical: 7),
                            leading: _InfoIcon(
                                icon: CupertinoIcons
                                    .chevron_left_slash_chevron_right,
                                color: primary),
                            title: const Text('开源项目'),
                            subtitle: Text('xlist-io/xlist',
                                style: theme.textTheme.bodySmall
                                    ?.copyWith(color: muted)),
                            trailing: Icon(CupertinoIcons.arrow_up_right,
                                size: 18, color: muted),
                            onTap: onOpenSource,
                          ),
                        ]),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 32, 24, 26),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Text('基于 xlist-io/xlist 开源项目\n© 2023 xlist.io · GPL-3.0',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: muted, height: 1.8)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoIcon extends StatelessWidget {
  const _InfoIcon({required this.icon, required this.color});
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
            color: color.withOpacity(0.10),
            borderRadius: BorderRadius.circular(12)),
        child: Icon(icon, size: 21, color: color),
      );
}
