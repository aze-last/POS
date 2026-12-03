import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Thrown when the Laravel sync server is unreachable, times out, or returns 5xx.
class ServerOfflineException implements Exception {
  final String message;
  const ServerOfflineException(this.message);

  @override
  String toString() => message;
}

/// Thrown when the Sanctum token is missing, expired, or wiped from the server (401).
class UnauthorizedApiException implements Exception {
  final String message;
  const UnauthorizedApiException(this.message);

  @override
  String toString() => message;
}

/// Thrown when Laravel rejects a mutation due to business rules or invalid fields.
class ApiException implements Exception {
  final int statusCode;
  final String message;
  const ApiException(this.statusCode, this.message);

  @override
  String toString() => 'HTTP $statusCode: $message';
}

class HealthCheckResult {
  final String status;
  final String serverInstanceId;
  final String apiVersion;
  final bool hasUsers;

  const HealthCheckResult({
    required this.status,
    required this.serverInstanceId,
    required this.apiVersion,
    required this.hasUsers,
  });

  factory HealthCheckResult.fromJson(Map<String, dynamic> json) {
    return HealthCheckResult(
      status: json['status'] as String? ?? 'ok',
      serverInstanceId: json['server_instance_id'] as String? ?? '',
      apiVersion: json['api_version'] as String? ?? '1',
      hasUsers: json['has_users'] as bool? ?? false,
    );
  }
}

class AuthSessionResult {
  final String token;
  final String userUuid;
  final String userEmail;
  final String? userName;
  final String serverInstanceId;

  const AuthSessionResult({
    required this.token,
    required this.userUuid,
    required this.userEmail,
    this.userName,
    required this.serverInstanceId,
  });

  factory AuthSessionResult.fromJson(Map<String, dynamic> json) {
    final user = json['user'] as Map<String, dynamic>? ?? const {};
    return AuthSessionResult(
      token: json['token'] as String,
      userUuid: (user['uuid'] ?? user['id'] ?? '').toString(),
      userEmail: user['email'] as String? ?? '',
      userName: user['name'] as String?,
      serverInstanceId: json['server_instance_id'] as String? ?? '',
    );
  }
}

class PushMutationItem {
  final String clientMutationId;
  final String entityType;
  final String entityId;
  final String op;
  final DateTime updatedAt;
  final Map<String, dynamic> payload;

  const PushMutationItem({
    required this.clientMutationId,
    required this.entityType,
    required this.entityId,
    required this.op,
    required this.updatedAt,
    required this.payload,
  });

  Map<String, dynamic> toJson() => {
    'client_mutation_id': clientMutationId,
    'entity_type': entityType,
    'entity_id': entityId,
    'op': op,
    'updated_at': updatedAt.toUtc().toIso8601String(),
    'payload': payload,
  };
}

class PushMutationAck {
  final String clientMutationId;
  final String entityType;
  final String entityId;
  final String
  status; // applied | duplicate_ignored | conflict_stale | validation_error
  final int? serverSeq;
  final Map<String, dynamic>? serverRecord;
  final String? error;

  const PushMutationAck({
    required this.clientMutationId,
    required this.entityType,
    required this.entityId,
    required this.status,
    this.serverSeq,
    this.serverRecord,
    this.error,
  });

  factory PushMutationAck.fromJson(Map<String, dynamic> json) {
    return PushMutationAck(
      clientMutationId: json['client_mutation_id'] as String,
      entityType: json['entity_type'] as String,
      entityId: json['entity_id'] as String,
      status: json['status'] as String,
      serverSeq: json['server_seq'] as int?,
      serverRecord: json['server_record'] as Map<String, dynamic>?,
      error: json['error'] as String?,
    );
  }
}

class PushSyncResult {
  final String serverInstanceId;
  final int serverSeq;
  final List<PushMutationAck> results;

  const PushSyncResult({
    required this.serverInstanceId,
    required this.serverSeq,
    required this.results,
  });

