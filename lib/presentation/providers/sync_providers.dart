import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/services/laravel_api_client.dart';
import '../../data/services/sync_config_service.dart';
import '../../data/services/sync_service.dart';
import 'database_provider.dart';

final syncConfigServiceProvider = Provider<SyncConfigService>((ref) {
  return SyncConfigService();
});

final laravelApiClientProvider = Provider<LaravelApiClient>((ref) {
  return LaravelApiClient();
});

final syncServiceProvider = Provider<SyncService>((ref) {
  final db = ref.watch(databaseProvider);
  final config = ref.watch(syncConfigServiceProvider);
  final client = ref.watch(laravelApiClientProvider);
  return SyncService(db, config, client);
});

final syncStateProvider = NotifierProvider<SyncNotifier, SyncStateInfo>(
  SyncNotifier.new,
);

class SyncNotifier extends Notifier<SyncStateInfo> {
  Timer? _autoSyncTimer;
  AppLifecycleListener? _lifecycleListener;
  bool _isAutoSyncing = false;

  @override
  SyncStateInfo build() {
    final service = ref.watch(syncServiceProvider);

    ref.onDispose(() {
      _autoSyncTimer?.cancel();
      _lifecycleListener?.dispose();
    });

    _initAutoSync();

    return service.currentState;
  }

  void _initAutoSync() {
    _autoSyncTimer?.cancel();
    _lifecycleListener?.dispose();

    Future.microtask(() async {
      await refreshStatus();
      await syncSilently();
    });

    _autoSyncTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      syncSilently();
    });

    _lifecycleListener = AppLifecycleListener(onResume: () => syncSilently());
  }

  /// Refreshes sync state from disk (`sync_states` + `outbox_items` + `SyncConfigService`).
  Future<SyncStateInfo> refreshStatus() async {
    final service = ref.read(syncServiceProvider);
    final info = await service.loadStatus();
    state = info;
    return info;
  }

  /// Triggers an immediate silent background sync after local repository writes.
  Future<void> triggerAutoSync() async {
    await refreshStatus();
    await syncSilently();
  }

  /// Performs a background sync without showing blocking UI or interrupting
  /// the user when offline (e.g. overnight 10pm–8am server downtime).
  Future<void> syncSilently() async {
    final service = ref.read(syncServiceProvider);
    final current = await service.loadStatus();
    state = current;
    if (!current.isConfigured || current.needsServerRelink) return;
    if (_isAutoSyncing || state.status == SyncStatus.syncing) return;

    _isAutoSyncing = true;
    try {
      final result = await service.sync();
      state = result;
    } catch (_) {
      // Never interrupt stall POS operations
    } finally {
      _isAutoSyncing = false;
    }
  }

  /// Explicit user-initiated sync (e.g. tapping "Sync Now" in Settings).
  Future<void> syncNow() async {
    final service = ref.read(syncServiceProvider);
    state = SyncStateInfo(
      status: SyncStatus.syncing,
      lastSyncedAt: state.lastSyncedAt,
      pendingOutboxCount: state.pendingOutboxCount,
      lastServerSeq: state.lastServerSeq,
      needsServerRelink: state.needsServerRelink,
      serverInstanceId: state.serverInstanceId,
      userEmail: state.userEmail,
      apiBaseUrl: state.apiBaseUrl,
    );
    final result = await service.sync(ignoreBackoff: true);
    state = result;
  }

  /// Tests and persists a new Laravel API Base URL at runtime.
  Future<HealthCheckResult> configureServerUrl(
    String url, {
    bool allowHttpLocalhost = false,
  }) async {
    final service = ref.read(syncServiceProvider);
    final health = await service.testAndSaveBaseUrl(
      url,
      allowHttpLocalhost: allowHttpLocalhost,
    );
    state = await service.loadStatus();
    return health;
  }

  /// Signs into an existing Laravel user account.
  Future<SyncStateInfo> login({
    required String email,
    required String password,
  }) async {
    final service = ref.read(syncServiceProvider);
    final result = await service.login(email: email, password: password);
    state = result;
    return result;
  }

  /// Creates an account on the Laravel server (including new/wiped server recovery).
  Future<SyncStateInfo> register({
    required String name,
    required String email,
    required String password,
    String? inviteCode,
  }) async {
    final service = ref.read(syncServiceProvider);
    final result = await service.register(
      name: name,
      email: email,
      password: password,
      inviteCode: inviteCode,
    );
    state = result;
    return result;
  }

  /// Signs out locally without removing any local POS SQLite records.
  Future<void> logout() async {
    final service = ref.read(syncServiceProvider);
    state = await service.logout();
  }

  /// Pushes all local records + tombstones to the signed-in server account.
  Future<SyncStateInfo> reuploadAllLocalData() async {
    final service = ref.read(syncServiceProvider);
    state = SyncStateInfo(
      status: SyncStatus.syncing,
      lastSyncedAt: state.lastSyncedAt,
      pendingOutboxCount: state.pendingOutboxCount,
      lastServerSeq: 0,
      needsServerRelink: false,
      serverInstanceId: state.serverInstanceId,
      userEmail: state.userEmail,
      apiBaseUrl: state.apiBaseUrl,
    );
    final result = await service.reuploadAllLocalData();
    state = result;
    return result;
  }
}
