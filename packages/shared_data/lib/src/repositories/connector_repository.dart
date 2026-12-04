import 'dart:typed_data';

import 'package:shared_models/shared_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../failure.dart';
import '../storage_paths.dart';
import 'base.dart';

/// The connector list (readable by anyone) and requests to add a plug type
/// that is not in it. Who may request or decide is checked in the database.
class ConnectorRepository extends Repository {
  ConnectorRepository(super.client);

  /// Active connectors in display order; staff can ask for switched-off ones
  /// too. Also teaches [ConnectorType] the current names.
  Future<List<ConnectorCatalogEntry>> types({bool includeInactive = false}) async {
    final r = await rpc<List<dynamic>>('list_connector_types', {'p_include_inactive': includeInactive});
    final list = r.map(ConnectorCatalogEntry.fromJson).toList();
    for (final e in list) {
      ConnectorType.register(e.code, e.label);
    }
    return list;
  }

  /// Uploads the plug photo and asks for [label] to be added. The point
  /// should already be saved with connector "other". When the name is
  /// already in the list nothing is requested and the result carries its code.
  Future<ConnectorRequestResult> request({
    required String businessId,
    required String stationId,
    required String chargingPointId,
    required String label,
    required CurrentType currentType,
    required num maxPowerKw,
    String? cars,
    required Uint8List photo,
    required String photoName,
  }) =>
      guard(() async {
        final path = StoragePaths.stationMedia(businessId: businessId, stationId: stationId, fileName: photoName);
        await client.storage
            .from(StoragePaths.mediaBucket)
            .uploadBinary(path, photo, fileOptions: FileOptions(contentType: StoragePaths.mimeFor(photoName)));
        final r = await rpc<Map<String, dynamic>>('request_connector', {
          'p_charging_point_id': chargingPointId,
          'p_label': label,
          'p_current_type': currentType.wire,
          'p_max_power_kw': maxPowerKw,
          'p_cars': (cars?.trim().isEmpty ?? true) ? null : cars!.trim(),
          'p_photo_path': path,
        });
        return ConnectorRequestResult.fromJson(r);
      });

  /// Requests visible to the caller: an owner sees their own stations',
  /// staff see all (application reviewers only those of draft stations).
  Future<List<ConnectorRequest>> requests({ConnectorRequestStatus? status, String? stationId}) async {
    final r = await rpc<List<dynamic>>('list_connector_requests', {'p_status': status?.wire, 'p_station_id': stationId});
    return r.map(ConnectorRequest.fromJson).toList();
  }

  /// Approve (as a new connector, optionally renamed, or as an existing
  /// [code]) or reject with a [note] the owner sees. On approval the point
  /// is switched to the connector right away.
  Future<String?> decide(String requestId,
          {required bool approve, String? note, String? label, String? code, String? hint}) =>
      guard(() async {
        final r = await rpc<Map<String, dynamic>>('decide_connector_request', {
          'p_request_id': requestId,
          'p_approve': approve,
          'p_note': note,
          'p_label': label,
          'p_code': code,
          'p_hint': hint,
        });
        // A new plug type can only be used once the approval has committed,
        // so the point is switched in a second call.
        if (approve) await rpc<dynamic>('apply_connector_requests');
        return Json.of(r).strOrNull('code');
      });

  Future<void> updateType(String code, {required String label, String? hint, bool isActive = true, int? sortOrder}) =>
      rpc<void>('update_connector_type', {
        'p_code': code,
        'p_label': label,
        'p_hint': hint,
        'p_is_active': isActive,
        'p_sort_order': sortOrder,
      });

  String photoUrl(String path) => client.storage.from(StoragePaths.mediaBucket).getPublicUrl(path);
}
