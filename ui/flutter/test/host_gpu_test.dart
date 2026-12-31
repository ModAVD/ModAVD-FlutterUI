import 'package:flutter_test/flutter_test.dart';
import 'package:modavd_fluent/domain/host_gpu.dart';
import 'package:modavd_fluent/domain/instance_target.dart';

void main() {
  test(
    'host GPU catalog validates its envelope and skips malformed devices',
    () {
      expect(HostGpuCatalog.read({}), isNull);
      expect(HostGpuCatalog.read({'supported': true}), isNull);
      expect(HostGpuCatalog.read({'supported': 'true', 'devices': []}), isNull);
      expect(HostGpuCatalog.read({'supported': true, 'devices': {}}), isNull);

      final catalog = HostGpuCatalog.read({
        'supported': true,
        'future_field': 'ignored',
        'devices': [
          {'key': 'vk:first', 'name': 'First GPU', 'extra': true},
          null,
          'bad',
          {'key': 7, 'name': 'Bad key'},
          {'key': '', 'name': 'Empty key'},
          {'key': 'vk:blank', 'name': '   '},
          {'key': 'vk:second', 'name': 'Second GPU'},
        ],
      });
      expect(catalog, isNotNull);
      expect(catalog!.supported, isTrue);
      expect(catalog.devices.map((device) => device.key), [
        'vk:first',
        'vk:second',
      ]);
      expect(catalog.devices.map((device) => device.name), [
        'First GPU',
        'Second GPU',
      ]);
      expect(catalog.error, isEmpty);

      final failed = HostGpuCatalog.read({
        'supported': true,
        'devices': [],
        'error': '  probe failed  ',
      });
      expect(failed!.error, 'probe failed');

      final empty = HostGpuCatalog.read({'supported': true, 'devices': []});
      expect(empty!.error, isEmpty);
      expect(empty.devices, isEmpty);
      final unsupported = HostGpuCatalog.read({
        'supported': false,
        'devices': [],
        'error': 12,
      });
      expect(unsupported!.supported, isFalse);
      expect(unsupported.error, isEmpty);
      expect(
        HostGpuCatalog.read({
          'supported': true,
          'devices': [],
          'error': '   ',
        })!.error,
        isEmpty,
      );
    },
  );

  test(
    'host GPU values normalize auto and missing to the same saved choice',
    () {
      for (final config in [
        <String, dynamic>{},
        {'host_gpu': null},
        {'host_gpu': ''},
        {'host_gpu': '   '},
        {'host_gpu': hostGpuAuto},
        {'host_gpu': 7},
      ]) {
        expect(normalizeHostGpu(config), hostGpuAuto);
      }
      expect(
        normalizeHostGpu({'host_gpu': 'vk:vendor:device:uuid'}),
        'vk:vendor:device:uuid',
      );
    },
  );

  test(
    'settings conflicts treat omitted and explicit auto host_gpu as equal',
    () {
      final missing = <String, dynamic>{'config': <String, dynamic>{}};
      final auto = <String, dynamic>{
        'config': {'host_gpu': 'auto'},
      };
      expect(settingsConflict(missing, auto, ['host_gpu']), isFalse);
      expect(settingsConflict(auto, missing, ['host_gpu']), isFalse);
      final first = <String, dynamic>{
        'config': {'host_gpu': 'vk:first'},
      };
      final second = <String, dynamic>{
        'config': {'host_gpu': 'vk:second'},
      };
      expect(settingsConflict(first, second, ['host_gpu']), isTrue);
      expect(settingsConflict(first, auto, ['host_gpu']), isTrue);
      expect(settingsConflict(first, second, ['title']), isFalse);
    },
  );
}
