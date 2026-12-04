import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Small on-device state: recent stations, the last search, the unfinished
/// booking and UI preferences. Nothing here is authoritative; bookings and
/// payments always come from the server.
class LocalStore {
  LocalStore(this._prefs);

  final KeyValueStore _prefs;

  static Future<LocalStore> open() async => LocalStore(_PrefsStore(await SharedPreferencesWithCache.create(
        cacheOptions: const SharedPreferencesWithCacheOptions(),
      )));

  /// In-memory store for tests and when device storage is unavailable
  /// (for example private browsing). Nothing survives a restart.
  static Future<LocalStore> memory() async => LocalStore(MemoryStore());

  static const _recent = 'recent_stations_v1';
  static const _search = 'last_search_v1';
  static const _draft = 'booking_draft_v1';
  static const _locale = 'locale_v1';
  static const _otp = 'otp_attempts_v1';
  static const _places = 'recent_places_v1';
  static const _qrs = 'booking_qrs_v2';
  static const _favourites = 'favourite_stations_v1';
  static const _vehicle = 'vehicle_profile_v1';
  static const _connector = 'my_connector_v1';
  static const _reminders = 'booking_reminders_v1';
  static const _whatsappCard = 'whatsapp_card_dismissed_v1';
  static const _emailPrompt = 'email_verify_prompt_v1';
  static const _whatsappKnown = 'whatsapp_opted_numbers_v1';
  static const _connectorAsked = 'connector_asked_v1';
  static const _locationExplained = 'location_explained_v1';
  static const _verifyPrompt = 'account_verify_prompt_v1';
  static const _estimates = 'charge_estimates_v1';
  static const _welcome = 'welcome_seen_v1';
  static const _advance = 'advance_booking_v1';
  static const _lastRoute = 'last_route_v1';

  /// Numbers known to have opted in to WhatsApp, as SHA-256 hashes (never the
  /// number itself). A preference, so it is kept on sign-out: the checkbox
  /// is not asked again for that number.
  static String _phoneHash(String phone) => sha256.convert(utf8.encode('ck-wa:$phone')).toString();

  bool knownWhatsAppOptIn(String? phone) {
    if (phone == null || phone.isEmpty) return false;
    return (_prefs.getString(_whatsappKnown) ?? '').split(',').contains(_phoneHash(phone));
  }

  Future<void> rememberWhatsAppOptIn(String phone, bool on) async {
    final hashes = (_prefs.getString(_whatsappKnown) ?? '').split(',').where((h) => h.isNotEmpty).toList();
    final h = _phoneHash(phone);
    if (on == hashes.contains(h)) return;
    if (on) {
      hashes.add(h);
    } else {
      hashes.remove(h);
    }
    await _prefs.setString(_whatsappKnown, hashes.skip(hashes.length > 10 ? hashes.length - 10 : 0).join(','));
  }

  /// "Which charger do you need?" was answered (or closed) once.
  bool connectorAsked() => _prefs.getString(_connectorAsked) != null;

  /// The answer: a connector wire value, or 'any'.
  String? connectorChoice() => _prefs.getString(_connectorAsked);
  Future<void> setConnectorChoice(String? wire) => _prefs.setString(_connectorAsked, wire ?? 'any');

  /// The "why we ask for location" note was shown.
  /// The first-launch Sign in / Sign up screen was answered (signed in or
  /// skipped). A device preference, so it is kept on sign-out.
  bool welcomeSeen() => _prefs.getString(_welcome) == 'yes';
  Future<void> setWelcomeSeen() => _prefs.setString(_welcome, 'yes');

  /// Explore's Advance switch: on = book a time ahead, off = walk-in
  /// (charge now). A device preference, kept on sign-out. Off by default.
  bool advanceBooking() => _prefs.getString(_advance) == 'on';
  Future<void> setAdvanceBooking(bool on) => _prefs.setString(_advance, on ? 'on' : 'off');

  /// The screen the app was last on, for reopening it after Android closes
  /// the app in the background (see RouteMemory).
  String? lastRoute() => _prefs.getString(_lastRoute);
  Future<void> saveLastRoute(String? value) => value == null ? _prefs.remove(_lastRoute) : _prefs.setString(_lastRoute, value);

