import 'dart:async';

import 'package:shared_data/shared_data.dart';
import 'package:shared_models/shared_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'firebase_phone.dart';
import 'food_models.dart';
import 'google_sign_in.dart';
import 'models.dart';
import 'place_qr.dart';
import 'whatsapp_otp.dart';

/// Everything the Retail App asks of the backend. Guests can call the
/// discovery methods with the publishable key; the rest need the customer
/// session created by phone OTP. All authorisation happens server-side.
class RetailRepository extends Repository {
  RetailRepository(super.client,
      {this.timeout = const Duration(seconds: 20), FirebasePhoneAuth? firebasePhone, bool? whatsappOtp, OtpChannels? otpChannels})
      : otpChannels = otpChannels ?? OtpChannels.fromBuild,
        whatsappOtp = whatsappOtp ?? OtpProviderConfig.whatsapp,
        firebasePhone = firebasePhone ?? (FirebasePhoneConfig.usable ? FirebasePhoneAuth() : null);

  /// Sign-in codes come from the phone-otp Edge Function (OTP_PROVIDER=whatsapp).
  final bool whatsappOtp;

  /// Channels this build may use for codes (OTP_CHANNELS).
  final OtpChannels otpChannels;

  /// WhatsApp and SMS are off: customers sign in with an email code.
  bool get emailSignIn => otpChannels.emailSignIn;

  /// A mobile number can be verified by code (SMS or WhatsApp is on).
  /// Off in email-only mode: the verify options stay hidden.
  bool get canVerifyPhone => otpChannels.whatsapp || otpChannels.sms;

  /// WhatsApp messages can be offered (checkbox, Profile switch, Explore prompt).
  bool get whatsappAvailable => otpChannels.whatsapp;

  /// "Continue with Google" is offered (GOOGLE_SIGN_IN).
  bool get googleSignIn => GoogleSignInConfig.enabled;

  /// Opens Google's sign-in in the browser. The session arrives later, when
  /// the browser returns to the app ([authChanges] signedIn); then call
  /// [finishGoogleSignIn]. A new Google user becomes a new customer account;
  /// an existing login with the same (confirmed) email is the same account.
  Future<void> startGoogleSignIn() => guard(() async {
        final opened = await client.auth.signInWithOAuth(
          OAuthProvider.google,
          redirectTo: GoogleSignInConfig.redirectUrl,
          queryParams: const {'prompt': 'select_account'},
        );
        if (!opened) throw const AppFailure(FailureKind.server, 'google_unavailable', 'Google sign-in could not be opened.');
      }, log: log, what: 'start Google sign-in');

  /// After the browser returns: keeps the session only for a customer account
  /// (an admin or business login is signed out again, as with codes).
  Future<void> finishGoogleSignIn() => _requireCustomer();

  /// Set when phone codes come from Firebase instead of Supabase (FIREBASE_OTP).
  final FirebasePhoneAuth? firebasePhone;

  final Duration timeout;

  Future<T> _rpc<T>(String fn, [Map<String, dynamic>? params]) => rpc<T>(fn, params).timeout(
        timeout,
        onTimeout: () {
          log.severe('rpc $fn timed out after ${timeout.inSeconds} s');
          throw const AppFailure(FailureKind.network, 'timeout', 'This is taking too long. Check your connection and try again.');
        },
      );

  /// Discovery calls work without an account. If the server rejects the
  /// request as unauthenticated, a stale session on this device is the usual
  /// cause: drop it and try once more as a guest. If there is no session,
  /// the app's own key was rejected, which is a setup problem, not something
  /// the customer can fix by signing in.
  Future<T> _public<T>(String fn, [Map<String, dynamic>? params]) async {
    try {
      return await _rpc<T>(fn, params);
    } on AppFailure catch (f) {
      if (f.kind != FailureKind.unauthenticated) rethrow;
      if (client.auth.currentSession != null) {
        log.info('$fn rejected the saved session; signing out locally and retrying as a guest');
        await client.auth.signOut(scope: SignOutScope.local).catchError((_) {});
        return _rpc<T>(fn, params);
      }
      log.severe('$fn rejected the app key (${f.code}): check SUPABASE_ANON_KEY in the env file');
      throw AppFailure(FailureKind.server, 'api_key_rejected', 'The server did not accept this app.', detail: f.code);
    }
  }

  bool get signedIn => client.auth.currentUser != null;
  String? get userId => client.auth.currentUser?.id;
  String? get sessionPhone {
    final p = client.auth.currentUser?.phone;
    if (p == null || p.isEmpty) return null;
    return p.startsWith('+') ? p : '+$p';
  }

