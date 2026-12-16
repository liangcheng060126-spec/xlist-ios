import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xlist/services/local_files.dart';

Future<void> openLocalExternally(
    BuildContext context, LocalEntry entry, LocalFilesApi api) async {
  try {
    await api.open(entry);
  } on PlatformException catch (e) {
    if (context.mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message ?? '无法打开文件')));
  }
}

class LocalPreviewPage extends StatefulWidget {
  const LocalPreviewPage(
      {super.key, required this.entry, this.api = const LocalFilesApi()});
  final LocalEntry entry;
  final LocalFilesApi api;
  @override
  State<LocalPreviewPage> createState() => _LocalPreviewPageState();
}

class _LocalPreviewPageState extends State<LocalPreviewPage> {
  late final Future<Object> _content;
  @override
  void initState() {
    super.initState();
    _content = widget.entry.kind == LocalFileKind.image
        ? widget.api.image(widget.entry)
        : widget.api.text(widget.entry);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
            title: Text(widget.entry.name,
                maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                  tooltip: '使用其他应用打开',
                  icon: const Icon(Icons.open_in_new),
                  onPressed: () =>
                      openLocalExternally(context, widget.entry, widget.api)),
            ]),
        body: FutureBuilder<Object>(
            future: _content,
            builder: (context, snapshot) {
              if (snapshot.hasError)
                return Center(
                    child: Padding(
                        padding: const EdgeInsets.all(24),
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          Text(
                              snapshot.error is PlatformException
                                  ? (snapshot.error as PlatformException)
                                          .message ??
                                      '无法预览此文件'
                                  : '无法预览此文件',
                              textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          FilledButton(
                              onPressed: () => openLocalExternally(
                                  context, widget.entry, widget.api),
                              child: const Text('使用其他应用打开')),
                        ])));
              if (!snapshot.hasData)
                return const Center(child: CircularProgressIndicator());
              if (snapshot.data is Uint8List)
                return SizedBox.expand(
                    child: InteractiveViewer(
                        minScale: 0.5,
                        maxScale: 6,
                        child: Center(
                            child: Image.memory(snapshot.data as Uint8List,
                                fit: BoxFit.contain,
                                errorBuilder: (_, __, ___) =>
                                    const Text('图片格式暂不支持，请使用其他应用打开')))));
              return SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(snapshot.data as String));
            }),
      );
}
