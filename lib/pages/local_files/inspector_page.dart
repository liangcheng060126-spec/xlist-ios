import 'package:flutter/material.dart';
import 'package:xlist/services/file_inspector.dart';
import 'package:xlist/services/local_files.dart';
import 'package:xlist/services/runtime_diagnostics.dart';

enum InspectorMode { text, hex, plist, sqlite }

class InspectorPage extends StatefulWidget {
  const InspectorPage(
      {super.key,
      required this.entry,
      this.api = const LocalFilesApi(),
      this.mode = InspectorMode.text});
  final LocalEntry entry;
  final LocalFilesApi api;
  final InspectorMode mode;
  @override
  State<InspectorPage> createState() => _InspectorPageState();
}

class _InspectorPageState extends State<InspectorPage> {
  late final FileInspector inspector =
      FileInspector(widget.entry, api: widget.api);
  late InspectorMode mode = widget.mode;
  String output = '', error = '';
  bool loading = true, more = false;
  int offset = 0, generation = 0;
  int nextOffset = 0;
  final previousOffsets = <int>[];
  List<String> tables = [];
  String? table;
  SqlitePage? page;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final current = ++generation;
    setState(() {
      loading = true;
      error = '';
    });
    RuntimeDiagnostics.instance.record(const [
      RuntimeEvent.inspector_text,
      RuntimeEvent.inspector_hex,
      RuntimeEvent.inspector_plist,
      RuntimeEvent.inspector_sqlite
    ][mode.index]);
    try {
      String text = '';
      bool next = false;
      var followingOffset = offset;
      SqlitePage? sql;
      switch (mode) {
        case InspectorMode.text:
          final preview = await inspector.text();
          text =
              '${preview.encoding} · 只读${preview.truncated ? ' · 已截断（最多 256 KiB）' : ''}\n\n${preview.text}';
          break;
        case InspectorMode.hex:
          final range = await inspector.range(offset: offset);
          text = formatHex(range.bytes, offset: offset);
          next = !range.eof;
          followingOffset = offset + range.bytes.length;
          break;
        case InspectorMode.plist:
          final result = await widget.api.plist(widget.entry);
          text =
              '${result['truncated'] == true ? '已截断\n' : ''}${PlistNode.parse(result['tree'] as Map).format()}';
          break;
        case InspectorMode.sqlite:
          if (tables.isEmpty) tables = await inspector.tables();
          table ??= tables.isEmpty ? null : tables.first;
          if (table != null) {
            sql = await inspector.rows(table!, offset: offset);
            next = sql.hasMore;
            followingOffset = sql.nextOffset;
          } else {
            text = '没有可读取的普通表';
          }
      }
      if (mounted && current == generation) {
        setState(() {
          output = text;
          more = next;
          nextOffset = followingOffset;
          page = sql;
        });
      }
    } catch (failure) {
      if (mounted && current == generation) {
        setState(() => error = inspectorErrorText(failure));
      }
    } finally {
      if (mounted && current == generation) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.entry.name), actions: [
          PopupMenuButton<InspectorMode>(
              initialValue: mode,
              onSelected: (value) {
                setState(() {
                  mode = value;
                  offset = 0;
                  previousOffsets.clear();
                  page = null;
                });
                _load();
              },
              itemBuilder: (_) => [
                    for (final value in InspectorMode.values)
                      PopupMenuItem(
                          value: value,
                          child: Text(const [
                            '文本',
                            'Hex',
                            'Plist',
                            'SQLite'
                          ][value.index]))
                  ]),
        ]),
        body: SafeArea(
            child: Column(children: [
          const Padding(
              padding: EdgeInsets.all(8), child: Text('只读检查器 · 文件内容仅在当前页面显示')),
          if (mode == InspectorMode.sqlite && tables.isNotEmpty)
            DropdownButton<String>(
                value: table,
                isExpanded: true,
                items: [
                  for (final value in tables)
                    DropdownMenuItem(
                        value: value,
                        child: Text(value,
                            maxLines: 1, overflow: TextOverflow.ellipsis))
                ],
                onChanged: loading
                    ? null
                    : (value) {
                        setState(() {
                          table = value;
                          offset = 0;
                          previousOffsets.clear();
                        });
                        _load();
                      }),
          if (page?.truncated == true) const Text('部分单元格或响应已截断'),
          Expanded(
              child: loading
                  ? const Center(child: CircularProgressIndicator())
                  : error.isNotEmpty
                      ? Center(child: Text(error))
                      : page != null
                          ? SingleChildScrollView(
                              child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: DataTable(
                                    columns: [
                                      for (final column in page!.columns)
                                        DataColumn(
                                            label: Text(
                                                '${column['name']}\n${column['type']}'))
                                    ],
                                    rows: [
                                      for (final row in page!.rows)
                                        DataRow(cells: [
                                          for (final cell in row)
                                            DataCell(Text(
                                                cell?.toString() ?? 'NULL'))
                                        ])
                                    ],
                                  )))
                          : SingleChildScrollView(
                              padding: const EdgeInsets.all(16),
                              child: SelectableText(output,
                                  style: TextStyle(
                                      fontFamily: mode == InspectorMode.hex
                                          ? 'monospace'
                                          : null,
                                      fontSize: 13)))),
          if (mode == InspectorMode.hex || mode == InspectorMode.sqlite)
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              TextButton(
                  onPressed: loading || previousOffsets.isEmpty
                      ? null
                      : () {
                          offset = previousOffsets.removeLast();
                          _load();
                        },
                  child: const Text('上一页')),
              Text('偏移 $offset'),
              TextButton(
                  onPressed: loading || !more
                      ? null
                      : () {
                          previousOffsets.add(offset);
                          offset = nextOffset;
                          _load();
                        },
                  child: const Text('下一页')),
            ]),
        ])),
      );
}
