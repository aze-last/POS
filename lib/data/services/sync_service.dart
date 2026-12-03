import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p_path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../database/app_database.dart';
import '../database/outbox_writer.dart';
import 'laravel_api_client.dart';
import 'sync_config_service.dart';

enum SyncStatus { disabled, idle, syncing, success, error, needsRelink }

class SyncStateInfo {
  final SyncStatus status;
  final DateTime? lastSyncedAt;
  final String? errorMessage;
  final int pendingOutboxCount;
  final int lastServerSeq;
  final bool needsServerRelink;
  final String? serverInstanceId;
  final String? userEmail;
  final String? apiBaseUrl;

  const SyncStateInfo({
    required this.status,
    this.lastSyncedAt,
    this.errorMessage,
    this.pendingOutboxCount = 0,
    this.lastServerSeq = 0,
    this.needsServerRelink = false,
    this.serverInstanceId,
    this.userEmail,
    this.apiBaseUrl,
  });

  bool get isConfigured => status != SyncStatus.disabled;
}

/// Offline-first sync orchestrator between Drift SQLite and Laravel MySQL API.
class SyncService {
  static const int pushBatchSize = 50;
  static const int pullPageLimit = 200;

  final AppDatabase _db;
  final SyncConfigService? _configService;
  final LaravelApiClient _apiClient;
  final Future<Directory> Function()? _imagesDirProvider;
  final Random _random;
  final _uuid = const Uuid();

  SyncStatus _currentStatus = SyncStatus.disabled;
  DateTime? _lastSyncedAt;
  String? _lastError;
  int _lastServerSeq = 0;
  bool _needsServerRelink = false;
  int _pendingOutboxCount = 0;
  String? _serverInstanceId;
  String? _userEmail;
  String? _apiBaseUrl;

  SyncService(
    this._db, [
    this._configService,
    LaravelApiClient? apiClient,
    Future<Directory> Function()? imagesDirProvider,
    Random? random,
  ]) : _apiClient = apiClient ?? LaravelApiClient(),
       _imagesDirProvider = imagesDirProvider,
       _random = random ?? Random();

  /// Synchronous readiness hint; prefer [loadStatus()] for persisted config.
  bool get isConfigured =>
      _apiBaseUrl != null && _currentStatus != SyncStatus.disabled;

  SyncStateInfo get currentState => SyncStateInfo(
    status: _currentStatus,
    lastSyncedAt: _lastSyncedAt,
    errorMessage: _lastError,
    pendingOutboxCount: _pendingOutboxCount,
    lastServerSeq: _lastServerSeq,
    needsServerRelink: _needsServerRelink,
    serverInstanceId: _serverInstanceId,
    userEmail: _userEmail,
    apiBaseUrl: _apiBaseUrl,
  );

  /// Generates a new RFC-4122 UUID v4 string.
  String generateUuid() => _uuid.v4();

  /// Enqueues an entity change to the local outbox using [OutboxWriter].
  Future<void> enqueueOutbox({
    required String entityType,
    required String entityId,
    required String op,
    required Map<String, dynamic> payload,
    DateTime? baseUpdatedAt,
  }) {
    final writer = OutboxWriter(_db);
    if (op == 'delete') {
      return writer.enqueueDelete(
        entityType: entityType,
        entityId: entityId,
        payload: payload,
        baseUpdatedAt: baseUpdatedAt,
      );
    }
    return writer.enqueueUpsert(
      entityType: entityType,
      entityId: entityId,
      payload: payload,
      baseUpdatedAt: baseUpdatedAt,
    );
  }

  /// Reads persisted sync state, runtime config, and pending outbox count.
  Future<SyncStateInfo> loadStatus() async {
    final pendingRows = await _db.select(_db.outboxItems).get();
    _pendingOutboxCount = pendingRows.length;

    final persisted = await (_db.select(
      _db.syncStates,
    )..where((s) => s.id.equals(1))).getSingleOrNull();
    if (persisted != null) {
      _lastSyncedAt = persisted.lastSyncedAt;
      _lastServerSeq = persisted.lastServerSeq;
      _needsServerRelink = persisted.needsServerRelink;
      _lastError = persisted.lastErrorMessage;
      _serverInstanceId = persisted.serverInstanceId;
    }

    if (_configService == null) {
      _currentStatus = SyncStatus.disabled;
      return currentState;
    }

    final config = await _configService.loadConfig();
    _apiBaseUrl = config.apiBaseUrl;
    _userEmail = config.userEmail;
    _serverInstanceId = config.serverInstanceId ?? _serverInstanceId;

    if (!config.isReadyToSync) {
      _currentStatus = _needsServerRelink
          ? SyncStatus.needsRelink
          : SyncStatus.disabled;
      return currentState;
    }

    if (_needsServerRelink) {
      _currentStatus = SyncStatus.needsRelink;
      return currentState;
    }

    if (_currentStatus == SyncStatus.disabled) {
      _currentStatus = persisted?.lastSyncStatus == 'error'
          ? SyncStatus.error
          : persisted?.lastSyncStatus == 'success'
          ? SyncStatus.success
          : SyncStatus.idle;
    }
    return currentState;
  }

