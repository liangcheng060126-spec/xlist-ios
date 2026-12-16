import 'package:xlist/models/object.dart';

/// Common source resolution for both existing players. Local media only changes
/// the input URI; decoders, controls, tracks and playback settings stay shared.
class PlaybackSource {
  static String localUri(String value) {
    final uri = Uri.tryParse(value);
    if (uri?.scheme == 'content' || uri?.scheme == 'file') return value;
    return Uri.file(value).toString();
  }

  static Future<ObjectModel> resolve(
      {required ObjectModel candidate,
      required bool local,
      String file = '',
      required Future<ObjectModel> Function() remoteLoader}) async {
    if (!local) return remoteLoader();
    final uri = file.isNotEmpty ? localUri(file) : candidate.rawUrl;
    if (uri == null ||
        !['content', 'file'].contains(Uri.tryParse(uri)?.scheme)) {
      throw StateError('Local playback requires an authorized local URI');
    }
    return ObjectModel.fromJson({
      ...candidate.toJson(),
      'raw_url': uri,
      'is_dir': false,
      'size': candidate.size ?? 0,
      'provider': '本地存储',
      'thumb': null,
      'related': null
    });
  }
}
