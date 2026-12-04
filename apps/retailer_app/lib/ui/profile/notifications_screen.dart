import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../common/format.dart';

final notificationRepositoryProvider = Provider<NotificationRepository>(
  (ref) => NotificationRepository(ref.watch(retailRepositoryProvider).client),
);

/// The signed-in customer's in-app notifications (newest first); empty for guests.
final myNotificationsProvider = FutureProvider<List<AppNotification>>((ref) async {
  if (ref.watch(customerIdProvider).value == null) return const [];
  return ref.watch(notificationRepositoryProvider).list(limit: 50);
});

/// Unread count for the bell's red dot; 0 when unknown or signed out.
final unreadNotificationsProvider = Provider<int>((ref) {
  final list = ref.watch(myNotificationsProvider).value ?? const <AppNotification>[];
  return list.where((n) => n.readAt == null).length;
});

/// Bell with a red dot while something is unread.
class NotificationBell extends ConsumerWidget {
  const NotificationBell({super.key, this.color});
  final Color? color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unread = ref.watch(unreadNotificationsProvider);
    return IconButton(
      key: const ValueKey('notification-bell'),
      tooltip: context.l(K.notificationsTitle),
      onPressed: () => context.push('/notifications'),
      icon: Badge(
        isLabelVisible: unread > 0,
        smallSize: 9,
        backgroundColor: const Color(0xFFEF4444),
        child: Icon(Icons.notifications_none_rounded, color: color),
      ),
    );
  }
}

/// Booking and account updates. Opening it marks everything read.
class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (ref.read(customerIdProvider).value == null) return;
      try {
        await ref.read(notificationRepositoryProvider).markAllRead();
        ref.invalidate(myNotificationsProvider);
      } catch (_) {
        // Not fatal: they stay unread.
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l;
    final f = RFmt(l);
    final t = Theme.of(context);
    final signedIn = ref.watch(customerIdProvider).value != null;
    return Scaffold(
      appBar: AppBar(title: Text(l(K.notificationsTitle))),
      body: !signedIn
          ? EmptyState(icon: Icons.notifications_none_rounded, title: l(K.notificationsSignIn))
          : AsyncView(
              value: ref.watch(myNotificationsProvider),
              onRetry: () => ref.invalidate(myNotificationsProvider),
              builder: (list) => list.isEmpty
                  ? EmptyState(icon: Icons.notifications_none_rounded, title: l(K.notificationsEmpty))
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, i) {
                        final n = list[i];
                        final bookingId = n.data['booking_id'];
                        final ticketId = n.data['ticket_id'];
                        return Card(
                          child: ListTile(
                            leading: Icon(n.readAt == null ? Icons.circle : Icons.notifications_none_rounded,
                                size: n.readAt == null ? 10 : 22, color: n.readAt == null ? Brand.green : t.colorScheme.onSurfaceVariant),
                            title: Text(n.title, style: t.textTheme.titleSmall),
                            subtitle: Text('${n.body}\n${f.ago(n.createdAt, DateTime.now())}'),
                            isThreeLine: true,
                            onTap: ticketId is String
                                ? () => context.push('/support/t/$ticketId')
                                : bookingId is String
                                    ? () => context.push('/booking/$bookingId')
                                    : null,
                          ),
                        );
                      },
                    ),
            ),
    );
  }
}