  bool locationExplained() => _prefs.getString(_locationExplained) == 'yes';
  Future<void> setLocationExplained() => _prefs.setString(_locationExplained, 'yes');

  /// The "Verify your email" sheet was shown for this user and address.
  bool emailPromptShown(String key) => (_prefs.getString(_emailPrompt) ?? '').split('\n').contains(key);
  Future<void> markEmailPromptShown(String key) async {
    final keys = (_prefs.getString(_emailPrompt) ?? '').split('\n').where((k) => k.isNotEmpty).toList();
    if (!keys.contains(key)) keys.add(key);
    await _prefs.setString(_emailPrompt, keys.skip(keys.length > 20 ? keys.length - 20 : 0).join('\n'));
  }

  /// After-payment "Secure your account" prompt: bookings it was shown for
  /// (at most once each) and how often it was put off with "Later".
  bool verifyPromptShownFor(String bookingId) => (_prefs.getString(_verifyPrompt) ?? '').split('\n').skip(1).contains(bookingId);
  int verifyPromptDismissals() => int.tryParse((_prefs.getString(_verifyPrompt) ?? '').split('\n').first) ?? 0;
  Future<void> markVerifyPromptShown(String bookingId, {bool dismissed = false}) async {
    final lines = (_prefs.getString(_verifyPrompt) ?? '0').split('\n');
    final count = (int.tryParse(lines.first) ?? 0) + (dismissed ? 1 : 0);
    final ids = lines.skip(1).where((x) => x.isNotEmpty && x != bookingId).toList()..add(bookingId);
    await _prefs.setString(_verifyPrompt, ['$count', ...ids.skip(ids.length > 20 ? ids.length - 20 : 0)].join('\n'));
  }

  /// The "Get updates on WhatsApp" card on Explore was closed.
  bool whatsappCardDismissed() => _prefs.getString(_whatsappCard) == 'yes';
  Future<void> dismissWhatsappCard() => _prefs.setString(_whatsappCard, 'yes');

  bool remindersEnabled() => _prefs.getString(_reminders) != 'off';
  Future<void> setRemindersEnabled(bool on) => _prefs.setString(_reminders, on ? 'on' : 'off');

