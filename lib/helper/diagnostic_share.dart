import 'dart:ui';
import 'package:share_plus/share_plus.dart';
import 'package:xlist/services/runtime_diagnostics.dart';

class DiagnosticShare {
  static Future<ShareResult> shareXFiles(List<XFile> files,
      {String? subject, String? text, Rect? sharePositionOrigin}) async {
    try {
      final result = await Share.shareXFiles(files,
          subject: subject,
          text: text,
          sharePositionOrigin: sharePositionOrigin);
      RuntimeDiagnostics.instance
          .record(RuntimeEvent.share_result, {'status': result.status.name});
      return result;
    } catch (error) {
      RuntimeDiagnostics.instance.failure(RuntimeEvent.share_result, error);
      rethrow;
    }
  }

  static Future<ShareResult> share(String text,
      {String? subject, Rect? sharePositionOrigin}) async {
    try {
      final result = await Share.shareWithResult(text,
          subject: subject, sharePositionOrigin: sharePositionOrigin);
      RuntimeDiagnostics.instance
          .record(RuntimeEvent.share_result, {'status': result.status.name});
      return result;
    } catch (error) {
      RuntimeDiagnostics.instance.failure(RuntimeEvent.share_result, error);
      rethrow;
    }
  }
}
