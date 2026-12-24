import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modavd_fluent/domain/engine_resources.dart';
import 'package:modavd_fluent/domain/host_display.dart';
import 'package:modavd_fluent/domain/instance_target.dart';
import 'package:modavd_fluent/domain/values.dart';
import 'package:modavd_fluent/l10n/generated/app_localizations.dart';
import 'package:modavd_fluent/l10n/generated/app_localizations_en.dart';
import 'package:modavd_fluent/performance.dart';
import 'package:modavd_fluent/presentation/manager_combo_box.dart';

Json next(Json config) => {'engine': 'next', 'config': config};

void main() {
  testWidgets('pending frame generation preserves the saved disabled controls', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final strings = AppLocalizationsEn();
    final limits = EngineResources.read({}, 'next');
    Widget form(bool pending) => FluentApp(
      localizationsDelegates: [
        ...AppLocalizations.localizationsDelegates,
        FluentLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: PerformancePicker(
        mode: PerformanceMode.recommended,
        selected: performancePreset(limits, false),
        limits: limits,
        onMode: (_) {},
        onTune: (_) {},
        hostFrameGenerationPending: pending,
        hostFrameGenerationBackend: 'dlss',
        hostFrameGenerationBackends: pending ? {} : {'fsr', 'dlss'},
        hostFrameGenerationMultiplier: 6,
        hostFrameGenerationMultipliers: pending ? {} : {2, 6},
        onHostFrameGenerationBackend: (_) {},
        onHostFrameGenerationMultiplier: (_) {},
        smartMemory: false,
        onSmartMemory: (_) {},
      ),
    );
    final provider = find.byKey(const ValueKey('host-frame-generation-backend'));
    final multiplier = find.byKey(
      const ValueKey('host-frame-generation-multiplier'),
    );
    await tester.pumpWidget(form(true));
    expect(tester.widget<ManagerComboBox<String>>(provider).value, 'dlss');
    expect(tester.widget<ManagerComboBox<String>>(provider).onChanged, isNull);
    expect(tester.widget<ManagerComboBox<int>>(multiplier).value, 6);
    expect(tester.widget<ManagerComboBox<int>>(multiplier).onChanged, isNull);
    expect(find.text(strings.unknownState), findsOneWidget);
    expect(tester.widget<ToggleSwitch>(
      find.byKey(const ValueKey('smart-memory-optimization')),
    ).onChanged, isNotNull);
    await tester.pumpWidget(form(false));
    expect(tester.widget<ManagerComboBox<String>>(provider).onChanged, isNotNull);
    expect(tester.widget<ManagerComboBox<int>>(multiplier).onChanged, isNotNull);
    expect(find.text(strings.unknownState), findsNothing);
  });

  test('legacy or unsupported capability never manufactures a write', () {
    for (final row in [
      next({'resolution': 720}),
      next({
        'host_super_resolution': 'off',
        'host_super_resolution_available': false,
        'host_super_resolution_targets': ['1080p'],
      }),
      {
        'engine': 'classic',
        'config': {
          'host_super_resolution': 'off',
          'host_super_resolution_available': true,
          'host_super_resolution_targets': ['1080p'],
        },
      },
    ]) {
      final draft = HostDisplayDraft.from(row);
      expect(draft.shownResolution, isNull);
      draft.selectResolution('1080p');
      expect(draft.changes(null), isEmpty);
    }
  });

  test(
    'resolution uses only advertised recognized values, independently of guest',
    () {
      final draft = HostDisplayDraft.from(
        next({
          'resolution': 720,
          'host_super_resolution': 'off',
          'host_super_resolution_available': true,
          'host_super_resolution_targets': ['1440p', '1080p', 'fake', 2160],
          'host_frame_generation_backend': 'fsr',
        }),
      );
      expect(draft.shownResolution, 'off');
      expect(draft.resolutionTargets, {'1080p', '1440p'});
      expect(draft.changes('fsr'), isEmpty);
      draft.selectResolution('2160p');
      expect(draft.changes('fsr'), isEmpty);
      draft.selectResolution('1440p');
      expect(draft.changes('fsr'), {'host_super_resolution': '1440p'});
      draft.selectResolution('off');
      expect(draft.changes('fsr'), isEmpty);
    },
  );

  test('an unavailable saved value can still be switched off', () {
    final draft = HostDisplayDraft.from(
      next({
        'host_super_resolution': '2160p',
        'host_super_resolution_available': false,
        'host_super_resolution_targets': [],
      }),
    );
    expect(draft.shownResolution, '2160p');
    expect(draft.resolutionTargets, isEmpty);
    expect(draft.changes(null), isEmpty);
    draft.selectResolution('1080p');
    expect(draft.changes(null), isEmpty);
    draft.selectResolution('off');
    expect(draft.changes(null), {'host_super_resolution': 'off'});
  });

  test('multiplier applies only to the verified selected backend', () {
    final config = {
      'host_frame_generation_available': true,
      'host_frame_generation_backend': 'dlss',
      'host_frame_generation_backends': ['fsr', 'dlss'],
      'host_frame_generation_multipliers': [2, 4, 6, '8', 0],
    };
    final draft = HostDisplayDraft.from(next(config));
    expect(draft.shownMultiplier('dlss'), 2);
    expect(draft.shownMultiplier('fsr'), isNull);
    expect(draft.changes('dlss'), isEmpty);
    draft.selectMultiplier('dlss', 8);
    expect(draft.changes('dlss'), isEmpty);
    draft.selectMultiplier('dlss', 4);
    expect(draft.changes('dlss'), {'host_frame_generation_multiplier': 4});
    expect(draft.changes('fsr'), isEmpty);
    expect(draft.changes('off'), isEmpty);
    expect(
      HostDisplayDraft.from(
        next({
          ...config,
          'host_frame_generation_multipliers': [2],
        }),
      ).shownMultiplier('dlss'),
      isNull,
    );
    expect(
      HostDisplayDraft.from(
        next({...config, 'host_frame_generation_available': false}),
      ).shownMultiplier('dlss'),
      isNull,
    );
  });

  test('pending probe preserves the saved multiplier and independent SR', () {
    final config = {
      'host_frame_generation_pending': true,
      'host_frame_generation_available': true,
      'host_frame_generation_backend': 'dlss',
      'host_frame_generation_multiplier': 6,
      'host_frame_generation_backends': ['fsr', 'dlss'],
      'host_frame_generation_multipliers_by_backend': {
        'fsr': [2],
        'dlss': [2, 6],
      },
      'host_super_resolution': 'off',
      'host_super_resolution_available': true,
      'host_super_resolution_targets': ['1080p'],
    };
    final original = next(config);
    final draft = HostDisplayDraft.from(original);
    expect(draft.frameGenerationPending, isTrue);
    expect(draft.shownMultiplier('dlss'), 6);
    expect(draft.multiplierTargets('dlss'), isEmpty);
    draft.selectBackend('fsr');
    draft.selectMultiplier('dlss', 2);
    expect(draft.shownMultiplier('dlss'), 6);
    expect(draft.changes('fsr'), isEmpty);
    draft.selectResolution('1080p');
    expect(draft.changes('dlss'), {'host_super_resolution': '1080p'});
    final ready = next({...config, 'host_frame_generation_pending': false});
    expect(HostDisplayDraft.from(ready).frameGenerationPending, isFalse);
    expect(HostDisplayDraft.from(ready).multiplierTargets('dlss'), {2, 6});
    expect(settingsConflict(original, ready, ['cpu']), isFalse);
    for (final key in [
      'host_frame_generation',
      'host_frame_generation_backend',
      'host_frame_generation_multiplier',
    ]) {
      expect(settingsConflict(original, ready, [key]), isTrue);
    }
    expect(HostDisplayDraft.from(next({})).frameGenerationPending, isFalse);
  });

  test('per-provider map switches immediately and saves atomically', () {
    final draft = HostDisplayDraft.from(
      next({
        'host_frame_generation_available': true,
        'host_frame_generation_backend': 'dlss',
        'host_frame_generation_backends': ['fsr', 'xess', 'dlss'],
        'host_frame_generation_multiplier': 6,
        'host_frame_generation_multipliers': [2, 3, 4, 5, 6],
        'host_frame_generation_multipliers_by_backend': {
          'fsr': [2],
          'xess': [2, 3, 4, '6', 0],
          'dlss': [2, 3, 4, 5, 6],
          'unavailable': [2, 9],
        },
      }),
    );
    expect(draft.shownMultiplier('dlss'), 6);
    expect(draft.changes('dlss'), isEmpty);
    draft.selectBackend('xess');
    expect(draft.shownMultiplier('xess'), 2);
    expect(draft.multiplierTargets('xess'), {2, 3, 4});
    draft.selectMultiplier('xess', 6);
    expect(draft.changes('xess'), {'host_frame_generation_multiplier': 2});
    draft.selectMultiplier('xess', 4);
    expect(draft.changes('xess'), {'host_frame_generation_multiplier': 4});
    draft.selectBackend('fsr');
    expect(draft.shownMultiplier('fsr'), isNull);
    expect(draft.changes('fsr'), {'host_frame_generation_multiplier': 2});
    draft.selectBackend('off');
    expect(draft.shownMultiplier('off'), isNull);
    expect(draft.changes('off'), isEmpty);
    draft.selectBackend('dlss');
    expect(draft.shownMultiplier('dlss'), 6);
    expect(draft.changes('dlss'), isEmpty);
    expect(draft.multiplierTargets('unavailable'), isEmpty);
  });

  test('map supports selecting from off without legacy flat list', () {
    final draft = HostDisplayDraft.from(
      next({
        'host_frame_generation_available': true,
        'host_frame_generation_backend': 'off',
        'host_frame_generation_backends': ['xess', 'fsr'],
        'host_frame_generation_multiplier': 2,
        'host_frame_generation_multipliers_by_backend': {
          'xess': [2, 3, 4],
          'fsr': [2],
          'dlss': [2, 6],
        },
      }),
    );
    expect(draft.shownMultiplier('off'), isNull);
    draft.selectBackend('xess');
    expect(draft.shownMultiplier('xess'), 2);
    draft.selectMultiplier('xess', 3);
    expect(draft.changes('xess'), {'host_frame_generation_multiplier': 3});
    expect(draft.multiplierTargets('dlss'), isEmpty);
  });

  test('map conflict depends on capabilities, not list or map order', () {
    final config = {
      'host_frame_generation_available': true,
      'host_frame_generation_backend': 'off',
      'host_frame_generation_backends': ['fsr', 'xess'],
      'host_frame_generation_multiplier': 2,
      'host_frame_generation_multipliers_by_backend': {
        'fsr': [2],
        'xess': [2, 3, 4],
      },
    };
    final original = next(config);
    final reordered = next({
      ...config,
      'host_frame_generation_backends': ['xess', 'fsr'],
      'host_frame_generation_multipliers_by_backend': {
        'xess': [4, 2, 3],
        'fsr': [2],
      },
    });
    final shrunk = next({
      ...config,
      'host_frame_generation_multipliers_by_backend': {
        'xess': [2],
        'fsr': [2],
      },
    });
    expect(
      settingsConflict(original, reordered, [
        'host_frame_generation_multiplier',
      ]),
      isFalse,
    );
    expect(
      settingsConflict(original, shrunk, ['host_frame_generation_multiplier']),
      isTrue,
    );
    expect(settingsConflict(original, shrunk, ['resolution']), isFalse);
  });
  test('concurrent capability changes conflict only with dependent writes', () {
    final config = {
      'resolution': 720,
      'host_super_resolution': 'off',
      'host_super_resolution_available': true,
      'host_super_resolution_targets': ['1440p', '1080p'],
      'host_frame_generation_available': true,
      'host_frame_generation_backend': 'dlss',
      'host_frame_generation_backends': ['fsr', 'dlss'],
      'host_frame_generation_multipliers': [2, 4, 6],
      'host_frame_generation_multiplier': 2,
    };
    final original = next(config);
    final reordered = next({
      ...config,
      'host_super_resolution_targets': ['1080p', '1440p'],
      'host_frame_generation_multipliers': [6, 2, 4],
      'resolution': 1080,
    });
    expect(
      settingsConflict(original, reordered, [
        'host_super_resolution',
        'host_frame_generation_multiplier',
      ]),
      isFalse,
    );
    final changed = next({
      ...config,
      'host_super_resolution_targets': ['1080p'],
      'host_frame_generation_multipliers': [2],
    });
    expect(settingsConflict(original, changed, ['resolution']), isFalse);
    expect(
      settingsConflict(original, changed, ['host_super_resolution']),
      isTrue,
    );
    expect(
      settingsConflict(original, changed, ['host_frame_generation_multiplier']),
      isTrue,
    );
    expect(
      settingsConflict(
        original,
        next({
          ...config,
          'host_frame_generation_backends': ['fsr'],
        }),
        ['host_frame_generation_multiplier'],
      ),
      isTrue,
    );
  });
}
