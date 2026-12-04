import 'package:shared_models/shared_models.dart';

import '../../l10n/l10n.dart';

/// Customer-language labels for roadside enums (shared_models labels are
/// English only).
extension AssistLabels on L {
  String breakdown(BreakdownType b) => this(switch (b) {
        BreakdownType.batteryIssue => K.assistBdBattery,
        BreakdownType.outOfCharge => K.assistBdOutOfCharge,
        BreakdownType.tyrePuncture => K.assistBdPuncture,
        BreakdownType.mechanicalIssue => K.assistBdMechanical,
        BreakdownType.towing => K.assistBdTowing,
        BreakdownType.other => K.assistBdOther,
      });

  String vehicle(AssistVehicleType v) => this(switch (v) {
        AssistVehicleType.twoWheeler => K.assistVh2,
        AssistVehicleType.threeWheeler => K.assistVh3,
        AssistVehicleType.fourWheeler => K.assistVh4,
        AssistVehicleType.commercial => K.assistVhCommercial,
      });

  String assistStatus(AssistanceStatus s) => this(switch (s) {
        AssistanceStatus.searching => K.assistStSearching,
        AssistanceStatus.noResponse => K.assistStNoResponse,
        AssistanceStatus.accepted => K.assistStAccepted,
        AssistanceStatus.onTheWay => K.assistStOnTheWay,
        AssistanceStatus.arrived => K.assistStArrived,
        AssistanceStatus.inspectionStarted => K.assistStInspection,
        AssistanceStatus.estimateShared => K.assistStEstimate,
        AssistanceStatus.serviceInProgress => K.assistStService,
        AssistanceStatus.completed => K.assistStCompleted,
        AssistanceStatus.garageCancelled => K.assistStGarageCancelled,
        AssistanceStatus.cancelledByCustomer => K.assistStCancelledByYou,
        AssistanceStatus.cancelledByAdmin => K.assistStCancelledBySupport,
        AssistanceStatus.expired => K.assistStExpired,
      });

  /// Customer cancel reasons, in the order shown.
  static const customerReasons = {
    'got_help_elsewhere': K.assistRsHelpElsewhere,
    'issue_resolved': K.assistRsResolved,
    'waiting_too_long': K.assistRsTooLong,
    'wrong_location': K.assistRsWrongLocation,
    'changed_mind': K.assistRsChangedMind,
    'other': K.assistRsOther,
  };

  String cancelReason(String code) {
    final k = customerReasons[code] ?? (code == 'timed_out' ? K.assistRsTimedOut : null);
    return k == null ? AssistCancelReasons.label(code) : this(k);
  }
}
