import 'dart:async';
import 'dart:typed_data';

import 'package:shared_models/shared_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../failure.dart';
import '../storage_paths.dart';
import 'base.dart';

/// Restaurants and food pre-orders (migration 20261128000400). Every rule
/// (who may do what, the profile score, status changes) lives in the
/// database; this class only calls the RPCs.
class RestaurantRepository extends Repository {
  RestaurantRepository(super.client);

  // ---- Business: restaurant profile ----------------------------------------

  Future<List<Restaurant>> myRestaurants(String businessId) async =>
      (await rpc<List<dynamic>>('list_my_restaurants', {'p_business_id': businessId})).map(Restaurant.fromJson).toList();

  /// With the menu.
  Future<Restaurant> restaurant(String restaurantId) async =>
      Restaurant.fromJson(await rpc<Object?>('get_restaurant', {'p_restaurant_id': restaurantId}));

  /// Creates when [restaurantId] is null (owner only), otherwise edits.
  Future<Restaurant> save({required String businessId, String? restaurantId, required Map<String, dynamic> data}) async =>
      Restaurant.fromJson(await rpc<Object?>(
          'save_restaurant', {'p_business_id': businessId, 'p_restaurant_id': restaurantId, 'p_data': data}));

  Future<Restaurant> setHours(String restaurantId, List<RestaurantHours> hours) async => Restaurant.fromJson(await rpc<Object?>(
      'set_restaurant_hours', {'p_restaurant_id': restaurantId, 'p_hours': hours.map((h) => h.toJson()).toList()}));

  /// Shop photos go to the public media bucket, everything else stays private.
  Future<Restaurant> uploadDocument({
    required String businessId,
    required String restaurantId,
    required String docType,
    required Uint8List bytes,
    required String fileName,
  }) =>
      guard(() async {
        final mime = StoragePaths.mimeFor(fileName);
        final isPhoto = docType == 'shop_photo' || docType == 'kitchen_photo';
        final allowed = isPhoto
            ? const ['image/jpeg', 'image/png', 'image/webp']
            : const ['application/pdf', 'image/jpeg', 'image/png', 'image/webp'];
        if (!allowed.contains(mime)) {
          throw AppFailure(FailureKind.validation, 'invalid_file_type',
              isPhoto ? 'Upload a JPG, PNG or WEBP photo.' : 'Upload a PDF, JPG, PNG or WEBP file.');
        }
        final bucket = docType == 'shop_photo' ? StoragePaths.restaurantMediaBucket : StoragePaths.restaurantDocumentsBucket;
        final limit = bucket == StoragePaths.restaurantMediaBucket ? 5 : 10;
        if (bytes.length > limit * 1024 * 1024) {
          throw AppFailure(FailureKind.validation, 'file_too_large', 'The file is larger than $limit MB.');
        }
        final path = StoragePaths.restaurantFile(businessId: businessId, restaurantId: restaurantId, fileName: fileName);
        await client.storage.from(bucket).uploadBinary(path, bytes, fileOptions: FileOptions(contentType: mime));
        return Restaurant.fromJson(await client.rpc<dynamic>('add_restaurant_document', params: {
          'p_restaurant_id': restaurantId,
          'p_doc_type': docType,
          'p_storage_path': path,
          'p_file_name': fileName,
        }));
      }, log: log, what: 'upload restaurant document');

  Future<Restaurant> removeDocument(String documentId) async =>
      Restaurant.fromJson(await rpc<Object?>('remove_restaurant_document', {'p_document_id': documentId}));

  /// A short-lived link to view a private document or photo.
  Future<String> documentUrl(RestaurantDocument doc, {Duration ttl = const Duration(minutes: 5)}) => guard(() async {
        if (doc.storageBucket == StoragePaths.restaurantMediaBucket) {
          return client.storage.from(doc.storageBucket).getPublicUrl(doc.storagePath);
        }
        return client.storage.from(doc.storageBucket).createSignedUrl(doc.storagePath, ttl.inSeconds);
      });

