import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_downloader/flutter_downloader.dart';
import 'package:xlist/helper/download_transfer.dart';
import 'package:xlist/pages/setting/download/view.dart';

void main() {
  test(
      'byte samples update within the same integer percentage and measure actual speed',
      () {
    final meter = DownloadTransferMeter();
    DownloadTransfer sample(int seconds, int bytes,
            {DownloadTaskStatus status = DownloadTaskStatus.running}) =>
        meter.sample(
            id: 'large',
            status: status,
            progress: 1,
            totalBytes: 10000000000,
            receivedBytes: bytes,
            timestampMicros: seconds * 1000000);
    expect(sample(0, 100000000).bytesPerSecond, isNull);
    final next = sample(1, 120000000);
    expect(next.bytesPerSecond, 20000000);
    expect(next.fraction, .012);
    expect(next.percentLabel, '1.2%');
    expect(next.speedLabel, '19.1 MB/s');
    expect(sample(2, 120000000).bytesPerSecond, 0);
    expect(sample(3, 120000000, status: DownloadTaskStatus.paused).speedLabel,
        isEmpty);
    expect(sample(30, 220000000).bytesPerSecond, isNull);
    expect(sample(31, 230000000).bytesPerSecond, 10000000);
    expect(sample(32, 0).bytesPerSecond, 0);
  });

  test('missing size and changed task IDs never invent transfer rates', () {
    final meter = DownloadTransferMeter();
    final missing = meter.sample(
        id: 'old',
        status: DownloadTaskStatus.running,
        progress: -1,
        totalBytes: 0,
        receivedBytes: null,
        timestampMicros: 0);
    expect(missing.fraction, isNull);
    expect(missing.bytesPerSecond, isNull);
    final resumed = meter.sample(
        id: 'new',
        status: DownloadTaskStatus.running,
        progress: 50,
        totalBytes: 10000,
        receivedBytes: 5000,
        timestampMicros: 1000000);
    expect(resumed.bytesPerSecond, isNull);
    expect(resumed.sizeLabel, '4.9 KB / 9.8 KB');
  });

  testWidgets('progress and speed repaint live and fit a narrow card',
      (tester) async {
    var bytes = 1000000;
    late StateSetter update;
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: Scaffold(
                body: Center(
                    child: SizedBox(
                        width: 240,
                        child: StatefulBuilder(builder: (_, setState) {
                          update = setState;
                          return DownloadTransferDetails(
                              transfer: DownloadTransfer(
                                  status: DownloadTaskStatus.running,
                                  progress: 1,
                                  totalBytes: 100000000,
                                  receivedBytes: bytes,
                                  bytesPerSecond: 2097152));
                        })))))));
    expect(find.text('1.0%'), findsOneWidget);
    expect(find.text('2.0 MB/s'), findsOneWidget);
    update(() => bytes = 2500000);
    await tester.pump();
    expect(find.text('2.5%'), findsOneWidget);
    expect(
        tester
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        .025);
    expect(tester.takeException(), isNull);
  });
}
