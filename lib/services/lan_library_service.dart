import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:xlist/helper/driver_helper.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/diagnostic_log.dart';
import 'package:xlist/services/lan_share_service.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:xlist/storages/user_storage.dart';

class LanLibraryAddress {
  static String host(String value) {
    final text = value.trim().replaceAll(RegExp(r'[。．]'), '.');
    if (text.isEmpty || text == '0.0.0.0') return '0.0.0.0';
    final parts = text.split('.');
    if (parts.length != 4 ||
        parts.any((v) =>
            !RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(v) ||
            int.parse(v) > 255)) {
      throw const FormatException('请输入手机当前的局域网 IPv4 地址，留空则自动识别');
    }
    final numbers = parts.map(int.parse).toList();
    if (!(numbers[0] == 10 ||
        (numbers[0] == 172 && numbers[1] >= 16 && numbers[1] <= 31) ||
        (numbers[0] == 192 && numbers[1] == 168) ||
        (numbers[0] == 169 && numbers[1] == 254))) {
      throw const FormatException('请填写手机的局域网地址');
    }
    return text;
  }

  static int port(String value) {
    final number = int.tryParse(value.trim());
    if (number == null || number < 1024 || number > 65535) {
      throw const FormatException('端口范围为 1024–65535');
    }
    return number;
  }
}

class LanLibraryService extends GetxService with WidgetsBindingObserver {
  LanLibraryService({this.snapshot});
  final Future<List<Map<String, dynamic>>> Function()? snapshot;
  static LanLibraryService get to => Get.find<LanLibraryService>();
  final enabled = false.obs, running = false.obs, busy = false.obs;
  final host = '0.0.0.0'.obs, port = 5244.obs, error = ''.obs;
  final urls = <String>[].obs;
  final availableAddresses = <String>[].obs;
  final connections = 0.obs, sent = 0.obs;
  final rootEnabled = false.obs, rootActive = false.obs, rootBusy = false.obs;
  final rootError = ''.obs;
  bool _stoppedForSession = false;
  bool _closed = false;

  @override
  void onInit() {
    super.onInit();
    if (Get.isRegistered<PreferencesStorage>()) {
      final pref = Get.find<PreferencesStorage>();
      enabled.value = pref.lanLibraryAutoStart.val;
      host.value = pref.lanLibraryHost.val;
      port.value = pref.lanLibraryPort.val;
    }
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void onReady() {
    super.onReady();
    resumeAutoStart();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) resumeAutoStart();
  }

  Future<void> resumeAutoStart() async {
    if (_closed || !enabled.value || _stoppedForSession || busy.value) return;
    try {
      await refresh();
      if (!_closed && !running.value && !_stoppedForSession) await start();
    } catch (_) {
      // Keep startup responsive. No timer/retry loop; retry on the next resume.
    }
  }

  void _state(Map row) {
    running.value = row['running'] == true;
    if (row['stoppedByUser'] == true) _stoppedForSession = true;
    urls.assignAll(List<String>.from(row['urls'] as List? ?? []));
    availableAddresses
        .assignAll(List<String>.from(row['availableAddresses'] as List? ?? []));
    error.value = row['error'] as String? ?? '';
    connections.value = (row['connections'] as num?)?.toInt() ?? 0;
    sent.value = (row['sent'] as num?)?.toInt() ?? 0;
  }

  Future<void> refresh() async {
    final row = await LanShareService.channel.invokeMapMethod('libraryState');
    if (row != null) _state(row);
    try {
      final root = await LanShareService.channel.invokeMapMethod('rootState');
      if (root != null) _rootState(root);
    } on MissingPluginException {/* Older/non-Android builds. */}
  }

  void _rootState(Map row) {
    rootEnabled.value = row['enabled'] == true;
    rootActive.value = row['active'] == true;
    rootError.value = row['error'] as String? ?? '';
  }

  Future<void> setRootKeepAlive(bool value) async {
    if (rootBusy.value) return;
    rootBusy.value = true;
    rootError.value = '';
    try {
      final row = await LanShareService.channel
          .invokeMapMethod('setRootKeepAlive', {'enabled': value});
      if (row != null) _rootState(row);
      if (value && !running.value) await start();
      DiagnosticLog.instance.record('lan_library.root', {'enabled': value});
    } on PlatformException catch (e) {
      rootError.value = e.message ?? 'Root 保活设置失败';
      rethrow;
    } finally {
      rootBusy.value = false;
    }
  }

