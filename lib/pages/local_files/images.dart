import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:xlist/components/comic_reader.dart';
import 'package:xlist/services/local_files.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'viewer.dart';
import 'package:xlist/helper/comic_folder_scales.dart';

class LocalImagesPage extends StatefulWidget {
  const LocalImagesPage(
      {super.key,
      required this.entry,
      required this.entries,
      this.api = const LocalFilesApi()});
  final LocalEntry entry;
  final List<LocalEntry> entries;
  final LocalFilesApi api;
  @override
  State<LocalImagesPage> createState() => _LocalImagesPageState();
}

class _LocalImagesPageState extends State<LocalImagesPage> {
  late bool _continuous;
  late final List<ComicPicture> _pictures;
  @override
  void initState() {
    super.initState();
    _continuous = Get.isRegistered<PreferencesStorage>()
        ? Get.find<PreferencesStorage>().comicReaderEnabled.val
        : true;
    final images =
        widget.entries.where((e) => e.kind == LocalFileKind.image).toList();
    if (!images.any((e) => e.uri == widget.entry.uri)) images.add(widget.entry);
    _pictures = images
        .map((entry) => ComicPicture(
              id: entry.uri,
              name: entry.name,
              load: (pixels) async => MemoryImage(await widget.api
                  .image(entry, maxWidth: pixels, maxHeight: 8192)),
              onLongPress: () =>
                  openLocalExternally(context, entry, widget.api),
            ))
        .toList();
  }

  @override
  Widget build(BuildContext context) => ComicReader(
        folderKey: ComicFolderScales.local(widget.entry.uri),
        pictures: _pictures,
        initialId: widget.entry.uri,
        continuous: _continuous,
        onModeChanged: (enabled) {
          setState(() => _continuous = enabled);
          if (Get.isRegistered<PreferencesStorage>())
            Get.find<PreferencesStorage>().comicReaderEnabled.val = enabled;
        },
        onBack: () => Navigator.of(context).pop(),
      );
}
