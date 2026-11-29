import 'dart:convert';

import 'package:http/http.dart' as http;

/// Talks to the Plaid backend (Cloud Run).
///
/// If the backend sets APP_API_KEY, build the app with
///   --dart-define=APP_API_KEY=the-same-value
/// and every call below sends it as X-App-Key. Without it nothing changes.
class PlaidService {
  static const _baseUrl =
      "https://plaid-backend-302704940049.us-central1.run.app";
  //"http://127.0.0.1:8080";

  static const _appKey = String.fromEnvironment('APP_API_KEY');
  static const _timeout = Duration(seconds: 45);

  static Map<String, String> get _headers => {
        "Content-Type": "application/json",
        if (_appKey.isNotEmpty) "X-App-Key": _appKey,
      };

  /// The backend answers errors as {"error": "..."}; show just that text.
  static String _errorText(http.Response res) {
    try {
      final j = jsonDecode(res.body);
      if (j is Map && j["error"] != null) return '${j["error"]}';
    } catch (_) {}
    return res.body.isEmpty ? 'Error ${res.statusCode}' : res.body;
  }

  // ---------------------------------------------------------------
  // Link token. Pass [institution] (the bank key, as stored under
  // BankLink/{user}) to repair that bank instead of linking a new one.
  // ---------------------------------------------------------------
  static Future<String?> createLinkToken({
    required String orgId,
    required String userId,
    String bankName = "",
    String? institution,

    /// Months of history to load for a NEW bank (the bank fixes this when it
    /// is first linked). Ignored when repairing an existing login.
    int months = 12,
  }) async {
    final uri = Uri.parse("$_baseUrl/create_link_token").replace(
      queryParameters: {
        "orgId": orgId,
        "userId": userId,
        "months": "$months",
        if (institution != null && institution.isNotEmpty)
          "institution": institution,
      },
    );

    try {
      final res = await http.get(uri, headers: _headers).timeout(_timeout);
      if (res.statusCode == 200) {
        return jsonDecode(res.body)["link_token"];
      }
    } catch (_) {}
    return null;
  }

  // ---------------------------------------------------------------
  // Exchange. The backend now saves the bank, its accounts and the
  // account index itself. [exchange] returns what it saved; the key it
  // used ("US Bank" for "U.S. Bank") is in [LinkedBankResponse.institutionKey].
  // ---------------------------------------------------------------
  static Future<LinkedBankResponse?> exchange({
    required String publicToken,
    required String orgId,
    required String userId,
  }) async {
    try {
      final res = await http
          .post(
            Uri.parse("$_baseUrl/exchange_public_token"),
            headers: _headers,
            body: jsonEncode({
              "public_token": publicToken,
              "orgId": orgId,
              "userId": userId,
            }),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return LinkedBankResponse.fromJson(
        Map<String, dynamic>.from(jsonDecode(res.body) as Map),
      );
    } catch (_) {
      return null;
    }
  }

  /// Kept for existing callers.
  static Future<bool> exchangePublicToken({
    required String publicToken,
    required String orgId,
    required String userId,
    String bankName = "",
  }) async {
    return await exchange(
          publicToken: publicToken,
          orgId: orgId,
          userId: userId,
        ) !=
        null;
  }

  // ---------------------------------------------------------------
  // Balance: {"balance", "asOf", "refreshesLeft", "error"}
  // ---------------------------------------------------------------
  static Future<Map<String, dynamic>> getBalance({
    required String orgId,
    required String userId,
    required String institutionName,
    String mask = "",
    required String acctId,
  }) async {
    try {
      final res = await http
          .post(
            Uri.parse("$_baseUrl/balance"),
            headers: _headers,
            body: jsonEncode({
              "orgId": orgId,
              "userId": userId,
              "institutionName": institutionName,
              "acctId": acctId,
            }),
          )
          .timeout(_timeout);

      if (res.statusCode != 200) {
        return {
          "balance": null,
          "error": res.statusCode == 429
              ? "No balance refreshes left today."
              : _errorText(res),
          "refreshesLeft": res.statusCode == 429 ? 0 : null,
        };
      }

      final json = jsonDecode(res.body);
      final bal = json["balance"];
      if (bal is num) {
        return {
          "balance": bal.toDouble(),
          "currency": json["currency"],
          "asOf": json["asOf"],
          "refreshesLeft": json["refreshesLeft"],
          "error": null,
        };
      }
      return {"balance": null, "error": "Invalid balance format"};
    } catch (e) {
      return {"balance": null, "error": "Exception: $e"};
    }
  }

  // ---------------------------------------------------------------
  // "Sync now". The backend lets this run once every few minutes; if it
  // was too soon the answer is {"throttled": true, "retryAfter": seconds}.
  // ---------------------------------------------------------------
  static Future<Map<String, dynamic>> syncNow({required String orgId}) async {
    try {
      final res = await http
          .post(
            Uri.parse("$_baseUrl/syncer"),
            headers: _headers,
            body: jsonEncode({"orgId": orgId}),
          )
          .timeout(const Duration(minutes: 3));
      if (res.statusCode != 200) return {"error": _errorText(res)};
      return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
    } catch (e) {
      return {"error": "Exception: $e"};
    }
  }

  /// Kept for existing callers.
  static Future<void> syncer({required String orgId}) async {
    await syncNow(orgId: orgId);
  }

  // ---------------------------------------------------------------
  // Remove a bank: the backend cancels the Plaid item (stops billing)
  // and marks the bank disconnected. Returns an error text, or null.
  // ---------------------------------------------------------------
  static Future<String?> disconnectItem({
    required String orgId,
    required String userId,
    required String institutionName,
  }) async {
    try {
      final res = await http
          .post(
            Uri.parse("$_baseUrl/disconnect_item"),
            headers: _headers,
            body: jsonEncode({
              "orgId": orgId,
              "userId": userId,
              "institutionName": institutionName,
            }),
          )
          .timeout(_timeout);
      return res.statusCode == 200 ? null : _errorText(res);
    } catch (e) {
      return "Exception: $e";
    }
  }
}

class LinkedBankResponse {
  /// The key the bank is stored under (BankLink/{user}/{key}).
  final String institutionKey;
  final String displayName;
  final String itemId;
  final List<Map<String, dynamic>> accounts;

  const LinkedBankResponse({
    required this.institutionKey,
    required this.displayName,
    required this.itemId,
    required this.accounts,
  });

  factory LinkedBankResponse.fromJson(Map<String, dynamic> j) {
    final key = '${j["institution_name"] ?? ""}';
    return LinkedBankResponse(
      institutionKey: key,
      displayName: '${j["institution_display_name"] ?? key}',
      itemId: '${j["item_id"] ?? ""}',
      accounts: [
        for (final a in (j["accounts"] as List? ?? const []))
          Map<String, dynamic>.from(a as Map),
      ],
    );
  }
}
