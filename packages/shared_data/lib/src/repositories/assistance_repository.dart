import 'dart:async';
import 'dart:typed_data';

import 'package:shared_models/shared_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../failure.dart';
import '../storage_paths.dart';
import 'base.dart';

/// Roadside assistance for all three apps (migrations 20261105000200-400).
/// Every rule (who may do what, timeouts, the one-winner accept) is enforced
/// in the database; this class only calls the RPCs and listens on Realtime.
class AssistanceRepository extends Repository {
  AssistanceRepository(super.client);

  // ---- Customer -----------------------------------------------------------

  Future<List<NearbyGarage>> nearbyGarages({
    required double latitude,
    required double longitude,
    double radiusKm = 5,
    BreakdownType? breakdown,
    AssistVehicleType? vehicle,
  }) async =>
      (await rpc<List<dynamic>>('find_nearby_garages', {
        'p_latitude': latitude,
        'p_longitude': longitude,
        'p_radius_km': radiusKm,
        'p_breakdown_type': breakdown?.wire,
        'p_vehicle_type': vehicle?.wire,
      }))
          .map(NearbyGarage.fromJson)
          .toList();

  /// [clientRequestId] must stay the same when retrying one tap, so a retry
  /// after a dropped connection never creates a second request.
  Future<AssistanceRequest> createRequest({
    required String clientRequestId,
    required BreakdownType breakdown,
    required double latitude,
    required double longitude,
    double? accuracyM,
    String locationSource = 'gps',
    AssistVehicleType? vehicleType,
    String? vehicleMakeModel,
    String? vehicleNumber,
    String? description,
    String? addressText,
    String? landmark,
    String? contactName,
    String? contactPhone,
  }) async =>
      AssistanceRequest.fromJson(await rpc<Object?>('create_assistance_request', {
        'p_client_request_id': clientRequestId,
        'p_data': {
          'breakdown_type': breakdown.wire,
          'latitude': latitude,
          'longitude': longitude,
          'location_accuracy_m': accuracyM?.round(),
          'location_source': locationSource,
          'vehicle_type': vehicleType?.wire,
          'vehicle_make_model': vehicleMakeModel,
          'vehicle_number': vehicleNumber,
          'description': description,
          'address_text': addressText,
          'landmark': landmark,
          'contact_name': contactName,
          'contact_phone': contactPhone,
        },
      }));

  /// The customer's open request when [id] is null (or null when none).
  Future<AssistanceRequest?> myRequest([String? id]) async {
    final r = await rpc<Object?>('get_my_assistance_request', {'p_request_id': id});
    return r == null ? null : AssistanceRequest.fromJson(r);
  }

  Future<List<AssistanceRequest>> myRequests({int limit = 50}) async =>
      (await rpc<List<dynamic>>('list_my_assistance_requests', {'p_limit': limit})).map(AssistanceRequest.fromJson).toList();

  Future<AssistanceRequest> expandSearch(String id, int radiusKm) async =>
      AssistanceRequest.fromJson(await rpc<Object?>('expand_assistance_search', {'p_request_id': id, 'p_radius_km': radiusKm}));

  Future<AssistanceRequest> retrySearch(String id) async =>
      AssistanceRequest.fromJson(await rpc<Object?>('retry_assistance_search', {'p_request_id': id}));

  Future<AssistanceRequest> cancel(String id, String reasonCode, {String? note}) async => AssistanceRequest.fromJson(
      await rpc<Object?>('cancel_assistance_request', {'p_request_id': id, 'p_reason_code': reasonCode, 'p_note': note}));

  Future<AssistanceRequest> respondToEstimate(String id, {required bool approve}) async =>
      AssistanceRequest.fromJson(await rpc<Object?>('respond_to_estimate', {'p_request_id': id, 'p_approve': approve}));

  Future<AssistanceRequest> review(String id, int rating, {String? comment}) async => AssistanceRequest.fromJson(
      await rpc<Object?>('submit_assistance_review', {'p_request_id': id, 'p_rating': rating, 'p_comment': comment}));

