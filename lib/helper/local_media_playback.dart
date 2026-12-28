import 'package:get/get.dart';
import 'package:xlist/helper/video_folders.dart';
import 'package:xlist/pages/video_player/index.dart';
import 'package:xlist/pages/audio_player/index.dart';
import 'package:xlist/services/local_files.dart';

class LocalMediaPlayback {
  static Map<String, dynamic> arguments(
      LocalEntry selected, List<LocalEntry> entries,
      {String directoryName = '本地文件',
      String? directoryUri,
      List<LocalEntry> siblings = const [],
      LocalFilesApi api = const LocalFilesApi()}) {
    final kind = selected.kind;
    final rows = entries.where((entry) => entry.kind == kind).toList();
    if (!rows.any((entry) => entry.uri == selected.uri))
      rows.insert(0, selected);
    return {
      'localPlayback': true,
      'serverId': 0,
      'path': '$directoryName/',
      'name': selected.name,
      // The player resolves this opaque URI and owns its security-scoped lease.
      'selectedUri': selected.uri,
      if (directoryUri != null) 'localDirectoryUri': directoryUri,
      if (kind == LocalFileKind.video && siblings.isNotEmpty)
        'videoFolders': VideoFolders.local(siblings, api),
      'objects': rows.map(localMediaObject).toList(),
    };
  }

  static Future<void> open(LocalEntry selected, List<LocalEntry> entries,
      {String directoryName = '本地文件',
      String? directoryUri,
      List<LocalEntry> siblings = const [],
      LocalFilesApi api = const LocalFilesApi()}) async {
    final args = arguments(selected, entries,
        directoryName: directoryName,
        directoryUri: directoryUri,
        siblings: siblings,
        api: api);
    final video = selected.kind == LocalFileKind.video;
    // Use the same pages and bindings, without the remote authentication guard.
    await Get.to<void>(
        () => video ? const VideoPlayerPage() : const AudioPlayerPage(),
        binding: video ? VideoPlayerBinding() : AudioPlayerBinding(),
        arguments: args);
  }

  static Future<void> openDownloaded(
      {required bool video, required Map<String, dynamic> arguments}) async {
    await Get.to<void>(
        () => video ? const VideoPlayerPage() : const AudioPlayerPage(),
        binding: video ? VideoPlayerBinding() : AudioPlayerBinding(),
        arguments: arguments);
  }
}