  /// Validates and tests connectivity to a candidate Laravel API URL via `/api/v1/health`.
  Future<HealthCheckResult> testAndSaveBaseUrl(
    String rawUrl, {
    bool allowHttpLocalhost = false,
  }) async {
    final cfg = _configService;
    if (cfg == null) {
      throw StateError('SyncConfigService is required.');
    }
    final err = SyncConfigService.validateApiBaseUrl(
      rawUrl,
      allowHttpLocalhost: allowHttpLocalhost,
    );
    if (err != null) {
      throw ArgumentError(err);
    }
    final normalized = SyncConfigService.normalizeApiBaseUrl(rawUrl);
    final health = await _apiClient.health(normalized);
    final previous = await cfg.loadConfig();

    await cfg.setApiBaseUrl(normalized, allowHttpLocalhost: allowHttpLocalhost);

    if (previous.serverInstanceId != null &&
        health.serverInstanceId.isNotEmpty &&
        previous.serverInstanceId != health.serverInstanceId) {
      await _markNeedsRelink(
        'Connected to a new or reset sync server. Sign in and re-upload local data.',
      );
    }

    await loadStatus();
    return health;
  }

  /// Signs in to the configured Laravel server and persists Sanctum Bearer token.
  Future<SyncStateInfo> login({
    required String email,
    required String password,
  }) async {
    final cfg = _configService;
    if (cfg == null) throw StateError('SyncConfigService is required.');
    final runtime = await cfg.loadConfig();
    final baseUrl = runtime.apiBaseUrl;
    if (baseUrl == null || baseUrl.isEmpty) {
      throw StateError('Set API server URL first.');
    }

    final previousInstance = runtime.serverInstanceId;
    final auth = await _apiClient.login(
      baseUrl: baseUrl,
      email: email.trim(),
      password: password,
      deviceId: runtime.deviceId,
    );

    final instanceChanged =
        previousInstance != null &&
        auth.serverInstanceId.isNotEmpty &&
        previousInstance != auth.serverInstanceId;

    await cfg.saveSession(
      token: auth.token,
      userUuid: auth.userUuid,
      userEmail: auth.userEmail,
      userName: auth.userName,
      serverInstanceId: auth.serverInstanceId,
    );

    await _saveSyncStateRow(
      serverInstanceId: auth.serverInstanceId,
      needsServerRelink: instanceChanged,
      lastServerSeq: instanceChanged ? 0 : _lastServerSeq,
      status: instanceChanged ? 'relink' : 'idle',
      clearError: true,
    );

    return loadStatus();
  }

  /// Registers a new account on the Laravel server (including empty/replaced server recovery).
  Future<SyncStateInfo> register({
    required String name,
    required String email,
    required String password,
    String? inviteCode,
  }) async {
    final cfg = _configService;
    if (cfg == null) throw StateError('SyncConfigService is required.');
    final runtime = await cfg.loadConfig();
    final baseUrl = runtime.apiBaseUrl;
    if (baseUrl == null || baseUrl.isEmpty) {
      throw StateError('Set API server URL first.');
    }

    final auth = await _apiClient.register(
      baseUrl: baseUrl,
      name: name.trim(),
      email: email.trim(),
      password: password,
      deviceId: runtime.deviceId,
      inviteCode: inviteCode,
    );

    await cfg.saveSession(
      token: auth.token,
      userUuid: auth.userUuid,
      userEmail: auth.userEmail,
      userName: auth.userName,
      serverInstanceId: auth.serverInstanceId,
    );

    // Registering on a new/empty server starts at seq 0 cleanly.
    await _saveSyncStateRow(
      serverInstanceId: auth.serverInstanceId,
      needsServerRelink: false,
      lastServerSeq: 0,
      status: 'idle',
      clearError: true,
    );

    return loadStatus();
  }

  /// Signs out cleanly on this device without deleting any local SQLite POS data.
  Future<SyncStateInfo> logout() async {
    final cfg = _configService;
    if (cfg == null) return currentState;
    final runtime = await cfg.loadConfig();
    if (runtime.isReadyToSync) {
      try {
        await _apiClient.logout(
          baseUrl: runtime.apiBaseUrl!,
          token: runtime.sanctumToken!,
        );
      } catch (_) {
        // Offline logout still clears local token cleanly
      }
    }
    await cfg.clearSession();
    _currentStatus = SyncStatus.disabled;
    return loadStatus();
  }

