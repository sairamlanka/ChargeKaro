import 'package:shared_models/shared_models.dart';

import 'base.dart';

/// The car list customers pick from for slot length suggestions. Anyone
/// can read it; only staff with vehicles.manage can change it (checked in
/// the database).
class EvModelRepository extends Repository {
  EvModelRepository(super.client);

  /// Active cars in display order; staff can ask for switched-off ones too.
  Future<List<EvModel>> list({bool includeInactive = false}) async {
    final r = await rpc<List<dynamic>>('list_ev_models', {'p_include_inactive': includeInactive});
    return r.map(EvModel.fromJson).toList();
  }

  /// Adds a car ([id] null) or changes one. Returns its id.
  Future<String> save({
    String? id,
    required String brand,
    required String model,
    String? variant,
    required double batteryKwh,
    required double acKw,
    double? dcKw,
    double? dcAvgKw,
    String connector = 'ccs2',
    bool isActive = true,
    int? sortOrder,
  }) async {
    final r = await rpc<String>('save_ev_model', {
      'p_id': id,
      'p_brand': brand,
      'p_model': model,
      'p_variant': (variant?.trim().isEmpty ?? true) ? null : variant!.trim(),
      'p_battery_kwh': batteryKwh,
      'p_ac_kw': acKw,
      'p_dc_kw': dcKw,
      'p_dc_avg_kw': dcAvgKw,
      'p_connector': connector,
      'p_is_active': isActive,
      'p_sort_order': sortOrder,
    });
    return r;
  }
}