  /// The signed-in login's email (email sign-in).
  String? get sessionEmail {
    final e = client.auth.currentUser?.email;
    return e == null || e.isEmpty ? null : e.toLowerCase();
  }

  /// False when the mobile was typed at an email sign-in and never confirmed by a code.
  bool get sessionPhoneVerified => client.auth.currentUser?.phoneConfirmedAt != null;

  Stream<AuthState> get authChanges => client.auth.onAuthStateChange;

  // -------------------------------------------------------------------------
  // Discovery (guests)
  // -------------------------------------------------------------------------

  /// Near Me: stations within [radiusKm] (null: the platform default).
  Future<SearchResult> searchStations(double lat, double lng, double? radiusKm) async => SearchResult.fromJson(
        await _public<Object?>('search_stations', {'p_latitude': lat, 'p_longitude': lng, 'p_radius_km': radiusKm, 'p_limit': 60}),
      );

  /// Driving routes between two places, the engine's pick first, then up to
  /// two alternatives (route-plan function, free OpenStreetMap routing).
  /// Fails with no_route, route_too_short, route_too_long or
  /// routing_unavailable.
  Future<List<RoutePlan>> planRoutes(TripPlace from, TripPlace to) async => RoutePlan.listFromJson(await _invoke('route-plan', {
        'from': _point(from.latitude, from.longitude),
        'to': _point(to.latitude, to.longitude),
      }));

  /// Extra distance and time for stopping at a station on [route].
  Future<Detour> detour(TripPlace from, TripPlace to, RoutePlan route, double lat, double lng) async {
    final via = RoutePlan.fromJson(await _invoke('route-plan', {
      'from': _point(from.latitude, from.longitude),
      'to': _point(to.latitude, to.longitude),
      'via': _point(lat, lng),
    }));
    return Detour(
      extraKm: (via.distanceKm - route.distanceKm).clamp(0, double.infinity).toDouble(),
      extraMinutes: (via.durationMinutes - route.durationMinutes).clamp(0, 1 << 20),
    );
  }

  /// Near Me: driving distance to each station (at most 25), by station id.
  /// Stations the engine could not route to are left out.
  Future<Map<String, DrivingDistance>> drivingDistances(double lat, double lng, List<StationSummary> stations) async {
    final some = stations.take(25).toList();
    if (some.isEmpty) return const {};
    final r = await _invoke('route-plan', {
      'from': _point(lat, lng),
      'destinations': [for (final s in some) _point(s.latitude, s.longitude)],
    });
    final list = r['distances'] as List? ?? const [];
    return {
      for (final (i, s) in some.indexed)
        if (i < list.length && DrivingDistance.fromJson(list[i]) != null) s.id: DrivingDistance.fromJson(list[i])!,
    };
  }

  static Map<String, double> _point(double lat, double lng) => {'latitude': lat, 'longitude': lng};

  /// Along My Route: stations within [corridorKm] of the route (null: the
  /// platform default), in the order they are reached.
  /// "From start" comes back measured on the simplified route line; it is
  /// scaled here to road km so it agrees with the trip distance.
  Future<SearchResult> searchAlongRoute(RoutePlan route, double? corridorKm) async {
    final raw = await _public<Object?>('search_stations_along_route', {'p_path': route.pathJson, 'p_corridor_km': corridorKm, 'p_limit': 100});
    if (raw is Map && raw['stations'] is List) {
      for (final s in raw['stations'] as List) {
        final along = s is Map ? s['along_route_km'] : null;
        if (along is num) s['along_route_km'] = (route.roadKmAlong(along.toDouble()) * 10).round() / 10;
      }
    }
    return SearchResult.fromJson(raw);
  }

  Future<StationDetail> station(String id, {double? lat, double? lng}) async =>
      StationDetail.fromJson(await _public<Object?>('get_public_station', {'p_station_id': id, 'p_latitude': lat, 'p_longitude': lng}));

  Future<SlotGrid> slots(String stationId, DateTime localDate) async =>
      SlotGrid.fromJson(await _public<Object?>('get_station_slots', {'p_station_id': stationId, 'p_date': Repository.date(localDate)}));

  /// Whether any compatible point at the station is free for the period.
  Future<SlotCheck> checkSlot(String stationId, DateTime start, DateTime end, {String? connector}) async =>
      SlotCheck.fromJson(await _public<Object?>('check_station_availability', {
        'p_station_id': stationId,
        'p_start_at': start.toUtc().toIso8601String(),
        'p_end_at': end.toUtc().toIso8601String(),
        'p_connector_type': connector,
      }));

