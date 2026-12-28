import 'package:get/get.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:get/get_instance/src/extension_instance.dart';
import 'diagnostic_schema.dart';

// DeviceInfo
class DeviceInfoService extends GetxService {
  static DeviceInfoService get to => Get.find();
  InitializationState initializationState = InitializationState.notStarted;
  FailureKind? failure;
  Map<String, Object?> get safeSummary => DiagnosticWhitelist.map({
        'state': initializationState.name,
        if (failure != null) 'failure': failure!.name,
        if (_iosInfo != null) ...{
          'systemVersion': _iosInfo!.systemVersion,
          'machine': _iosInfo!.utsname.machine,
          'isPhysicalDevice': _iosInfo!.isPhysicalDevice,
          'deviceClass': (_iosInfo!.utsname.machine ?? '').startsWith('iPad')
              ? 'iPad'
              : (_iosInfo!.utsname.machine ?? '').startsWith('iPhone')
                  ? 'iPhone'
                  : 'unknown',
        },
      });

  // iosInfo
  IosDeviceInfo? _iosInfo;
  IosDeviceInfo? get iosInfo => _iosInfo;

  // androidInfo
  late AndroidDeviceInfo _androidInfo;
  AndroidDeviceInfo get androidInfo => _androidInfo;

  // Init
  Future<DeviceInfoService> init() async {
    initializationState = InitializationState.initializing;
    try {
      DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
      if (GetPlatform.isIOS)
        _iosInfo = await deviceInfo.iosInfo.timeout(const Duration(seconds: 2));
      if (GetPlatform.isAndroid)
        _androidInfo =
            await deviceInfo.androidInfo.timeout(const Duration(seconds: 2));
      initializationState = InitializationState.ready;
      failure = null;
    } catch (e) {
      initializationState = InitializationState.failed;
      failure = classifyFailure(e);
    }
    return this;
  }

  // isIpad
  bool get isIpad =>
      GetPlatform.isIOS &&
      (_iosInfo?.utsname.machine?.toLowerCase().contains('ipad') ?? false);
}