  /// Enqueues all local SQLite records (including soft-deleted tombstones) in
  /// topological FK order, resets `lastServerSeq = 0`, and pushes everything to
  /// the currently signed-in account on a new or empty server.
  Future<SyncStateInfo> reuploadAllLocalData() async {
    final cfg = _configService;
    if (cfg == null) {
      _currentStatus = SyncStatus.disabled;
      return currentState;
    }
    final runtime = await cfg.loadConfig();
    if (!runtime.isReadyToSync) {
      _currentStatus = SyncStatus.needsRelink;
      _lastError = 'Sign in to the sync server before re-uploading data.';
      return currentState;
    }

    String? liveInstanceId = runtime.serverInstanceId;
    try {
      final health = await _apiClient.health(runtime.apiBaseUrl!);
      if (health.serverInstanceId.isNotEmpty) {
        liveInstanceId = health.serverInstanceId;
        await cfg.setServerInstanceId(liveInstanceId);
      }
    } on ServerOfflineException catch (e) {
      _currentStatus = SyncStatus.error;
      _lastError = e.message;
      return currentState;
    }

    await _db.transaction(() async {
      await _db.delete(_db.outboxItems).go();
      final outbox = OutboxWriter(_db);

      for (final p in await _db.select(_db.products).get()) {
        await outbox.enqueueUpsert(
          entityType: 'products',
          entityId: p.id,
          payload: OutboxWriter.productPayload(p),
          baseUpdatedAt: p.updatedAt,
        );
      }
      for (final r in await _db.select(_db.restockPurchases).get()) {
        await outbox.enqueueUpsert(
          entityType: 'restock_purchases',
          entityId: r.id,
          payload: OutboxWriter.restockPayload(r),
          baseUpdatedAt: r.updatedAt,
        );
      }
      for (final b in await _db.select(_db.stockBatches).get()) {
        await outbox.enqueueUpsert(
          entityType: 'stock_batches',
          entityId: b.id,
          payload: OutboxWriter.stockBatchPayload(b),
          baseUpdatedAt: b.updatedAt,
        );
      }
      for (final c in await _db.select(_db.capitalHistory).get()) {
        await outbox.enqueueUpsert(
          entityType: 'capital_history',
          entityId: c.id,
          payload: OutboxWriter.capitalHistoryPayload(c),
          baseUpdatedAt: c.updatedAt,
        );
      }
      for (final s in await _db.select(_db.sales).get()) {
        await outbox.enqueueUpsert(
          entityType: 'sales',
          entityId: s.id,
          payload: OutboxWriter.salePayload(s),
          baseUpdatedAt: s.updatedAt,
        );
      }
      for (final i in await _db.select(_db.saleItems).get()) {
        await outbox.enqueueUpsert(
          entityType: 'sale_items',
          entityId: i.id,
          payload: OutboxWriter.saleItemPayload(i),
          baseUpdatedAt: i.updatedAt,
        );
      }
      for (final e in await _db.select(_db.saleEdits).get()) {
        await outbox.enqueueUpsert(
          entityType: 'sale_edits',
          entityId: e.id,
          payload: OutboxWriter.saleEditPayload(e),
          baseUpdatedAt: e.editedAt.toUtc(),
        );
      }
      for (final ex in await _db.select(_db.expenses).get()) {
        await outbox.enqueueUpsert(
          entityType: 'expenses',
          entityId: ex.id,
          payload: OutboxWriter.expensePayload(ex),
          baseUpdatedAt: ex.updatedAt,
        );
      }
      for (final py in await _db.select(_db.payouts).get()) {
        await outbox.enqueueUpsert(
          entityType: 'payouts',
          entityId: py.id,
          payload: OutboxWriter.payoutPayload(py),
          baseUpdatedAt: py.updatedAt,
        );
      }
      for (final st in await _db.select(_db.settings).get()) {
        await outbox.enqueueUpsert(
          entityType: 'settings',
          entityId: st.id,
          payload: OutboxWriter.settingsPayload(st),
          baseUpdatedAt: st.updatedAt,
        );
      }

      await _saveSyncStateRow(
        lastServerSeq: 0,
        serverInstanceId: liveInstanceId,
        needsServerRelink: false,
        status: 'syncing',
        clearError: true,
      );
    });

    return sync(ignoreBackoff: true);
  }

  /// Runs a full push -> pull synchronization cycle against Laravel + MySQL.
  Future<SyncStateInfo> sync({bool ignoreBackoff = false}) async {
    await loadStatus();
    if (_configService == null) {
      _currentStatus = SyncStatus.disabled;
      return currentState;
    }

    final config = await _configService.loadConfig();
    if (!config.isReadyToSync) {
      _currentStatus = _needsServerRelink
          ? SyncStatus.needsRelink
          : SyncStatus.disabled;
      return currentState;
    }
    if (_needsServerRelink) {
      _currentStatus = SyncStatus.needsRelink;
      return currentState;
    }

    _currentStatus = SyncStatus.syncing;
    _lastError = null;
    final baseUrl = config.apiBaseUrl!;
    final token = config.sanctumToken!;

    try {
      // 1. Push due outbox batches
      await _pushOutboxBatches(config: config, ignoreBackoff: ignoreBackoff);

      // 2. Pull incremental server changes using monotonic server_seq cursor
      await _pullIncrementalChanges(baseUrl: baseUrl, token: token);

      _lastSyncedAt = DateTime.now().toUtc();
      _currentStatus = SyncStatus.success;
      _needsServerRelink = false;
      _pendingOutboxCount = (await _db.select(_db.outboxItems).get()).length;

      await _saveSyncStateRow(
        lastServerSeq: _lastServerSeq,
        serverInstanceId: _serverInstanceId,
        lastSyncedAt: _lastSyncedAt,
        status: 'success',
        needsServerRelink: false,
        clearError: true,
      );

      return currentState;
    } on UnauthorizedApiException catch (e) {
      await _handleUnauthorized(baseUrl, config.serverInstanceId, e.message);
      return currentState;
    } on _ServerInstanceChangedException catch (e) {
      await _markNeedsRelink(e.message);
      return currentState;
    } on ServerOfflineException catch (e) {
      await _applyRetryBackoff(e.message);
      return currentState;
    } catch (e, st) {
      debugPrint('[sync] unexpected error: $e\n$st');
      _currentStatus = SyncStatus.error;
      _lastError = e.toString();
      await _saveSyncStateRow(
        lastServerSeq: _lastServerSeq,
        status: 'error',
        errorMessage: _lastError,
      );
      return currentState;
    }
  }

