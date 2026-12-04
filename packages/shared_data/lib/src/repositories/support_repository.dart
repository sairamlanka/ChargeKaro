import 'package:shared_models/shared_models.dart';

import 'base.dart';

/// Admin app Support page (support.tickets.read / handle / manage). Every
/// check is in the database; this only calls the RPCs.
class SupportRepository extends Repository {
  SupportRepository(super.client);

  Future<SupportOverview> overview() async => SupportOverview.fromJson(await rpc<Object?>('admin_support_overview'));

  /// [view]: queue, mine, active, done or all.
  Future<List<SupportTicket>> tickets({String view = 'queue', String? search, int limit = 100}) async {
    final list = await rpc<List<dynamic>?>('admin_list_support_tickets', {
      'p_view': view,
      'p_search': (search?.trim().isEmpty ?? true) ? null : search!.trim(),
      'p_limit': limit,
    });
    return (list ?? const []).map(SupportTicket.fromJson).toList();
  }

  Future<SupportTicketDetail> ticket(String id) async =>
      SupportTicketDetail.fromJson(await rpc<Object?>('admin_get_support_ticket', {'p_id': id}));

  Future<void> accept(String id) => rpc<void>('admin_accept_support_ticket', {'p_id': id});

  /// [status]: null keeps it, or in_progress / waiting_customer / resolved.
  Future<void> reply(String id, String message, {bool internal = false, SupportStatus? status}) =>
      rpc<void>('admin_reply_support_ticket', {
        'p_id': id,
        'p_message': message.trim(),
        'p_internal': internal,
        'p_status': status?.wire,
      });

  Future<void> setStatus(String id, SupportStatus status, {String? note}) =>
      rpc<void>('admin_set_support_ticket_status', {'p_id': id, 'p_status': status.wire, 'p_note': note});

  Future<void> release(String id, {String? note}) => rpc<void>('admin_release_support_ticket', {'p_id': id, 'p_note': note});

  Future<List<SupportAgent>> agents() async {
    final list = await rpc<List<dynamic>?>('admin_list_support_agents');
    return (list ?? const []).map(SupportAgent.fromJson).toList();
  }

  Future<void> assign(String id, String userId) => rpc<void>('admin_assign_support_ticket', {'p_id': id, 'p_user': userId});
}