  VehicleProfile? vehicle() {
    final raw = _prefs.getString(_vehicle);
    if (raw == null) return null;
    try {
      return VehicleProfile.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  /// The connector the customer's car uses (wire value), if remembered.
  String? myConnector() => _prefs.getString(_connector);
  Future<void> setMyConnector(String? wire) => wire == null ? _prefs.remove(_connector) : _prefs.setString(_connector, wire);

  Future<void> setVehicle(VehicleProfile? v) => v == null ? _prefs.remove(_vehicle) : _prefs.setString(_vehicle, jsonEncode(v.toJson()));
  static const _theme = 'theme_mode_v1';
  static const _textScale = 'text_scale_v1';

  /// Stations the customer starred, newest first, for one-tap rebooking.
  List<RecentStation> favouriteStations() {
    final raw = _prefs.getString(_favourites);
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List).map((e) => RecentStation.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> setFavouriteStations(List<RecentStation> list) =>
      _prefs.setString(_favourites, jsonEncode(list.take(30).map((r) => r.toJson()).toList()));

  /// 'system', 'light' or 'dark'; light until the customer picks.
  String themeMode() => _prefs.getString(_theme) ?? 'light';
  Future<void> setThemeMode(String mode) => _prefs.setString(_theme, mode);

  /// Text size multiplier on top of the phone's own setting (1.0, 1.15, 1.3).
  double textScale() => double.tryParse(_prefs.getString(_textScale) ?? '') ?? 1.0;
  Future<void> setTextScale(double v) => _prefs.setString(_textScale, '$v');

  /// The last QR issued to this device for each booking, so opening the
  /// booking again shows the same code instead of revoking it. Cleared on
  /// sign-out.
  BookingQr? bookingQr(String bookingId) {
    final raw = _prefs.getString(_qrs);
    if (raw == null) return null;
    try {
      final entry = (jsonDecode(raw) as Map<String, dynamic>)[bookingId];
      return entry == null ? null : BookingQr.fromJson(bookingId, entry);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveBookingQr(BookingQr qr) async {
    final now = DateTime.now();
    Map<String, dynamic> all;
    try {
      all = jsonDecode(_prefs.getString(_qrs) ?? '{}') as Map<String, dynamic>;
    } catch (_) {
      all = {};
    }
    all.removeWhere((id, v) => BookingQr.fromJson(id, v).expiredAt(now));
    all[qr.bookingId] = qr.toJson();
    await _prefs.setString(_qrs, jsonEncode(all));
  }

  Future<void> clearBookingQrs() => _prefs.remove(_qrs);

  List<RecentStation> recentStations() {
    final raw = _prefs.getString(_recent);
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List).map((e) => RecentStation.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> addRecentStation(RecentStation s) async {
    final list = [s, ...recentStations().where((r) => r.id != s.id)].take(8).toList();
    await _prefs.setString(_recent, jsonEncode(list.map((r) => r.toJson()).toList()));
  }

  Future<void> clearRecent() => _prefs.remove(_recent);

  /// Places the customer picked in a place search, newest first, so they
  /// can be suggested again without waiting for the network.
  List<AreaMatch> recentPlaces() {
    final raw = _prefs.getString(_places);
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List).map((e) => AreaMatch.fromJson(Json.of(e))).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> addRecentPlace(AreaMatch m) async {
    bool same(AreaMatch x) => x.label == m.label && (x.latitude - m.latitude).abs() < 0.001 && (x.longitude - m.longitude).abs() < 0.001;
    final list = [m, ...recentPlaces().where((x) => !same(x))].take(8).toList();
    await _prefs.setString(_places, jsonEncode(list.map((x) => x.toJson()).toList()));
  }

  SavedSearch? lastSearch() {
    final raw = _prefs.getString(_search);
    if (raw == null) return null;
    try {
      return SavedSearch.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSearch(SavedSearch s) => _prefs.setString(_search, jsonEncode(s.toJson()));

  Map<String, dynamic>? draft() {
    final raw = _prefs.getString(_draft);
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveDraft(Map<String, dynamic>? json) => json == null ? _prefs.remove(_draft) : _prefs.setString(_draft, jsonEncode(json));

  String? locale() => _prefs.getString(_locale);
  Future<void> setLocale(String code) => _prefs.setString(_locale, code);

  /// OTP request timestamps per phone, to pace resends on this device. The
  /// auth server enforces the real limits.
  List<DateTime> otpRequests(String phone) {
    final raw = _prefs.getString(_otp);
    if (raw == null) return const [];
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return ((map[phone] as List?) ?? const []).map((e) => DateTime.parse(e as String)).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> recordOtpRequest(String phone, DateTime at) async {
    final map = _recentOtpRequests(at);
    final recent = [...otpRequests(phone).where((t) => at.difference(t) < const Duration(hours: 1)), at];
    map[phone] = recent.map((t) => t.toIso8601String()).toList();
    await _prefs.setString(_otp, jsonEncode(map));
  }

  /// Send times from the last hour only; numbers with none are dropped, so
  /// old phone numbers do not stay on the device.
  Map<String, dynamic> _recentOtpRequests(DateTime now) {
    final out = <String, dynamic>{};
    try {
      final map = jsonDecode(_prefs.getString(_otp) ?? '{}') as Map<String, dynamic>;
      for (final e in map.entries) {
        final times = ((e.value as List?) ?? const [])
            .map((v) => DateTime.tryParse(v as String))
            .whereType<DateTime>()
            .where((t) => now.difference(t) < const Duration(hours: 1))
            .map((t) => t.toIso8601String())
            .toList();
        if (times.isNotEmpty) out[e.key] = times;
      }
    } catch (_) {
      // Unreadable: start again.
    }
    return out;
  }

  Future<void> pruneOtpRequests([DateTime? now]) async {
    final map = _recentOtpRequests(now ?? DateTime.now());
    if (map.isEmpty) {
      await _prefs.remove(_otp);
    } else {
      await _prefs.setString(_otp, jsonEncode(map));
    }
  }

  Map<String, dynamic> _chargeEstimates() {
    final raw = _prefs.getString(_estimates);
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map).cast<String, dynamic>();
    } catch (_) {
      return {};
    }
  }

  /// The charging cost estimated when booking [bookingId], if any.
  ChargeCostEstimate? chargeEstimate(String bookingId) {
    final e = _chargeEstimates()[bookingId];
    if (e is! Map) return null;
    try {
      return ChargeCostEstimate.fromJson(e.cast<String, dynamic>());
    } catch (_) {
      return null;
    }
  }

  /// Keeps the estimate for the 20 most recent bookings.
  Future<void> saveChargeEstimate(String bookingId, ChargeCostEstimate e) async {
    final map = _chargeEstimates()
      ..remove(bookingId)
      ..[bookingId] = {...e.toJson(), 'at': DateTime.now().toIso8601String()};
    while (map.length > 20) {
      map.remove(map.keys.first);
    }
    await _prefs.setString(_estimates, jsonEncode(map));
  }

  /// On sign-out: the booking QR codes, the unfinished booking (name, phone,
  /// email), charging estimates and old code send times go; app settings,
  /// recent stations and the saved vehicle stay.
  Future<void> clearOnSignOut() async {
    await clearBookingQrs();
    await saveDraft(null);
    await saveLastRoute(null);
    await _prefs.remove(_estimates);
    await pruneOtpRequests();
  }
}

@immutable
class RecentStation {
  const RecentStation({required this.id, required this.name, required this.subtitle, required this.viewedAt});
  factory RecentStation.fromJson(Map<String, dynamic> j) =>
      RecentStation(id: j['id'] as String, name: j['name'] as String, subtitle: j['subtitle'] as String? ?? '', viewedAt: DateTime.parse(j['at'] as String));
  final String id;
  final String name;
  final String subtitle;
  final DateTime viewedAt;
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'subtitle': subtitle, 'at': viewedAt.toIso8601String()};
}

/// The last search: a centre (nearby search) or, when [to] is set, a trip
/// from [from] to [to].
@immutable
class SavedSearch {
  const SavedSearch({
    required this.label,
    required this.latitude,
    required this.longitude,
    required this.radiusKm,
    required this.fromDevice,
    this.from,
    this.to,
    this.corridorKm,
  });
  factory SavedSearch.fromJson(Map<String, dynamic> j) => SavedSearch(
        label: j['label'] as String,
        latitude: (j['lat'] as num).toDouble(),
        longitude: (j['lng'] as num).toDouble(),
        radiusKm: (j['radius'] as num).toDouble(),
        fromDevice: j['device'] as bool? ?? false,
        from: j['from'] is Map ? TripPlace.fromJson((j['from'] as Map).cast<String, dynamic>()) : null,
        to: j['to'] is Map ? TripPlace.fromJson((j['to'] as Map).cast<String, dynamic>()) : null,
        corridorKm: (j['corridor'] as num?)?.toDouble(),
      );
  final String label;
  final double latitude;
  final double longitude;
  final double radiusKm;
  final bool fromDevice;
  final TripPlace? from;
  final TripPlace? to;
  final double? corridorKm;

  bool get isTrip => from != null && to != null;

  Map<String, dynamic> toJson() => {
        'label': label,
        'lat': latitude,
        'lng': longitude,
        'radius': radiusKm,
        'device': fromDevice,
        if (from != null) 'from': from!.toJson(),
        if (to != null) 'to': to!.toJson(),
        'corridor': ?corridorKm,
      };
}

/// The few storage operations LocalStore needs.
abstract interface class KeyValueStore {
  String? getString(String key);
  Future<void> setString(String key, String value);
  Future<void> remove(String key);
}

class _PrefsStore implements KeyValueStore {
  _PrefsStore(this._p);
  final SharedPreferencesWithCache _p;
  @override
  String? getString(String key) => _p.getString(key);
  @override
  Future<void> setString(String key, String value) => _p.setString(key, value);
  @override
  Future<void> remove(String key) => _p.remove(key);
}

class MemoryStore implements KeyValueStore {
  final _m = <String, String>{};
  @override
  String? getString(String key) => _m[key];
  @override
  Future<void> setString(String key, String value) async => _m[key] = value;
  @override
  Future<void> remove(String key) async => _m.remove(key);
}
