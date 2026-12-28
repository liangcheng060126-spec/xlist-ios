import 'package:xlist/common/platform_capabilities.dart';
import 'package:xlist/common/capability_channel.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:xlist/models/vmess_node.dart';
import 'diagnostic_log.dart';

class ProxyService extends GetxService with WidgetsBindingObserver {
  static const channel = CapabilityMethodChannel('io.xlist/proxy');
  static const events = CapabilityEventChannel('io.xlist/proxy_events');
  static ProxyService get to => Get.find<ProxyService>();
  final nodes = <VmessNode>[].obs;
  final selectedId = ''.obs, stage = 'idle'.obs, error = ''.obs;
  final downloadRate = 0.obs,
      uploadRate = 0.obs,
      downloaded = 0.obs,
      uploaded = 0.obs;
  final loading = true.obs, busy = false.obs, available = true.obs;
  StreamSubscription<dynamic>? _subscription;
  VmessNode? get selected =>
      nodes.firstWhereOrNull((node) => node.id == selectedId.value);
  bool get enabled => ['starting', 'running', 'stopping'].contains(stage.value);
  bool get transitioning =>
      busy.value || ['starting', 'stopping'].contains(stage.value);

  Future<ProxyService> init() async {
    if (!supportsAndroidChannel(PlatformCapability.proxy)) {
      available.value = false;
      loading.value = false;
      return this;
    }
    WidgetsBinding.instance.addObserver(this);
    _subscription = events.receiveBroadcastStream().listen((value) {
      if (value is Map) _state(value);
    }, onError: (_) {
      available.value = false;
      error.value = '代理状态读取失败，请重新进入';
    });
    await reload();
    return this;
  }

  Future<void> reload() async {
    loading.value = true;
    try {
      final value = await channel.invokeMethod<String>('load');
      final row = jsonDecode(value ?? '{"nodes":[],"selectedId":""}') as Map;
      final loaded = (row['nodes'] as List)
          .map((n) => VmessNode.fromJson(Map<String, dynamic>.from(n)))
          .toList();
      nodes.assignAll(loaded);
      selectedId.value = row['selectedId'] as String? ?? '';
      await refreshState();
      available.value = true;
    } on MissingPluginException {
      available.value = false;
      error.value = '内置代理仅支持 Android';
    } catch (_) {
      available.value = false;
      error.value = '节点配置读取失败，请重试';
    } finally {
      loading.value = false;
    }
  }

  void _state(Map row) {
    final next = row['stage'] as String? ?? 'idle';
    if (next != stage.value)
      DiagnosticLog.instance.record('proxy.state', {'stage': next});
    stage.value = next;
    error.value = row['error'] as String? ?? '';
    uploadRate.value = (row['uploadRate'] as num?)?.toInt() ?? 0;
    downloadRate.value = (row['downloadRate'] as num?)?.toInt() ?? 0;
    uploaded.value = (row['uploaded'] as num?)?.toInt() ?? 0;
    downloaded.value = (row['downloaded'] as num?)?.toInt() ?? 0;
  }

  Future<void> refreshState() async {
    final state = await channel.invokeMapMethod<dynamic, dynamic>('state');
    if (state != null) _state(state);
  }

  Future<void> _save(List<VmessNode> value, String selection) async {
    await channel.invokeMethod<void>('save', {
      'value': jsonEncode({
        'nodes': value.map((n) => n.toJson()).toList(),
        'selectedId': selection
      })
    });
    nodes.assignAll(value);
    selectedId.value = selection;
  }

  Future<int> add(List<VmessNode> incoming) async {
    if (transitioning) throw const FormatException('请等待当前操作完成');
    busy.value = true;
    try {
      final next = nodes.toList();
      final keys = next.map((n) => n.fingerprint).toSet();
      for (var node in incoming) {
        if (keys.add(node.fingerprint)) {
          if (next.any((existing) => existing.id == node.id)) {
            node = VmessNode.fromJson({...node.toJson(), 'id': ''});
          }
          next.add(node);
        }
      }
      if (next.length > 200) throw const FormatException('最多保存 200 个节点');
      final count = next.length - nodes.length;
      await _save(
          next,
          selectedId.isEmpty && next.isNotEmpty
              ? next.first.id
              : selectedId.value);
      return count;
    } finally {
      busy.value = false;
    }
  }

  Future<void> select(String id) async {
    if (transitioning || id == selectedId.value) return;
    if (!nodes.any((n) => n.id == id)) throw const FormatException('节点不存在');
    busy.value = true;
    try {
      final restart = enabled;
      final previous = selectedId.value;
      await _save(nodes.toList(), id);
      if (restart) {
        try {
          await _start();
        } catch (_) {
          await _save(nodes.toList(), previous);
          rethrow;
        }
      }
    } finally {
      busy.value = false;
    }
  }

  Future<void> updateNode(String id, VmessNode value) async {
    if (transitioning) throw const FormatException('请等待当前操作完成');
    final index = nodes.indexWhere((node) => node.id == id);
    if (index < 0) throw const FormatException('节点不存在，请重新进入编辑页');
    // Keep the local identity and validate even when called outside the editor.
    final updated = VmessNode.fromJson({...value.toJson(), 'id': id});
    if (nodes.any(
        (node) => node.id != id && node.fingerprint == updated.fingerprint)) {
      throw const FormatException('已存在相同配置的节点');
    }
    busy.value = true;
    try {
      final previous = nodes.toList();
      final selection = selectedId.value;
      final restart = enabled &&
          selection == id &&
          previous[index].fingerprint != updated.fingerprint;
      final next = previous.toList()..[index] = updated;
      await _save(next, selection);
      if (restart) {
        try {
          await _start();
        } catch (_) {
          await _save(previous, selection);
          rethrow;
        }
      }
    } finally {
      busy.value = false;
    }
  }

  Future<void> remove(String id) async {
    if (transitioning) return;
    if (enabled && id == selectedId.value)
      throw const FormatException('请先关闭代理，再删除当前节点');
    busy.value = true;
    try {
      final next = nodes.where((n) => n.id != id).toList();
      await _save(
          next,
          selectedId.value == id
              ? (next.isEmpty ? '' : next.first.id)
              : selectedId.value);
    } finally {
      busy.value = false;
    }
  }

  Future<void> _start() async {
    final node = selected;
    if (node == null) throw const FormatException('请先添加并选择节点');
    final accepted = await channel
        .invokeMethod<bool>('start', {'node': jsonEncode(node.toJson())});
    if (accepted != true) throw const FormatException('未授予 VPN 连接权限，代理未开启');
    await refreshState();
  }

  Future<void> toggle(bool on) async {
    if (busy.value ||
        stage.value == 'stopping' ||
        (on && stage.value == 'starting')) return;
    busy.value = true;
    try {
      if (on) {
        await _start();
      } else {
        await channel.invokeMethod<void>('stop');
        await refreshState();
      }
    } finally {
      busy.value = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && available.value) {
      refreshState().catchError((_) {});
    }
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _subscription?.cancel();
    super.onClose();
  }
}