  Future<List<Map<String, dynamic>>> _snapshot() async {
    final database = DatabaseService.to.database;
    final user = Get.find<UserStorage>();
    final servers = await database.serverDao.findAllServer();
    final rows = <Map<String, dynamic>>[];
    for (var i = 0; i < servers.length; i++) {
      final server = servers[i];
      final passwords = await database.database.rawQuery(
          'SELECT path, password FROM password_manager WHERE server_id = ?',
          [server.id]);
      final config = <String, dynamic>{
        'url': server.url,
        'path': '/',
        'username': server.username,
        'loginPassword': server.password,
        'token': server.id == user.serverId.val ? user.token.val : '',
        'headers': DriverHelper.getHeaders(null, null),
        'passwords': {
          for (final p in passwords) p['path'] as String: p['password']
        },
      };
      final serverName = Uri.tryParse(server.url)?.host ?? '';
      rows.add({
        ...config,
        'group': 'servers',
        'title': '服务器 ${i + 1}${serverName.isEmpty ? '' : ' · $serverName'}'
      });
      final favorites =
          await database.favoriteDao.findFavoriteByServerId(server.id!, 500, 0);
      for (final favorite in favorites) {
        rows.add({
          ...config,
          'group': 'favorites',
          'title': favorite.name,
          'path':
              '${favorite.path.replaceFirst(RegExp(r'/+$'), '')}/${favorite.name}',
          'isDirectory': favorite.type == 1,
          'size': favorite.size
        });
      }
    }
    return rows;
  }

  Future<void> start() => _start(LanLibraryAddress.host(host.value),
      LanLibraryAddress.port('${port.value}'));

  void _save(String address, int selectedPort) {
    host.value = address;
    port.value = selectedPort;
    if (Get.isRegistered<PreferencesStorage>()) {
      final pref = Get.find<PreferencesStorage>();
      pref.lanLibraryHost.val = address;
      pref.lanLibraryPort.val = selectedPort;
    }
  }

  Future<void> _start(String address, int selectedPort,
      {bool save = false}) async {
    if (_closed || busy.value) return;
    busy.value = true;
    error.value = '';
    try {
      final rows = await (snapshot?.call() ?? _snapshot());
      if (_closed) return;
      final state =
          await LanShareService.channel.invokeMapMethod('startLibrary', {
        'source':
            jsonEncode({'host': address, 'port': selectedPort, 'mounts': rows})
      });
      if (state != null) _state(state);
      if (save) _save(address, selectedPort);
      _stoppedForSession = false;
      DiagnosticLog.instance
          .record('lan_library.started', {'sources': rows.length});
    } catch (e) {
      // A failed rebind can stop the old listener. Reflect its actual state.
      try {
        final state =
            await LanShareService.channel.invokeMapMethod('libraryState');
        if (state != null) _state(state);
      } catch (_) {}
      error.value = e is FormatException
          ? e.message
          : e is PlatformException
              ? e.message ?? '无法启动局域网共享'
              : '无法启动局域网共享，请重试';
      DiagnosticLog.instance.record('lan_library.start_failed');
      rethrow;
    } finally {
      busy.value = false;
    }
  }

  Future<void> setEnabled(bool value) async {
    enabled.value = value;
    if (Get.isRegistered<PreferencesStorage>()) {
      Get.find<PreferencesStorage>().lanLibraryAutoStart.val = value;
    }
    if (value) {
      _stoppedForSession = false;
      if (!running.value) await start();
    } else {
      await stop();
    }
  }

  Future<void> configure(String address, String selectedPort,
      {bool start = false}) async {
    if (busy.value) return;
    final nextHost = LanLibraryAddress.host(address);
    final nextPort = LanLibraryAddress.port(selectedPort);
    if (running.value || enabled.value || start) {
      await _start(nextHost, nextPort, save: true);
      return;
    }
    busy.value = true;
    error.value = '';
    try {
      final state = await LanShareService.channel.invokeMapMethod(
          'validateLibraryAddress', {'host': nextHost, 'port': nextPort});
      if (state != null) _state(state);
      _save(nextHost, nextPort);
    } on PlatformException catch (e) {
      error.value = e.message ?? '地址保存失败，请重试';
      rethrow;
    } finally {
      busy.value = false;
    }
  }

  Future<void> stop() async {
    if (busy.value) return;
    busy.value = true;
    try {
      final row = await LanShareService.channel.invokeMapMethod('stopLibrary');
      if (row != null) _state(row);
      _stoppedForSession = true;
      DiagnosticLog.instance.record('lan_library.stopped');
    } finally {
      busy.value = false;
    }
  }

  @override
  void onClose() {
    _closed = true;
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }
}
