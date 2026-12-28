import 'package:xlist/common/capability_channel.dart';
import 'dart:convert';
import 'package:get/get.dart';
import 'diagnostic_log.dart';
import 'package:xlist/storages/preferences_storage.dart';

class LanShareSource {
  const LanShareSource(
      {required this.title,
      required this.url,
      this.headers = const {},
      this.isFolder = false,
      this.folderOptions = const {},
      this.allowPartialIso = false,
      this.directory = const {}});
  final String title, url;
  final Map<String, String> headers;
  final bool isFolder;
  final bool allowPartialIso;
  final Map<String, dynamic> folderOptions;
  final Map<String, dynamic> directory;
  Map<String, dynamic> toJson() => {
        ...folderOptions,
        'title': title,
        'url': url,
        'headers': headers,
        if (allowPartialIso) 'allowPartialIso': true,
        if (directory.isNotEmpty) 'directory': directory,
        if (isFolder) 'kind': 'folder'
      };
}

class LanShareService extends GetxService {
  static const channel = CapabilityMethodChannel('io.xlist/lan_share');
  static LanShareService get to => Get.find<LanShareService>();
  final running = false.obs, busy = false.obs;
  final folder = false.obs;
  final title = ''.obs, error = ''.obs;
  final urls = <String>[].obs;
  final connections = 0.obs, sent = 0.obs;
  final compatible = true.obs, compatibilityAvailable = true.obs;
  final browserDecode = true.obs;
  final conversion = <String, dynamic>{}.obs;
  @override
  void onInit() {
    super.onInit();
    if (Get.isRegistered<PreferencesStorage>()) {
      compatible.value =
          Get.find<PreferencesStorage>().lanAutoCompatibility.val;
      browserDecode.value = Get.find<PreferencesStorage>().lanBrowserDecode.val;
    }
  }

  void setCompatible(bool value) {
    compatible.value = value;
    if (Get.isRegistered<PreferencesStorage>()) {
      Get.find<PreferencesStorage>().lanAutoCompatibility.val = value;
    }
  }

  void setBrowserDecode(bool value) {
    browserDecode.value = value;
    if (Get.isRegistered<PreferencesStorage>()) {
      Get.find<PreferencesStorage>().lanBrowserDecode.val = value;
    }
  }

  String get conversionLabel {
    final stage = conversion['stage'];
    if (stage == 'error') return conversion['error'] as String? ?? '兼容转换失败';
    if (stage == 'analyzing') return '正在分析视频…';
    if (stage == 'preparing') return '正在准备可播放的视频…';
    if (stage == 'ready') {
      return const {
            'original': '原画质直接播放',
            'remux': '已转封装，保留原画质',
            'audio': '已兼容音轨，保留原画质',
            'video': '兼容转码播放中',
            'browser': '浏览器直接解码，手机仅转发原始流',
            'folder': '文件夹及子文件夹可访问，音视频由浏览器直接解码'
          }[conversion['mode']] ??
          '';
    }
    return '';
  }

  void _state(Map<dynamic, dynamic> row) {
    final previousStage = conversion['stage'];
    running.value = row['running'] == true;
    folder.value = row['folder'] == true;
    title.value = row['title'] as String? ?? '';
    error.value = row['error'] as String? ?? '';
    urls.assignAll(List<String>.from(row['urls'] as List? ?? []));
    connections.value = (row['connections'] as num?)?.toInt() ?? 0;
    sent.value = (row['sent'] as num?)?.toInt() ?? 0;
    compatibilityAvailable.value = row['compatibilityAvailable'] != false;
    try {
      conversion.assignAll(Map<String, dynamic>.from(
          jsonDecode(row['conversion'] as String? ?? '{}') as Map));
    } catch (_) {
      conversion.clear();
    }
    if (conversion['stage'] != null && conversion['stage'] != previousStage) {
      DiagnosticLog.instance.record('lan_share.compatibility', {
        'stage': conversion['stage'],
        'mode': conversion['mode'],
        'failure': conversion['failure'],
        'probeExit': conversion['probeExit'],
      });
    }
  }

  Future<void> refresh() async {
    final state = await channel.invokeMapMethod<dynamic, dynamic>('state');
    if (state != null) _state(state);
  }

  Future<void> start(LanShareSource source) async {
    if (busy.value) return;
    final uri = Uri.tryParse(source.url);
    if (uri == null ||
        !['http', 'https', 'content', 'file'].contains(uri.scheme)) {
      throw const FormatException('分享来源尚未就绪，请稍后重试');
    }
    busy.value = true;
    try {
      final state = await channel.invokeMapMethod<dynamic, dynamic>('start', {
        'source': jsonEncode({
          ...source.toJson(),
          'compatible': !source.isFolder && compatible.value,
          'browserDecode': source.isFolder || browserDecode.value
        })
      });
      if (state != null) _state(state);
      DiagnosticLog.instance.record('lan_share.started', {
        'local': uri.scheme == 'file' || uri.scheme == 'content',
        'folder': source.isFolder
      });
    } finally {
      busy.value = false;
    }
  }

  Future<void> stop() async {
    if (busy.value) return;
    busy.value = true;
    try {
      final state = await channel.invokeMapMethod<dynamic, dynamic>('stop');
      if (state != null) _state(state);
      DiagnosticLog.instance.record('lan_share.stopped');
    } finally {
      busy.value = false;
    }
  }
}