  /// Owner only. [data]: method 'bank' (account_holder, account_number, ifsc)
  /// or 'upi' (account_holder, upi_id).
  Future<Restaurant> savePayout(String restaurantId, Map<String, dynamic> data) async =>
      Restaurant.fromJson(await rpc<Object?>('save_restaurant_payout', {'p_restaurant_id': restaurantId, 'p_data': data}));

  /// Owner only: the unmasked details for the edit form (null when not set).
  Future<Map<String, dynamic>?> payoutDetails(String restaurantId) async {
    final r = await rpc<Object?>('get_restaurant_payout', {'p_restaurant_id': restaurantId});
    return r == null ? null : Json.of(r).map;
  }

  Future<Restaurant> setAccepting(String restaurantId, bool accepting) async => Restaurant.fromJson(
      await rpc<Object?>('set_restaurant_accepting', {'p_restaurant_id': restaurantId, 'p_accepting': accepting}));

  Future<Restaurant> deactivate(String restaurantId, {String? reason}) async =>
      Restaurant.fromJson(await rpc<Object?>('deactivate_restaurant', {'p_restaurant_id': restaurantId, 'p_reason': reason}));

  Future<void> setMemberRestaurants(String memberId, List<String> restaurantIds) =>
      rpc<void>('set_member_restaurants', {'p_member_id': memberId, 'p_restaurant_ids': restaurantIds});

  // ---- Business: menu --------------------------------------------------------

  Future<RestaurantMenu> saveCategory(String restaurantId, {String? categoryId, required String name, int sortOrder = 0}) async =>
      RestaurantMenu.fromJson(await rpc<Object?>('save_menu_category', {
        'p_restaurant_id': restaurantId,
        'p_category_id': categoryId,
        'p_name': name,
        'p_sort_order': sortOrder,
      }));

  Future<RestaurantMenu> deleteCategory(String categoryId) async =>
      RestaurantMenu.fromJson(await rpc<Object?>('delete_menu_category', {'p_category_id': categoryId}));

  /// [price] is before GST.
  Future<RestaurantMenu> saveItem(
    String restaurantId, {
    String? itemId,
    required String name,
    required Money price,
    required FoodItemType itemType,
    required int prepMinutes,
    String? categoryId,
    String? description,
    String? photoPath,
    bool? isAvailable,
  }) async =>
      RestaurantMenu.fromJson(await rpc<Object?>('save_menu_item', {
        'p_restaurant_id': restaurantId,
        'p_item_id': itemId,
        'p_data': {
          'name': name,
          'price_paise': price.paise,
          'item_type': itemType.wire,
          'prep_minutes': prepMinutes,
          'category_id': categoryId,
          'description': description,
          'photo_path': photoPath,
          'is_available': ?isAvailable,
        },
      }));

  Future<RestaurantMenu> archiveItem(String itemId) async =>
      RestaurantMenu.fromJson(await rpc<Object?>('archive_menu_item', {'p_item_id': itemId}));

  /// Out of stock / back in stock (owner or restaurant staff).
  Future<RestaurantMenu> setItemAvailable(String itemId, bool available) async =>
      RestaurantMenu.fromJson(await rpc<Object?>('set_menu_item_available', {'p_item_id': itemId, 'p_available': available}));

  /// Uploads a dish photo to the public media bucket and returns its path.
  Future<String> uploadItemPhoto({
    required String businessId,
    required String restaurantId,
    required Uint8List bytes,
    required String fileName,
  }) =>
      guard(() async {
        final mime = StoragePaths.mimeFor(fileName);
        if (!const ['image/jpeg', 'image/png', 'image/webp'].contains(mime)) {
          throw const AppFailure(FailureKind.validation, 'invalid_file_type', 'Upload a JPG, PNG or WEBP photo.');
        }
        if (bytes.length > 5 * 1024 * 1024) {
          throw const AppFailure(FailureKind.validation, 'file_too_large', 'The photo is larger than 5 MB.');
        }
        final path = StoragePaths.restaurantFile(businessId: businessId, restaurantId: restaurantId, fileName: fileName);
        await client.storage
            .from(StoragePaths.restaurantMediaBucket)
            .uploadBinary(path, bytes, fileOptions: FileOptions(contentType: mime));
        return path;
      }, log: log, what: 'upload dish photo');