  Future<BookingTerms> terms() async => BookingTerms.fromJson(await _public<Object?>('get_booking_terms'));

  /// Place search: OpenStreetMap places (geocode-area function, ranked
  /// near [near] when given) and localities that have stations, merged and
  /// de-duplicated. Either source may fail alone.
  /// "LB Nagar, Hyderabad" for a spot (OpenStreetMap reverse lookup); null if unknown.
  Future<String?> areaName(double lat, double lng) async {
    final r = await _invoke('geocode-area', {
      'reverse': {'latitude': lat, 'longitude': lng},
    });
    final label = r['label'];
    return label is String && label.isNotEmpty ? label : null;
  }

  /// Every onboarded station (id, name, city, coordinates) for the Map tab.
  Future<List<MapStation>> mapStations() async =>
      ((await _rpc<Object?>('map_stations')) as List? ?? const []).map(MapStation.fromJson).toList();

  Future<AreaSearchOutcome> searchAreas(String query, {TripPlace? near}) async {
    final q = query.trim();
    // When the map search fails it is skipped for two minutes, so typing is
    // not held up waiting for it on every letter; at most 5 s per try.
    final down = _placeSearchDownUntil;
    final provider = down != null && DateTime.now().isBefore(down)
        ? Future<List<AreaMatch>?>.value(null)
        : _invoke('geocode-area', {
            'query': q,
            if (near != null) 'near': {'latitude': near.latitude, 'longitude': near.longitude},
          }).timeout(const Duration(seconds: 5)).then<List<AreaMatch>?>(
            (r) {
              _placeSearchDownUntil = null;
              return (r['results'] as List? ?? const []).map((e) => AreaMatch.fromJson(Json.of(e))).toList();
            },
            onError: (Object _) {
              _placeSearchDownUntil = DateTime.now().add(const Duration(minutes: 2));
              return null;
            },
          );
    final local = _public<List<dynamic>?>('search_areas', {'p_query': q, 'p_limit': 8})
        .then<List<AreaMatch>?>((r) => (r ?? const []).map((e) => _withCity(AreaMatch.fromJson(Json.of(e)))).toList(), onError: (_) => null);
    final results = await Future.wait([provider, local]);
    // With the place search down, an empty list would wrongly say the place
    // does not exist.
    if (results[0] == null && (results[1] == null || results[1]!.isEmpty)) {
      throw const AppFailure(FailureKind.network, 'area_search_failed', 'Area search is unavailable right now. Please try again.');
    }
    final seen = <String>{};
    final merged = <AreaMatch>[];
    for (final m in [...?results[0], ...?results[1]]) {
      final key = '${m.label.toLowerCase()}|${m.latitude.toStringAsFixed(2)}|${m.longitude.toStringAsFixed(2)}';
      if (seen.add(key)) merged.add(m);
    }
    return AreaSearchOutcome(merged, providerAvailable: results[0] != null);
  }

  static DateTime? _placeSearchDownUntil;

  /// A station locality named after a road ("Vijayawada Highway") reads like
  /// a city; add the city it is in ("Vijayawada Highway, Hyderabad") so it is
  /// not picked as the trip's start by mistake.
  static AreaMatch _withCity(AreaMatch m) {
    final city = m.secondary.split(',').first.trim();
    if (city.isEmpty || m.label.toLowerCase().contains(city.toLowerCase())) return m;
    return AreaMatch(
      label: '${m.label}, $city',
      secondary: m.secondary,
      latitude: m.latitude,
      longitude: m.longitude,
      stationCount: m.stationCount,
      fromProvider: m.fromProvider,
    );
  }

  // -------------------------------------------------------------------------
  // Support tickets (answered by ChargeKaro support in the Admin app)
  // -------------------------------------------------------------------------

  /// Returns the new ticket's id and reference.
  Future<({String id, String reference})> createSupportTicket({
    required String category,
    required String subject,
    required String message,
    String? bookingId,
  }) async {
    final r = await _rpc<Map<String, dynamic>>('create_support_ticket', {
      'p_category': category,
      'p_subject': subject.trim(),
      'p_message': message.trim(),
      'p_booking_id': bookingId,
    });
    return (id: r['id'] as String, reference: r['reference'] as String);
  }

  Future<List<SupportTicket>> mySupportTickets() async =>
      ((await _rpc<List<dynamic>?>('list_my_support_tickets')) ?? const []).map(SupportTicket.fromJson).toList();

