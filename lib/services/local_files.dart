import 'package:xlist/common/platform_capabilities.dart';
import 'runtime_diagnostics.dart';
import 'package:xlist/common/capability_channel.dart';
import 'dart:convert';
import 'package:image_gallery_saver/image_gallery_saver.dart';
import 'dart:typed_data';
import 'package:collection/collection.dart' show compareNatural;
import 'package:flutter/services.dart';

enum LocalFileKind {
  folder,
  image,
  video,
  audio,
  text,
  document,
  archive,
  other
}

class LocalEntry {
  const LocalEntry(
      {required this.uri,
      required this.name,
      this.mime = '',
      this.isDirectory = false,
      this.size = 0,
      this.modified = 0,
      this.accessible = true,
      this.treeUri});
  final String uri, name, mime;
  final bool isDirectory, accessible;
  final int size, modified;
  final String? treeUri;

  factory LocalEntry.fromMap(Map<dynamic, dynamic> value) => LocalEntry(
      uri: value['uri'] as String,
      name: value['name'] as String? ?? '未命名',
      mime: value['mime'] as String? ?? '',
      isDirectory: value['isDirectory'] == true,
      size: (value['size'] as num?)?.toInt() ?? 0,
      modified: (value['modified'] as num?)?.toInt() ?? 0,
      accessible: value['accessible'] != false,
      treeUri: value['treeUri'] as String?);

  LocalFileKind get kind {
    if (isDirectory) return LocalFileKind.folder;
    final extension =
        name.contains('.') ? name.split('.').last.toLowerCase() : '';
    if (mime.startsWith('image/') ||
        ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'heif', 'avif']
            .contains(extension)) return LocalFileKind.image;
    if (mime.startsWith('video/') ||
        [
          'mp4',
          'mkv',
          'avi',
          'mov',
          'webm',
          'm4v',
          'ts',
          'm2ts',
          '3gp',
          'flv',
          'wmv',
          'iso',
          'rmvb'
        ].contains(extension)) return LocalFileKind.video;
    if (mime.startsWith('audio/') ||
        ['mp3', 'flac', 'wav', 'aac', 'm4a', 'ogg', 'opus', 'ape', 'wma']
            .contains(extension)) return LocalFileKind.audio;
    if (mime.startsWith('text/') ||
        [
          'txt',
          'md',
          'json',
          'xml',
          'csv',
          'log',
          'yaml',
          'yml',
          'ini',
          'conf',
          'srt',
          'ass',
          'sql',
          'dart',
          'kt',
          'java',
          'js',
          'py'
        ].contains(extension)) return LocalFileKind.text;
    if (['pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'epub']
            .contains(extension) ||
        mime == 'application/pdf') return LocalFileKind.document;
    if (['zip', 'rar', '7z', 'tar', 'gz', 'xz'].contains(extension)) {
      return LocalFileKind.archive;
    }
    return LocalFileKind.other;
  }

