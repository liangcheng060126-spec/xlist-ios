import 'dart:convert';
import 'dart:typed_data';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/services/file_inspector.dart';
import 'package:xlist/services/local_files.dart';
import 'package:xlist/helper/playback_source.dart';
import 'package:xlist/pages/local_files/inspector_page.dart';

const entry = LocalEntry(uri: 'xlist-local://files/item', name: 'item');

class _Api extends LocalFilesApi {
  int releases = 0, reads = 0;
  List<int> bytes = [];
  @override
  Future<Map> readRange(LocalEntry entry,
      {int offset = 0, int length = 4096}) async {
    reads++;
    final part = bytes.skip(offset).take(length).toList();
    return {
      'bytes': Uint8List.fromList(part),
      'offset': offset,
      'size': bytes.length,
      'eof': offset + part.length >= bytes.length
    };
  }

  @override
  Future<Map> sqliteTables(LocalEntry entry) async => {
        'tables': ['safe'],
        'readOnly': true
      };
  @override
  Future<Map> sqliteRows(LocalEntry entry, String table,
          {int offset = 0, int limit = 50}) async =>
      {
        'columns': [
          {'name': 'value', 'type': 'TEXT'}
        ],
        'rows': [
          ['hello']
        ],
        'offset': offset,
        'hasMore': false,
        'readOnly': true,
        'truncated': false
      };
  @override
  Future<LocalMediaLease> acquireMedia(String uri) async =>
      LocalMediaLease('file:///sandbox/${uri.split('/').last}', '$uri-token',
          (_) async {
        releases++;
      });
}

class _PagedApi extends _Api {
  final offsets = <int>[];
  @override
  Future<Map> sqliteRows(LocalEntry entry, String table,
      {int offset = 0, int limit = 50}) async {
    offsets.add(offset);
    return {
      'columns': [
        {'name': 'value', 'type': 'TEXT'}
      ],
      'rows': List.generate(3, (i) => ['row ${offset + i}']),
      'offset': offset,
      'nextOffset': offset + 3,
      'hasMore': true,
      'readOnly': true,
      'truncated': true,
    };
  }
}

class _LeaseApi extends LocalFilesApi {
  int acquired = 0;
  final released = <String>[];
  Completer<void>? gate;
  @override
  Future<LocalMediaLease> acquireMedia(String uri) async {
    final token = 'lease-${++acquired}';
    await gate?.future;
    return LocalMediaLease('file:///external/same.mp4', token, (token) async {
      released.add(token);
    });
  }
}