  Future<SupportTicketDetail> supportTicket(String id) async =>
      SupportTicketDetail.fromJson(await _rpc<Object?>('get_my_support_ticket', {'p_id': id}));

  Future<void> replySupportTicket(String id, String message) =>
      _rpc<void>('reply_my_support_ticket', {'p_id': id, 'p_message': message.trim()});

  Future<void> closeSupportTicket(String id) => _rpc<void>('close_my_support_ticket', {'p_id': id});

  Future<String> reportStation(String stationId, String kind, String message) async {
    final r = await _rpc<Map<String, dynamic>>('submit_customer_report', {'p_kind': kind, 'p_message': message, 'p_station_id': stationId});
    return r['reference'] as String;
  }

  // -------------------------------------------------------------------------
  // Phone verification (creates or links the customer account)
  // -------------------------------------------------------------------------

  /// Sends a sign-in code. With OTP_PROVIDER=whatsapp it goes by WhatsApp
  /// (or SMS when WhatsApp fails); otherwise by SMS through Firebase or Supabase.
  /// [whatsappOptIn]: the customer ticked "Send OTP and booking updates on
  /// WhatsApp", so the code goes by WhatsApp first (otherwise SMS).
  Future<OtpSent> sendOtp(String phone, {bool whatsappOptIn = false}) {
    if (whatsappOtp) {
      return guard(
          () async => OtpSent.fromJson(
              await _invoke('phone-otp', {'action': 'send', 'phone': phone, 'whatsapp_opt_in': whatsappOptIn})),
          log: log,
          what: 'send OTP (WhatsApp)');
    }
    final fb = firebasePhone;
    if (fb != null) {
      return guard(() async {
        await fb.send(phone);
        return OtpSent.sms;
      }, log: log, what: 'send OTP (Firebase)');
    }
    return guard(() async {
      await client.auth.signInWithOtp(phone: phone, shouldCreateUser: true);
      return OtpSent.sms;
    }, log: log, what: 'send OTP');
  }

  /// Email sign-in (OTP_CHANNELS=email): emails a 6-digit code.
  Future<void> sendEmailSignInCode(String email) =>
      guard(() => _invoke('email-otp', {'action': 'send', 'email': email.trim()}), log: log, what: 'send email sign-in code');

  /// Checks the email code and signs in. The mobile is stored on the login,
  /// unconfirmed. Returns the phone status: saved, kept, in_use or none.
  /// The customer app is for customer accounts only (my_app_access). An
  /// admin or business login is refused by the sign-in functions before any
  /// code; this check also covers the plain Supabase SMS path and sessions
  /// from before the rule.
  Future<bool> hasCustomerAccess() async => await _rpc<bool?>('my_app_access', {'p_app': 'retail'}) == true;

  static const notCustomer = AppFailure(FailureKind.unauthenticated, 'not_customer_account', 'No customer account found. Please check and try again.');

  /// After a sign-in: keeps the session only for a customer account.
  Future<void> _requireCustomer() async {
    if (!signedIn) return;
    bool ok;
    try {
      ok = await hasCustomerAccess();
    } catch (e) {
      log.warning('could not check app access', e);
      ok = false;
    }
    if (!ok) {
      await client.auth.signOut();
      throw notCustomer;
    }
  }

  Future<String> verifyEmailSignInCode(String email, String code, {String? phone, String? name}) async {
    final status = await _verifyEmailSignInCode(email, code, phone: phone, name: name);
    await _requireCustomer();
    return status;
  }

  Future<String> _verifyEmailSignInCode(String email, String code, {String? phone, String? name}) => guard(() async {
        final r = await _invoke('email-otp', {
          'action': 'verify',
          'email': email.trim(),
          'code': code.trim(),
          if (phone != null && phone.isNotEmpty) 'phone': phone,
          if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
        });
        final refresh = r['refresh_token'] as String?;
        if (refresh == null) throw const AppFailure(FailureKind.server, 'sign_in_unavailable', 'Please try again.');
        await client.auth.setSession(refresh);
        return r['phone_status'] as String? ?? 'none';
      }, log: log, what: 'verify email sign-in code');

  /// Email sign-in: stores a (new) mobile on the login, unconfirmed.
  Future<void> setUnverifiedPhone(String phone) => guard(() async {
        await _invoke('email-otp', {'action': 'set_phone', 'phone': phone});
        await client.auth.refreshSession();
      }, log: log, what: 'set unverified phone');