  Future<void> _pushOutboxBatches({
    required SyncRuntimeConfig config,
    required bool ignoreBackoff,
  }) async {
    final nowUtc = DateTime.now().toUtc();
    final allRows = await _db.select(_db.outboxItems).get();
    final dueRows = allRows.where((item) {
      if (item.status == 'failed') return false;
      if (ignoreBackoff || item.nextRetryAt == null) return true;
      return !item.nextRetryAt!.toUtc().isAfter(nowUtc);
    }).toList();

    dueRows.sort((a, b) {
      final rankA = OutboxWriter.entityOrderRank[a.entityType] ?? 99;
      final rankB = OutboxWriter.entityOrderRank[b.entityType] ?? 99;
      final rankCmp = rankA.compareTo(rankB);
      if (rankCmp != 0) return rankCmp;
      return a.createdAt.compareTo(b.createdAt);
    });

    final uploadedProductImages = <String>{};

    for (var offset = 0; offset < dueRows.length; offset += pushBatchSize) {
      final end = (offset + pushBatchSize < dueRows.length)
          ? offset + pushBatchSize
          : dueRows.length;
      final batch = dueRows.sublist(offset, end);

      final mutations = batch.map((row) {
        final decoded = jsonDecode(row.payloadJson) as Map<String, dynamic>;
        final updatedStr = decoded['updated_at'] as String?;
        final updatedAt = updatedStr != null
            ? DateTime.parse(updatedStr).toUtc()
            : row.createdAt.toUtc();
        return PushMutationItem(
          clientMutationId: row.clientMutationId,
          entityType: row.entityType,
          entityId: row.entityId,
          op: row.op,
          updatedAt: updatedAt,
          payload: decoded,
        );
      }).toList();

      final pushResult = await _apiClient.push(
        baseUrl: config.apiBaseUrl!,
        token: config.sanctumToken!,
        deviceId: config.deviceId,
        serverInstanceId: config.serverInstanceId,
        mutations: mutations,
      );

      if (config.serverInstanceId != null &&
          pushResult.serverInstanceId.isNotEmpty &&
          pushResult.serverInstanceId != config.serverInstanceId) {
        throw const _ServerInstanceChangedException(
          'Sync server instance changed (server replaced or wiped). Sign in and re-upload local data.',
        );
      }

      if (pushResult.serverInstanceId.isNotEmpty) {
        _serverInstanceId = pushResult.serverInstanceId;
        await _configService?.setServerInstanceId(_serverInstanceId);
      }

      final rowByMutationId = {for (final r in batch) r.clientMutationId: r};
      final staleRecordsToApply = <PullSyncRecord>[];

      await _db.transaction(() async {
        for (final ack in pushResult.results) {
          final row = rowByMutationId[ack.clientMutationId];
          if (row == null) continue;

          if (ack.status == 'applied' || ack.status == 'duplicate_ignored') {
            await (_db.delete(
              _db.outboxItems,
            )..where((o) => o.id.equals(row.id))).go();
            if (row.entityType == 'products' &&
                row.op == 'upsert' &&
                ack.status == 'applied') {
              uploadedProductImages.add(row.entityId);
            }
          } else if (ack.status == 'conflict_stale') {
            await (_db.delete(
              _db.outboxItems,
            )..where((o) => o.id.equals(row.id))).go();
            if (ack.serverRecord != null) {
              staleRecordsToApply.add(
                PullSyncRecord.fromJson(ack.serverRecord!),
              );
            }
          } else if (ack.status == 'validation_error') {
            await (_db.update(
              _db.outboxItems,
            )..where((o) => o.id.equals(row.id))).write(
              OutboxItemsCompanion(
                status: const Value('failed'),
                attemptCount: Value(row.attemptCount + 1),
                lastError: Value(ack.error ?? 'Validation rejected by server'),
              ),
            );
          }
        }

        for (final stale in staleRecordsToApply) {
          await _applyPulledRecordInTx(stale, ignorePendingOutbox: true);
        }
      });

      // Upload product photos separately after push confirmation (never bloat JSON)
      for (final prodId in uploadedProductImages) {
        await _uploadProductImageIfPresent(
          baseUrl: config.apiBaseUrl!,
          token: config.sanctumToken!,
          productId: prodId,
        );
      }
    }
  }