void main() {
  test(
      'lease publication survives background cancellation and same URL candidate release',
      () async {
    final api = _LeaseApi();
    final access = LocalPlaybackAccess(api: api);
    final first = access.beginOperation();
    final url = await first.resolve('xlist-local://external/stable');
    first.publish(url);
    await first.dispose();
    expect(access.sourceUri, 'xlist-local://external/stable');
    expect(api.released, isEmpty);
    final cancelled = access.beginOperation();
    await cancelled.resolve('xlist-local://external/other');
    await cancelled.dispose();
    expect(api.released, ['lease-2']);
    expect(access.tokenFor(url), 'lease-1');
    final replacement = access.beginOperation();
    final resolved = await replacement.resolve(access.sourceUri!);
    replacement.publish(resolved);
    expect(access.tokenFor(url), 'lease-3');
    await replacement.confirm();
    expect(api.released, ['lease-2', 'lease-1']);
    await replacement.fail();
    expect(access.hasActiveLease, false);
    expect(access.sourceUri, 'xlist-local://external/stable');
    await access.dispose();
    expect(api.released.toSet(), {'lease-1', 'lease-2', 'lease-3'});
  });
  test('late cancelled acquire releases only its own grant', () async {
    final api = _LeaseApi()..gate = Completer<void>();
    final access = LocalPlaybackAccess(api: api);
    final cancelled = access.beginOperation();
    final result = expectLater(
        cancelled.resolve('xlist-local://external/stable'), throwsStateError);
    await cancelled.dispose();
    api.gate!.complete();
    await result;
    expect(api.released, ['lease-1']);
    await access.dispose();
  });
  test('Plist budgets count UTF-8 keys, multibyte values and placeholder nodes',
      () {
    final manyBytes = {
      'type': 'array',
      'children':
          List.generate(100, (_) => {'type': 'string', 'value': '中' * 600})
    };
    expect(() => PlistNode.parse(manyBytes), throwsFormatException);
    expect(
        () =>
            PlistNode.parse({'type': 'string', 'key': '中' * 100, 'value': ''}),
        throwsFormatException);
    final nodes = {
      'type': 'array',
      'children': List.generate(
          1999, (_) => {'type': 'string', 'value': '', 'truncated': true})
    };
    expect(PlistNode.parse(nodes).children.length, 1999);
    (nodes['children'] as List)
        .add({'type': 'string', 'value': '…', 'truncated': true});
    expect(() => PlistNode.parse(nodes), throwsFormatException);
  });
  testWidgets(
      'SQLite next offset and previous stack preserve byte-limited pages',
      (tester) async {
    final api = _PagedApi();
    await tester.pumpWidget(MaterialApp(
        home:
            InspectorPage(entry: entry, api: api, mode: InspectorMode.sqlite)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上一页'));
    await tester.pumpAndSettle();
    expect(api.offsets, [0, 3, 6, 3]);
    expect(find.text('row 3'), findsOneWidget);
  });
  test(
      'WAL errors use a fixed actionable message without native path disclosure',
      () {
    expect(
        inspectorErrorText(PlatformException(
            code: 'SQLITE_WAL_READONLY', message: '/private/secret.db')),
        contains('WAL'));
    expect(
        inspectorErrorText(PlatformException(
            code: 'SQLITE_WAL_READONLY', message: '/private/secret.db')),
        isNot(contains('secret')));
    expect(inspectorErrorText(StateError('secret')), isNot(contains('WAL')));
  });
  test('UTF-8 BOM and UTF-16 BOM decode safely', () {
    expect(decodeInspectorText([239, 187, 191, ...utf8.encode('hello')]).text,
        'hello');
    expect(decodeInspectorText([255, 254, 65, 0, 0x2d, 0x4e]).text, 'A中');
    expect(decodeInspectorText([254, 255, 0, 65]).text, 'A');
  });
  test('truncated UTF-8 drops only incomplete final multibyte scalar', () {
    for (final value in ['中', '😀', 'é']) {
      final bytes = utf8.encode(value);
      for (var i = 1; i < bytes.length; i++) {
        final preview =
            decodeInspectorText([65, ...bytes.take(i)], truncated: true);
        expect(preview.text, 'A');
        expect(preview.encoding, 'UTF-8');
        expect(preview.truncated, true);
      }
      expect(
          decodeInspectorText([65, ...bytes], truncated: true).text, 'A$value');
    }
  });
  test('invalid UTF-8 uses Latin1 and preserves byte values', () {
    final value = decodeInspectorText([65, 255, 66]);
    expect(value.encoding, 'Latin1');
    expect(value.text, 'AÿB');
  });
  test('text reads at most 256 KiB in bounded chunks', () async {
    final api = _Api()..bytes = List.filled(300 * 1024, 65);
    final value = await FileInspector(entry, api: api).text();
    expect(value.text.length, 256 * 1024);
    expect(value.truncated, true);
    expect(api.reads, 4);
  });
  test('Hex offsets, padding and printable ASCII are deterministic', () {
    final value = formatHex([0, 31, 32, 65, 126, 127, 255], offset: 4096);
    expect(value, startsWith('00001000  00 1f 20 41 7e 7f ff'));
    expect(value, endsWith('|.. A~..|'));
    expect(
        formatHex(List.filled(17, 65)).split('\n')[1], startsWith('00000010'));
    expect(() => formatHex([], offset: -1), throwsArgumentError);
  });
  test('range paging rejects tampered offsets lengths and EOF', () async {
    final api = _Api()..bytes = List.generate(8193, (i) => i % 256);
    final inspector = FileInspector(entry, api: api);
    final first = await inspector.range();
    final second = await inspector.range(offset: 4096);
    expect(first.bytes.length, 4096);
    expect(second.offset, 4096);
    expect(second.eof, false);
    expect((await inspector.range(offset: 8192)).eof, true);
    expect(inspector.range(length: 65537), throwsArgumentError);
    expect(
        () => InspectorRange.fromMap(
            {'bytes': Uint8List(2), 'size': 2, 'offset': 1, 'eof': true},
            expectedOffset: 0),
        throwsFormatException);
  });
  test('Plist typed tree keeps truncation markers and readable structure', () {
    final tree = PlistNode.parse({
      'type': 'dict',
      'children': [
        {'key': 'name', 'type': 'string', 'value': 'demo'},
        {'key': 'data', 'type': 'data', 'value': 'YWJj', 'truncated': true}
      ]
    });
    expect(tree.children.last.truncated, true);
    expect(tree.format(), contains('name: [string] demo'));
    expect(tree.format(), contains('…'));
  });
  test('Plist rejects unknown types invalid values and excessive depth', () {
    expect(() => PlistNode.parse({'type': 'object'}), throwsFormatException);
    expect(() => PlistNode.parse({'type': 'string', 'value': []}),
        throwsFormatException);
    Map value = {'type': 'string', 'value': 'leaf'};
    for (var i = 0; i < 20; i++) {
      value = {
        'type': 'array',
        'children': [value]
      };
    }
    expect(() => PlistNode.parse(value), throwsFormatException);
  });
  test('SQLite validates table allowlist before requesting rows', () async {
    final inspector = FileInspector(entry, api: _Api());
    await expectLater(inspector.rows('safe'), throwsArgumentError);
    expect(await inspector.tables(), ['safe']);
    expect((await inspector.rows('safe', offset: 50)).offset, 50);
    await expectLater(inspector.rows('safe; DELETE'), throwsArgumentError);
    await expectLater(inspector.rows('safe', offset: -1), throwsArgumentError);
  });
  test('SQLite pagination rejects inconsistent rows and mutable responses', () {
    final map = {
      'offset': 0,
      'hasMore': false,
      'readOnly': true,
      'columns': [
        {'name': 'a', 'type': 'TEXT'}
      ],
      'rows': [
        ['a', 'b']
      ]
    };
    expect(() => SqlitePage.fromMap(map, expectedOffset: 0),
        throwsFormatException);
    expect(
        () => SqlitePage.fromMap({
              ...map,
              'rows': [
                ['a']
              ],
              'readOnly': false
            }, expectedOffset: 0),
        throwsFormatException);
    expect(
        () => SqlitePage.fromMap({
              ...map,
              'rows': [
                ['a']
              ]
            }, expectedOffset: 50),
        throwsFormatException);
  });
  test('local sorting groups directories and supports all four modes', () {
    const folder = LocalEntry(uri: 'folder', name: 'z', isDirectory: true);
    const a = LocalEntry(uri: 'a', name: 'file2.txt', size: 20, modified: 2);
    const b = LocalEntry(uri: 'b', name: 'file10.mp4', size: 10, modified: 1);
    expect(sortLocalEntries([b, a, folder], LocalSort.name), [folder, a, b]);
    expect(sortLocalEntries([a, b], LocalSort.size), [b, a]);
    expect(
        sortLocalEntries([a, b], LocalSort.modified, descending: true), [a, b]);
    expect(sortLocalEntries([a, b], LocalSort.type), [b, a]);
  });
  test('batch operations continue and summarize each success and failure',
      () async {
    const a = LocalEntry(uri: 'a', name: 'a');
    const b = LocalEntry(uri: 'b', name: 'b');
    final result = await LocalBatchResult.run([a, b], (entry) async {
      if (entry.uri == 'a') throw StateError('conflict');
    });
    expect(result.succeeded, [b]);
    expect(result.failed, [a]);
  });
  test('media leases release once; source changes keep only the active grant',
      () async {
    var calls = 0;
    final lease = LocalMediaLease('file:///a', 'token', (_) async {
      calls++;
    });
    await Future.wait([lease.release(), lease.release()]);
    expect(calls, 1);
    final api = _Api();
    final access = LocalPlaybackAccess(api: api);
    final a = await access.resolve('xlist-local://files/a');
    final b = await access.resolve('xlist-local://files/b');
    expect(access.tokenFor(a), isNotNull);
    expect(api.releases, 0);
    await access.retainOnly(b);
    expect(api.releases, 1);
    await access.resolve('xlist-local://files/cancelled');
    await access.discardPending();
    expect(api.releases, 2);
    expect(access.tokenFor(a), isNull);
    await access.dispose();
    await access.dispose();
    expect(api.releases, 3);
    await expectLater(
        access.resolve('xlist-local://files/c'), throwsStateError);
  });
}