  /// "Send by SMS instead": the same code again by SMS (OTP_PROVIDER=whatsapp only).
  Future<OtpSent> resendOtpBySms(String phone) => guard(
      () async => OtpSent.fromJson(await _invoke('phone-otp', {'action': 'resend_sms', 'phone': phone})),
      log: log,
      what: 'resend OTP by SMS');

  Future<void> verifyOtp(String phone, String code) async {
    await _verifyOtp(phone, code);
    await _requireCustomer();
  }

  Future<void> _verifyOtp(String phone, String code) {
    if (whatsappOtp) {
      return guard(() async {
        final r = await _invoke('phone-otp', {'action': 'verify', 'phone': phone, 'code': code.trim()});
        final refresh = r['refresh_token'] as String?;
        if (refresh == null) throw const AppFailure(FailureKind.server, 'sign_in_unavailable', 'Please try again.');
        await client.auth.setSession(refresh);
      }, log: log, what: 'verify OTP (WhatsApp)');
    }
    final fb = firebasePhone;
    if (fb == null) {
      return guard(() => client.auth.verifyOTP(phone: phone, token: code.trim(), type: OtpType.sms), log: log, what: 'verify OTP');
    }
    // Firebase checks the code; the server turns its token into our session.
    return guard(() async {
      final token = await fb.verify(phone, code);
      final r = await _invoke('firebase-phone-auth', {'action': 'sign_in', 'firebase_token': token});
      final refresh = r['refresh_token'] as String?;
      if (refresh == null) throw const AppFailure(FailureKind.server, 'sms_send_failed', 'Please try again.');
      await client.auth.setSession(refresh);
    }, log: log, what: 'verify OTP (Firebase)');
  }

  /// Local development only: the last code the dev SMS hook received for
  /// this number (supabase/dev/dev_otp.sql). Null when the hook isn't set up,
  /// which is always the case on a hosted project.
  Future<String?> devOtpCode(String phone) async {
    try {
      return await _rpc<String?>('dev_otp_code', {'p_phone': phone});
    } catch (_) {
      return null;
    }
  }

  /// Local development only: records a simulated payment outcome for a
  /// held booking through the same server path as a real payment
  /// (supabase/dev/dev_payments.sql). Does not exist on a hosted project.
  Future<void> devMockPayment(String bookingId, {required bool success}) =>
      _rpc<dynamic>('dev_mock_payment', {'p_booking_id': bookingId, 'p_outcome': success ? 'success' : 'failure'});

  /// Starts a mobile-number change; confirm with [confirmPhoneChange].
  Future<void> changePhone(String phone) {
    // Codes by WhatsApp/MSG91: verify and link to this login (phone-otp).
    if (whatsappOtp) return guard(() => _invoke('phone-otp', {'action': 'link_send', 'phone': phone}), log: log, what: 'send link code');
    final fb = firebasePhone;
    if (fb != null) return guard(() => fb.send(phone));
    return guard(() => client.auth.updateUser(UserAttributes(phone: phone)));
  }

  Future<void> confirmPhoneChange(String phone, String code) {
    if (whatsappOtp) {
      return guard(() async {
        await _invoke('phone-otp', {'action': 'link_verify', 'phone': phone, 'code': code.trim()});
        await client.auth.refreshSession();
      }, log: log, what: 'verify link code');
    }
    final fb = firebasePhone;
    if (fb == null) return guard(() => client.auth.verifyOTP(phone: phone, token: code.trim(), type: OtpType.phoneChange));
    return guard(() async {
      final token = await fb.verify(phone, code);
      await _invoke('firebase-phone-auth', {'action': 'change_phone', 'firebase_token': token});
      await client.auth.refreshSession();
    });
  }

  Future<void> signOut() => guard(() => client.auth.signOut());

  /// Turns WhatsApp messages (sign-in codes, booking updates) on or off.
  Future<void> setWhatsAppOptIn(bool enabled) => _rpc<dynamic>('set_whatsapp_opt_in', {'p_enabled': enabled});

  // -------------------------------------------------------------------------
  // Profile and consents
  // -------------------------------------------------------------------------

  Future<CustomerProfile?> profile() => maybeRow(
        client.from('profiles').select('id, full_name, phone, email, receipt_email, notification_prefs, locale, whatsapp_opt_in, email_verified_at').eq('id', uid).maybeSingle(),
        CustomerProfile.fromJson,
      );

  Future<void> updateProfile({String? fullName, String? receiptEmail, bool clearReceiptEmail = false, Map<String, bool>? prefs, String? locale}) {
    final patch = <String, dynamic>{
      if (fullName != null) 'full_name': fullName.trim(),
      if (receiptEmail != null) 'receipt_email': receiptEmail.trim().toLowerCase(),
      if (clearReceiptEmail) 'receipt_email': null,
      'notification_prefs': ?prefs,
      'locale': ?locale,
    };
    if (patch.isEmpty) return Future.value();
    return guard(() async => client.from('profiles').update(patch).eq('id', uid));
  }

