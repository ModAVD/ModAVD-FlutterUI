import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modavd_fluent/backend.dart';
import 'package:modavd_fluent/brand.dart';
import 'package:modavd_fluent/features/instances/host_gpu_setting.dart';
import 'package:modavd_fluent/l10n/generated/app_localizations.dart';
import 'package:modavd_fluent/model.dart';
import 'package:modavd_fluent/presentation/manager_combo_box.dart';

Widget _testRow(String label, Widget value, {String? hint}) => Padding(
  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label),
      const SizedBox(height: 4),
      value,
      if (hint != null) Text(hint),
    ],
  ),
);

Future<void> _pumpSetting(
  WidgetTester tester,
  Manager manager, {
  String selected = hostGpuAuto,
  ValueChanged<String>? onChanged,
  VoidCallback? onRetry,
  Locale locale = const Locale('en'),
  bool settle = true,
}) async {
  await tester.pumpWidget(
    FluentApp(
      localizationsDelegates: [
        ...AppLocalizations.localizationsDelegates,
        FluentLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale,
      theme: ModAvdBrand.theme(dark: true),
      home: SingleChildScrollView(
        child: HostGpuSetting(
          row: _testRow,
          manager: manager,
          selected: selected,
          onChanged: onChanged ?? (_) {},
          onRetry: onRetry ?? () {},
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Manager _hostManager([Json? catalog]) {
  final manager = Manager()..info = {'host_gpu_supported': true};
  if (catalog != null) manager.hostGpus = HostGpuCatalog.read(catalog);
  return manager;
}

void main() {
  final strings = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh', 'CN'));

  testWidgets(
    'host GPU shows its first-load state while the catalog is pending',
    (tester) async {
      final manager = _hostManager()..hostGpuLoading = true;
      addTearDown(manager.dispose);
      await _pumpSetting(tester, manager, settle: false);
      expect(find.byKey(const ValueKey('host_gpu')), findsOneWidget);
      expect(find.text(strings.hostGpu), findsOneWidget);
      expect(find.text(strings.hostGpuLoading), findsOneWidget);
      expect(find.text(strings.hostGpuHint), findsOneWidget);
      expect(find.byKey(const ValueKey('host-gpu-retry')), findsNothing);
    },
  );

  testWidgets('host GPU lists names but returns stable keys when selected', (
    tester,
  ) async {
    final manager = _hostManager({
      'supported': true,
      'devices': [
        {'key': 'vk:nvidia:4070', 'name': 'RTX 4070'},
        {'key': 'vk:amd:7800', 'name': 'RX 7800'},
      ],
    });
    addTearDown(manager.dispose);
    String? changed;
    await _pumpSetting(tester, manager, onChanged: (value) => changed = value);
    final combo = find.descendant(
      of: find.byKey(const ValueKey('host_gpu')),
      matching: find.byType(ManagerComboBox<String>),
    );
    expect(combo, findsOneWidget);
    expect(find.text(strings.automatic), findsOneWidget);
    await tester.tap(combo);
    await tester.pumpAndSettle();
    expect(find.text('RTX 4070'), findsOneWidget);
    expect(find.text('RX 7800'), findsOneWidget);
    await tester.tap(find.text('RTX 4070').last);
    await tester.pumpAndSettle();
    expect(changed, 'vk:nvidia:4070');
  });

  testWidgets(
    'host GPU probe failure and empty catalog use different messages',
    (tester) async {
      final failed = _hostManager({
        'supported': true,
        'devices': [],
        'error': 'driver query timed out',
      });
      addTearDown(failed.dispose);
      await _pumpSetting(tester, failed);
      expect(
        find.text(strings.hostGpuProbeFailed('driver query timed out')),
        findsOneWidget,
      );
      expect(find.text(strings.hostGpuNone), findsNothing);
      expect(find.text(strings.hostGpuLoadFailed), findsNothing);
      expect(find.byType(ManagerComboBox<String>), findsOneWidget);

      final empty = _hostManager({'supported': true, 'devices': []});
      addTearDown(empty.dispose);
      await _pumpSetting(tester, empty);
      expect(find.text(strings.hostGpuNone), findsOneWidget);
      expect(find.textContaining('driver query timed out'), findsNothing);
      expect(find.byType(ManagerComboBox<String>), findsOneWidget);
    },
  );

  testWidgets(
    'a saved missing GPU stays selected and can switch to automatic',
    (tester) async {
      final manager = _hostManager({
        'supported': true,
        'devices': [
          {'key': 'vk:present', 'name': 'Available GPU'},
        ],
      });
      addTearDown(manager.dispose);
      String? changed;
      await _pumpSetting(
        tester,
        manager,
        selected: 'vk:removed',
        locale: const Locale('zh', 'CN'),
        onChanged: (value) => changed = value,
      );
      expect(zh.hostGpuSavedUnavailable, '已保存的显卡（当前不可用）');
      expect(find.text(zh.hostGpuSavedUnavailable), findsOneWidget);
      expect(find.textContaining('vk:removed'), findsNothing);
      await tester.tap(find.byType(ManagerComboBox<String>));
      await tester.pumpAndSettle();
      expect(find.text('Available GPU'), findsOneWidget);
      expect(find.text(zh.automatic), findsWidgets);
      await tester.tap(find.text(zh.automatic).last);
      await tester.pumpAndSettle();
      expect(changed, hostGpuAuto);
    },
  );

  testWidgets('a matching saved GPU is shown by name rather than unavailable', (
    tester,
  ) async {
    final manager = _hostManager({
      'supported': true,
      'devices': [
        {'key': 'vk:present', 'name': 'Available GPU'},
      ],
    });
    addTearDown(manager.dispose);
    await _pumpSetting(tester, manager, selected: 'vk:present');
    expect(find.text(strings.hostGpuSavedUnavailable), findsNothing);
    expect(find.text('Available GPU'), findsOneWidget);
  });

  testWidgets('a failed first read is non-blocking and offers retry', (
    tester,
  ) async {
    final manager = _hostManager()
      ..hostGpuIssue = const Problem('offline', 503);
    addTearDown(manager.dispose);
    var retries = 0;
    await _pumpSetting(tester, manager, onRetry: () => retries++);
    expect(find.text(strings.hostGpuLoadFailed), findsOneWidget);
    expect(find.text(strings.hostGpuLoading), findsNothing);
    expect(find.byType(ManagerComboBox<String>), findsNothing);
    await tester.tap(find.byKey(const ValueKey('host-gpu-retry')));
    await tester.pumpAndSettle();
    expect(retries, 1);
  });

  testWidgets('missing capability or an unsupported response renders nothing', (
    tester,
  ) async {
    final legacy = Manager();
    addTearDown(legacy.dispose);
    await _pumpSetting(tester, legacy);
    expect(find.byType(HostGpuSetting), findsOneWidget);
    expect(find.byKey(const ValueKey('host_gpu')), findsNothing);
    expect(find.text(strings.hostGpu), findsNothing);
    expect(find.text(strings.hostGpuLoading), findsNothing);

    final unsupported = _hostManager({'supported': false, 'devices': []});
    addTearDown(unsupported.dispose);
    await _pumpSetting(tester, unsupported);
    expect(find.byKey(const ValueKey('host_gpu')), findsNothing);
    expect(find.text(strings.hostGpu), findsNothing);
  });
}
