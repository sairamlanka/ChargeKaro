// Parses real responses of the roadside-assistance RPCs, captured from the
// test database (test/fixtures/assistance, one full job from request to
// rating). A renamed column on either side fails here.
import 'dart:convert';
import 'dart:io';

import 'package:shared_models/shared_models.dart';
import 'package:test/test.dart';

Object? fx(String name) => jsonDecode(File('test/fixtures/assistance/$name.json').readAsStringSync());

void main() {
  test('garages and business access', () {
    final g = Garage.fromJson(fx('get_garage'));
    expect(g.name, 'Fixture Garage');
    expect(g.status, GarageStatus.active);
    expect(g.isOnline, isTrue);
    expect(g.services, containsAll([BreakdownType.batteryIssue, BreakdownType.outOfCharge]));
    expect(g.vehicleTypes, unorderedEquals([AssistVehicleType.twoWheeler, AssistVehicleType.fourWheeler]));
    expect(g.opensAt, '08:00');
    expect(g.documents.map((d) => d.docType), containsAll(GarageDocument.required));
    expect((fx('my_garages')! as List).map(Garage.fromJson).single.id, g.id);

    final access = (fx('access')! as List).map(BusinessAccess.fromJson).single;
    expect(access.offersGarage, isTrue);
    expect(access.showsGarage, isTrue);
    expect(access.garageIds, [g.id]);
  });

  test('nearby garages for a guest', () {
    final list = (fx('nearby')! as List).map(NearbyGarage.fromJson).toList();
    expect(list.single.name, 'Fixture Garage');
    expect(list.single.distanceKm, closeTo(2, 0.1));
    expect(list.single.canHelp, isTrue);
  });

  test('customer sees the job move from searching to rated', () {
    final searching = AssistanceRequest.fromJson(fx('customer_searching'));
    expect(searching.status, AssistanceStatus.searching);
    expect(searching.garagesNotified, 1);
    expect(searching.secondsLeft, inInclusiveRange(1, 60));
    expect(searching.nextRadiusKm, 10);
    expect(searching.garage, isNull);

    final onTheWay = AssistanceRequest.fromJson(fx('customer_on_the_way'));
    expect(onTheWay.status, AssistanceStatus.onTheWay);
    expect(onTheWay.garage!.name, 'Fixture Garage');
    expect(onTheWay.garage!.contactPhone, isNotEmpty);
    expect(onTheWay.etaMinutes, isNotNull);
    expect(onTheWay.garageLatitude, isNotNull);
    expect(onTheWay.events, isNotEmpty);

    final estimate = AssistanceRequest.fromJson(fx('customer_estimate'));
    expect(estimate.estimatePending, isTrue);
    expect(estimate.estimate, Money(45000));
    expect(estimate.estimateNote, 'Battery swap');

    final rated = AssistanceRequest.fromJson(fx('customer_rated'));
    expect(rated.status, AssistanceStatus.completed);
    expect(rated.finalAmount, Money(45000));
    expect(rated.review!.rating, 5);
    expect(rated.canRate, isFalse);

    final cancelled = AssistanceRequest.fromJson(fx('customer_cancelled'));
    expect(cancelled.status, AssistanceStatus.cancelledByCustomer);
    expect(cancelled.lastCancellation!.reasonCode, 'changed_mind');

    final list = (fx('customer_list')! as List).map(AssistanceRequest.fromJson).toList();
    expect(list.single.status, AssistanceStatus.completed);
  });

  test('garage sees the offer without contact details, then the job with them', () {
    final inbox = GarageInbox.fromJson(fx('inbox_offer'));
    final offer = inbox.offers.single;
    expect(offer.isPendingOffer, isTrue);
    expect(offer.customerPhone, isNull);
    expect(offer.vehicleNumber, isNull);
    expect(offer.locationExact, isFalse);
    expect(offer.distanceKm, closeTo(2, 0.1));

    final accepted = GarageRequest.fromJson(fx('accept'));
    expect(accepted.status, AssistanceStatus.accepted);
    expect(accepted.isAssigned, isTrue);
    expect(accepted.customerPhone, isNotNull);
    expect(accepted.locationExact, isTrue);
    expect(accepted.etaMinutes, 12);

    final done = GarageRequest.fromJson(fx('garage_request'));
    expect(done.status, AssistanceStatus.completed);
    expect(done.review!.rating, 5);
    expect((fx('garage_history')! as List).map(GarageRequest.fromJson), isNotEmpty);
  });

  test('admin lists, detail and stats', () {
    final garages = (fx('admin_garages')! as List).map(Garage.fromJson).toList();
    expect(garages.single.businessName, 'Fixture Garage Co');
    final g = Garage.fromJson(fx('admin_garage'));
    expect(g.stats!.accepted, 1);
    expect(g.stats!.completed, 1);

    final rows = (fx('admin_requests')! as List).map(AdminAssistRow.fromJson).toList();
    expect(rows.map((r) => r.status), containsAll([AssistanceStatus.completed, AssistanceStatus.cancelledByCustomer]));
    final detail = AdminAssistRow.fromJson(fx('admin_request'));
    expect(detail.garageName, 'Fixture Garage');
    expect(detail.detail!.offers.single.status, 'accepted');
    expect(detail.detail!.events.length, greaterThanOrEqualTo(7));
    expect(detail.detail!.review!.rating, 5);

    final stats = AssistanceStats.fromJson(fx('admin_stats'));
    expect(stats.total, greaterThanOrEqualTo(2));
    expect(stats.completed, greaterThanOrEqualTo(1));
  });
}
