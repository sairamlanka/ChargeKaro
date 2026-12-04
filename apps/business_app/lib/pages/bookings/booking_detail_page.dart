import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_ui/shared_ui.dart';

import '../../checkin/checkin_state.dart';
import '../../state.dart';
import '../checkin/checkin_widgets.dart';
import '../checkin/manual_checkin_page.dart';
import '../restaurant/food_orders_page.dart';
import '../restaurant/restaurant_state.dart';

typedef _Detail = ({Booking booking, List<BookingEvent> events, BookingPolicy policy});

final _detailProvider = FutureProvider.autoDispose.family<_Detail, String>((ref, id) async {
  final repo = ref.watch(bookingRepositoryProvider);
  final b = await repo.byId(id);
  final results = await Future.wait<Object>([repo.events(id), ref.watch(stationRepositoryProvider).policy(b.stationId)]);
  return (booking: b, events: results[0] as List<BookingEvent>, policy: results[1] as BookingPolicy);
});

/// Booking actions for staff. Every transition is validated and audited by
/// the database (state machine, arrival window, idempotency). Customer
/// details are shown only after check-in.
class BookingDetailPage extends ConsumerWidget {
  const BookingDetailPage({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(_detailProvider(id));
    void refresh() => ref.invalidate(_detailProvider(id));
    return Scaffold(
      appBar: AppBar(title: Text(data.value?.booking.reference ?? 'Booking')),
      body: AsyncView(
        value: data,
        onRetry: refresh,
        builder: (d) {
          final b = d.booking;
          final access = ref.watch(currentAccessProvider);
          final canCheckIn = access?.can(BusinessPermission.bookingsCheckin, stationId: b.stationId) ?? false;
          final canManage = access?.can(BusinessPermission.bookingsManage, stationId: b.stationId) ?? false;
          final now = DateTime.now();
          final repo = ref.read(bookingRepositoryProvider);
          Future<void> act(Future<void> Function() f, String done) async {
            if (await runAction(context, f, success: done)) refresh();
          }

          // A fresh idempotency key per tap; the server never starts or
          // completes the same booking twice anyway.
          Future<void> charging({required bool start}) async {
            final device = await ref.read(deviceIdProvider.future);
            final key = randomId();
            final r = start
                ? await repo.startCharging(b.id, idempotencyKey: key, deviceId: device)
                : await repo.completeCharging(b.id, idempotencyKey: key, deviceId: device);
            if (r.rejected) throw AppFailure(FailureKind.conflict, r.code ?? 'rejected', r.displayMessage);
          }

          // Prepaid: the station enters the units the charger shows; any
          // unused units go back to the customer.
          Future<void> completePrepaid() async {
            final kwh = await askDeliveredUnits(context, b);
            if (kwh == null || !context.mounted) return;
            await act(() async {
              final device = await ref.read(deviceIdProvider.future);
              final r = await repo.completeChargingWithUnits(b.id, deliveredKwh: kwh, idempotencyKey: randomId(), deviceId: device);
              if (r.rejected) throw AppFailure(FailureKind.conflict, r.code ?? 'rejected', r.displayMessage);
            }, 'Charging completed.');
          }

          return ListView(padding: const EdgeInsets.all(16), children: [
            Wrap(spacing: 8, runSpacing: 6, children: [
              StatusChip.booking(b.status),
              StatusChip.payment(b.paymentStatus),
              VerificationChip(b.verificationStatus),
            ]),
            const SizedBox(height: 12),
            KeyValue('Slot', Fmt.slot(b.startAt, b.endAt)),
            KeyValue('Charging point', b.chargingPointCode),
            if (b.compatibility != null) KeyValue('Charger', b.compatibility!.summary),
            if (b.checkinMethod != null) KeyValue('Checked in', '${b.checkinMethod!.label}${b.checkedInAt == null ? '' : ' at ${Fmt.time(b.checkedInAt!)}'}'),
            const SizedBox(height: 8),
            CustomerDetailsCard(booking: b),
            const SizedBox(height: 8),
            // The customer also ordered food from my restaurant.
            for (final o in ref.watch(foodOrdersForBookingProvider(b.id))) ...[
              Text('Food order', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              FoodOrderCard(o),
              const SizedBox(height: 8),
            ],
            if (b.prepaid) ...[
              PrepaidBanner(booking: b),
              const SizedBox(height: 8),
              KeyValue('Charging bill', '${b.chargeAmount.format()}${b.chargeKwh == null ? '' : ' for ${fmtKwh(b.chargeKwh!)}'} (paid online, paid out to you after charging)'),
              if (b.deliveredKwh != null) KeyValue('Units delivered', fmtKwh(b.deliveredKwh!)),
              KeyValue('Booking fee', '${b.bookingFee.format()} (ChargeKaro)'),
            ] else ...[
              KeyValue('Booking fee', '${b.bookingFee.format()} (paid to ChargeKaro)'),
              const KeyValue('Charging fee', 'Collected by your station directly'),
            ],
            if (b.cancellationReason != null) KeyValue('Cancelled', '${b.cancellationActor?.label ?? ''}: ${b.cancellationReason}'),
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (canCheckIn && b.status == BookingStatus.confirmed)
                FilledButton.icon(
                  icon: const Icon(Icons.how_to_reg),
                  label: const Text('Check in'),
                  onPressed: () async {
                    await Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => ManualConfirmLoader(bookingId: b.id, stationId: b.stationId)));
                    refresh();
                  },
                ),
              if (canCheckIn && b.status == BookingStatus.arrived)
                FilledButton.icon(
                  icon: const Icon(Icons.bolt),
                  label: const Text('Charging started'),
                  onPressed: () => act(() => charging(start: true), 'Charging started.'),
                ),
              if (canCheckIn && b.status == BookingStatus.inProgress)
                OutlinedButton.icon(
                  icon: const Icon(Icons.check),
                  label: const Text('Complete'),
                  onPressed: b.prepaid ? completePrepaid : () => act(() => charging(start: false), 'Charging completed.'),
                ),
              if (canCheckIn && b.prepaid && (b.status == BookingStatus.confirmed || b.status == BookingStatus.arrived))
                TextButton.icon(
                  key: const Key('cannot-charge'),
                  icon: const Icon(Icons.power_off_outlined),
                  label: const Text("Can't start charging"),
                  onPressed: () async {
                    final reason = await confirmWithReason(context,
                        title: "Can't start charging?",
                        message: 'The booking is cancelled and the customer gets the full ${b.total.format()} back.',
                        confirmLabel: 'Cancel and refund',
                        reasonLabel: 'Reason (for example: charger fault)',
                        destructive: true);
                    if (reason != null && context.mounted) {
                      await act(() => repo.reportCannotCharge(b.id, reason), 'Cancelled. The customer is refunded in full.');
                    }
                  },
                ),
              if (canManage && b.status == BookingStatus.confirmed)
                OutlinedButton(
                  onPressed: b.noShowAllowedAt(now, d.policy.arrivalGraceMinutes)
                      ? () async {
                          if (await confirm(context,
                                  title: 'Mark as no-show?',
                                  message: b.prepaid
                                      ? 'The customer did not arrive within the grace period. The charging bill is refunded; the booking fee is not.'
                                      : 'The customer did not arrive within the grace period. The booking fee is not refunded.',
                                  confirmLabel: 'Mark no-show') &&
                              context.mounted) {
                            await act(() => repo.markNoShow(b.id), 'Marked as no-show.');
                          }
                        }
                      : null,
                  child: const Text('No-show'),
                ),
              if (canManage && (b.status == BookingStatus.confirmed || b.status == BookingStatus.paymentPending))
                TextButton(
                  onPressed: () async {
                    final reason = await confirmWithReason(context,
                        title: 'Cancel booking',
                        message: b.prepaid
                            ? 'The customer is notified and gets the full ${b.total.format()} back.'
                            : 'The customer is notified. Because the station cancelled, the booking fee is refunded under the platform policy.',
                        confirmLabel: 'Cancel booking',
                        reasonLabel: 'Reason shown to the customer',
                        destructive: true);
                    if (reason != null && context.mounted) await act(() => repo.cancel(b.id, reason), 'Booking cancelled.');
                  },
                  child: const Text('Cancel booking'),
                ),
            ]),
            if (b.status == BookingStatus.confirmed && !b.checkInWindowContains(now, earlyMinutes: d.policy.earlyCheckinMinutes, graceMinutes: d.policy.arrivalGraceMinutes))
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(now.isBefore(b.startAt)
                    ? 'Check-in opens ${d.policy.earlyCheckinMinutes} min before the slot.'
                    : 'The arrival window has closed. A manager can still approve a late arrival.'),
              ),
            const SizedBox(height: 24),
            Text('History', style: Theme.of(context).textTheme.titleMedium),
            for (final e in d.events)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(e.summary),
                subtitle: Text([Fmt.dateTime(e.createdAt), e.actor.label, if (e.note != null) e.note!].join(' · ')),
              ),
          ]);
        },
      ),
    );
  }
}