  /// Whether this customer already accepted [version] of the booking terms,
  /// so a signed-in customer is not asked again on every booking.
  Future<bool> hasAcceptedTerms(String version) => guard(() async {
        final rows = await client
            .from('customer_consents')
            .select('id')
            .eq('user_id', uid)
            .eq('kind', 'booking_terms')
            .eq('version', version)
            .eq('granted', true)
            .limit(1);
        return rows.isNotEmpty;
      });

  Future<void> recordConsents({required String version, required bool terms, required bool marketing}) => guard(() async {
        await client.from('customer_consents').insert([
          if (terms) {'kind': 'booking_terms', 'version': version, 'granted': true},
          if (terms) {'kind': 'privacy_notice', 'version': version, 'granted': true},
          {'kind': 'marketing', 'version': version, 'granted': marketing},
        ]);
      });

  // -------------------------------------------------------------------------
  // Booking and payment
  // -------------------------------------------------------------------------

  /// Reserves the slot for the payment window. Retrying with the same
  /// [idempotencyKey] returns the same booking instead of a second one.
  /// The server assigns a free compatible point at the station.
  Future<CustomerBooking> createHold({
    required String stationId,
    required DateTime start,
    required DateTime end,
    required String idempotencyKey,
    String? connector,
    String? vehicleLabel,
  }) async {
    final hold = await _rpc<Map<String, dynamic>>('create_station_booking_hold', {
      'p_station_id': stationId,
      'p_start_at': start.toUtc().toIso8601String(),
      'p_end_at': end.toUtc().toIso8601String(),
      'p_idempotency_key': idempotencyKey,
      'p_connector_type': connector,
      'p_vehicle_label': vehicleLabel,
    });
    return booking(hold['id'] as String);
  }

  /// Walk-in charging: a booking that starts now, for [minutes], on a
  /// free point with [connector]. [chargeBy] ('percent', 'units' or
  /// 'amount') and [chargeValue] record what the customer asked for; for a
  /// percentage, [chargeKwh] is the units worked out for their car. When the
  /// charger has a price the server makes the bill from them, paid with the
  /// booking fee before charging starts.
  Future<CustomerBooking> createWalkInHold({
    required String stationId,
    required int minutes,
    required String idempotencyKey,
    required String chargeBy,
    double? chargeValue,
    double? chargeKwh,
    String? connector,
    String? vehicleLabel,
  }) async {
    final hold = await _rpc<Map<String, dynamic>>('create_walk_in_hold', {
      'p_station_id': stationId,
      'p_minutes': minutes,
      'p_idempotency_key': idempotencyKey,
      'p_connector_type': connector,
      'p_vehicle_label': vehicleLabel,
      'p_charge_type': chargeBy,
      'p_charge_value': chargeValue,
      'p_charge_kwh': chargeKwh,
    });
    return booking(hold['id'] as String);
  }

  Future<OrderInfo> createOrder(String bookingId) async => OrderInfo.fromJson(await _invoke('payments-create-order', {'booking_id': bookingId}));

  /// Returns the server's verdict: confirmed, revived, duplicate, slot_lost,
  /// refund_initiated, failed_recorded...
  Future<String> verifyPayment({required String orderId, required String paymentId, required String signature}) async {
    final r = await _invoke('payments-verify', {'razorpay_order_id': orderId, 'razorpay_payment_id': paymentId, 'razorpay_signature': signature});
    return r['result']?.toString() ?? 'unknown';
  }

  // ---------------------------------------------------------------------------
  // Food pre-orders
  // ---------------------------------------------------------------------------

  /// Restaurants within 1 km of the booking's station, and food already ordered for it.
  Future<FoodForBooking> foodForBooking(String bookingId) async =>
      FoodForBooking.fromJson(await _rpc<Object?>('food_restaurants_for_booking', {'p_booking_id': bookingId}));

  /// What a scanned ChargeKaro place QR opens (restaurant, station or charger).
  Future<PlaceQrTarget> resolvePlaceQr(String code) async =>
      PlaceQrTarget.fromJson(await _rpc<Object?>('resolve_place_qr', {'p_code': code}));

