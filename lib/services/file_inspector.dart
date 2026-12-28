import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'local_files.dart';

String inspectorErrorText(Object error) =>
    error is PlatformException && error.code == 'SQLITE_WAL_READONLY'
        ? '此数据库使用 WAL，无法保证只读检查的一致性。请先由原应用安全关闭数据库。'
        : '无法只读检查此文件。';

class TextPreview {
  const TextPreview(this.text, this.encoding, this.truncated);
  final String text, encoding;
  final bool truncated;
}

TextPreview decodeInspectorText(List<int> input, {bool truncated = false}) {
  var bytes = input;
  if (bytes.length >= 2 &&
      ((bytes[0] == 255 && bytes[1] == 254) ||
          (bytes[0] == 254 && bytes[1] == 255))) {
    final little = bytes[0] == 255;
    final units = <int>[];
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      units.add(
          little ? bytes[i] | bytes[i + 1] << 8 : bytes[i] << 8 | bytes[i + 1]);
    }
    if (truncated &&
        units.isNotEmpty &&
        units.last >= 0xd800 &&
        units.last <= 0xdbff) units.removeLast();
    return TextPreview(String.fromCharCodes(units),
        little ? 'UTF-16 LE' : 'UTF-16 BE', truncated);
  }
  if (bytes.length >= 3 &&
      bytes[0] == 239 &&
      bytes[1] == 187 &&
      bytes[2] == 191) bytes = bytes.sublist(3);
  if (truncated && bytes.isNotEmpty) {
    var start = bytes.length - 1;
    while (start >= 0 && bytes[start] & 0xc0 == 0x80) {
      start--;
    }
    if (start >= 0) {
      final lead = bytes[start];
      final needed = lead >= 0xf0 && lead <= 0xf4
          ? 4
          : lead >= 0xe0 && lead <= 0xef
              ? 3
              : lead >= 0xc2 && lead <= 0xdf
                  ? 2
                  : 1;
      if (bytes.length - start < needed) bytes = bytes.sublist(0, start);
    }
  }
  try {
    return TextPreview(utf8.decode(bytes), 'UTF-8', truncated);
  } on FormatException {
    return TextPreview(latin1.decode(bytes), 'Latin1', truncated);
  }
}

String formatHex(List<int> bytes, {int offset = 0}) {
  if (offset < 0) throw ArgumentError.value(offset);
  final lines = <String>[];
  for (var i = 0; i < bytes.length; i += 16) {
    final row = bytes.skip(i).take(16).toList();
    final hex = row
        .map((v) => v.toRadixString(16).padLeft(2, '0'))
        .join(' ')
        .padRight(47);
    final ascii = row
        .map((v) => v >= 32 && v <= 126 ? String.fromCharCode(v) : '.')
        .join();
    lines.add(
        '${(offset + i).toRadixString(16).padLeft(8, '0')}  $hex  |$ascii|');
  }
  return lines.join('\n');
}

class InspectorRange {
  InspectorRange.fromMap(Map map,
      {required int expectedOffset, int maxLength = 65536})
      : bytes = map['bytes'] is Uint8List
            ? Uint8List.fromList(map['bytes'] as Uint8List)
            : throw const FormatException('Invalid bytes'),
        offset = map['offset'] as int,
        size = (map['size'] as num).toInt(),
        eof = map['eof'] == true {
    if (offset != expectedOffset ||
        offset < 0 ||
        size < offset ||
        bytes.length > maxLength ||
        bytes.length > size - offset ||
        eof != (offset + bytes.length >= size)) {
      throw const FormatException('Invalid range');
    }
  }
  final Uint8List bytes;
  final int offset, size;
  final bool eof;
}

