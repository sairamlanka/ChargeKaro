import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/assist.dart';
import 'assist_home_screen.dart' show AssistHistoryCard;
import 'assist_labels.dart';

/// Home entry to roadside help. When the customer has an open request
/// (even after closing the app) it shows that request's status instead.
class AssistEntryCard extends ConsumerWidget {
  const AssistEntryCard({super.key, this.onlyWhenOpen = false});
  final bool onlyWhenOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final t = Theme.of(context);
    final open = ref.watch(openAssistProvider).value;
    final active = open != null;
    if (!active && onlyWhenOpen) return const SizedBox.shrink();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Pressable(
            child: Card(
              color: active ? Brand.amber.withValues(alpha: 0.16) : null,
              child: InkWell(
                onTap: () => active ? context.push('/assist/r/${open.id}') : context.go('/assist'),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(color: Brand.amber, borderRadius: BorderRadius.circular(14)),
                      child: Icon(active && open.status == AssistanceStatus.searching ? Icons.radar_rounded : Icons.car_repair_rounded,
                          color: Colors.white),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(active ? l(K.assistOpenTitle, {'status': l.assistStatus(open.status)}) : l(K.assistEntryTitle),
                            style: t.textTheme.titleSmall),
                        const SizedBox(height: 2),
                        Text(active ? l(K.assistOpenBody) : l(K.assistEntryBody), style: t.textTheme.bodySmall),
                      ]),
                    ),
                    const Icon(Icons.chevron_right_rounded),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The customer's roadside requests, newest first (Bookings > Roadside).
class AssistHistoryList extends ConsumerWidget {
  const AssistHistoryList({super.key, this.where, this.emptyTitle});

  /// Only requests whose status passes (My bookings: Upcoming, Past,
  /// Cancelled). All requests when null.
  final bool Function(AssistanceStatus status)? where;

  /// Empty-state text when [where] leaves nothing but there are requests.
  final String? emptyTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l;
    final value = ref.watch(assistHistoryProvider);
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(assistHistoryProvider),
      child: value.when(
        skipLoadingOnRefresh: true,
        loading: () => const Padding(padding: EdgeInsets.all(16), child: SkeletonList(count: 3, itemHeight: 76)),
        error: (e, _) => ListView(children: [
          Padding(
            padding: const EdgeInsets.all(24),
            child: Center(child: TextButton(onPressed: () => ref.invalidate(assistHistoryProvider), child: Text(l(K.assistTryAgain)))),
          ),
        ]),
        data: (all) {
          final list = where == null ? all : all.where((r) => where!(r.status)).toList();
          if (list.isEmpty && all.isNotEmpty && emptyTitle != null) {
            return ListView(children: [
              const SizedBox(height: 48),
              const Icon(Icons.car_repair_rounded, size: 48),
              const SizedBox(height: 12),
              Text(emptyTitle!, textAlign: TextAlign.center),
            ]);
          }
          return list.isEmpty
            ? ListView(children: [
                const SizedBox(height: 48),
                const Icon(Icons.car_repair_rounded, size: 48),
                const SizedBox(height: 12),
                Text(l(K.assistHistoryEmpty), textAlign: TextAlign.center),
                const SizedBox(height: 12),
                Center(child: FilledButton.tonal(
                    // A tab of its own: switch to it, don't stack it on Bookings.
                    onPressed: () => context.go('/assist'),
                    child: Text(l(K.assistEntryTitle)))),
              ])
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                itemCount: list.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, i) {
                  return AssistHistoryCard(list[i]);
                },
              );
        },
      ),
    );
  }
}
