import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

/// Abstraction for non-secret local device key-value preferences.
abstract class SyncPrefsStore {
  Future<String?> getString(String key);
  Future<void> setString(String key, String value);
  Future<void> remove(String key);
}

/// Default [SyncPrefsStore] backed by `shared_preferences`.
class SharedPreferencesSyncStore implements SyncPrefsStore {
  @override
  Future<String?> getString(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(key);
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> setString(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }

  @override
  Future<void> remove(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
    } on MissingPluginException {
      return;
    }
  }
}

/// Abstraction for hardware-backed token storage (`flutter_secure_storage`).
abstract class SecureTokenStore {
  Future<String?> readToken();
  Future<void> writeToken(String token);
  Future<void> deleteToken();
}

/// Default [SecureTokenStore] backed by [FlutterSecureStorage].
class FlutterSecureTokenStore implements SecureTokenStore {
  static const String _tokenKey = 'sync_sanctum_token';

  final FlutterSecureStorage _storage;

  const FlutterSecureTokenStore([
    FlutterSecureStorage storage = const FlutterSecureStorage(),
  ]) : _storage = storage;

  @override
  Future<String?> readToken() async {
    try {
      return await _storage.read(key: _tokenKey);
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> writeToken(String token) =>
      _storage.write(key: _tokenKey, value: token);

  @override
  Future<void> deleteToken() async {
    try {
      await _storage.delete(key: _tokenKey);
    } on MissingPluginException {
      return;
    }
  }
}

/// Runtime sync configuration loaded from device storage.
class SyncRuntimeConfig {
  final String? apiBaseUrl;
  final String? sanctumToken;
  final String deviceId;
  final String? serverInstanceId;
  final String? userUuid;
  final String? userEmail;
  final String? userName;

  const SyncRuntimeConfig({
    this.apiBaseUrl,
    this.sanctumToken,
    required this.deviceId,
    this.serverInstanceId,
    this.userUuid,
    this.userEmail,
    this.userName,
  });

  bool get isServerConfigured =>
      apiBaseUrl != null && apiBaseUrl!.trim().isNotEmpty;

  bool get isAuthenticated =>
      sanctumToken != null && sanctumToken!.trim().isNotEmpty;

  bool get isReadyToSync => isServerConfigured && isAuthenticated;
}

/// Manages runtime-configurable Laravel API coordinates and per-user Sanctum tokens.
///
/// Zero secrets or DB credentials are compiled into the app; only the public
/// user-entered API base URL (`shared_preferences`) and the user's Sanctum
/// Bearer token (`flutter_secure_storage`) are persisted on-device.
class SyncConfigService {
  static const String _apiBaseUrlKey = 'sync_api_base_url';
  static const String _deviceIdKey = 'sync_device_id';
  static const String _serverInstanceIdKey = 'sync_server_instance_id';
  static const String _userUuidKey = 'sync_user_uuid';
  static const String _userEmailKey = 'sync_user_email';
  static const String _userNameKey = 'sync_user_name';

  static const Set<int> _forbiddenDatabasePorts = {3306, 5432, 6543};
  static const _uuid = Uuid();

  final SyncPrefsStore _prefsStore;
  final SecureTokenStore _tokenStore;

  SyncConfigService({SyncPrefsStore? prefsStore, SecureTokenStore? tokenStore})
    : _prefsStore = prefsStore ?? SharedPreferencesSyncStore(),
      _tokenStore = tokenStore ?? const FlutterSecureTokenStore();

  /// Validates a user-entered Laravel API base URL.
  ///
  /// Returns `null` when valid, or a human-readable validation error message.
  static String? validateApiBaseUrl(
    String raw, {
    bool allowHttpLocalhost = false,
  }) {
    final candidate = raw.trim();
    if (candidate.isEmpty) {
      return 'API server URL is required.';
    }

    final Uri? uri = Uri.tryParse(candidate);
    if (uri == null || !uri.hasScheme) {
      return 'Enter a valid URL starting with https://.';
    }

    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'mysql' || scheme == 'postgres' || scheme == 'postgresql') {
      return 'Database connection URLs are not allowed. Use the HTTPS Laravel API URL.';
    }

    final host = uri.host.toLowerCase();
    final isLocalhost =
        host == 'localhost' || host == '127.0.0.1' || host == '10.0.2.2';
    final schemeAllowed =
        scheme == 'https' ||
        (allowHttpLocalhost && scheme == 'http' && isLocalhost);
    if (!schemeAllowed) {
      return 'API server URL must use https://.';
    }

    if (host.isEmpty) {
      return 'API server URL has no host.';
    }

    if (uri.userInfo.isNotEmpty) {
      return 'API server URL must not contain embedded credentials.';
    }

    if (uri.hasQuery || uri.hasFragment) {
      return 'API server URL must not contain query parameters or fragments.';
    }

    if (uri.hasPort && _forbiddenDatabasePorts.contains(uri.port)) {
      return 'Port ${uri.port} is a database port and is not allowed.';
    }

    if (host.startsWith('db.') || host.startsWith('pooler.')) {
      return 'Direct database hosts are not allowed. Use the Laravel API URL.';
    }

    return null;
  }

  /// Normalizes a validated base URL by trimming whitespace and trailing slashes.
  static String normalizeApiBaseUrl(String raw) {
    var trimmed = raw.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  /// Returns the persistent per-install device UUID, generating one if needed.
  Future<String> getOrCreateDeviceId() async {
    final existing = await _prefsStore.getString(_deviceIdKey);
    if (existing != null && existing.trim().isNotEmpty) {
      return existing;
    }
    final generated = _uuid.v4();
    await _prefsStore.setString(_deviceIdKey, generated);
    return generated;
  }

  /// Loads the complete current runtime sync configuration from local storage.
  Future<SyncRuntimeConfig> loadConfig() async {
    final deviceId = await getOrCreateDeviceId();
    final apiBaseUrl = await _prefsStore.getString(_apiBaseUrlKey);
    final serverInstanceId = await _prefsStore.getString(_serverInstanceIdKey);
    final userUuid = await _prefsStore.getString(_userUuidKey);
    final userEmail = await _prefsStore.getString(_userEmailKey);
    final userName = await _prefsStore.getString(_userNameKey);
    final token = await _tokenStore.readToken();

    return SyncRuntimeConfig(
      apiBaseUrl: apiBaseUrl,
      sanctumToken: token,
      deviceId: deviceId,
      serverInstanceId: serverInstanceId,
      userUuid: userUuid,
      userEmail: userEmail,
      userName: userName,
    );
  }

  /// Validates, normalizes, and persists the runtime Laravel API base URL.
  Future<String> setApiBaseUrl(
    String rawUrl, {
    bool allowHttpLocalhost = false,
  }) async {
    final error = validateApiBaseUrl(
      rawUrl,
      allowHttpLocalhost: allowHttpLocalhost,
    );
    if (error != null) {
      throw ArgumentError(error);
    }
    final normalized = normalizeApiBaseUrl(rawUrl);
    await _prefsStore.setString(_apiBaseUrlKey, normalized);
    return normalized;
  }

  /// Clears the configured API base URL.
  Future<void> clearApiBaseUrl() async {
    await _prefsStore.remove(_apiBaseUrlKey);
  }

  /// Persists the signed-in user's Sanctum Bearer token and identity metadata.
  Future<void> saveSession({
    required String token,
    required String userUuid,
    required String userEmail,
    String? userName,
    String? serverInstanceId,
  }) async {
    await _tokenStore.writeToken(token);
    await _prefsStore.setString(_userUuidKey, userUuid);
    await _prefsStore.setString(_userEmailKey, userEmail);
    if (userName != null && userName.trim().isNotEmpty) {
      await _prefsStore.setString(_userNameKey, userName.trim());
    } else {
      await _prefsStore.remove(_userNameKey);
    }
    if (serverInstanceId != null && serverInstanceId.trim().isNotEmpty) {
      await _prefsStore.setString(
        _serverInstanceIdKey,
        serverInstanceId.trim(),
      );
    }
  }

  /// Updates the last known backend `server_instance_id`.
  Future<void> setServerInstanceId(String? instanceId) async {
    if (instanceId == null || instanceId.trim().isEmpty) {
      await _prefsStore.remove(_serverInstanceIdKey);
    } else {
      await _prefsStore.setString(_serverInstanceIdKey, instanceId.trim());
    }
  }

  /// Clears auth credentials and user session metadata while keeping local POS
  /// SQLite data, `deviceId`, and configured `apiBaseUrl` intact.
  Future<void> clearSession() async {
    await _tokenStore.deleteToken();
    await _prefsStore.remove(_userUuidKey);
    await _prefsStore.remove(_userEmailKey);
    await _prefsStore.remove(_userNameKey);
  }
}
