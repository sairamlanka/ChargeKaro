import 'package:meta/meta.dart';

import 'json.dart';

/// Ticket categories a customer can pick (support_tickets.category).
const supportCategories = ['booking', 'payment', 'refund', 'charging', 'account', 'app', 'other'];

/// English labels, used by the Admin app (the customer app has its own translations).
String supportCategoryLabel(String category) => switch (category) {
      'booking' => 'Booking',
      'payment' => 'Payment',
      'refund' => 'Refund',
      'charging' => 'Charging at the station',
      'account' => 'Account and sign-in',
      'app' => 'App problem',
      _ => 'Other',
    };

/// Ticket life cycle (support_tickets.status).
enum SupportStatus {
  open('open', 'Waiting to be accepted'),
  inProgress('in_progress', 'In progress'),
  waitingCustomer('waiting_customer', 'Waiting for customer'),
  resolved('resolved', 'Resolved'),
  closed('closed', 'Closed');

  const SupportStatus(this.wire, this.label);
  final String wire;
  final String label;

  static SupportStatus parse(String? wire) => values.firstWhere((v) => v.wire == wire, orElse: () => open);

  bool get finished => this == resolved || this == closed;
}

/// A ticket in a list (customer's own list, or the Admin queue).
@immutable
class SupportTicket {
  const SupportTicket({
    required this.id,
    required this.reference,
    required this.category,
    required this.subject,
    required this.status,
    required this.createdAt,
    required this.lastMessageAt,
    this.bookingId,
    this.bookingReference,
    this.acceptedAt,
    this.resolvedAt,
    this.unread = false,
    this.assigneeName,
    this.lastMessage,
    this.assignedToMe = false,
    this.waitingMinutes,
    this.overdue = false,
    this.escalatedAt,
    this.customerFirstName,
  });

  factory SupportTicket.fromJson(Object? json) {
    final j = Json.of(json);
    return SupportTicket(
      id: j.str('id'),
      reference: j.str('reference'),
      category: j.strOrNull('category') ?? 'other',
      subject: j.strOrNull('subject') ?? '',
      status: SupportStatus.parse(j.strOrNull('status')),
      createdAt: j.dateTime('created_at'),
      lastMessageAt: j.dateTimeOrNull('last_message_at') ?? j.dateTime('created_at'),
      bookingId: j.strOrNull('booking_id'),
      bookingReference: j.strOrNull('booking_reference'),
      acceptedAt: j.dateTimeOrNull('accepted_at'),
      resolvedAt: j.dateTimeOrNull('resolved_at'),
      unread: j.boolean('unread'),
      assigneeName: j.strOrNull('assignee_name'),
      lastMessage: j.strOrNull('last_message'),
      assignedToMe: j.boolean('assigned_to_me'),
      waitingMinutes: j.intOrNull('waiting_minutes'),
      overdue: j.boolean('overdue'),
      escalatedAt: j.dateTimeOrNull('escalated_at'),
      customerFirstName: j.strOrNull('customer_first_name'),
    );
  }

  final String id;
  final String reference;
  final String category;
  final String subject;
  final SupportStatus status;
  final DateTime createdAt;
  final DateTime lastMessageAt;
  final String? bookingId;
  final String? bookingReference;
  final DateTime? acceptedAt;
  final DateTime? resolvedAt;

  /// Customer: support wrote since the customer last opened it. Staff: the
  /// customer wrote since the holder last opened it.
  final bool unread;
  final String? assigneeName;
  final String? lastMessage;

  // Staff-only fields.
  final bool assignedToMe;
  final int? waitingMinutes;
  final bool overdue;
  final DateTime? escalatedAt;
  final String? customerFirstName;
}

@immutable
class SupportMessage {
  const SupportMessage({
    required this.id,
    required this.authorKind,
    required this.body,
    required this.createdAt,
    this.authorName,
    this.internal = false,
  });

  factory SupportMessage.fromJson(Object? json) {
    final j = Json.of(json);
    return SupportMessage(
      id: j.str('id'),
      authorKind: j.strOrNull('author_kind') ?? 'system',
      body: j.strOrNull('body') ?? '',
      createdAt: j.dateTime('created_at'),
      authorName: j.strOrNull('author_name'),
      internal: j.boolean('internal'),
    );
  }

  final String id;

  /// customer, support or system.
  final String authorKind;
  final String body;
  final DateTime createdAt;
  final String? authorName;

  /// Staff-only note; never sent to the customer.
  final bool internal;

  bool get fromCustomer => authorKind == 'customer';
  bool get fromSupport => authorKind == 'support';
  bool get isSystem => authorKind == 'system';
}

/// A ticket with its conversation (get_my_support_ticket / admin_get_support_ticket).
@immutable
class SupportTicketDetail {
  const SupportTicketDetail({
    required this.ticket,
    required this.messages,
    this.canReply = false,
    this.canAccept = false,
    this.canAct = false,
    this.canReassign = false,
    this.customer,
    this.booking,
  });

