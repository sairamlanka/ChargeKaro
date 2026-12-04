import 'package:shared_models/shared_models.dart';

import 'base.dart';

String _date(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String? _blank(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();

/// Franchise companies (brands): the company owner's own calls, the
/// franchise owner's answers to link requests, and the admin calls. Every
/// permission is checked in the database.
class CompanyRepository extends Repository {
  CompanyRepository(super.client);

  // ---- Company owner ---------------------------------------------------------

  /// The signed-in login's company, or null.
  Future<Company?> myCompany() async {
    final r = await rpc<Object?>('my_company');
    return r == null ? null : Company.fromJson(r);
  }

  Future<Company> create({
    required String brandName,
    required String legalName,
    required String ownerFullName,
    required String contactPhone,
    required String contactEmail,
    String? gstin,
    String? website,
    String? city,
    String? state,
  }) async =>
      Company.fromJson(await rpc<Object?>('create_company', {
        'p_brand_name': brandName.trim(),
        'p_legal_name': legalName.trim(),
        'p_owner_full_name': ownerFullName.trim(),
        'p_contact_phone': contactPhone.trim(),
        'p_contact_email': contactEmail.trim(),
        'p_gstin': _blank(gstin),
        'p_website': _blank(website),
        'p_city': _blank(city),
        'p_state': _blank(state),
      }));

  Future<Company> update(
    String companyId, {
    required String brandName,
    required String legalName,
    required String ownerFullName,
    required String contactPhone,
    required String contactEmail,
    String? gstin,
    String? website,
    String? city,
    String? state,
  }) async =>
      Company.fromJson(await rpc<Object?>('update_company', {
        'p_company_id': companyId,
        'p_brand_name': brandName.trim(),
        'p_legal_name': legalName.trim(),
        'p_owner_full_name': ownerFullName.trim(),
        'p_contact_phone': contactPhone.trim(),
        'p_contact_email': contactEmail.trim(),
        'p_gstin': _blank(gstin),
        'p_website': _blank(website),
        'p_city': _blank(city),
        'p_state': _blank(state),
      }));

  Future<List<Franchise>> franchises(String companyId) async =>
      (await rpc<List<dynamic>>('list_company_franchises', {'p_company_id': companyId})).map(Franchise.fromJson).toList();

  Future<List<CompanyLinkRequest>> requests(String companyId) async =>
      (await rpc<List<dynamic>>('list_company_link_requests', {'p_company_id': companyId}))
          .map(CompanyLinkRequest.fromJson)
          .toList();

  /// Sends a join request to the franchise owner's login email. The answer
  /// is the same whether or not that email has a business.
  Future<void> requestLink(String companyId, String ownerEmail, {String? message}) =>
      rpc<Object?>('request_franchise_link', {'p_company_id': companyId, 'p_owner_email': ownerEmail.trim(), 'p_message': _blank(message)});

  Future<void> cancelRequest(String requestId) => rpc<Object?>('cancel_franchise_link_request', {'p_request_id': requestId});

  Future<void> removeFranchise(String companyId, String businessId, {String? reason}) =>
      rpc<Object?>('remove_franchise', {'p_company_id': companyId, 'p_business_id': businessId, 'p_reason': _blank(reason)});

  /// [from]..[to] are calendar dates (IST), at most a year apart.
  Future<CompanyReport> report(String companyId, DateTime from, DateTime to, {String? businessId, String? stationId}) async =>
      CompanyReport.fromJson(await rpc<Object?>('get_company_report', {
        'p_company_id': companyId,
        'p_from': _date(from),
        'p_to': _date(to),
        'p_business_id': businessId,
        'p_station_id': stationId,
      }));

  // ---- Franchise owner -------------------------------------------------------

  Future<MyCompanyLinks> myLinks() async => MyCompanyLinks.fromJson(await rpc<Object?>('my_company_links'));

  Future<void> respond(String requestId, {required bool accept}) =>
      rpc<Object?>('respond_franchise_link', {'p_request_id': requestId, 'p_accept': accept});

  // ---- Platform admin --------------------------------------------------------

  Future<List<Company>> adminList({CompanyStatus? status}) async =>
      (await rpc<List<dynamic>>('admin_list_companies', {'p_status': status?.wire})).map(Company.fromJson).toList();

  /// The company with its owner, franchises and requests.
  Future<({Company company, List<Franchise> franchises, List<CompanyLinkRequest> requests})> adminGet(String companyId) async {
    final r = Json.of(await rpc<Object?>('admin_get_company', {'p_company_id': companyId}));
    return (
      company: Company.fromJson(r.map),
      franchises: (r['franchises'] as List? ?? const []).map(Franchise.fromJson).toList(),
      requests: (r['requests'] as List? ?? const []).map(CompanyLinkRequest.fromJson).toList(),
    );
  }

  Future<void> adminSetStatus(String companyId, CompanyStatus status, {String? reason}) =>
      rpc<Object?>('admin_set_company_status', {'p_company_id': companyId, 'p_status': status.wire, 'p_reason': _blank(reason)});

  /// Businesses not in any company, matching [query] (name, owner or email).
  Future<List<Franchise>> adminLinkable(String? query) async =>
      (await rpc<List<dynamic>>('admin_linkable_businesses', {'p_query': _blank(query)}))
          .map((e) => Franchise.fromJson({...Json.of(e).map, 'business_status': Json.of(e).strOrNull('status')}))
          .toList();

  Future<void> adminLink(String companyId, String businessId, {String? reason}) =>
      rpc<Object?>('admin_link_business', {'p_company_id': companyId, 'p_business_id': businessId, 'p_reason': _blank(reason)});
}
