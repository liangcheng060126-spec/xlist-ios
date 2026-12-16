import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:get/get.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'comic_page_layout.dart';

class ComicFolderScale {
  const ComicFolderScale(this.zoom, this.fit);
  final double zoom;
  final ComicPageFit? fit;
}

class ComicFolderScales {
  static String key(List<String> parts) =>
      sha256.convert(utf8.encode(jsonEncode(parts))).toString();
  static String remote(String server, String account, String path) => key([
        'remote',
        server.replaceFirst(RegExp(r'/+$'), ''),
        account,
        '/${path.split('/').where((part) => part.isNotEmpty).join('/')}'
      ]);
  static String local(String value) {
    final uri = Uri.parse(value), parts = Uri.parse(value).pathSegments;
    final document = parts.lastIndexOf('document');
    final id = document >= 0 && document + 1 < parts.length
        ? parts[document + 1]
        : uri.path;
    final parent = id.contains('/')
        ? id.substring(0, id.lastIndexOf('/'))
        : id.split(':').first + ':';
    return key(['local', uri.authority, parent]);
  }

  static ComicFolderScale? read(String? folder, bool continuous) {
    if (folder == null || !Get.isRegistered<PreferencesStorage>()) return null;
    try {
      final rows =
          jsonDecode(Get.find<PreferencesStorage>().comicFolderScales.val)
              as Map;
      final row = rows['$folder:${continuous ? 'strip' : 'single'}'] as Map?;
      if (row == null) return null;
      final zoom = (row['zoom'] as num).toDouble();
      if (!zoom.isFinite || zoom < .01 || zoom > 100) return null;
      final fit =
          ComicPageFit.values.where((fit) => fit.name == row['fit']).toList();
      return ComicFolderScale(zoom, fit.isEmpty ? null : fit.first);
    } catch (_) {
      return null;
    }
  }

  static void write(
      String? folder, bool continuous, double zoom, ComicPageFit? fit) {
    if (folder == null ||
        !zoom.isFinite ||
        !Get.isRegistered<PreferencesStorage>()) return;
    final pref = Get.find<PreferencesStorage>();
    Map<String, dynamic> rows;
    try {
      rows = Map<String, dynamic>.from(
          jsonDecode(pref.comicFolderScales.val) as Map);
    } catch (_) {
      rows = {};
    }
    final id = '$folder:${continuous ? 'strip' : 'single'}';
    rows.remove(id);
    rows[id] = {'zoom': zoom.clamp(.01, 100), 'fit': fit?.name};
    while (rows.length > 400) {
      rows.remove(rows.keys.first);
    }
    pref.comicFolderScales.val = jsonEncode(rows);
  }
}