  factory SupportTicketDetail.fromJson(Object? json) {
    final j = Json.of(json);
    return SupportTicketDetail(
      ticket: SupportTicket.fromJson(json),
      messages: j.objects('messages').map((m) => SupportMessage.fromJson(m.map)).toList(),
      canReply: j.boolean('can_reply'),
      canAccept: j.boolean('can_accept'),
      canAct: j.boolean('can_act'),
      canReassign: j.boolean('can_reassign'),
      customer: j.objectOrNull('customer') == null ? null : SupportCustomer.fromJson(j.objectOrNull('customer')!.map),
      booking: j.objectOrNull('booking') == null ? null : SupportBooking.fromJson(j.objectOrNull('booking')!.map),
    );
  }

  final SupportTicket ticket;
  final List<SupportMessage> messages;

  /// Customer side: the customer may still write.
  final bool canReply;

  // Staff side.
  final bool canAccept;
  final bool canAct;
  final bool canReassign;
  final SupportCustomer? customer;
  final SupportBooking? booking;
}

/// The customer as support staff see them. Contact details are null unless
/// the viewer holds the ticket or manages support.
@immutable
class SupportCustomer {
  const SupportCustomer({
    required this.firstName,
    this.fullName,
    this.phone,
    this.email,
    this.memberSince,
    this.bookingsTotal = 0,
    this.contactHidden = true,
  });

  factory SupportCustomer.fromJson(Object? json) {
    final j = Json.of(json);
    return SupportCustomer(
      firstName: j.strOrNull('first_name') ?? 'Customer',
      fullName: j.strOrNull('full_name'),
      phone: j.strOrNull('phone'),
      email: j.strOrNull('email'),
      memberSince: j.dateTimeOrNull('member_since'),
      bookingsTotal: j.integer('bookings_total', 0),
      contactHidden: j.boolean('contact_hidden', true),
    );
  }

  final String firstName;
  final String? fullName;
  final String? phone;
  final String? email;
  final DateTime? memberSince;
  final int bookingsTotal;
  final bool contactHidden;
}

@immutable
class SupportBooking {
  const SupportBooking({
    required this.id,
    required this.reference,
    required this.status,
    required this.paymentStatus,
    required this.feePaise,
    required this.startsAt,
    required this.endsAt,
    required this.stationName,
    this.stationCity,
    this.checkedInAt,
  });

  factory SupportBooking.fromJson(Object? json) {
    final j = Json.of(json);
    return SupportBooking(
      id: j.str('id'),
      reference: j.str('reference'),
      status: j.strOrNull('status') ?? '',
      paymentStatus: j.strOrNull('payment_status') ?? '',
      feePaise: j.integer('fee_paise', 0),
      startsAt: j.dateTime('starts_at'),
      endsAt: j.dateTime('ends_at'),
      stationName: j.strOrNull('station_name') ?? '',
      stationCity: j.strOrNull('station_city'),
      checkedInAt: j.dateTimeOrNull('checked_in_at'),
    );
  }

  final String id;
  final String reference;
  final String status;
  final String paymentStatus;
  final int feePaise;
  final DateTime startsAt;
  final DateTime endsAt;
  final String stationName;
  final String? stationCity;
  final DateTime? checkedInAt;
}

/// Counts for the Support page header (admin_support_overview).
@immutable
class SupportOverview {
  const SupportOverview({
    this.waiting = 0,
    this.overdue = 0,
    this.mine = 0,
    this.mineUnread = 0,
    this.active = 0,
    this.resolvedToday = 0,
    this.acceptSlaMinutes = 15,
    this.canHandle = false,
    this.canManage = false,
  });

  factory SupportOverview.fromJson(Object? json) {
    final j = Json.of(json);
    return SupportOverview(
      waiting: j.integer('waiting', 0),
      overdue: j.integer('overdue', 0),
      mine: j.integer('mine', 0),
      mineUnread: j.integer('mine_unread', 0),
      active: j.integer('active', 0),
      resolvedToday: j.integer('resolved_today', 0),
      acceptSlaMinutes: j.integer('accept_sla_minutes', 15),
      canHandle: j.boolean('can_handle'),
      canManage: j.boolean('can_manage'),
    );
  }

  final int waiting;
  final int overdue;
  final int mine;
  final int mineUnread;
  final int active;
  final int resolvedToday;
  final int acceptSlaMinutes;
  final bool canHandle;
  final bool canManage;
}

@immutable
class SupportAgent {
  const SupportAgent({required this.userId, required this.name, required this.role, this.activeTickets = 0});

  factory SupportAgent.fromJson(Object? json) {
    final j = Json.of(json);
    return SupportAgent(
      userId: j.str('user_id'),
      name: j.strOrNull('name') ?? '',
      role: j.strOrNull('role') ?? '',
      activeTickets: j.integer('active_tickets', 0),
    );
  }

  final String userId;
  final String name;
  final String role;
  final int activeTickets;
}
