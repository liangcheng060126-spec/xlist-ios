import 'package:get/get.dart';
import 'package:xlist/constants/index.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/pages/video_player/index.dart';
import 'package:xlist/pages/audio_player/index.dart';
import 'package:xlist/services/local_files.dart';

class LocalMediaPlayback {
  static Map<String, dynamic> arguments(
      LocalEntry selected, List<LocalEntry> entries,
      {String directoryName = '本地文件', String? directoryUri}) {
    final kind = selected.kind;
    final rows = entries.where((entry) => entry.kind == kind).toList();
    if (!rows.any((entry) => entry.uri == selected.uri))
      rows.insert(0, selected);
    return {
      'localPlayback': true,
      'serverId': 0,
      'path': '$directoryName/',
      'name': selected.name,
      'selectedUri': selected.uri,
      if (directoryUri != null) 'localDirectoryUri': directoryUri,
      'objects': rows
          .map((entry) => ObjectModel.fromJson({
                'name': entry.name,
                'raw_url': entry.uri,
                'size': entry.size,
                'is_dir': false,
                'type': kind == LocalFileKind.video
                    ? FileType.VIDEO
                    : FileType.AUDIO,
                'provider': '本地存储',
                if (entry.modified > 0)
                  'modified':
                      DateTime.fromMillisecondsSinceEpoch(entry.modified)
                          .toIso8601String(),
              }))
          .toList()
    };
  }

  static Future<void> open(LocalEntry selected, List<LocalEntry> entries,
      {String directoryName = '本地文件', String? directoryUri}) async {
    final args = arguments(selected, entries,
        directoryName: directoryName, directoryUri: directoryUri);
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
