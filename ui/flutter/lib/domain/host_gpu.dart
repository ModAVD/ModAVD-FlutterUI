import 'values.dart';

const hostGpuAuto = 'auto';

final class HostGpuDevice {
  const HostGpuDevice({required this.key, required this.name});

  final String key;
  final String name;
}

final class HostGpuCatalog {
  const HostGpuCatalog._({
    required this.supported,
    required this.devices,
    required this.warning,
  });

  final bool supported;
  final List<HostGpuDevice> devices;
  final String warning;

  static HostGpuCatalog? read(Json row) {
    final supported = row['supported'];
    final rawDevices = row['devices'];
    if (supported is! bool || rawDevices is! List) return null;
    final devices = <HostGpuDevice>[];
    for (final raw in rawDevices) {
      if (raw is! Json) continue;
      final key = raw['key'];
      final name = raw['name'];
      if (key is! String ||
          key.trim().isEmpty ||
          name is! String ||
          name.trim().isEmpty) {
        continue;
      }
      devices.add(HostGpuDevice(key: key, name: name));
    }
    final rawWarning = row['warning'];
    return HostGpuCatalog._(
      supported: supported,
      devices: List.unmodifiable(devices),
      warning: rawWarning is String ? rawWarning.trim() : '',
    );
  }
}

String normalizeHostGpu(Json config) {
  final value = config['host_gpu'];
  return value is String && value.trim().isNotEmpty && value != hostGpuAuto
      ? value
      : hostGpuAuto;
}
