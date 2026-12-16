import 'package:flutter_test/flutter_test.dart';
import 'package:xlist/helper/playback_source.dart';
import 'package:xlist/helper/local_media_playback.dart';
import 'package:xlist/services/local_files.dart';
import 'package:xlist/models/object.dart';
import 'package:xlist/constants/index.dart';

void main() {
  test(
      'authorized content URI is unchanged and does not invoke the remote resolver',
      () async {
    const uri =
        'content://provider/tree/primary%3AMovies/document/primary%3AMovies%2Fclip%231.mp4';
    var remoteCalls = 0;
    final object = await PlaybackSource.resolve(
        candidate: ObjectModel.fromJson({
          'name': 'clip#1.mp4',
          'size': 1024,
          'type': FileType.VIDEO,
          'raw_url': uri
        }),
        local: true,
        remoteLoader: () async {
          remoteCalls++;
          throw StateError('offline');
        });
    expect(object.rawUrl, uri);
    expect(object.name, 'clip#1.mp4');
    expect(remoteCalls, 0);
  });
  test(
      'downloaded file path is escaped once and remote media still uses its resolver',
      () async {
    final object = await PlaybackSource.resolve(
        candidate: ObjectModel.fromJson(
            {'name': '电影 #1.mp4', 'size': 2048, 'type': FileType.VIDEO}),
        local: true,
        file: '/storage/emulated/0/电影 #1.mp4',
        remoteLoader: () async => throw StateError('offline'));
    expect(Uri.parse(object.rawUrl!).toFilePath(windows: false),
        '/storage/emulated/0/电影 #1.mp4');
    var calls = 0;
    final remote =
        ObjectModel.fromJson({'raw_url': 'https://server.invalid/video'});
    expect(
        await PlaybackSource.resolve(
            candidate: ObjectModel(),
            local: false,
            remoteLoader: () async {
              calls++;
              return remote;
            }),
        same(remote));
    expect(calls, 1);
  });
  test(
      'local playlist recognizes MIME without an extension and preserves duplicate-name identity',
      () {
    const first =
        LocalEntry(uri: 'content://p/one', name: '无扩展名', mime: 'video/mp4');
    const second =
        LocalEntry(uri: 'content://p/two', name: '无扩展名', mime: 'video/mp4');
    const audio = LocalEntry(
        uri: 'content://p/audio', name: 'song.mp3', mime: 'audio/mpeg');
    final args = LocalMediaPlayback.arguments(second, [first, second, audio],
        directoryUri: 'content://p/tree/root/document/root');
    expect(args['localDirectoryUri'], 'content://p/tree/root/document/root');
    final objects = args['objects'] as List<ObjectModel>;
    expect(args['serverId'], 0);
    expect(args['selectedUri'], second.uri);
    expect(objects, hasLength(2));
    expect(objects.every((o) => o.type == FileType.VIDEO), isTrue);
    expect(objects.last.rawUrl, second.uri);
  });
}
