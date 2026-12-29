import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sqflite/sqflite.dart' as sql;
import 'package:xlist/common/index.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/models/index.dart';
import 'package:xlist/routes/app_pages.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/storages/index.dart';
import 'package:xlist/helper/object_helper.dart';

/// A shortcut to recently played audio and video on the current server.
class PlaylistPage extends StatefulWidget {
  const PlaylistPage({super.key, this.active = true});
  final bool active;
  @override
  State<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends State<PlaylistPage> {
  List<Map<String, Object?>> _rows = [];
  bool _loading = true;
  String? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PlaylistPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final db = DatabaseService.to.database.database as sql.Database;
      final rows = await db.query('recent',
          where: 'server_id = ? AND type IN (?, ?)',
          whereArgs: [
            Get.find<UserStorage>().serverId.val,
            FileType.VIDEO,
            FileType.AUDIO
          ],
          orderBy: 'updated_at DESC',
          limit: 200);
      if (mounted && generation == _generation) {
        setState(() => _rows = rows
            .where((row) =>
                supportsAndroidChannel(PlatformCapability.discMedia) ||
                !(row['name'] as String? ?? '').toLowerCase().endsWith('.iso'))
            .toList());
      }
    } catch (_) {
      if (mounted && generation == _generation)
        setState(() => _error = '读取失败，点击右上角重试');
    } finally {
      if (mounted && generation == _generation)
        setState(() => _loading = false);
    }
  }

  Future<void> _open(Map<String, Object?> row) async {
    if (!supportsAndroidChannel(PlatformCapability.discMedia) &&
        (row['name'] as String? ?? '').toLowerCase().endsWith('.iso')) return;
    final type = row['type'] as int;
    final path = row['path'] as String;
    ObjectHelper.recordClick(
        path: path, type: type, name: row['name'] as String);
    final objects = _rows
        .where((r) => r['path'] == path && r['type'] == type)
        .map((r) => ObjectModel.fromJson({
              'name': r['name'],
              'type': r['type'],
              'size': r['size'],
              'is_dir': false,
            }))
        .toList();
    await Get.toNamed(
        type == FileType.VIDEO ? Routes.VIDEO_PLAYER : Routes.AUDIO_PLAYER,
        arguments: {'path': path, 'name': row['name'], 'objects': objects});
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final barColor = dark
        ? const Color.fromARGB(255, 18, 18, 18)
        : const Color.fromARGB(255, 242, 242, 247);
    return CupertinoPageScaffold(
      backgroundColor: barColor,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: barColor,
        brightness: dark ? Brightness.dark : Brightness.light,
        border: Border.all(width: 0, color: Colors.transparent),
        transitionBetweenRoutes: false,
        automaticallyImplyLeading: false,
        middle: Text('播放列表',
            style: TextStyle(color: theme.colorScheme.onSurface)),
        trailing: CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: _loading ? null : _load,
            child: const Icon(CupertinoIcons.refresh)),
      ),
      child: SafeArea(
          bottom: false,
          child: _loading
              ? const Center(child: CupertinoActivityIndicator())
              : _error != null
                  ? Center(child: Text(_error!))
                  : _rows.isEmpty
                      ? const Center(
                          child: Text('暂无播放记录\n在首页打开视频或音频后会显示在这里',
                              textAlign: TextAlign.center))
                      : ListView(children: [
                          const Padding(
                              padding: EdgeInsets.all(20),
                              child: Text('当前服务器最近播放 · 最多 200 项',
                                  style: TextStyle(color: Colors.grey))),
                          for (final row in _rows)
                            CupertinoListTile(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 20, vertical: 12),
                              leading: Icon(
                                  row['type'] == FileType.VIDEO
                                      ? CupertinoIcons.play_rectangle
                                      : CupertinoIcons.music_note,
                                  color: Get.theme.primaryColor),
                              title: Text(row['name'] as String,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                              subtitle: Text(row['path'] as String,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                              trailing: const CupertinoListTileChevron(),
                              onTap: () => _open(row),
                            ),
                        ])),
    );
  }
}
