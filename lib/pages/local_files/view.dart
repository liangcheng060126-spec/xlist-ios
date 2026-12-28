import 'package:xlist/common/platform_capabilities.dart';
import 'package:xlist/pages/local_files/inspector_page.dart';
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
  LocalSort _sort = LocalSort.name;
  bool _descending = false;
  final _selected = <String>{};
  bool get _ios => supportsIosChannel(PlatformCapability.localFiles);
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
      if (mounted && generation == _generation) {
        setState(() => _entries = entries);
      }
    } on PlatformException catch (e) {
      if (mounted && generation == _generation) {
        setState(() => _error = e.message ?? '读取文件夹失败，请重新授权');
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _error = '读取文件夹失败，请重试');
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _choose() async {
    if (_choosing) return;
    setState(() => _choosing = true);
    try {
      final entry = await widget.api.chooseRoot();
      if (!mounted || entry == null) return;
      if (!entry.isDirectory) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('文件已复制导入“我的文件”。iOS 12 使用单文件导入。')));
        await _load();
        return;
      }
      if (_root) {
        await _load();
      } else {
        Navigator.of(context).pushReplacement(MaterialPageRoute<void>(
            builder: (_) => LocalFilesPage(directory: entry, api: widget.api)));
      }
    } on PlatformException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message ?? '无法选择文件夹')));
      }
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
  }

  Future<void> _open(LocalEntry entry) async {
    if (_selected.isNotEmpty) {
      setState(() {
        if (!_selected.add(entry.uri)) _selected.remove(entry.uri);
      });
      return;
    }
    if (_ios &&
        !entry.isDirectory &&
        ['plist', 'db', 'sqlite', 'sqlite3']
            .contains(entry.name.split('.').last.toLowerCase())) {
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => InspectorPage(
              entry: entry,
              api: widget.api,
              mode: entry.name.toLowerCase().endsWith('.plist')
                  ? InspectorMode.plist
                  : InspectorMode.sqlite)));
      return;
    }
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
        page = _ios
            ? InspectorPage(entry: entry, api: widget.api)
            : LocalPreviewPage(entry: entry, api: widget.api);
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
    if (mounted) {
      await Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => page!));
    }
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
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message ?? '移除失败')));
      }
    }
  }

  Future<String?> _name(String title, [String initial = '']) async {
    final result = await showDialog<String>(
        context: context,
        builder: (_) => _LocalNameDialog(title: title, initial: initial));
    return result == null || result.trim().isEmpty ? null : result.trim();
  }

  Future<void> _mkdir() async {
    final name = await _name('新建文件夹');
    if (name == null || widget.directory == null) return;
    await _run(() => widget.api.mkdir(widget.directory!, name));
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      if (mounted) await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('操作失败，请检查授权或同名文件。原文件不会被静默覆盖。')));
      }
    }
  }

  Future<LocalEntry?> _destination() async {
    final navigator = <LocalEntry>[];
    var entries = await widget.api.entries();
    if (!mounted) return null;
    return showDialog<LocalEntry>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, setDialog) => AlertDialog(
                    title: Text(
                        navigator.isEmpty ? '选择目标目录' : navigator.last.name),
                    content: SizedBox(
                        width: 360,
                        height: 320,
                        child: ListView(children: [
                          if (navigator.isNotEmpty)
                            ListTile(
                                leading: const Icon(Icons.arrow_upward),
                                title: const Text('上一级'),
                                onTap: () async {
                                  navigator.removeLast();
                                  final rows = await widget.api.entries(
                                      navigator.isEmpty
                                          ? null
                                          : navigator.last.uri);
                                  if (context.mounted) {
                                    setDialog(() => entries = rows);
                                  }
                                }),
                          for (final entry in entries
                              .where((e) => e.isDirectory && e.accessible))
                            ListTile(
                                leading: const Icon(Icons.folder),
                                title: Text(entry.name),
                                onTap: () async {
                                  try {
                                    final rows =
                                        await widget.api.entries(entry.uri);
                                    if (context.mounted) {
                                      setDialog(() {
                                        navigator.add(entry);
                                        entries = rows;
                                      });
                                    }
                                  } catch (_) {
                                    /* Keep the current destination when a grant is unavailable. */
                                  }
                                }),
                        ])),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('取消')),
                      TextButton(
                          onPressed: navigator.isEmpty
                              ? null
                              : () => Navigator.pop(context, navigator.last),
                          child: const Text('选择此目录'))
                    ])));
  }

  Future<void> _batch(String action, List<LocalEntry> entries) async {
    LocalEntry? destination;
    if (action == 'copy' || action == 'move') {
      destination = await _destination();
      if (destination == null) return;
    }
    if (!mounted) return;
    if (action == 'delete') {
      final confirm = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                  title: Text('删除 ${entries.length} 项文件？'),
                  content: const Text('此操作会删除选中的文件，无法在本应用中撤销。'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('取消')),
                    TextButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('删除'))
                  ]));
      if (confirm != true) return;
    }
    final result = await LocalBatchResult.run(entries, (entry) {
      if (action == 'copy') return widget.api.copy(entry, destination!);
      if (action == 'move') return widget.api.move(entry, destination!);
      return widget.api.delete(entry);
    });
    if (!mounted) return;
    setState(() => _selected.clear());
    await _load();
    if (!mounted) return;
    await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
                title: Text(result.partial.isEmpty
                    ? '成功 ${result.succeeded.length} 项，失败 ${result.failed.length} 项'
                    : '成功 ${result.succeeded.length} 项，部分成功 ${result.partial.length} 项，失败 ${result.failed.length} 项'),
                content: SingleChildScrollView(
                    child: Text([
                  for (final entry in result.succeeded) '成功：${entry.name}',
                  for (final entry in result.partial)
                    '部分成功：${entry.name}（目标已复制，源文件删除失败）',
                  for (final entry in result.failed) '失败：${entry.name}',
                ].join('\n'))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('确定'))
                ]));
  }

  Future<void> _menu(LocalEntry entry) async {
    try {
      await _menuAction(entry);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('文件操作失败，请检查授权后重试')));
    }
  }

  Future<void> _menuAction(LocalEntry entry) async {
    final externalRoot = _root &&
        entry.treeUri != null &&
        (!_ios ||
            !const {'files', 'downloads'}
                .contains(Uri.tryParse(entry.uri)?.host));
    final actions = <String, String>{
      if (supportsAndroidChannel(PlatformCapability.lanShare) &&
          entry.isDirectory &&
          entry.accessible)
        'lan': '局域网分享文件夹',
      if (externalRoot) 'remove': '移除入口',
      if (_ios && !_root) ...{
        'select': '选择',
        'rename': '重命名',
        'copy': '复制',
        'move': '移动',
        'delete': '删除',
        'stat': '详情',
        'systemShare': '分享'
      },
      if (_ios && !entry.isDirectory) ...{
        'text': '按文本查看',
        'hex': '按 Hex 查看',
        'plist': '按 Plist 查看',
        'sqlite': '按 SQLite 查看'
      },
    };
    final action = await showModalBottomSheet<String>(
        context: context,
        builder: (context) => SafeArea(
                child: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final item in actions.entries)
                ListTile(
                    title: Text(item.value),
                    onTap: () => Navigator.pop(context, item.key))
            ]))));
    if (!mounted || action == null) return;
    if (action == 'lan') {
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => LanSharePage(source: FolderSharing.local(entry))));
    } else if (action == 'remove') {
      await _remove(entry);
    } else if (action == 'select') {
      setState(() => _selected.add(entry.uri));
    } else if (action == 'rename') {
      final name = await _name('重命名', entry.name);
      if (name != null) await _run(() => widget.api.rename(entry, name));
    } else if (['copy', 'move', 'delete'].contains(action)) {
      await _batch(action, [entry]);
    } else if (action == 'systemShare') {
      await _run(() => widget.api.share(entry));
    } else if (action == 'stat') {
      final info = await widget.api.stat(entry);
      if (!mounted) return;
      await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
                  title: Text(info.name),
                  content: Text(
                      '${info.sizeLabel}\n类型：${info.kind.name}\n修改：${DateTime.fromMillisecondsSinceEpoch(info.modified)}'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('确定'))
                  ]));
    } else {
      final mode = InspectorMode.values.byName(action);
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) =>
              InspectorPage(entry: entry, api: widget.api, mode: mode)));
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
    if (_error.isNotEmpty) {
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
    }
    final rows = sortLocalEntries(_entries, _sort, descending: _descending)
        .where(
            (entry) => entry.name.toLowerCase().contains(_query.toLowerCase()))
        .toList();
    if (rows.isEmpty) {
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
    }
    if (!_grid) {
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
                  selected: _selected.contains(entry.uri),
                  trailing: entry.treeUri == null && !_ios
                      ? null
                      : IconButton(
                          tooltip: '移除入口',
                          onPressed: () => _menu(entry),
                          icon: const Icon(Icons.more_horiz)),
                  onTap: () => _open(entry),
                  onLongPress:
                      _ios || entry.isDirectory || entry.treeUri != null
                          ? () => _menu(entry)
                          : null);
            },
          ));
    }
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
                      onLongPress:
                          _ios || entry.isDirectory || entry.treeUri != null
                              ? () => _menu(entry)
                              : null,
                      child: Column(children: [
                        if (_selected.contains(entry.uri))
                          const Icon(Icons.check_circle),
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
              PopupMenuButton<LocalSort>(
                  tooltip: '排序',
                  initialValue: _sort,
                  onSelected: (value) => setState(() {
                        if (_sort == value) _descending = !_descending;
                        _sort = value;
                      }),
                  itemBuilder: (_) => [
                        for (final value in LocalSort.values)
                          PopupMenuItem(
                              value: value,
                              child: Text(const [
                                '名称',
                                '大小',
                                '修改时间',
                                '类型'
                              ][value.index]))
                      ]),
              if (_ios && !_root)
                IconButton(
                    tooltip: '新建文件夹',
                    onPressed: _mkdir,
                    icon: const Icon(Icons.create_new_folder)),
              if (_ios && _root)
                IconButton(
                    tooltip: '导入文件（iOS 12 通过复制导入）',
                    onPressed: () => _run(() async {
                          await widget.api.importFile();
                        }),
                    icon: const Icon(Icons.file_download)),
              if (_selected.isNotEmpty)
                PopupMenuButton<String>(
                    tooltip: '批量操作',
                    onSelected: (action) {
                      if (action == 'cancel') {
                        setState(() => _selected.clear());
                        return;
                      }
                      _batch(
                          action,
                          _entries
                              .where((entry) => _selected.contains(entry.uri))
                              .toList());
                    },
                    itemBuilder: (_) => [
                          for (final item in {
                            'copy': '复制所选',
                            'move': '移动所选',
                            'delete': '删除所选',
                            'cancel': '取消选择'
                          }.entries)
                            PopupMenuItem(
                                value: item.key, child: Text(item.value))
                        ]),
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

class _LocalNameDialog extends StatefulWidget {
  const _LocalNameDialog({required this.title, required this.initial});
  final String title, initial;
  @override
  State<_LocalNameDialog> createState() => _LocalNameDialogState();
}

class _LocalNameDialogState extends State<_LocalNameDialog> {
  late final input = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          title: Text(widget.title),
          content: TextField(controller: input, autofocus: true),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消')),
            TextButton(
                onPressed: () => Navigator.pop(context, input.text),
                child: const Text('确定')),
          ]);
}
