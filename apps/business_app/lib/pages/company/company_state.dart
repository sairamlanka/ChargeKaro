import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';

/// The signed-in login's franchise company (brand), or null.
final myCompanyProvider = FutureProvider<Company?>((ref) async {
  final userId = ref.watch(sessionUserIdProvider).value;
  if (userId == null) return null;
  return ref.watch(companyRepositoryProvider).myCompany();
});

final companyFranchisesProvider = FutureProvider.autoDispose.family<List<Franchise>, String>(
    (ref, companyId) => ref.watch(companyRepositoryProvider).franchises(companyId));

final companyRequestsProvider = FutureProvider.autoDispose.family<List<CompanyLinkRequest>, String>(
    (ref, companyId) => ref.watch(companyRepositoryProvider).requests(companyId));

/// Franchise owner: join requests and current company links.
final myCompanyLinksProvider = FutureProvider.autoDispose<MyCompanyLinks>((ref) async {
  ref.watch(sessionUserIdProvider);
  return ref.watch(companyRepositoryProvider).myLinks();
});

/// A date range preset for the company dashboard.
enum CompanyRange {
  today('Today'),
  week('Last 7 days'),
  month('Last 30 days'),
  thisMonth('This month'),
  lastMonth('Last month'),
  custom('Custom');

  const CompanyRange(this.label);
  final String label;
}

typedef CompanyPeriod = ({CompanyRange preset, DateTime from, DateTime to});

/// Today's calendar date in India.
DateTime istToday([DateTime? now]) {
  final t = (now ?? DateTime.now()).toUtc().add(const Duration(hours: 5, minutes: 30));
  return DateTime(t.year, t.month, t.day);
}

CompanyPeriod periodFor(CompanyRange preset, {DateTime? now}) {
  final today = istToday(now);
  return switch (preset) {
    CompanyRange.today => (preset: preset, from: today, to: today),
    CompanyRange.week => (preset: preset, from: today.subtract(const Duration(days: 6)), to: today),
    CompanyRange.month || CompanyRange.custom => (preset: preset, from: today.subtract(const Duration(days: 29)), to: today),
    CompanyRange.thisMonth => (preset: preset, from: DateTime(today.year, today.month), to: today),
    CompanyRange.lastMonth => (
        preset: preset,
        from: DateTime(today.year, today.month - 1),
        to: DateTime(today.year, today.month).subtract(const Duration(days: 1)),
      ),
  };
}

class CompanyPeriodNotifier extends Notifier<CompanyPeriod> {
  @override
  CompanyPeriod build() {
    ref.watch(sessionUserIdProvider);
    return periodFor(CompanyRange.month);
  }

  void preset(CompanyRange r) => state = periodFor(r);
  void custom(DateTime from, DateTime to) => state = (preset: CompanyRange.custom, from: from, to: to);
}

final companyPeriodProvider = NotifierProvider<CompanyPeriodNotifier, CompanyPeriod>(CompanyPeriodNotifier.new);

typedef CompanyReportKey = ({String companyId, DateTime from, DateTime to, String? businessId});

final companyReportProvider = FutureProvider.autoDispose.family<CompanyReport, CompanyReportKey>((ref, k) =>
    ref.watch(companyRepositoryProvider).report(k.companyId, k.from, k.to, businessId: k.businessId));