  /// A restaurant's menu opened from its QR, with the bookings that can order there.
  Future<ScannedRestaurantMenu> restaurantMenu(String restaurantId) async =>
      ScannedRestaurantMenu.fromJson(await _rpc<Object?>('food_menu_for_restaurant', {'p_restaurant_id': restaurantId}));

  /// A restaurant's menu for a booking, or for ordering at the restaurant
  /// itself when [bookingId] is a [FoodHere] id (dine-in / takeaway).
  Future<FoodMenu> foodMenu(String bookingId, String restaurantId) async => FoodHere.isHere(bookingId)
      ? FoodMenu.here(await restaurantMenu(restaurantId), bookingId)
      : FoodMenu.fromJson(await _rpc<Object?>('food_menu_for_booking', {'p_booking_id': bookingId, 'p_restaurant_id': restaurantId}));

  /// Prices the cart on the server and keeps it for 15 minutes.
  Future<FoodCheckout> createFoodCheckout(FoodCart cart) async {
    final items = [for (final l in cart.lines.values) {'menu_item_id': l.item.id, 'quantity': l.quantity}];
    final note = cart.note.trim().isEmpty ? null : cart.note.trim();
    if (FoodHere.isHere(cart.bookingId)) {
      return FoodCheckout.fromJson(await _rpc<Object?>('create_dine_in_food_checkout', {
        'p_restaurant_id': cart.restaurantId,
        'p_items': items,
        'p_table': FoodHere.tableOf(cart.bookingId),
        'p_note': note,
      }));
    }
    return FoodCheckout.fromJson(await _rpc<Object?>('create_food_checkout', {
      'p_booking_id': cart.bookingId,
      'p_restaurant_id': cart.restaurantId,
      'p_items': items,
      'p_note': note,
    }));
  }

  Future<FoodCheckout> foodCheckout(String checkoutId) async =>
      FoodCheckout.fromJson(await _rpc<Object?>('get_food_checkout', {'p_checkout_id': checkoutId}));

  Future<FoodPayOrder> createFoodPayment(String checkoutId) async =>
      FoodPayOrder.fromJson(await _invoke('food-payments', {'action': 'create', 'checkout_id': checkoutId}));

  /// Returns the server's verdict: placed, refund_initiated, duplicate, failed_recorded, pending.
  Future<String> verifyFoodPayment({required String orderId, required String paymentId, required String signature}) async {
    final r = await _invoke('food-payments', {
      'action': 'verify',
      'razorpay_order_id': orderId,
      'razorpay_payment_id': paymentId,
      'razorpay_signature': signature,
    });
    return r['result']?.toString() ?? 'unknown';
  }

  /// Development only (no Razorpay keys): see supabase/dev/dev_payments.sql.
  Future<void> devMockFoodPayment(String checkoutId, {required bool success}) =>
      _rpc<dynamic>('dev_mock_food_payment', {'p_checkout_id': checkoutId, 'p_outcome': success ? 'success' : 'failure'});

  Future<List<CustomerFoodOrder>> myFoodOrders({String? bookingId}) async =>
      ((await _rpc<List<dynamic>?>('get_my_food_orders', {'p_booking_id': bookingId, 'p_limit': 100})) ?? const [])
          .map(CustomerFoodOrder.fromJson)
          .toList();

  Future<CustomerFoodOrder> myFoodOrder(String id) async =>
      CustomerFoodOrder.fromJson(await _rpc<Object?>('get_my_food_order', {'p_order_id': id}));

  /// Public URL of a dish or shop photo.
  String foodPhotoUrl(String path) => client.storage.from('restaurant-media').getPublicUrl(path);

  Future<List<CustomerBooking>> myBookings() async {
    final list = await _rpc<List<dynamic>?>('get_my_bookings', {'p_limit': 200});
    return (list ?? const []).map(CustomerBooking.fromJson).toList();
  }

  /// Moves a confirmed booking to a new time at the same station (once).
  Future<CustomerBooking> reschedule(String id, DateTime start, DateTime end, {String? connector}) async =>
      CustomerBooking.fromJson(await _rpc<Object?>('reschedule_booking', {
        'p_booking_id': id,
        'p_start_at': start.toUtc().toIso8601String(),
        'p_end_at': end.toUtc().toIso8601String(),
        'p_connector_type': connector,
      }));

  Future<CustomerBooking> setDriver(String bookingId, {String? name, String? phone}) async =>
      CustomerBooking.fromJson(await _rpc<Object?>('set_booking_driver', {'p_booking_id': bookingId, 'p_name': name, 'p_phone': phone}));