  Future<void> _uploadProductImageIfPresent({
    required String baseUrl,
    required String token,
    required String productId,
  }) async {
    final prod = await (_db.select(
      _db.products,
    )..where((p) => p.id.equals(productId))).getSingleOrNull();
    if (prod == null ||
        prod.deletedAt != null ||
        prod.imagePath == null ||
        prod.imagePath!.isEmpty) {
      return;
    }
    try {
      final file = File(prod.imagePath!);
      if (!await file.exists()) return;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return;
      final hash = prod.imageHash ?? sha256.convert(bytes).toString();
      await _apiClient.uploadProductImage(
        baseUrl: baseUrl,
        token: token,
        productId: prod.id,
        jpegBytes: bytes,
        imageHash: hash,
      );
    } catch (_) {
      // Photo upload errors should not corrupt core transactional data sync
    }
  }

  Future<void> _pullIncrementalChanges({
    required String baseUrl,
    required String token,
  }) async {
    var hasMore = true;
    final productsNeedingImageDownload = <(String, String?)>[];

    while (hasMore) {
      final page = await _apiClient.pull(
        baseUrl: baseUrl,
        token: token,
        sinceSeq: _lastServerSeq,
        limit: pullPageLimit,
      );

      if (_serverInstanceId != null &&
          page.serverInstanceId.isNotEmpty &&
          page.serverInstanceId != _serverInstanceId) {
        throw const _ServerInstanceChangedException(
          'Sync server instance changed (server replaced or wiped). Sign in and re-upload local data.',
        );
      }

      if (page.serverInstanceId.isNotEmpty) {
        _serverInstanceId = page.serverInstanceId;
        await _configService?.setServerInstanceId(_serverInstanceId);
      }

      await _db.transaction(() async {
        for (final change in page.changes) {
          final downloadedProdId = await _applyPulledRecordInTx(change);
          if (downloadedProdId != null) {
            productsNeedingImageDownload.add(downloadedProdId);
          }
        }
        _lastServerSeq = page.nextSeq;
        await _saveSyncStateRow(
          lastServerSeq: _lastServerSeq,
          serverInstanceId: _serverInstanceId,
        );
      });

      hasMore = page.hasMore;
      if (page.changes.isEmpty) break;
    }

    // Download missing/changed product photos outside the SQLite write lock
    for (final (prodId, expectedHash) in productsNeedingImageDownload) {
      await _downloadAndCacheProductImage(
        baseUrl: baseUrl,
        token: token,
        productId: prodId,
        expectedHash: expectedHash,
      );
    }
  }

