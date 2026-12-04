import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/search.dart';

/// "Which connector does your car use?", asked before a Near Me or Along My
/// Route search. One tap picks a connector (or "Not sure? Show all
/// stations"), closes the sheet and returns true; the choice is remembered on
/// this device and under My vehicle. Closing the sheet returns false (then
/// nothing is searched).
Future<bool> askConnector(BuildContext context, WidgetRef ref) async {
  // Read before awaiting: the screen that asked may be gone by the time the
  // sheet closes (the route screen pops itself).
  final container = ProviderScope.containerOf(context, listen: false);
  final initial = container.read(searchProvider).filters.connectors.singleOrNull ?? container.read(myConnectorProvider);
  final picked = await showModalBottomSheet<_Choice>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _ConnectorSheet(initial: initial),
  );
  if (picked == null) return false;
  container.read(searchProvider.notifier).setConnector(picked.type);
  // Remembered: the question is asked once, the chip above the list changes it.
  await container.read(localStoreProvider).setConnectorChoice(picked.type?.wire);
  if (picked.type != null) await container.read(myConnectorProvider.notifier).set(picked.type);
  return true;
}

/// Asks only the first time; after that the remembered choice is used (the
/// connector chip above the results changes it).
Future<bool> askConnectorOnce(BuildContext context, WidgetRef ref) async {
  if (ref.read(localStoreProvider).connectorAsked()) return true;
  return askConnector(context, ref);
}

class _Choice {
  const _Choice(this.type);
  final ConnectorType? type;
}

class _ConnectorSheet extends ConsumerWidget {
  const _ConnectorSheet({this.initial});
  final ConnectorType? initial;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final t = Theme.of(context);
    final types = ref.watch(connectorTypesProvider);
    // Only connectors customers can actually book somewhere.
    final offered = (types.value ?? const <ConnectorCatalogEntry>[]).where((e) => e.inUse).toList();
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(l(K.connectorQuestion), style: t.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(l(K.connectorTapHint), style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          const SizedBox(height: 16),
          if (types.isLoading && types.value == null)
            const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
          else if (offered.isEmpty)
            Text(l(K.connectorNoneListed))
          else
            LayoutBuilder(builder: (context, c) {
              final w = (c.maxWidth - 12) / 2;
              return Wrap(spacing: 12, runSpacing: 12, children: [
                for (final (i, e) in offered.indexed)
                  SizedBox(
                    width: w,
                    child: Entrance(
                      index: i,
                      child: _ConnectorCard(
                        entry: e,
                        selected: initial == e.type,
                        onTap: () => Navigator.pop(context, _Choice(e.type)),
                      ),
                    ),
                  ),
              ]);
            }),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            key: const ValueKey('connector-show-all'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: () => Navigator.pop(context, const _Choice(null)),
            icon: const Icon(Icons.ev_station_outlined),
            label: Text(l(K.connectorShowAllStations), style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ]),
      ),
    );
  }
}

/// One connector: icon badge, name, AC/DC and a short hint. Tap to choose.
class _ConnectorCard extends StatelessWidget {
  const _ConnectorCard({required this.entry, required this.selected, required this.onTap});
  final ConnectorCatalogEntry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final dc = entry.currentType == CurrentType.dc;
    final accent = dc ? Brand.amber : Brand.green;
    return Semantics(
      selected: selected,
      button: true,
      label: entry.label,
      child: Pressable(
        child: Material(
          color: selected ? accent.withValues(alpha: 0.10) : t.colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: selected ? accent : t.colorScheme.outlineVariant, width: selected ? 2 : 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('connector-${entry.type.wire}'),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 120),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(color: accent.withValues(alpha: 0.14), shape: BoxShape.circle),
                      child: Icon(dc ? Icons.bolt_rounded : Icons.power_rounded, color: accent),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: accent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
                      child: Text(entry.currentType.label, style: t.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w800)),
                    ),
                  ]),
                  const SizedBox(height: 14),
                  Text(entry.label, style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                  if (entry.hint != null)
                    Text(
                      entry.hint!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                    ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