  Future<WaitlistEntry> joinWaitlist(String stationId, DateTime from, DateTime to, int minutes, {String? connector}) async =>
      WaitlistEntry.fromJson(Json.of(await _rpc<Object?>('join_waitlist', {
        'p_station_id': stationId,
        'p_window_start': from.toUtc().toIso8601String(),
        'p_window_end': to.toUtc().toIso8601String(),
        'p_minutes': minutes,
        'p_connector_type': connector,
      })));

  Future<void> leaveWaitlist(String id) => _rpc<Object?>('leave_waitlist', {'p_id': id});

  Future<List<WaitlistEntry>> myWaitlist() async =>
      ((await _rpc<List<dynamic>?>('get_my_waitlist')) ?? const []).map((e) => WaitlistEntry.fromJson(Json.of(e))).toList();

  Future<void> submitReview(String bookingId, int rating, String? comment) =>
      _rpc<Object?>('submit_station_review', {'p_booking_id': bookingId, 'p_rating': rating, 'p_comment': comment});

  Future<StationReviews> stationReviews(String stationId) async =>
      StationReviews.fromJson(await _rpc<Object?>('get_station_reviews', {'p_station_id': stationId, 'p_limit': 10}));

  Future<CustomerBooking> booking(String id) async => CustomerBooking.fromJson(await _rpc<Object?>('get_my_booking', {'p_booking_id': id}));

  Future<CustomerBooking> bookingByReference(String reference) async =>
      CustomerBooking.fromJson(await _rpc<Object?>('get_my_booking', {'p_booking_id': null, 'p_reference': reference}));

  /// Issues a fresh QR for the booking, revoking any earlier one.
  Future<BookingQr> issueBookingQr(String id) async =>
      BookingQr.fromJson(id, await _rpc<Map<String, dynamic>>('get_my_booking_qr', {'p_booking_id': id}));

  Future<CancellationPreview> previewCancellation(String id) async =>
      CancellationPreview.fromJson(await _rpc<Object?>('preview_cancellation', {'p_booking_id': id}));

  Future<void> cancel(String id) => _rpc<Object?>('cancel_booking', {'p_booking_id': id, 'p_reason': null});

  /// False when nothing was queued because the email is not verified yet.
  Future<bool> resendEmail(String id, {String? email}) async {
    final r = await _rpc<Object?>('resend_booking_email', {'p_booking_id': id, 'p_email': email});
    return !(r is Map && r['queued'] == false);
  }

  /// Emails a 6-digit code to the contact email. True when it is already verified.
  Future<bool> sendEmailCode() async => (await _invoke('email-verify', {'action': 'send'}))['verified'] == true;

  Future<void> confirmEmailCode(String code) => _invoke('email-verify', {'action': 'confirm', 'code': code.trim()});

  Future<String> reportBookingIssue(String bookingId, String kind, String? message) async {
    final r = await _rpc<Map<String, dynamic>>('submit_customer_report', {'p_kind': kind, 'p_message': message, 'p_booking_id': bookingId});
    return r['reference'] as String;
  }

  Future<DeletionCheck> deletionCheck() async => DeletionCheck.fromJson(await _rpc<Object?>('get_account_deletion_check'));

  Future<void> requestDeletion(String? reason) => _rpc<Object?>('request_account_deletion', {'p_reason': reason});

  // -------------------------------------------------------------------------

  /// Calls an Edge Function and maps its `{error, message}` body to AppFailure.
  Future<Map<String, dynamic>> _invoke(String fn, Map<String, dynamic> body) => logged('function $fn', () async {
        try {
          final res = await client.functions.invoke(fn, body: body).timeout(timeout);
          final data = res.data;
          return data is Map<String, dynamic> ? data : <String, dynamic>{};
        } on FunctionException catch (e) {
          final details = e.details;
          final code = details is Map ? details['error']?.toString() ?? 'function_error' : 'function_error';
          final message = details is Map ? details['message']?.toString() : null;
          throw AppFailure(
            _kindFor(e.status),
            code,
            AppFailure.messages[code] ?? message ?? 'The request could not be completed.',
            detail: 'HTTP ${e.status}${message == null ? '' : ': $message'}',
          );
        } on TimeoutException {
          throw const AppFailure(FailureKind.network, 'timeout', 'This is taking too long. Check your connection and try again.');
        }
      }, params: body);

  static FailureKind _kindFor(int status) => switch (status) {
        401 => FailureKind.unauthenticated,
        403 => FailureKind.forbidden,
        404 => FailureKind.notFound,
        409 => FailureKind.conflict,
        422 => FailureKind.validation,
        0 => FailureKind.network,
        _ => FailureKind.server,
      };
}
