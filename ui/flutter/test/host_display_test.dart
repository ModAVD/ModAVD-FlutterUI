import 'package:flutter_test/flutter_test.dart';
import 'package:modavd_fluent/domain/host_display.dart';
import 'package:modavd_fluent/domain/instance_target.dart';
import 'package:modavd_fluent/domain/values.dart';

Json next(Json config) => {'engine': 'next', 'config': config};

void main() {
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