class PlistNode {
  PlistNode._(this.type, this.value, this.key, this.children, this.truncated);
  final String type;
  final Object? value;
  final String? key;
  final List<PlistNode> children;
  final bool truncated;
  static PlistNode parse(Map map) {
    var count = 0;
    var bytes = 0;
    PlistNode node(Map row, int depth) {
      if (++count > 2000 || depth > 16) {
        throw const FormatException('Plist limit');
      }
      final type = row['type'];
      if (!const {
        'dict',
        'array',
        'string',
        'int',
        'double',
        'bool',
        'date',
        'data'
      }.contains(type)) throw const FormatException('Invalid plist type');
      final value = row['value'];
      if (value != null &&
          value is! String &&
          value is! num &&
          value is! bool) {
        throw const FormatException('Invalid plist value');
      }
      if (value is String && value.length > 8192) {
        throw const FormatException('Plist limit');
      }
      if (row['key'] != null && row['key'] is! String) {
        throw const FormatException('Invalid key');
      }
      final key = row['key'] as String?;
      bytes += 64 +
          (key == null ? 0 : utf8.encode(key).length) +
          (value is String ? utf8.encode(value).length : 0);
      if (bytes > 128 * 1024 || key != null && utf8.encode(key).length > 256) {
        throw const FormatException('Plist output limit');
      }
      final raw = row['children'] ?? const [];
      if (raw is! List || raw.any((child) => child is! Map)) {
        throw const FormatException('Invalid children');
      }
      if (depth >= 16 && raw.isNotEmpty)
        throw const FormatException('Plist depth limit');
      return PlistNode._(
          type as String,
          value,
          row['key'] as String?,
          List.unmodifiable(raw.map((child) => node(child as Map, depth + 1))),
          row['truncated'] == true);
    }

    return node(map, 0);
  }

  String format([int depth = 0]) =>
      '${'  ' * depth}${key == null ? '' : '$key: '}[$type] ${value ?? ''}${truncated ? ' …' : ''}\n${children.map((e) => e.format(depth + 1)).join()}';
}

class SqlitePage {
  SqlitePage.fromMap(Map map, {required int expectedOffset})
      : offset = map['offset'] as int,
        nextOffset = map['nextOffset'] as int? ??
            (map['offset'] as int) + (map['rows'] as List).length,
        hasMore = map['hasMore'] == true,
        truncated = map['truncated'] == true,
        columns = List<Map>.unmodifiable((map['columns'] as List)
            .cast<Map>()
            .map((column) => Map.unmodifiable(column))),
        rows = List<List>.unmodifiable((map['rows'] as List)
            .cast<List>()
            .map((row) => List.unmodifiable(row))) {
    if (map['readOnly'] != true ||
        offset != expectedOffset ||
        offset < 0 ||
        nextOffset != offset + rows.length ||
        hasMore && nextOffset <= offset ||
        columns.isEmpty ||
        columns.length > 64 ||
        rows.length > 50 ||
        columns
            .any((col) => col['name'] is! String || col['type'] is! String) ||
        rows.any((row) =>
            row.length != columns.length ||
            row.any((cell) =>
                cell != null && (cell is! String || cell.length > 4096)))) {
      throw const FormatException('Invalid SQLite page');
    }
  }
  final int offset, nextOffset;
  final bool hasMore, truncated;
  final List<Map> columns;
  final List<List> rows;
}

class FileInspector {
  FileInspector(this.entry, {this.api = const LocalFilesApi()});
  final LocalEntry entry;
  final LocalFilesApi api;
  Set<String>? _tables;
  Future<InspectorRange> range({int offset = 0, int length = 4096}) async {
    if (offset < 0 || length < 1 || length > 65536) {
      throw ArgumentError('Invalid range');
    }
    return InspectorRange.fromMap(
        await api.readRange(entry, offset: offset, length: length),
        expectedOffset: offset,
        maxLength: length);
  }

  Future<TextPreview> text() async {
    final bytes = BytesBuilder(copy: false);
    var offset = 0, eof = false;
    while (offset < 256 * 1024 && !eof) {
      final page = await range(offset: offset, length: 65536);
      bytes.add(page.bytes);
      offset += page.bytes.length;
      eof = page.eof;
      if (page.bytes.isEmpty) break;
    }
    return decodeInspectorText(bytes.takeBytes(), truncated: !eof);
  }

  Future<List<String>> tables() async {
    final map = await api.sqliteTables(entry);
    final rows = map['tables'];
    if (map['readOnly'] != true ||
        rows is! List ||
        rows.length > 100 ||
        rows.any((e) => e is! String || e.length > 256)) {
      throw const FormatException('Invalid tables');
    }
    _tables = rows.cast<String>().toSet();
    return List.unmodifiable(_tables!);
  }

  Future<SqlitePage> rows(String table, {int offset = 0}) async {
    if (_tables == null ||
        !_tables!.contains(table) ||
        offset < 0 ||
        offset > 1000000) throw ArgumentError('Unverified table');
    return SqlitePage.fromMap(
        await api.sqliteRows(entry, table, offset: offset),
        expectedOffset: offset);
  }
}
