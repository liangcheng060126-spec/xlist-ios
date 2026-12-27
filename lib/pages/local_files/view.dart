import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:xlist/services/grid_density.dart';
import 'package:xlist/services/local_files.dart';
import 'package:xlist/pages/local_files/viewer.dart';
import 'package:xlist/pages/local_files/images.dart';
import 'package:xlist/helper/local_media_playback.dart';
import 'package:xlist/helper/folder_sharing.dart';
import 'package:xlist/pages/setting/lan_share_page.dart';
import 'package:xlist/components/local_video_thumbnail.dart';
import 'package:xlist/storages/preferences_storage.dart';

class LocalFilesPage extends StatefulWidget {
  const LocalFilesPage(
      {super.key,
      this.directory,
      this.siblings = const [],
      this.api = const LocalFilesApi()});
  final LocalEntry? directory;
  final List<LocalEntry> siblings;
  final LocalFilesApi api;
  @override
  State<LocalFilesPage> createState() => _LocalFilesPageState();
}

class _LocalFilesPageState extends State<LocalFilesPage> {
  List<LocalEntry> _entries = [];
  bool _loading = true, _choosing = false, _grid = true;
  String _error = '', _query = '';
  int _generation = 0;
  bool get _root => widget.directory == null;

  Widget _thumbnail(LocalEntry entry, double size) {
    final fallback = Icon(_icon(entry.kind),
        color: Theme.of(context).primaryColor, size: size);
    final show = !Get.isRegistered<PreferencesStorage>() ||
        Get.find<PreferencesStorage>().isShowPreview.val;
    if (!show ||
        !entry.accessible ||
        entry.kind != LocalFileKind.video ||
        entry.name.toLowerCase().endsWith('.iso')) return fallback;
    return LocalVideoThumbnail(
        uri: entry.uri,
        name: entry.name,
        fileSize: entry.size,
        modified: entry.modified,
        size: size,
        fallback: fallback);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final entries = await widget.api.entries(widget.directory?.uri);
      if (mounted && generation == _generation)
        setState(() => _entries = entries);
    } on PlatformException catch (e) {
      if (mounted && generation == _generation)
        setState(() => _error = e.message ?? '读取文件夹失败，请重新授权');
    } catch (_) {
      if (mounted && generation == _generation)
        setState(() => _error = '读取文件夹失败，请重试');
    } finally {
      if (mounted && generation == _generation)
        setState(() => _loading = false);
    }
  }

  Future<void> _choose() async {
    if (_choosing) return;
    setState(() => _choosing = true);
    try {
      final entry = await widget.api.chooseRoot();
      if (!mounted || entry == null) return;
      if (_root) {
        await _load();
      } else {
        Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
            builder: (_) => LocalFilesPage(directory: entry, api: widget.api)));
      }
    } on PlatformException catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message ?? '无法选择文件夹')));
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
  }

  Future<void> _open(LocalEntry entry) async {
    if (!entry.accessible) {
      await _choose();
      return;
    }
    Widget? page;
    switch (entry.kind) {
      case LocalFileKind.folder:
        // Separate SAF roots are independent grants, not sibling folders.
        page = LocalFilesPage(
            directory: entry,
            api: widget.api,
            siblings: _root
                ? const []
                : _entries
                    .where((e) => e.isDirectory && e.accessible)
                    .toList());
        break;
      case LocalFileKind.image:
        page =
            LocalImagesPage(entry: entry, entries: _entries, api: widget.api);
        break;
      case LocalFileKind.text:
        page = LocalPreviewPage(entry: entry, api: widget.api);
        break;
      case LocalFileKind.audio:
      case LocalFileKind.video:
        await LocalMediaPlayback.open(entry, _entries,
            directoryName: widget.directory?.name ?? '本地文件',
            directoryUri: widget.directory?.uri,
            siblings: widget.siblings,
            api: widget.api);
        return;
      default:
        await openLocalExternally(context, entry, widget.api);
        return;
    }
    if (mounted)
      await Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => page!));
  }

  Future<void> _remove(LocalEntry entry) async {
    if (entry.treeUri == null) return;
    final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('移除本地文件夹入口？'),
                content: Text('“${entry.name}”中的文件会保留。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消')),
                  TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('移除入口')),
                ]));
    if (confirm != true) return;
    try {
      await widget.api.removeRoot(entry);
      if (mounted) await _load();
    } on PlatformException catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message ?? '移除失败')));
    }
  }

  Future<void> _menu(LocalEntry entry) async {
    final action = await showModalBottomSheet<String>(
        context: context,
        builder: (context) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (entry.isDirectory && entry.accessible)
                ListTile(
                    leading: const Icon(Icons.wifi),
                    title: const Text('局域网分享文件夹'),
                    onTap: () => Navigator.pop(context, 'share')),
              if (entry.treeUri != null)
                ListTile(
                    leading: const Icon(Icons.remove_circle_outline),
                    title: const Text('移除入口'),
                    onTap: () => Navigator.pop(context, 'remove')),
            ])));
    if (!mounted) return;
    if (action == 'share') {
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => LanSharePage(source: FolderSharing.local(entry))));
    } else if (action == 'remove') {
      await _remove(entry);
    }
  }

  IconData _icon(LocalFileKind kind) {
    switch (kind) {
      case LocalFileKind.folder:
        return Icons.folder_rounded;
      case LocalFileKind.image:
        return Icons.image_outlined;
      case LocalFileKind.video:
        return Icons.movie_outlined;
      case LocalFileKind.audio:
        return Icons.audio_file_outlined;
      case LocalFileKind.text:
        return Icons.description_outlined;
      case LocalFileKind.document:
        return Icons.article_outlined;
      case LocalFileKind.archive:
        return Icons.folder_zip_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  Widget _files(int columns) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error.isNotEmpty)
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.folder_off_outlined, size: 44),
                const SizedBox(height: 16),
                Text(_error, textAlign: TextAlign.center),
                TextButton(onPressed: _load, child: const Text('重试')),
                TextButton(
                    onPressed: _choosing ? null : _choose,
                    child: const Text('重新选择文件夹')),
              ])));
    final rows = _entries
        .where(
            (entry) => entry.name.toLowerCase().contains(_query.toLowerCase()))
        .toList();
    if (rows.isEmpty)
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(
                    _root
                        ? Icons.create_new_folder_outlined
                        : Icons.folder_open,
                    size: 56,
                    color: Theme.of(context).primaryColor),
                const SizedBox(height: 16),
                Text(
                    _query.isNotEmpty
                        ? '没有匹配的文件'
                        : _root
                            ? '添加手机中的文件夹，即可浏览本地文件'
                            : '此文件夹为空',
                    textAlign: TextAlign.center),
                if (_root)
                  Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: FilledButton.icon(
                          onPressed: _choosing ? null : _choose,
                          icon: const Icon(Icons.add),
                          label: const Text('添加本地文件夹'))),
              ])));
    if (!_grid)
      return RefreshIndicator(
          onRefresh: _load,
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final entry = rows[index];
              return ListTile(
                  leading: _thumbnail(entry, 34),
                  title: Text(entry.name,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle:
                      Text(entry.accessible ? entry.sizeLabel : '授权已失效，点击重新选择'),
                  trailing: entry.treeUri == null
                      ? null
                      : IconButton(
                          tooltip: '移除入口',
                          onPressed: () => _menu(entry),
                          icon: const Icon(Icons.more_horiz)),
                  onTap: () => _open(entry),
                  onLongPress: entry.isDirectory || entry.treeUri != null
                      ? () => _menu(entry)
                      : null);
            },
          ));
    return LayoutBuilder(builder: (context, constraints) {
      final width = (constraints.maxWidth - 32 - 10 * (columns - 1)) / columns;
      final iconSize = (width * 0.6).clamp(30, 76).toDouble();
      final fontSize = width < 70 ? 12.0 : 14.0;
      final height = iconSize +
          MediaQuery.textScalerOf(context).scale(fontSize) * 4.1 +
          30;
      return RefreshIndicator(
          onRefresh: _load,
          child: GridView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            itemCount: rows.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                crossAxisSpacing: 10,
                mainAxisSpacing: 12,
                mainAxisExtent: height),
            itemBuilder: (context, index) {
              final entry = rows[index];
              return Material(
                  color: Colors.transparent,
                  child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _open(entry),
                      onLongPress: entry.isDirectory || entry.treeUri != null
                          ? () => _menu(entry)
                          : null,
                      child: Column(children: [
                        _thumbnail(entry, iconSize),
                        const SizedBox(height: 10),
                        Text(entry.name,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: fontSize, height: 1.3)),
                        const SizedBox(height: 4),
                        Text(entry.accessible ? entry.sizeLabel : '需重新授权',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: fontSize - 1,
                                height: 1.3,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurface
                                    .withOpacity(0.55))),
                      ])));
            },
          ));
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text(widget.directory?.name ?? '本地文件',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              if (_root)
                IconButton(
                    tooltip: '添加本地文件夹',
                    onPressed: _choosing ? null : _choose,
                    icon: const Icon(Icons.create_new_folder_outlined)),
              IconButton(
                  tooltip: _grid ? '列表' : '网格',
                  onPressed: () => setState(() => _grid = !_grid),
                  icon:
                      Icon(_grid ? Icons.view_list_outlined : Icons.grid_view)),
              IconButton(
                  tooltip: '刷新',
                  onPressed: _loading ? null : _load,
                  icon: const Icon(Icons.refresh)),
            ]),
        body: SafeArea(
            child: Column(children: [
          if (_choosing) const LinearProgressIndicator(),
          Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(
                    hintText: '搜索当前文件夹',
                    prefixIcon: const Icon(Icons.search),
                    isDense: true,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14))),
              )),
          Expanded(
              child: Get.isRegistered<GridDensity>()
                  ? Obx(() => _files(Get.find<GridDensity>().columns.value))
                  : _files(3)),
        ])),
      );
}
