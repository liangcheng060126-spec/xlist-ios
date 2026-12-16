import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:xlist/components/bottom_sheet/add_server_bottom_sheet.dart';
import 'package:xlist/database/database.dart';
import 'package:xlist/database/dao/server_dao.dart';
import 'package:xlist/database/entity/server_entity.dart';
import 'package:xlist/services/database_service.dart';
import 'package:xlist/services/device_info_service.dart';

class _MemoryDao extends Fake implements ServerDao {
  _MemoryDao(this.rows);
  final List<ServerEntity> rows;
  int updates = 0, inserts = 0;
  @override
  Future<List<ServerEntity>> findAllServer() async => List.of(rows);
  @override
  Future<int> updateServer(ServerEntity server) async {
    final index = rows.indexWhere((row) => row.id == server.id);
    if (index == -1) return 0;
    rows[index] = server;
    updates++;
    return 1;
  }

  @override
  Future<int> insertServer(ServerEntity server) async {
    inserts++;
    return 100;
  }
}

class _Database extends Fake implements XlistDatabase {
  _Database(this.serverDao);
  @override
  final ServerDao serverDao;
}

class _Service extends DatabaseService {
  _Service(ServerDao dao) : _database = _Database(dao);
  final XlistDatabase _database;
  @override
  XlistDatabase get database => _database;
}

class _RealHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

void main() {
  for (final scenario in ['save', 'invalid-password', 'duplicate', 'cancel']) {
    testWidgets(
        'editing server: $scenario preserves identity and isolates login',
        (tester) => HttpOverrides.runWithHttpOverrides(() async {
              Get.testMode = true;
              late HttpServer server;
              var requests = 0;
              final bodies = <Map<String, dynamic>>[];
              await tester.runAsync(() async {
                server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
                server.listen((request) async {
                  requests++;
                  request.response.headers.contentType = ContentType.json;
                  if (request.uri.path == '/api/auth/login') {
                    bodies.add(
                        jsonDecode(await utf8.decoder.bind(request).join())
                            as Map<String, dynamic>);
                    request.response
                        .write(jsonEncode(scenario == 'invalid-password'
                            ? {'code': 400, 'message': 'incorrect password'}
                            : {
                                'code': 200,
                                'data': {'token': 'edited-session'}
                              }));
                  } else {
                    expect(request.headers.value('Authorization'),
                        'edited-session');
                    request.response.write(jsonEncode({
                      'code': 200,
                      'data': {'id': 5, 'username': 'updated'}
                    }));
                  }
                  await request.response.close();
                });
              });
              addTearDown(() async {
                await tester.pump(const Duration(seconds: 4));
                await tester.pumpAndSettle();
                await SmartDialog.dismiss(status: SmartStatus.allToast);
                await SmartDialog.dismiss();
                await tester.pumpAndSettle();
                await tester.runAsync(() =>
                    Future<void>.delayed(const Duration(milliseconds: 100)));
                await tester.pumpWidget(const SizedBox());
                Get.reset();
                await tester.runAsync(() => server.close(force: true));
              });
              final url = 'http://127.0.0.1:${server.port}';
              final original = ServerEntity(
                  id: 7,
                  url: 'https://old.example.com',
                  type: 0,
                  username: 'original',
                  password: 'old password');
              final dao = _MemoryDao([
                original,
                if (scenario == 'duplicate')
                  ServerEntity(
                      id: 9,
                      url: '$url/',
                      type: 0,
                      username: 'updated',
                      password: 'other'),
              ]);
              Get.put<DatabaseService>(_Service(dao));
              Get.put(DeviceInfoService());
              dynamic result;
              await tester.pumpWidget(ScreenUtilInit(
                  designSize: const Size(1080, 1920),
                  builder: (context, child) => GetMaterialApp(
                        builder: FlutterSmartDialog.init(),
                        home: Scaffold(
                            body: TextButton(
                                onPressed: () async {
                                  result = await Get.to(() =>
                                      AddServerBottomSheet(server: original));
                                },
                                child: const Text('open editor'))),
                      )));
              SmartDialog.config.toast = SmartConfigToast(
                displayType: SmartToastType.last,
                displayTime: const Duration(milliseconds: 1),
                intervalTime: Duration.zero,
                useAnimation: false,
              );
              await tester.tap(find.text('open editor'));
              await tester.pumpAndSettle();
              final fields = find.byType(TextField);
              expect(tester.widget<TextField>(fields.at(0)).controller!.text,
                  original.url);
              expect(tester.widget<TextField>(fields.at(2)).controller!.text,
                  original.password);
              expect(
                  tester.widget<TextField>(fields.at(2)).obscureText, isTrue);
              if (scenario == 'cancel') {
                Get.back();
                await tester.pumpAndSettle();
              } else {
                await tester.enterText(fields.at(0), url);
                await tester.enterText(fields.at(1), 'updated');
                await tester.enterText(fields.at(2), ' new password ');
                final save = find.byType(ElevatedButton);
                await tester.ensureVisible(save);
                await tester.pumpAndSettle();
                await tester.runAsync(() async {
                  await tester.tap(save);
                  await Future<void>.delayed(const Duration(milliseconds: 400));
                });
                await tester.pumpAndSettle();
              }
              if (scenario == 'save') {
                expect(result, isA<ServerEditResult>(),
                    reason:
                        'requests=$requests, updates=${dao.updates}, route=${Get.currentRoute}, messages=${tester.widgetList<Text>(find.byType(Text)).map((text) => text.data).toList()}');
                expect((result as ServerEditResult).token, 'edited-session');
                expect(dao.rows.first.id, 7);
                expect(dao.rows.first.url, url);
                expect(dao.rows.first.password, ' new password ');
                expect(bodies.single['password'], ' new password ');
                expect(dao.updates, 1);
              } else {
                expect(dao.rows.first, same(original));
                expect(dao.updates, 0);
                expect(result, isNull);
                if (scenario != 'invalid-password') expect(requests, 0);
              }
              expect(dao.inserts, 0);
              for (var frame = 0; frame < 3; frame++) {
                await tester.pump();
                await tester.runAsync(() =>
                    Future<void>.delayed(const Duration(milliseconds: 100)));
              }
              expect(tester.takeException(), isNull);
            }, _RealHttp()));
  }
}
