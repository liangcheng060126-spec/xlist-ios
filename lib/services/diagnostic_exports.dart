import 'dart:async';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'diagnostic_report.dart';

/// One process-wide owner survives page disposal and serializes publication/clear.
class DiagnosticExports {
  DiagnosticExports({Future<Directory> Function()? directory})
      : _directory = directory ?? getTemporaryDirectory;
  static final instance = DiagnosticExports();
  final Future<Directory> Function() _directory;
  Future<void> _queue = Future.value();
  int _generation = 0, _sequence = 0;
  int get generation => _generation;
  bool isCurrent(int generation) => generation == _generation;
  Future<T> _serial<T>(Future<T> Function() operation) {
    final next = _queue.then((_) => operation());
    _queue = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  Future<File?> export(DiagnosticReport report,
      {required int generation, Future<void> Function(File)? share}) async {
    if (!isCurrent(generation)) return null;
    final directory = await _directory();
    if (!isCurrent(generation)) return null;
    return _serial(() async {
      if (!isCurrent(generation)) return null;
      final probes = report.toJson()['probes'] as Map;
      final build = (probes['app_build'] as Map?)?['data'] as Map?;
      final name =
          'Xlist-SelfCheck-${build?['version'] ?? 'unknown'}-${build?['build'] ?? 'unknown'}.md';
      final target = File(p.join(directory.path, name));
      final temporary = File('${target.path}.tmp-${_sequence++}');
      try {
        await temporary.writeAsString(report.toMarkdown(), flush: true);
        if (!isCurrent(generation)) return null;
        await temporary.rename(target.path);
        if (!isCurrent(generation)) return null;
        if (share != null) {
          await share(target);
          if (!isCurrent(generation)) return null;
        }
        return target;
      } finally {
        if (await temporary.exists()) await temporary.delete();
      }
    });
  }

  Future<void> clear({Future<void> Function()? clearData}) {
    ++_generation; // Synchronous invalidation, before directory lookup or I/O.
    final data = clearData?.call() ?? Future<void>.value();
    return _serial(() async {
      await data;
      final directory = await _directory();
      for (final dir in [
        directory,
        Directory(p.join(directory.path, 'share_plus'))
      ]) {
        if (!await dir.exists()) continue;
        await for (final entry in dir.list(followLinks: false)) {
          final name = p.basename(entry.path);
          if (entry is File &&
              (name == 'xlist-diagnostics.txt' ||
                  RegExp(r'^Xlist-SelfCheck-[^/\\]+\.md(?:\.tmp-\d+)?$')
                      .hasMatch(name))) {
            await entry.delete();
          }
        }
      }
    });
  }
}
