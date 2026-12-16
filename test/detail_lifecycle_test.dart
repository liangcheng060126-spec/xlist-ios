import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:xlist/database/database.dart';
import 'package:xlist/database/dao/password_manager_dao.dart';
import 'package:xlist/database/entity/password_manager_entity.dart';
import 'package:xlist/pages/detail/controller.dart';
import 'package:xlist/pages/detail/view.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/device_info_service.dart';
import 'package:xlist/storages/preferences_storage.dart';
import 'package:xlist/storages/user_storage.dart';

class _Passwords extends Fake implements PasswordManagerDao {
  final requests = <Completer<List<PasswordManagerEntity>?>>[];
  @override
  Future<List<PasswordManagerEntity>?> findPasswordManagerByPath(
      int serverId, String path) {
    final request = Completer<List<PasswordManagerEntity>?>();
    requests.add(request);
    return request.future;
  }
}

class _Db extends Fake implements XlistDatabase {
  _Db(this.passwordManagerDao);
  @override
  final PasswordManagerDao passwordManagerDao;
}

class _Database extends DatabaseService {
  _Database(this.db);
  final XlistDatabase db;
  @override
  XlistDatabase get database => db;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final directory = await Directory.systemTemp.createTemp('xlist-detail-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => directory.path);
    for (final name in ['PreferencesStorage', 'UserStorage']) {
      await GetStorage(name, directory.path).initStorage;
    }
  });

  for (final failLate in [false, true]) {
    testWidgets(
        'same folder routes survive pop animation and late ${failLate ? 'error' : 'result'}',
        (tester) async {
      Get.testMode = true;
      final passwords = _Passwords();
      Get.put<DatabaseService>(_Database(_Db(passwords)));
      Get.put(PreferencesStorage());
      Get.put(UserStorage());
      Get.put(DeviceInfoService());
      await tester.pumpWidget(ScreenUtilInit(
        designSize: const Size(1080, 1920),
        builder: (_, __) => GetMaterialApp(home: const Scaffold()),
      ));

      final firstKey = GlobalKey();
      final secondKey = GlobalKey();
      void open(GlobalKey key, String route) {
        Get.to(() => DetailPage(key: key, tag: '/same-folder'),
            routeName: route,
            arguments: {'path': '/', 'name': 'same-folder'},
            duration: const Duration(milliseconds: 300));
      }

      open(firstKey, '/first');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final first =
          (firstKey.currentState as dynamic).controller as DetailController;
      final firstTag = (firstKey.currentState as dynamic).tag as String;
      open(secondKey, '/second');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final second =
          (secondKey.currentState as dynamic).controller as DetailController;
      final secondTag = (secondKey.currentState as dynamic).tag as String;
      expect(firstTag, isNot(secondTag));
      expect(first, isNot(same(second)));
      expect(passwords.requests.length, 2);

      Get.back();
      await tester.pump();
      // A reactive notification during the outgoing route's animation must
      // still use its own live controller, never a removed Get.find entry.
      second.layoutType.value = second.layoutType.value == 0 ? 1 : 0;
      second.isFolderDragMode.value = true;
      await tester.pump(const Duration(milliseconds: 100));
      expect(second.isClosed, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 350));
      expect(second.isClosed, isTrue);
      expect(Get.isRegistered<DetailController>(tag: secondTag), isFalse);
      expect(first.isClosed, isFalse);
      expect(Get.find<DetailController>(tag: firstTag), same(first));

      Get.back();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(first.isClosed, isTrue);
      for (final request in passwords.requests) {
        if (failLate) {
          request.completeError(StateError('late database failure'));
        } else {
          request.complete([]);
        }
      }
      await tester.pump();
      expect(first.isFirstLoading.value, isTrue);
      expect(second.isFirstLoading.value, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      Get.reset();
    });
  }
}
