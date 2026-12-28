import 'package:xlist/common/capability_channel.dart';
import 'dart:convert';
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
    if (['zip', 'rar', '7z', 'tar', 'gz', 'xz'].contains(extension))
      return LocalFileKind.archive;
    return LocalFileKind.other;
  }

  String get sizeLabel {
    if (isDirectory) return '文件夹';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    if (size < 1024 * 1024 * 1024)
      return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(size / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
}

class LocalFilesApi {
  const LocalFilesApi();
  static const channel = CapabilityMethodChannel('io.xlist/local_files');
  Future<LocalEntry?> chooseRoot() async {
    final row = await channel.invokeMapMethod<dynamic, dynamic>('chooseRoot');
    return row == null ? null : LocalEntry.fromMap(row);
  }

  Future<List<LocalEntry>> entries([String? uri]) async {
    final rows = await channel.invokeListMethod<dynamic>(
            uri == null ? 'roots' : 'list',
            uri == null ? null : {'uri': uri}) ??
        [];
    final entries = rows.map((row) => LocalEntry.fromMap(row as Map)).toList();
    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      final order = compareNatural(a.name.toLowerCase(), b.name.toLowerCase());
      return order == 0 ? a.name.compareTo(b.name) : order;
    });
    return entries;
  }

  Future<void> removeRoot(LocalEntry entry) =>
      channel.invokeMethod<void>('removeRoot', {'treeUri': entry.treeUri});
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