  String mediaUrl(String path) => client.storage.from(StoragePaths.restaurantMediaBucket).getPublicUrl(path);

  // ---- Business: orders ------------------------------------------------------

  /// [scope]: 'today' (open + today's closed), 'open' or 'all'.
  Future<List<FoodOrder>> orders(String restaurantId, {String scope = 'today', int limit = 100}) async =>
      (await rpc<List<dynamic>>('list_restaurant_orders', {'p_restaurant_id': restaurantId, 'p_scope': scope, 'p_limit': limit}))
          .map(FoodOrder.fromJson)
          .toList();

  /// [action]: accept | reject (needs [reason]) | start | ready |
  /// picked_up (needs the customer's 4-digit [code]) | no_show.
  Future<FoodOrder> orderAction(String orderId, String action, {String? code, String? reason}) async =>
      FoodOrder.fromJson(await rpc<Object?>('food_order_action', {
        'p_order_id': orderId,
        'p_action': action,
        'p_code': code,
        'p_reason': reason,
      }));

  /// Emits when an order of [restaurantId] is created or changes. Listeners
  /// re-fetch through the RPC.
  Stream<void> orderChanges(String restaurantId) {
    late final RealtimeChannel channel;
    final controller = StreamController<void>.broadcast(onCancel: () => client.removeChannel(channel));
    channel = client
        .channel('food-orders-$restaurantId')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'food_orders',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'restaurant_id', value: restaurantId),
          callback: (_) => controller.add(null),
        )
        .subscribe();
    return controller.stream;
  }

  // ---- Admin -----------------------------------------------------------------

  Future<List<Restaurant>> adminRestaurants({RestaurantStatus? status, String? search}) async =>
      (await rpc<List<dynamic>>('admin_list_restaurants', {'p_status': status?.wire, 'p_search': search, 'p_limit': 500}))
          .map(Restaurant.fromJson)
          .toList();

  Future<Restaurant> adminRestaurant(String restaurantId) async =>
      Restaurant.fromJson(await rpc<Object?>('admin_get_restaurant', {'p_restaurant_id': restaurantId}));

  /// [action]: verify | reject | suspend | reactivate (reject and suspend need a reason).
  Future<Restaurant> adminSetStatus(String restaurantId, String action, {String? reason}) async => Restaurant.fromJson(
      await rpc<Object?>('admin_set_restaurant_status', {'p_restaurant_id': restaurantId, 'p_action': action, 'p_reason': reason}));

  /// 0 removes the discount.
  Future<Restaurant> adminSetDiscount(String restaurantId, double percent, {String? note, DateTime? validUntil}) async =>
      Restaurant.fromJson(await rpc<Object?>('admin_set_restaurant_discount', {
        'p_restaurant_id': restaurantId,
        'p_percent': percent,
        'p_note': note,
        'p_valid_until': validUntil == null
            ? null
            : '${validUntil.year.toString().padLeft(4, '0')}-${validUntil.month.toString().padLeft(2, '0')}-${validUntil.day.toString().padLeft(2, '0')}',
      }));

  Future<void> adminReviewDocument(String documentId, {required bool approve, String? note}) =>
      rpc<void>('admin_review_restaurant_document', {'p_document_id': documentId, 'p_approve': approve, 'p_note': note});

  Future<FoodOrderPage> adminOrders(
    String restaurantId, {
    FoodOrderStatus? status,
    DateTime? from,
    DateTime? to,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async =>
      FoodOrderPage.fromJson(await rpc<Object?>('admin_list_restaurant_orders', {
        'p_restaurant_id': restaurantId,
        'p_status': status?.wire,
        'p_from': from?.toUtc().toIso8601String(),
        'p_to': to?.toUtc().toIso8601String(),
        'p_search': search,
        'p_limit': limit,
        'p_offset': offset,
      }));

  Future<int> adminPendingCount() async => (await rpc<num>('admin_count_restaurants_pending')).toInt();
}
