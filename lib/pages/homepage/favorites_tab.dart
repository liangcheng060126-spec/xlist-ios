import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:xlist/pages/setting/favorite/controller.dart';
import 'package:xlist/pages/setting/favorite/view.dart';

class FavoritesTab extends StatefulWidget {
  const FavoritesTab({super.key, required this.active});
  final bool active;
  @override
  State<FavoritesTab> createState() => _FavoritesTabState();
}

class _FavoritesTabState extends State<FavoritesTab> {
  late final String _tag = 'navigation-favorites-${identityHashCode(this)}';
  late final FavoriteController _controller;

  @override
  void initState() {
    super.initState();
    _controller = Get.put(FavoriteController(), tag: _tag);
  }

  @override
  void didUpdateWidget(covariant FavoritesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _controller.pagingController.refresh();
    }
  }

  @override
  void dispose() {
    Get.delete<FavoriteController>(tag: _tag, force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FavoritePage(embedded: true, tag: _tag);
}
