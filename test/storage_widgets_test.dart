import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mindsync/engine/models.dart';
import 'package:mindsync/state/mind_sync_store.dart';
import 'package:mindsync/theme/mindsync_theme.dart';
import 'package:mindsync/widgets/storage_widgets.dart';

const _gb = 1024 * 1024 * 1024;

Widget _host(Widget child) => MaterialApp(
      theme: MindSyncTheme.build(MindSyncColors.light),
      home: Scaffold(
        body: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    );

void main() {
  group('formatByteSize', () {
    test('reads sizes in the largest unit that fits, one decimal', () {
      expect(formatByteSize(null), 'unknown');
      expect(formatByteSize(512), '512 B');
      expect(formatByteSize(1536), '1.5 KB');
      expect(formatByteSize(25 * _gb), '25.0 GB');
      expect(formatByteSize(2 * 1024 * _gb), '2.0 TB');
    });
  });

  group('DriveStorage', () {
    test('reads the drives op entry and gives the used share', () {
      final drive = DriveStorage.fromJson({
        'letter': 'C:\\',
        'label': 'Windows',
        'total': 100 * _gb,
        'free': 25 * _gb,
        'browsable': true,
      });
      expect(drive.title, 'Windows (C:)');
      expect(drive.sizeKnown, isTrue);
      expect(drive.usedFraction, closeTo(0.75, 1e-9));
    });

    test('a missing size is unknown, not zero', () {
      final drive = DriveStorage.fromJson({'letter': 'D:\\', 'label': '', 'total': null, 'free': null});
      expect(drive.title, 'Drive D:');
      expect(drive.sizeKnown, isFalse);
      expect(drive.usedFraction, isNull);
    });

    test('a total of zero counts as unknown', () {
      const drive = DriveStorage(letter: 'E:\\', totalBytes: 0, freeBytes: 0);
      expect(drive.sizeKnown, isFalse);
      expect(drive.usedFraction, isNull);
    });
  });

  group('DriveStorageRow', () {
    testWidgets('shows the used percent, the usage bar and free of total', (tester) async {
      await tester.pumpWidget(_host(const DriveStorageRow(
        drive: DriveStorage(letter: 'C:\\', label: 'Windows', totalBytes: 100 * _gb, freeBytes: 25 * _gb),
      )));

      expect(find.text('Windows (C:)'), findsOneWidget);
      expect(find.text('75% used'), findsOneWidget);
      expect(find.text('25.0 GB free of 100.0 GB'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
      expect(bar.value, closeTo(0.75, 1e-9));
    });

    testWidgets('a full drive reads 100% used', (tester) async {
      await tester.pumpWidget(_host(const DriveStorageRow(
        drive: DriveStorage(letter: 'C:\\', totalBytes: 50 * _gb, freeBytes: 0),
      )));

      expect(find.text('100% used'), findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 1.0);
    });

    testWidgets('a drive with an unknown size has no bar and says size unknown', (tester) async {
      await tester.pumpWidget(_host(const DriveStorageRow(
        drive: DriveStorage(letter: 'D:\\', label: 'Backup'),
      )));

      expect(find.text('Backup (D:)'), findsOneWidget);
      expect(find.text('Size unknown'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.textContaining('% used'), findsNothing);
    });

    testWidgets('a known total with unknown free space shows the total and no bar', (tester) async {
      await tester.pumpWidget(_host(const DriveStorageRow(
        drive: DriveStorage(letter: 'F:\\', totalBytes: 100 * _gb),
      )));

      expect(find.text('Total 100.0 GB · free space unknown'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.textContaining('% used'), findsNothing);
    });
  });

  group('ComputerStorageSection', () {
    DeviceInfo computer({required bool online}) => DeviceInfo(
          id: 'dev_viper',
          name: 'Viper',
          platformLabel: 'Windows',
          kind: DeviceKind.windows,
          online: online,
          lastSeen: '2 hours ago',
        );

    testWidgets('an offline computer is not asked and says it is offline', (tester) async {
      final store = MindSyncStore();
      addTearDown(store.dispose);
      await tester.pumpWidget(_host(ComputerStorageSection(store: store, device: computer(online: false))));

      expect(find.text('Storage'), findsOneWidget);
      expect(find.textContaining('Viper is offline'), findsOneWidget);
      expect(find.byTooltip('Refresh drives'), findsNothing);
      expect(find.byType(DriveStorageRow), findsNothing);
    });

    testWidgets('an online computer with no session shows the reason instead of drives', (tester) async {
      final store = MindSyncStore();
      addTearDown(store.dispose);
      await tester.pumpWidget(_host(ComputerStorageSection(store: store, device: computer(online: true))));
      await tester.pumpAndSettle();

      expect(find.text('Sign in again to browse files.'), findsOneWidget);
      expect(find.byType(DriveStorageRow), findsNothing);
      expect(find.byTooltip('Refresh drives'), findsOneWidget);
    });
  });
}