  /// Applies one pulled record using entity-specific conflict rules:
  /// - `sale_edits`, `capital_history`: immutable append-only union merge
  /// - mutable tables: LWW on `updated_at` UTC, respecting newer local outbox mutations
  ///
  /// Returns `(productId, imageHash)` when a product photo needs download.
  Future<(String, String?)?> _applyPulledRecordInTx(
    PullSyncRecord rec, {
    bool ignorePendingOutbox = false,
  }) async {
    final p = rec.payload;
    final remoteUpdatedAt = rec.updatedAt.toUtc();
    final remoteDeletedAt = rec.deletedAt?.toUtc();

    // Check pending local outbox protection for mutable records
    if (!ignorePendingOutbox &&
        rec.entityType != 'sale_edits' &&
        rec.entityType != 'capital_history') {
      final pendingOutbox =
          await (_db.select(_db.outboxItems)..where(
                (o) =>
                    o.entityType.equals(rec.entityType) &
                    o.entityId.equals(rec.entityId) &
                    o.status.equals('pending'),
              ))
              .getSingleOrNull();

      if (pendingOutbox != null) {
        final localTs = (pendingOutbox.baseUpdatedAt ?? pendingOutbox.createdAt)
            .toUtc();
        if (localTs.isAfter(remoteUpdatedAt)) {
          // Local unpushed change is newer -> preserve local row & outbox item
          return null;
        }
        // Remote wins LWW -> discard superseded local pending outbox item
        await (_db.delete(
          _db.outboxItems,
        )..where((o) => o.id.equals(pendingOutbox.id))).go();
      }
    }

    switch (rec.entityType) {
      case 'products':
        final existing = await (_db.select(
          _db.products,
        )..where((t) => t.id.equals(rec.entityId))).getSingleOrNull();
        if (existing != null &&
            existing.updatedAt != null &&
            !remoteUpdatedAt.isAfter(existing.updatedAt!.toUtc())) {
          return null;
        }
        final remoteHash = p['image_hash'] as String?;
        final bool imageRemoved = remoteHash == null || remoteDeletedAt != null;
        String? nextImagePath = imageRemoved ? null : existing?.imagePath;

        if (imageRemoved && existing?.imagePath != null) {
          try {
            final f = File(existing!.imagePath!);
            if (f.existsSync()) f.deleteSync();
          } catch (_) {}
        }

        await _db
            .into(_db.products)
            .insertOnConflictUpdate(
              ProductsCompanion.insert(
                id: Value(rec.entityId),
                name: p['name'] as String,
                defaultPriceCentavos: p['default_price_centavos'] as int,
                capitalCentavos: p['capital_centavos'] as int,
                sortOrder: Value(p['sort_order'] as int? ?? 0),
                archived: Value(p['archived'] as bool? ?? false),
                imagePath: Value(nextImagePath),
                imageHash: Value(remoteHash),
                updatedAt: Value(remoteUpdatedAt),
                deletedAt: Value(remoteDeletedAt),
              ),
            );

        if (!imageRemoved &&
            (existing == null ||
                existing.imageHash != remoteHash ||
                existing.imagePath == null)) {
          return (rec.entityId, remoteHash);
        }
        return null;

      case 'capital_history':
        // Append-only: insert if absent, never overwrite
        final existing = await (_db.select(
          _db.capitalHistory,
        )..where((t) => t.id.equals(rec.entityId))).getSingleOrNull();
        if (existing == null) {
          await _db
              .into(_db.capitalHistory)
              .insert(
                CapitalHistoryCompanion.insert(
                  id: Value(rec.entityId),
                  productId: p['product_id'] as String,
                  oldCentavos: p['old_centavos'] as int,
                  newCentavos: p['new_centavos'] as int,
                  changedAt: DateTime.parse(p['changed_at'] as String),
                  updatedAt: Value(remoteUpdatedAt),
                ),
              );
        }
        return null;

      case 'restock_purchases':
        final existing = await (_db.select(
          _db.restockPurchases,
        )..where((t) => t.id.equals(rec.entityId))).getSingleOrNull();
        if (existing != null &&
            existing.updatedAt != null &&
            !remoteUpdatedAt.isAfter(existing.updatedAt!.toUtc())) {
          return null;
        }
        await _db
            .into(_db.restockPurchases)
            .insertOnConflictUpdate(
              RestockPurchasesCompanion.insert(
                id: Value(rec.entityId),
                date: DateTime.parse(p['date'] as String),
                amountCentavos: p['amount_centavos'] as int,
                note: Value(p['note'] as String?),
                updatedAt: Value(remoteUpdatedAt),
                deletedAt: Value(remoteDeletedAt),
              ),
            );
        return null;

      case 'stock_batches':
        final existing = await (_db.select(
          _db.stockBatches,
        )..where((t) => t.id.equals(rec.entityId))).getSingleOrNull();
        if (existing != null &&
            existing.updatedAt != null &&
            !remoteUpdatedAt.isAfter(existing.updatedAt!.toUtc())) {
          return null;
        }
        await _db
            .into(_db.stockBatches)
            .insertOnConflictUpdate(
              StockBatchesCompanion.insert(
                id: Value(rec.entityId),
                productId: p['product_id'] as String,
                date: DateTime.parse(p['date'] as String),
                initialGrams: p['initial_grams'] as int,
                remainingGrams: p['remaining_grams'] as int,
                costPerKgCentavos: p['cost_per_kg_centavos'] as int,
                totalCostCentavos: p['total_cost_centavos'] as int,
                supplierNote: Value(p['supplier_note'] as String?),
                restockPurchaseId: Value(p['restock_purchase_id'] as String?),
                updatedAt: Value(remoteUpdatedAt),
                deletedAt: Value(remoteDeletedAt),
              ),
            );
        return null;

      case 'sales':
        final existing = await (_db.select(
          _db.sales,
        )..where((t) => t.id.equals(rec.entityId))).getSingleOrNull();
        if (existing != null &&
            existing.updatedAt != null &&
            !remoteUpdatedAt.isAfter(existing.updatedAt!.toUtc())) {
          return null;
        }
        await _db
            .into(_db.sales)
            .insertOnConflictUpdate(
              SalesCompanion.insert(
                id: Value(rec.entityId),
                createdAt: DateTime.parse(p['created_at'] as String),
                exactTotalCentavos: p['exact_total_centavos'] as int,
                chargedCentavos: p['charged_centavos'] as int,
                paidCentavos: p['paid_centavos'] as int,
                changeCentavos: p['change_centavos'] as int,
                voided: Value(p['voided'] as bool? ?? false),
                editedAt: Value(
                  p['edited_at'] != null
                      ? DateTime.parse(p['edited_at'] as String)
                      : null,
                ),
                editCount: Value(p['edit_count'] as int? ?? 0),
                updatedAt: Value(remoteUpdatedAt),
                deletedAt: Value(remoteDeletedAt),
              ),
            );
        return null;

      case 'sale_items':
        final existing = await (_db.select(
          _db.saleItems,
        )..where((t) => t.id.equals(rec.entityId))).getSingleOrNull();
        if (existing != null &&
            existing.updatedAt != null &&
            !remoteUpdatedAt.isAfter(existing.updatedAt!.toUtc())) {
          return null;
        }
        await _db
            .into(_db.saleItems)
            .insertOnConflictUpdate(
              SaleItemsCompanion.insert(
                id: Value(rec.entityId),
                saleId: p['sale_id'] as String,
                productId: p['product_id'] as String,
                productNameSnapshot: p['product_name_snapshot'] as String,
                grams: p['grams'] as int,
                pricePerKgCentavos: p['price_per_kg_centavos'] as int,
                capitalPerKgCentavos: p['capital_per_kg_centavos'] as int,
                updatedAt: Value(remoteUpdatedAt),
                deletedAt: Value(remoteDeletedAt),
              ),
            );
        return null;

      case 'sale_edits':
        // Append-only audit ledger: union-merge by UUID, NEVER overwrite or delete
        final existing = await (_db.select(
          _db.saleEdits,
        )..where((t) => t.id.equals(rec.entityId))).getSingleOrNull();
        if (existing == null) {
          final beforeRaw = p['before_json'];
          final afterRaw = p['after_json'];
          await _db
              .into(_db.saleEdits)
              .insert(
                SaleEditsCompanion.insert(
                  id: Value(rec.entityId),
                  saleId: p['sale_id'] as String,
                  editedAt: DateTime.parse(p['edited_at'] as String),
                  beforeJson: beforeRaw is String
                      ? beforeRaw
                      : jsonEncode(beforeRaw),
                  afterJson: afterRaw is String
                      ? afterRaw
                      : jsonEncode(afterRaw),
                  reason: Value(p['reason'] as String?),
                ),
              );
        }
        return null;

      case 'expenses':
        final existing = await (_db.select(
          _db.expenses,
        )..where((t) => t.id.equals(rec.entityId))).getSingleOrNull();
        if (existing != null &&
            existing.updatedAt != null &&
            !remoteUpdatedAt.isAfter(existing.updatedAt!.toUtc())) {
          return null;
        }
        await _db
            .into(_db.expenses)
            .insertOnConflictUpdate(
              ExpensesCompanion.insert(
                id: Value(rec.entityId),
                date: DateTime.parse(p['date'] as String),
                type: p['type'] as String,
                amountCentavos: p['amount_centavos'] as int,
                note: Value(p['note'] as String?),
                productId: Value(p['product_id'] as String?),
                grams: Value(p['grams'] as int?),
                capitalPerKgCentavos: Value(
                  p['capital_per_kg_centavos'] as int?,
                ),
                updatedAt: Value(remoteUpdatedAt),
                deletedAt: Value(remoteDeletedAt),
              ),
            );
        return null;

      case 'payouts':
        final existing = await (_db.select(
          _db.payouts,
        )..where((t) => t.id.equals(rec.entityId))).getSingleOrNull();
        if (existing != null &&
            existing.updatedAt != null &&
            !remoteUpdatedAt.isAfter(existing.updatedAt!.toUtc())) {
          return null;
        }
        await _db
            .into(_db.payouts)
            .insertOnConflictUpdate(
              PayoutsCompanion.insert(
                id: Value(rec.entityId),
                date: DateTime.parse(p['date'] as String),
                toParentsCentavos: p['to_parents_centavos'] as int,
                salaryCentavos: p['salary_centavos'] as int,
                reserveCentavos: p['reserve_centavos'] as int,
                locked: Value(p['locked'] as bool? ?? false),
                updatedAt: Value(remoteUpdatedAt),
                deletedAt: Value(remoteDeletedAt),
              ),
            );
        return null;

      case 'settings':
        final existingList = await _db.select(_db.settings).get();
        final existing = existingList
            .where((s) => s.id == rec.entityId)
            .firstOrNull;
        if (existing != null &&
            existing.updatedAt != null &&
            !remoteUpdatedAt.isAfter(existing.updatedAt!.toUtc())) {
          return null;
        }
        if (existing == null && existingList.length == 1) {
          final currentLocal = existingList.single;
          if (currentLocal.updatedAt != null &&
              !remoteUpdatedAt.isAfter(currentLocal.updatedAt!.toUtc())) {
            return null;
          }
          await _db.delete(_db.settings).go();
        }
        await _db
            .into(_db.settings)
            .insertOnConflictUpdate(
              SettingsCompanion.insert(
                id: Value(rec.entityId),
                salaryMode: Value(p['salary_mode'] as String),
                salaryPercentBasisPoints: Value(
                  p['salary_percent_basis_points'] as int,
                ),
                fixedDailySalaryCentavos: Value(
                  p['fixed_daily_salary_centavos'] as int,
                ),
                updatedAt: Value(remoteUpdatedAt),
              ),
            );
        return null;
    }
    return null;
  }