  /// Emits when the request row or the garage's live position changes.
  /// Payloads are not used: listeners re-fetch through the RPC.
  Stream<void> requestChanges(String requestId) {
    late final RealtimeChannel channel;
    final controller = StreamController<void>.broadcast(onCancel: () => client.removeChannel(channel));
    channel = client
        .channel('assist-request-$requestId')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'assistance_requests',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'id', value: requestId),
          callback: (_) => controller.add(null),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'garage_live_locations',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'request_id', value: requestId),
          callback: (_) => controller.add(null),
        )
        .subscribe();
    return controller.stream;
  }

  // ---- Business: garages ----------------------------------------------------

  Future<List<String>> setCapabilities(String businessId, Set<BusinessCapability> capabilities) async =>
      (await rpc<List<dynamic>>('set_business_capabilities', {
        'p_business_id': businessId,
        'p_capabilities': capabilities.map((c) => c.wire).toList(),
      }))
          .cast<String>();

  Future<List<Garage>> myGarages(String businessId) async =>
      (await rpc<List<dynamic>>('list_my_garages', {'p_business_id': businessId})).map(Garage.fromJson).toList();

  Future<Garage> garage(String garageId) async => Garage.fromJson(await rpc<Object?>('get_garage', {'p_garage_id': garageId}));

  /// Creates when [garageId] is null (owner only), otherwise edits.
  Future<Garage> saveGarage({required String businessId, String? garageId, required Map<String, dynamic> data}) async =>
      Garage.fromJson(await rpc<Object?>('save_garage', {'p_business_id': businessId, 'p_garage_id': garageId, 'p_data': data}));

  Future<void> uploadGarageDocument({
    required String businessId,
    required String garageId,
    required String docType,
    required Uint8List bytes,
    required String fileName,
  }) =>
      guard(() async {
        final mime = StoragePaths.mimeFor(fileName);
        if (!const ['application/pdf', 'image/jpeg', 'image/png', 'image/webp'].contains(mime)) {
          throw const AppFailure(FailureKind.validation, 'invalid_file_type', 'Upload a PDF, JPG, PNG or WEBP file.');
        }
        if (bytes.length > 10 * 1024 * 1024) {
          throw const AppFailure(FailureKind.validation, 'file_too_large', 'The file is larger than 10 MB.');
        }
        final path = StoragePaths.garageDocument(businessId: businessId, garageId: garageId, fileName: fileName);
        await client.storage.from(StoragePaths.garageDocumentsBucket).uploadBinary(path, bytes, fileOptions: FileOptions(contentType: mime));
        await client.rpc<dynamic>('add_garage_document',
            params: {'p_garage_id': garageId, 'p_doc_type': docType, 'p_storage_path': path, 'p_file_name': fileName});
      }, log: log, what: 'upload garage document');

  Future<String> garageDocumentUrl(String storagePath, {Duration ttl = const Duration(minutes: 5)}) =>
      guard(() => client.storage.from(StoragePaths.garageDocumentsBucket).createSignedUrl(storagePath, ttl.inSeconds));

  Future<Garage> submitGarage(String garageId) async =>
      Garage.fromJson(await rpc<Object?>('submit_garage_for_verification', {'p_garage_id': garageId}));

  Future<Garage> deactivateGarage(String garageId, {String? reason}) async =>
      Garage.fromJson(await rpc<Object?>('deactivate_garage', {'p_garage_id': garageId, 'p_reason': reason}));

  Future<Garage> setOnline(String garageId, bool online) async =>
      Garage.fromJson(await rpc<Object?>('set_garage_online', {'p_garage_id': garageId, 'p_online': online}));

  /// Offline until [until] (max 30 days), then online again on its own.
  Future<Garage> setOfflineUntil(String garageId, DateTime until) async => Garage.fromJson(
      await rpc<Object?>('set_garage_offline_until', {'p_garage_id': garageId, 'p_until': until.toUtc().toIso8601String()}));

  Future<void> setMemberGarages(String memberId, List<String> garageIds) =>
      rpc<void>('set_member_garages', {'p_member_id': memberId, 'p_garage_ids': garageIds});

  // ---- Business: requests ---------------------------------------------------

  /// Pending offers and active jobs ([garageId] null = every garage I work at).
  Future<GarageInbox> inbox({String? garageId}) async =>
      GarageInbox.fromJson(await rpc<Object?>('list_garage_requests', {'p_garage_id': garageId, 'p_scope': 'live'}));

  Future<List<GarageRequest>> history({String? garageId}) async =>
      (await rpc<List<dynamic>>('list_garage_requests', {'p_garage_id': garageId, 'p_scope': 'history'}))
          .map(GarageRequest.fromJson)
          .toList();

  Future<GarageRequest> garageRequest(String requestId, String garageId) async =>
      GarageRequest.fromJson(await rpc<Object?>('get_garage_request', {'p_request_id': requestId, 'p_garage_id': garageId}));

  Future<GarageRequest> accept(String offerId, {int? etaMinutes}) async =>
      GarageRequest.fromJson(await rpc<Object?>('accept_assistance_offer', {'p_offer_id': offerId, 'p_eta_minutes': etaMinutes}));

  Future<GarageRequest> reject(String offerId, {String? reason}) async =>
      GarageRequest.fromJson(await rpc<Object?>('reject_assistance_offer', {'p_offer_id': offerId, 'p_reason': reason}));

  Future<GarageRequest> updateStatus(String requestId, AssistanceStatus to,
          {String? note, Money? estimate, Money? finalAmount}) async =>
      GarageRequest.fromJson(await rpc<Object?>('update_assistance_status', {
        'p_request_id': requestId,
        'p_status': to.wire,
        'p_note': note,
        'p_estimate_paise': estimate?.paise,
        'p_final_paise': finalAmount?.paise,
      }));

  Future<GarageRequest> garageCancel(String requestId, String reasonCode, {String? note}) async => GarageRequest.fromJson(
      await rpc<Object?>('garage_cancel_assistance', {'p_request_id': requestId, 'p_reason_code': reasonCode, 'p_note': note}));

  Future<int?> sendLocation(String requestId, double latitude, double longitude, {int? etaMinutes}) async {
    final r = await rpc<Object?>('update_garage_location', {
      'p_request_id': requestId,
      'p_latitude': latitude,
      'p_longitude': longitude,
      'p_eta_minutes': etaMinutes,
    });
    return r is Map ? (r['eta_minutes'] as num?)?.toInt() : null;
  }

  /// Emits when an offer for one of [garageIds] is created or changes, or a
  /// job assigned to them changes.
  Stream<void> garageChanges(List<String> garageIds) {
    final channels = <RealtimeChannel>[];
    final controller = StreamController<void>.broadcast(onCancel: () {
      for (final c in channels) {
        client.removeChannel(c);
      }
    });
    for (final g in garageIds) {
      channels.add(client
          .channel('assist-garage-$g')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'assistance_offers',
            filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'garage_id', value: g),
            callback: (_) => controller.add(null),
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'assistance_requests',
            filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'assigned_garage_id', value: g),
            callback: (_) => controller.add(null),
          )
          .subscribe());
    }
    return controller.stream;
  }

  // ---- Admin ----------------------------------------------------------------

  Future<List<Garage>> adminGarages({GarageStatus? status, String? search}) async =>
      (await rpc<List<dynamic>>('admin_list_garages', {'p_status': status?.wire, 'p_search': search, 'p_limit': 500}))
          .map(Garage.fromJson)
          .toList();

  Future<Garage> adminGarage(String garageId) async =>
      Garage.fromJson(await rpc<Object?>('admin_get_garage', {'p_garage_id': garageId}));

  /// [action]: verify, reject, suspend or reactivate.
  Future<Garage> adminSetGarageStatus(String garageId, String action, {String? reason}) async => Garage.fromJson(
      await rpc<Object?>('admin_set_garage_status', {'p_garage_id': garageId, 'p_action': action, 'p_reason': reason}));

  Future<void> adminReviewGarageDocument(String documentId, {required bool approve, String? note}) =>
      rpc<void>('admin_review_garage_document', {'p_document_id': documentId, 'p_approve': approve, 'p_note': note});

  /// [status]: a status wire value, 'open', 'cancelled' or null for all.
  Future<List<AdminAssistRow>> adminRequests({
    String? status,
    DateTime? from,
    DateTime? to,
    String? search,
    String? garageId,
    bool unassigned = false,
  }) async =>
      (await rpc<List<dynamic>>('admin_list_assistance_requests', {
        'p_status': status,
        'p_garage_id': ?garageId,
        if (unassigned) 'p_unassigned': true,
        'p_from': from?.toUtc().toIso8601String(),
        'p_to': to?.toUtc().toIso8601String(),
        'p_search': search,
        'p_limit': 500,
      }))
          .map(AdminAssistRow.fromJson)
          .toList();

  Future<AdminAssistRow> adminRequest(String id) async =>
      AdminAssistRow.fromJson(await rpc<Object?>('admin_get_assistance_request', {'p_request_id': id}));

  Future<void> adminCancel(String id, String reason) =>
      rpc<Object?>('admin_cancel_assistance_request', {'p_request_id': id, 'p_reason': reason});

  Future<AssistanceStats> adminStats({DateTime? from, DateTime? to}) async =>
      AssistanceStats.fromJson(await rpc<Object?>('admin_assistance_stats', {
        'p_from': from?.toUtc().toIso8601String(),
        'p_to': to?.toUtc().toIso8601String(),
      }));
}
