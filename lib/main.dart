import 'package:flutter/services.dart';
import 'dart:io';
import 'package:xlist/services/runtime_diagnostics.dart';
import 'package:xlist/services/runtime_self_check.dart';
import 'dart:async';
import 'dart:ui';
import 'package:get/get.dart';
import 'package:flutter/material.dart';
import 'package:flutter_phoenix/flutter_phoenix.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

import 'package:xlist/global.dart';
import 'package:xlist/themes.dart';
import 'package:xlist/components/index.dart';
import 'package:xlist/routes/app_pages.dart';
import 'package:xlist/pages/splash/index.dart';
import 'package:xlist/langs/translation_service.dart';
import 'package:xlist/services/diagnostic_log.dart';

void main() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    if (Platform.isIOS) {
      PaintingBinding.instance.imageCache.maximumSize = 200;
      PaintingBinding.instance.imageCache.maximumSizeBytes = 64 * 1024 * 1024;
    }
    final log = DiagnosticLog.instance;
    await log.init();
    if (log.directoryPath.isNotEmpty) {
      await RuntimeDiagnostics.instance.init(Directory(log.directoryPath));
    }
    FlutterError.onError = (details) {
      log.error('flutter.error', details.exception, details.stack);
      RuntimeDiagnostics.instance
          .failure(RuntimeEvent.global_exception, details.exception);
      FlutterError.presentError(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      log.error('platform.error', error, stack);
      RuntimeDiagnostics.instance.failure(RuntimeEvent.global_exception, error);
      return true;
    };
    log.observeFrames();
    try {
      await Global.init();
    } catch (error) {
      RuntimeDiagnostics.instance.failure(RuntimeEvent.app_core_failed, error);
      await RuntimeDiagnostics.instance.persist();
      runApp(StartupFailureApp(failure: classifyFailure(error)));
      return;
    }
    log.record('app.ready');
    RuntimeDiagnostics.instance.record(RuntimeEvent.app_ready);
    RuntimeSelfCheck.instance.scheduleAfterFirstFrame();
    runApp(Phoenix(child: XlistApp()));
  }, (error, stack) {
    DiagnosticLog.instance.error('uncaught.error', error, stack);
    RuntimeDiagnostics.instance.failure(RuntimeEvent.global_exception, error);
  });
}

class XlistApp extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return ScreenUtilInit(
      designSize: Size(1080, 1920),
      minTextAdapt: true,
      splitScreenMode: true,
      builder: (context, child) => GetMaterialApp(
        title: 'Xlist',
        theme: Themes.light,
        darkTheme: Themes.dark,
        themeMode: ThemeMode.light,
        home: SplashPage(),
        initialBinding: SplashBinding(),
        defaultTransition: Transition.cupertino,
        debugShowCheckedModeBanner: false,
        initialRoute: AppPages.INITIAL,
        getPages: AppPages.routes,
        unknownRoute: AppPages.unknownRoute,
        builder: (BuildContext context, Widget? child) {
          return MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaleFactor: 1.0),
            child: FlutterSmartDialog.init(
              toastBuilder: (String msg) => ToastComponent(message: msg),
            )(context, child),
          );
        },
        translations: TranslationService(),
        locale: TranslationService.locale,
        fallbackLocale: TranslationService.fallbackLocale,
      ),
    );
  }
}

/// Intentionally independent of GetX, database, translations and app services.
class StartupFailureApp extends StatelessWidget {
  const StartupFailureApp({super.key, required this.failure});
  final FailureKind failure;
  @override
  Widget build(BuildContext context) => MaterialApp(
          home: Scaffold(
        appBar: AppBar(title: const Text('Xlist 启动诊断')),
        body: Padding(
            padding: const EdgeInsets.all(24),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('核心初始化未完成。请保留以下脱敏摘要。'),
              SelectableText(
                  'schema_version=1\nstartup=failed\nfailure=${failure.name}'),
              ElevatedButton(
                  onPressed: () => Clipboard.setData(ClipboardData(
                      text:
                          'Xlist schema_version=1 startup=failed failure=${failure.name}')),
                  child: const Text('复制启动失败摘要')),
            ])),
      ));
}