  Future<void> _downloadAndCacheProductImage({
    required String baseUrl,
    required String token,
    required String productId,
    required String? expectedHash,
  }) async {
    try {
      final bytes = await _apiClient.downloadProductImage(
        baseUrl: baseUrl,
        token: token,
        productId: productId,
      );
      if (bytes == null || bytes.isEmpty) return;
      final dir = await _getImagesDirectory();
      final targetPath = p_path.join(dir.path, 'product_$productId.jpg');
      await File(targetPath).writeAsBytes(bytes, flush: true);
      final actualHash = expectedHash ?? sha256.convert(bytes).toString();
      await (_db.update(
        _db.products,
      )..where((p) => p.id.equals(productId))).write(
        ProductsCompanion(
          imagePath: Value(targetPath),
          imageHash: Value(actualHash),
        ),
      );
    } catch (_) {
      // Missing/failed image fetch keeps product metadata usable offline
    }
  }

  Future<Directory> _getImagesDirectory() async {
    if (_imagesDirProvider != null) {
      final dir = await _imagesDirProvider();
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir;
    }
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final dir = Directory(p_path.join(appDir.path, 'product_images'));
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } catch (_) {
      final tempDir = Directory(
        p_path.join(Directory.systemTemp.path, 'banana_pos_product_images'),
      );
      if (!await tempDir.exists()) {
        await tempDir.create(recursive: true);
      }
      return tempDir;
    }
  }

  Future<void> _applyRetryBackoff(String message) async {
    final nowUtc = DateTime.now().toUtc();
    final rows = await (_db.select(
      _db.outboxItems,
    )..where((o) => o.status.equals('pending'))).get();

    await _db.transaction(() async {
      for (final row in rows) {
        // Leave items already waiting in a future backoff window untouched.
        if (row.nextRetryAt != null &&
            row.nextRetryAt!.toUtc().isAfter(nowUtc)) {
          continue;
        }
        final nextAttempt = row.attemptCount + 1;
        final expSeconds = min(900, 15 * (1 << min(nextAttempt, 6)));
        final jitterSeconds = _random.nextInt(max(1, expSeconds ~/ 4));
        final retryAt = nowUtc.add(
          Duration(seconds: expSeconds + jitterSeconds),
        );
        await (_db.update(
          _db.outboxItems,
        )..where((o) => o.id.equals(row.id))).write(
          OutboxItemsCompanion(
            attemptCount: Value(nextAttempt),
            nextRetryAt: Value(retryAt),
            lastError: Value(message),
          ),
        );
      }
    });

    _currentStatus = SyncStatus.error;
    _lastError = message;
    _pendingOutboxCount = rows.length;
    await _saveSyncStateRow(
      lastServerSeq: _lastServerSeq,
      status: 'error',
      errorMessage: message,
    );
  }

  Future<void> _handleUnauthorized(
    String baseUrl,
    String? knownInstanceId,
    String originalMessage,
  ) async {
    try {
      final health = await _apiClient.health(baseUrl);
      if (!health.hasUsers ||
          (knownInstanceId != null &&
              health.serverInstanceId.isNotEmpty &&
              health.serverInstanceId != knownInstanceId)) {
        await _configService?.clearSession();
        await _markNeedsRelink(
          'Server appears empty or replaced. Sign up / sign in and re-upload local data.',
        );
        return;
      }
    } catch (_) {
      // Health ping unreachable -> treat as session relink needed without touching data
    }
    await _configService?.clearSession();
    await _markNeedsRelink(originalMessage);
  }

  Future<void> _markNeedsRelink(String message) async {
    _needsServerRelink = true;
    _currentStatus = SyncStatus.needsRelink;
    _lastError = message;
    await _saveSyncStateRow(
      lastServerSeq: _lastServerSeq,
      needsServerRelink: true,
      status: 'relink',
      errorMessage: message,
    );
  }

  Future<void> _saveSyncStateRow({
    int? lastServerSeq,
    String? serverInstanceId,
    DateTime? lastSyncedAt,
    String? status,
    bool? needsServerRelink,
    String? errorMessage,
    bool clearError = false,
  }) async {
    final existing = await (_db.select(
      _db.syncStates,
    )..where((s) => s.id.equals(1))).getSingleOrNull();

    await _db
        .into(_db.syncStates)
        .insertOnConflictUpdate(
          SyncStatesCompanion.insert(
            id: const Value(1),
            lastServerSeq: Value(lastServerSeq ?? existing?.lastServerSeq ?? 0),
            serverInstanceId: Value(
              serverInstanceId ?? existing?.serverInstanceId,
            ),
            lastSyncedAt: Value(lastSyncedAt ?? existing?.lastSyncedAt),
            lastSyncStatus: Value(status ?? existing?.lastSyncStatus),
            needsServerRelink: Value(
              needsServerRelink ?? existing?.needsServerRelink ?? false,
            ),
            lastErrorMessage: Value(
              clearError ? null : (errorMessage ?? existing?.lastErrorMessage),
            ),
          ),
        );
  }
}

class _ServerInstanceChangedException implements Exception {
  final String message;
  const _ServerInstanceChangedException(this.message);
}
