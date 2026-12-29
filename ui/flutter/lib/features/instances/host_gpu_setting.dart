import 'package:fluent_ui/fluent_ui.dart';

import '../../l10n/locale_policy.dart';
import '../../model.dart';
import '../../performance.dart';
import '../../presentation/manager_controls.dart';

/// Controlled host GPU row for the instance configuration's Advanced section.
class HostGpuSetting extends StatelessWidget {
  const HostGpuSetting({
    super.key,
    required this.row,
    required this.manager,
    required this.selected,
    required this.onChanged,
    required this.onRetry,
  });

  final PerformanceRowBuilder row;
  final Manager manager;
  final String selected;
  final ValueChanged<String> onChanged;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    if (!manager.hostGpuVisible) return const SizedBox.shrink();
    final catalog = manager.hostGpus;
    final Widget content;
    if (catalog == null) {
      content = manager.hostGpuIssue == null
          ? _loading(context)
          : _failed(context);
    } else {
      content = _catalog(context, catalog);
    }
    return KeyedSubtree(key: const ValueKey('host_gpu'), child: content);
  }

  Widget _loading(BuildContext context) {
    final strings = context.strings;
    return row(
      strings.hostGpu,
      Semantics(
        liveRegion: true,
        label: strings.hostGpuLoading,
        child: Row(
          children: [
            busyIndicator(context),
            space8,
            Flexible(child: Text(strings.hostGpuLoading)),
          ],
        ),
      ),
      hint: strings.hostGpuHint,
    );
  }

  Widget _failed(BuildContext context) {
    final strings = context.strings;
    return row(
      strings.hostGpu,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(strings.hostGpuLoadFailed),
          const SizedBox(height: 8),
          Button(
            key: const ValueKey('host-gpu-retry'),
            onPressed: onRetry,
            child: Text(strings.retry),
          ),
        ],
      ),
      hint: strings.hostGpuHint,
    );
  }

  Widget _catalog(BuildContext context, HostGpuCatalog catalog) {
    final strings = context.strings;
    final choices = <String, String>{
      hostGpuAuto: strings.automatic,
      for (final device in catalog.devices) device.key: device.name,
    };
    if (selected != hostGpuAuto && !choices.containsKey(selected)) {
      choices[selected] = strings.hostGpuSavedUnavailable;
    }
    final selector = Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 288),
        child: Semantics(
          label: strings.hostGpu,
          child: choice(
            choices,
            selected,
            onChanged,
            width: double.infinity,
            enabled: choices.length > 1,
          ),
        ),
      ),
    );
    if (catalog.warning.isNotEmpty) {
      return row(
        strings.hostGpu,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(strings.hostGpuProbeFailed(catalog.warning)),
            const SizedBox(height: 4),
            selector,
          ],
        ),
        hint: strings.hostGpuHint,
      );
    }
    if (catalog.devices.isEmpty) {
      return row(
        strings.hostGpu,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(strings.hostGpuNone),
            const SizedBox(height: 4),
            selector,
          ],
        ),
        hint: strings.hostGpuHint,
      );
    }
    return row(strings.hostGpu, selector, hint: strings.hostGpuHint);
  }
}