  String get sizeLabel {
    if (isDirectory) return '文件夹';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    if (size < 1024 * 1024 * 1024) {
      return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(size / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
}

class LocalFilesApi {
  const LocalFilesApi();
  static const channel = CapabilityMethodChannel('io.xlist/local_files');
  Future<LocalEntry?> chooseRoot() async {
    final row = await channel.invokeMapMethod<dynamic, dynamic>('chooseRoot');
    if (row != null) {
      RuntimeDiagnostics.instance.record(RuntimeEvent.local_root_added);
    }
    return row == null ? null : LocalEntry.fromMap(row);
  }

  Future<List<LocalEntry>> entries([String? uri]) async {
    try {
      final rows = await channel.invokeListMethod<dynamic>(
              uri == null ? 'roots' : 'list',
              uri == null ? null : {'uri': uri}) ??
          [];
      final entries =
          rows.map((row) => LocalEntry.fromMap(row as Map)).toList();
      entries.sort((a, b) {
        if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
        final order =
            compareNatural(a.name.toLowerCase(), b.name.toLowerCase());
        return order == 0 ? a.name.compareTo(b.name) : order;
      });
      RuntimeDiagnostics.instance.record(RuntimeEvent.local_list_loaded);
      return entries;
    } catch (_) {
      RuntimeDiagnostics.instance.record(RuntimeEvent.local_access_failed);
      rethrow;
    }
  }

  Future<void> removeRoot(LocalEntry entry) async {
    await channel.invokeMethod<void>('removeRoot', {'treeUri': entry.treeUri});
    RuntimeDiagnostics.instance.record(RuntimeEvent.local_root_removed);
  }

  bool get ios => supportsIosChannel(PlatformCapability.localFiles);
  Future<T?> _ios<T>(String method, Map<String, Object?> args) async {
    if (!ios) throw UnsupportedError('此功能仅适用于 iOS 本地文件');
    try {
      return await channel.invokeMethod<T>(method, args);
    } catch (_) {
      RuntimeDiagnostics.instance.record(RuntimeEvent.local_access_failed);
      rethrow;
    }
  }

  Future<LocalEntry?> importFile() async {
    final row = await _ios<Map>('importFile', {});
    return row == null ? null : LocalEntry.fromMap(row);
  }

  Future<void> _operation(String method, LocalEntry entry, RuntimeEvent event,
      [Map<String, Object?> extra = const {}]) async {
    await _ios<Object?>(method, {'uri': entry.uri, ...extra});
    RuntimeDiagnostics.instance.record(event);
  }

  Future<void> mkdir(LocalEntry parent, String name) =>
      _operation('mkdir', parent, RuntimeEvent.local_mkdir, {'name': name});
  Future<void> rename(LocalEntry entry, String name) =>
      _operation('rename', entry, RuntimeEvent.local_rename, {'name': name});
  Future<void> copy(LocalEntry entry, LocalEntry destination) => _operation(
      'copy',
      entry,
      RuntimeEvent.local_copy,
      {'destinationUri': destination.uri});
  Future<void> move(LocalEntry entry, LocalEntry destination) => _operation(
      'move',
      entry,
      RuntimeEvent.local_move,
      {'destinationUri': destination.uri});
  Future<void> delete(LocalEntry entry) =>
      _operation('delete', entry, RuntimeEvent.local_delete);
  Future<void> share(LocalEntry entry) =>
      _operation('share', entry, RuntimeEvent.local_share);
  Future<LocalEntry> stat(LocalEntry entry) async =>
      LocalEntry.fromMap((await _ios<Map>('stat', {'uri': entry.uri}))!);
  Future<Map> readRange(LocalEntry entry,
          {int offset = 0, int length = 4096}) async =>
      (await _ios<Map>('readRange',
          {'uri': entry.uri, 'offset': offset, 'length': length}))!;
  Future<Map> plist(LocalEntry entry) async =>
      (await _ios<Map>('plist', {'uri': entry.uri}))!;
  Future<Map> sqliteTables(LocalEntry entry) async =>
      (await _ios<Map>('sqliteTables', {'uri': entry.uri}))!;
  Future<Map> sqliteRows(LocalEntry entry, String table,
          {int offset = 0, int limit = 50}) async =>
      (await _ios<Map>('sqliteRows', {
        'uri': entry.uri,
        'table': table,
        'offset': offset,
        'limit': limit
      }))!;
  Future<LocalMediaLease> acquireMedia(String uri) async {
    final row = (await _ios<Map>('resolveMedia', {'uri': uri}))!;
    return LocalMediaLease(row['url'] as String, row['accessToken'] as String,
        (token) => releaseMedia(token));
  }

  Future<void> releaseMedia(String token) =>
      _ios<void>('releaseMedia', {'accessToken': token});

  Future<void> saveImage(LocalEntry entry,
      {Future<dynamic> Function(String)? saveFile}) async {
    LocalMediaLease? lease;
    try {
      String path;
      if (ios) {
        lease = await acquireMedia(entry.uri);
        final uri = Uri.parse(lease.url);
        if (uri.scheme != 'file') throw StateError('Invalid media lease');
        path = uri.toFilePath(windows: false);
      } else {
        final uri = Uri.parse(entry.uri);
        if (uri.scheme != 'file') throw UnsupportedError('File path required');
        path = uri.toFilePath();
      }
      final result = saveFile != null
          ? await saveFile(path)
          : ios
              ? await _ios<Map>('saveImageFile',
                  {'url': lease!.url, 'accessToken': lease.token})
              : await ImageGallerySaver.saveFile(path);
      if (result is! Map || result['isSuccess'] != true)
        throw StateError('Save failed');
      RuntimeDiagnostics.instance
          .record(RuntimeEvent.image_save, {'status': 'success'});
    } catch (error) {
      RuntimeDiagnostics.instance.failure(RuntimeEvent.image_save, error);
      rethrow;
    } finally {
      await lease?.release();
    }
  }

  Future<dynamic> saveManagedImage(String path) => ios
      ? _ios<Map>('saveImageFile', {'url': Uri.file(path).toString()})
      : ImageGallerySaver.saveFile(path);

  Future<void> open(LocalEntry entry) =>
      channel.invokeMethod<void>('open', {'uri': entry.uri});
  Future<Uint8List> image(LocalEntry entry,
          {int? maxWidth, int? maxHeight}) async =>
      (await channel.invokeMethod<Uint8List>('image', {
        'uri': entry.uri,
        if (maxWidth != null) 'maxWidth': maxWidth,
        if (maxHeight != null) 'maxHeight': maxHeight
      }))!;
  Future<String> text(LocalEntry entry) async {
    final bytes =
        (await channel.invokeMethod<Uint8List>('text', {'uri': entry.uri}))!;
    return utf8
        .decode(bytes, allowMalformed: true)
        .replaceFirst(RegExp(r'^\uFEFF'), '');
  }
}

/// A single owner releases once even when route disposal races source replacement.
class LocalMediaLease {
  LocalMediaLease(this.url, this.token, this._release);
  final String url, token;
  final Future<void> Function(String) _release;
  Future<void>? _released;
  Future<void> release() => _released ??= _release(token);
}

enum LocalSort { name, size, modified, type }

List<LocalEntry> sortLocalEntries(Iterable<LocalEntry> entries, LocalSort sort,
    {bool descending = false}) {
  final result = entries.toList();
  result.sort((a, b) {
    if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
    int order;
    switch (sort) {
      case LocalSort.name:
        order = compareNatural(a.name.toLowerCase(), b.name.toLowerCase());
        break;
      case LocalSort.size:
        order = a.size.compareTo(b.size);
        break;
      case LocalSort.modified:
        order = a.modified.compareTo(b.modified);
        break;
      case LocalSort.type:
        order = a.kind.index.compareTo(b.kind.index);
        break;
    }
    final tie = order == 0 ? a.name.compareTo(b.name) : order;
    return descending ? -tie : tie;
  });
  return result;
}

class LocalBatchResult {
  const LocalBatchResult(this.succeeded, this.failed,
      {this.partial = const []});
  final List<LocalEntry> succeeded, failed, partial;
  static Future<LocalBatchResult> run(Iterable<LocalEntry> entries,
      Future<void> Function(LocalEntry) action) async {
    final succeeded = <LocalEntry>[],
        failed = <LocalEntry>[],
        partial = <LocalEntry>[];
    for (final entry in entries) {
      try {
        await action(entry);
        succeeded.add(entry);
      } on PlatformException catch (error) {
        if (error.code == 'MOVE_PARTIAL_SOURCE_RETAINED') {
          partial.add(entry);
        } else {
          failed.add(entry);
        }
      } catch (_) {
        failed.add(entry);
      }
    }
    return LocalBatchResult(
        List.unmodifiable(succeeded), List.unmodifiable(failed),
        partial: List.unmodifiable(partial));
  }
}