  factory PushSyncResult.fromJson(Map<String, dynamic> json) {
    final rawResults = json['results'] as List? ?? const [];
    return PushSyncResult(
      serverInstanceId: json['server_instance_id'] as String? ?? '',
      serverSeq: json['server_seq'] as int? ?? 0,
      results: rawResults
          .map((e) => PushMutationAck.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class PullSyncRecord {
  final int serverSeq;
  final String entityType;
  final String entityId;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final Map<String, dynamic> payload;

  const PullSyncRecord({
    required this.serverSeq,
    required this.entityType,
    required this.entityId,
    required this.updatedAt,
    this.deletedAt,
    required this.payload,
  });

  factory PullSyncRecord.fromJson(Map<String, dynamic> json) {
    return PullSyncRecord(
      serverSeq: json['server_seq'] as int? ?? 0,
      entityType: json['entity_type'] as String,
      entityId: json['entity_id'] as String,
      updatedAt: DateTime.parse(json['updated_at'] as String).toUtc(),
      deletedAt: json['deleted_at'] != null
          ? DateTime.parse(json['deleted_at'] as String).toUtc()
          : null,
      payload: json['payload'] as Map<String, dynamic>,
    );
  }
}

class PullSyncResult {
  final String serverInstanceId;
  final int nextSeq;
  final bool hasMore;
  final List<PullSyncRecord> changes;

  const PullSyncResult({
    required this.serverInstanceId,
    required this.nextSeq,
    required this.hasMore,
    required this.changes,
  });

  factory PullSyncResult.fromJson(Map<String, dynamic> json) {
    final rawChanges = json['changes'] as List? ?? const [];
    return PullSyncResult(
      serverInstanceId: json['server_instance_id'] as String? ?? '',
      nextSeq: json['next_seq'] as int? ?? 0,
      hasMore: json['has_more'] as bool? ?? false,
      changes: rawChanges
          .map((e) => PullSyncRecord.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

/// REST HTTP client for the self-hosted Laravel + MySQL POS sync API.
class LaravelApiClient {
  static const Duration defaultTimeout = Duration(seconds: 15);

  final http.Client _httpClient;
  final Duration timeout;

  LaravelApiClient({http.Client? httpClient, this.timeout = defaultTimeout})
    : _httpClient = httpClient ?? http.Client();

  Uri _endpoint(String baseUrl, String path, [Map<String, String>? query]) {
    final cleanBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final uri = Uri.parse('$cleanBase$path');
    return query == null ? uri : uri.replace(queryParameters: query);
  }

  Map<String, String> _headers({String? token}) => {
    'Accept': 'application/json',
    'Content-Type': 'application/json',
    if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
  };

  Future<Map<String, dynamic>> _sendJson(
    Future<http.Response> Function() execute,
  ) async {
    final http.Response response;
    try {
      response = await execute().timeout(timeout);
    } on TimeoutException {
      throw const ServerOfflineException(
        'Sync server timed out (server may be offline).',
      );
    } on SocketException catch (e) {
      throw ServerOfflineException('Cannot reach sync server: ${e.message}');
    } on http.ClientException catch (e) {
      throw ServerOfflineException('Network error: ${e.message}');
    }

    if (response.statusCode == 401) {
      throw const UnauthorizedApiException(
        'Authentication expired or server was reset.',
      );
    }
    if (response.statusCode >= 500) {
      throw ServerOfflineException(
        'Sync server unavailable (HTTP ${response.statusCode}).',
      );
    }

    Map<String, dynamic> decoded = <String, dynamic>{};
    try {
      final raw = jsonDecode(response.body);
      if (raw is Map<String, dynamic>) {
        decoded = raw;
      }
    } catch (_) {}

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded;
    }

    final message =
        decoded['message'] as String? ??
        'Request failed (${response.statusCode})';
    throw ApiException(response.statusCode, message);
  }

  Future<HealthCheckResult> health(String baseUrl) async {
    final data = await _sendJson(
      () => _httpClient.get(
        _endpoint(baseUrl, '/api/v1/health'),
        headers: _headers(),
      ),
    );
    return HealthCheckResult.fromJson(data);
  }

  Future<AuthSessionResult> register({
    required String baseUrl,
    required String name,
    required String email,
    required String password,
    required String deviceId,
    String deviceName = 'Android POS',
    String? inviteCode,
  }) async {
    final data = await _sendJson(
      () => _httpClient.post(
        _endpoint(baseUrl, '/api/v1/auth/register'),
        headers: _headers(),
        body: jsonEncode({
          'name': name,
          'email': email,
          'password': password,
          'device_id': deviceId,
          'device_name': deviceName,
          if (inviteCode != null && inviteCode.trim().isNotEmpty)
            'invite_code': inviteCode.trim(),
        }),
      ),
    );
    return AuthSessionResult.fromJson(data);
  }

  Future<AuthSessionResult> login({
    required String baseUrl,
    required String email,
    required String password,
    required String deviceId,
    String deviceName = 'Android POS',
  }) async {
    final data = await _sendJson(
      () => _httpClient.post(
        _endpoint(baseUrl, '/api/v1/auth/login'),
        headers: _headers(),
        body: jsonEncode({
          'email': email,
          'password': password,
          'device_id': deviceId,
          'device_name': deviceName,
        }),
      ),
    );
    return AuthSessionResult.fromJson(data);
  }

  Future<void> logout({required String baseUrl, required String token}) async {
    await _sendJson(
      () => _httpClient.post(
        _endpoint(baseUrl, '/api/v1/auth/logout'),
        headers: _headers(token: token),
      ),
    );
  }

  Future<PushSyncResult> push({
    required String baseUrl,
    required String token,
    required String deviceId,
    String? serverInstanceId,
    required List<PushMutationItem> mutations,
  }) async {
    final data = await _sendJson(
      () => _httpClient.post(
        _endpoint(baseUrl, '/api/v1/sync/push'),
        headers: _headers(token: token),
        body: jsonEncode({
          'device_id': deviceId,
          'server_instance_id': ?serverInstanceId,
          'mutations': mutations.map((m) => m.toJson()).toList(),
        }),
      ),
    );
    return PushSyncResult.fromJson(data);
  }

  Future<PullSyncResult> pull({
    required String baseUrl,
    required String token,
    required int sinceSeq,
    int limit = 200,
  }) async {
    final data = await _sendJson(
      () => _httpClient.get(
        _endpoint(baseUrl, '/api/v1/sync/pull', {
          'since_seq': '$sinceSeq',
          'limit': '$limit',
        }),
        headers: _headers(token: token),
      ),
    );
    return PullSyncResult.fromJson(data);
  }

  Future<void> uploadProductImage({
    required String baseUrl,
    required String token,
    required String productId,
    required List<int> jpegBytes,
    required String imageHash,
  }) async {
    final uri = _endpoint(baseUrl, '/api/v1/products/$productId/image');
    final request = http.MultipartRequest('POST', uri)
      ..headers['Accept'] = 'application/json'
      ..headers['Authorization'] = 'Bearer $token'
      ..fields['image_hash'] = imageHash
      ..files.add(
        http.MultipartFile.fromBytes(
          'image',
          jpegBytes,
          filename: 'product_$productId.jpg',
        ),
      );

    final http.StreamedResponse streamed;
    try {
      streamed = await _httpClient.send(request).timeout(timeout);
    } on TimeoutException {
      throw const ServerOfflineException('Image upload timed out.');
    } on SocketException catch (e) {
      throw ServerOfflineException('Image upload network error: ${e.message}');
    }

    if (streamed.statusCode == 401) {
      throw const UnauthorizedApiException(
        'Authentication expired or server was reset.',
      );
    }
    if (streamed.statusCode >= 500) {
      throw ServerOfflineException(
        'Image upload server error (${streamed.statusCode}).',
      );
    }
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      throw ApiException(
        streamed.statusCode,
        'Image upload failed (${streamed.statusCode}).',
      );
    }
  }

  Future<List<int>?> downloadProductImage({
    required String baseUrl,
    required String token,
    required String productId,
  }) async {
    final uri = _endpoint(baseUrl, '/api/v1/products/$productId/image');
    final http.Response response;
    try {
      response = await _httpClient
          .get(
            uri,
            headers: {
              'Accept': 'image/jpeg,application/octet-stream',
              'Authorization': 'Bearer $token',
            },
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const ServerOfflineException('Image download timed out.');
    } on SocketException catch (e) {
      throw ServerOfflineException(
        'Image download network error: ${e.message}',
      );
    }

    if (response.statusCode == 404) return null;
    if (response.statusCode == 401) {
      throw const UnauthorizedApiException(
        'Authentication expired or server was reset.',
      );
    }
    if (response.statusCode >= 500) {
      throw ServerOfflineException(
        'Image download server error (${response.statusCode}).',
      );
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response.bodyBytes;
    }
    return null;
  }
}
