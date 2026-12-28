import 'package:xlist/services/local_files.dart';
import 'package:xlist/models/object.dart';

/// Common source resolution for both existing players. Local media only changes
/// the input URI; decoders, controls, tracks and playback settings stay shared.
class PlaybackSource {
  static String localUri(String value) {
    final uri = Uri.tryParse(value);
    if (uri?.scheme == 'content' ||
        uri?.scheme == 'file' ||
        uri?.scheme == 'xlist-local') return value;
    return Uri.file(value).toString();
  }

  static Future<ObjectModel> resolve(
      {required ObjectModel candidate,
      required bool local,
      String file = '',
      LocalPlaybackAccess? access,
      LocalPlaybackOperation? operation,
      required Future<ObjectModel> Function() remoteLoader}) async {
    if (!local) return remoteLoader();
    var uri = file.isNotEmpty ? localUri(file) : candidate.rawUrl;
    if (Uri.tryParse(uri ?? '')?.scheme == 'xlist-local') {
      if (access == null && operation == null) throw StateError('缺少本地文件授权持有者');
      uri = await (operation?.resolve(uri!) ?? access!.resolve(uri!));
    }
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

class LocalPlaybackAccess {
  LocalPlaybackAccess({this.api = const LocalFilesApi()});
  final LocalFilesApi api;
  final _leases = <String, LocalMediaLease>{};
  final _stableUris = <String, String>{};
  bool _disposed = false;
  String? _activeUrl;
  String? _activeToken;
  String? sourceUri;
  LocalPlaybackOperation beginOperation() => LocalPlaybackOperation._(this);
  Future<String> resolve(String uri) async {
    if (_disposed) throw StateError('Playback disposed');
    final lease = await api.acquireMedia(uri);
    if (_disposed) {
      await lease.release();
      throw StateError('Playback disposed');
    }
    _leases[lease.token] = lease;
    _stableUris[lease.token] = uri;
    return lease.url;
  }

  String? tokenFor(String url) {
    if (_leases[_activeToken]?.url == url) return _activeToken;
    for (final lease in _leases.values.toList().reversed) {
      if (lease.url == url) return lease.token;
    }
    return null;
  }

  bool get hasActiveLease =>
      _activeToken != null && _leases.containsKey(_activeToken);
  Future<void> _release(String token) async {
    if (_activeToken == token) _activeToken = null;
    _stableUris.remove(token);
    await _leases.remove(token)?.release();
  }

  Future<void> releaseActive() async {
    final token = _activeToken;
    if (token != null) await _release(token);
  }

  Future<void> discardPending() => retainOnly(_activeUrl);
  Future<void> retainOnly(String? url) async {
    _activeUrl = url;
    _activeToken = url == null ? null : tokenFor(url);
    sourceUri = _stableUris[_activeToken] ?? sourceUri;
    final removed = _leases.keys.where((key) => key != _activeToken).toList();
    for (final key in removed) {
      await _release(key);
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await retainOnly(null);
  }
}

/// A candidate owns its grant independently of other opens, even for one URL.
class LocalPlaybackOperation {
  LocalPlaybackOperation._(this._owner);
  final LocalPlaybackAccess _owner;
  final _tokens = <String>[];
  String? _previousToken;
  String? _publishedToken;
  bool _published = false, _disposed = false;
  Future<String> resolve(String uri) async {
    if (_disposed || _owner._disposed) throw StateError('Playback disposed');
    final lease = await _owner.api.acquireMedia(uri);
    if (_disposed || _owner._disposed) {
      await lease.release();
      throw StateError('Playback disposed');
    }
    _owner._leases[lease.token] = lease;
    _owner._stableUris[lease.token] = uri;
    _tokens.add(lease.token);
    return lease.url;
  }

  /// Call in the same synchronous turn as publishing the resolved ObjectModel.
  void publish(String? url, {String? sourceUri}) {
    if (_disposed || _owner._disposed) throw StateError('Playback disposed');
    _previousToken = _owner._activeToken;
    _publishedToken = _tokens.cast<String?>().lastWhere(
        (token) => _owner._leases[token]?.url == url,
        orElse: () => null);
    _owner._activeToken = _publishedToken;
    _owner._activeUrl = url;
    _owner.sourceUri = sourceUri ?? _owner._stableUris[_publishedToken];
    _published = true;
  }

  Future<void> confirm() async {
    final previous = _previousToken;
    _previousToken = null;
    if (previous != null && previous != _owner._activeToken)
      await _owner._release(previous);
  }

  Future<void> fail() async {
    for (final token in _tokens) {
      await _owner._release(token);
    }
    await confirm();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final token in _tokens) {
      if (!_published || token != _owner._activeToken)
        await _owner._release(token);
    }
    if (_published) await confirm();
  }
}
