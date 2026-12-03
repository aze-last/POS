import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pos/data/database/app_database.dart';
import 'package:pos/data/database/outbox_writer.dart';
import 'package:pos/data/repositories/product_repository.dart';
import 'package:pos/data/repositories/sale_repository.dart';
import 'package:pos/data/services/laravel_api_client.dart';
import 'package:pos/data/services/sync_config_service.dart';
import 'package:pos/data/services/sync_service.dart';
import 'package:pos/domain/models/weight.dart';

class _MemPrefs implements SyncPrefsStore {
  final Map<String, String> data = {};
  @override
  Future<String?> getString(String key) async => data[key];
  @override
  Future<void> setString(String key, String value) async => data[key] = value;
  @override
  Future<void> remove(String key) async => data.remove(key);
}

class _MemTokenStore implements SecureTokenStore {
  String? token;
  @override
  Future<String?> readToken() async => token;
  @override
  Future<void> writeToken(String t) async => token = t;
  @override
  Future<void> deleteToken() async => token = null;
}

void main() {
  late AppDatabase db;
  late _MemPrefs prefs;
  late _MemTokenStore tokenStore;
  late SyncConfigService configService;
  late Directory tempImgDir;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    prefs = _MemPrefs();
    tokenStore = _MemTokenStore();
    configService = SyncConfigService(
      prefsStore: prefs,
      tokenStore: tokenStore,
    );
    tempImgDir = await Directory.systemTemp.createTemp('pos_sync_img_');
  });

  tearDown(() async {
    await db.close();
    if (await tempImgDir.exists()) {
      await tempImgDir.delete(recursive: true);
    }
  });

  Future<void> configureAuthenticatedSession({
    String instanceId = 'srv-1',
    String token = '1|sanctum-token',
  }) async {
    await configService.setApiBaseUrl('https://api.example.com');
    await configService.saveSession(
      token: token,
      userUuid: 'user-uuid-1',
      userEmail: 'stall@example.com',
      userName: 'Stall Owner',
      serverInstanceId: instanceId,
    );
  }

  group('SyncService Laravel + MySQL Engine Tests', () {
    test('reports disabled status when sync server is unconfigured', () async {
      final service = SyncService(db, configService);
      final state = await service.loadStatus();
      expect(state.status, equals(SyncStatus.disabled));
      expect(state.isConfigured, isFalse);

      final result = await service.sync();
      expect(result.status, equals(SyncStatus.disabled));
    });

    test(
      'enqueueOutbox writes and coalesces mutable outboxItems cleanly',
      () async {
        final service = SyncService(db, configService);
        final uuid = service.generateUuid();
        await service.enqueueOutbox(
          entityType: 'products',
          entityId: uuid,
          op: 'upsert',
          payload: {'id': uuid, 'name': 'Cardava'},
        );
        final first = (await db.select(db.outboxItems).get()).single;

        await service.enqueueOutbox(
          entityType: 'products',
          entityId: uuid,
          op: 'upsert',
          payload: {'id': uuid, 'name': 'Cardava v2'},
        );
        final after = await db.select(db.outboxItems).get();
        expect(after.length, equals(1));
        expect(after.single.payloadJson, contains('Cardava v2'));
        expect(
          after.single.clientMutationId,
          isNot(equals(first.clientMutationId)),
        );
      },
    );

    test('pushes outbox in topological FK order, handles duplicate_ignored idempotency, and persists server_seq', () async {
      await configureAuthenticatedSession(instanceId: 'srv-1');
      final saleRepo = SaleRepository(db);
      final cardava = (await db.getAllActiveProducts()).first;

      // Complete a sale -> enqueues sales + sale_items inside same TX
      await saleRepo.completeSale(
        lines: [
          SaleLineInput(
            productId: cardava.id,
            productName: cardava.name,
            weight: Weight.fromGrams(1000),
            pricePerKgCentavos: 3000,
            capitalPerKgCentavos: 2000,
          ),
        ],
        chargedCentavos: 3000,
        paidCentavos: 3000,
      );

      final pushedOrders = <List<String>>[];
      final seenSinceSeq = <String>[];

      final mockClient = MockClient((request) async {
        expect(
          request.headers['Authorization'],
          equals('Bearer 1|sanctum-token'),
        );
        if (request.url.path == '/api/v1/sync/push') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final mutations = (body['mutations'] as List)
              .cast<Map<String, dynamic>>();
          pushedOrders.add(
            mutations.map((m) => m['entity_type'] as String).toList(),
          );
          // Acknowledge 1st as applied and 2nd as duplicate_ignored (idempotent retry)
          final acks = [
            for (int i = 0; i < mutations.length; i++)
              {
                'client_mutation_id': mutations[i]['client_mutation_id'],
                'entity_type': mutations[i]['entity_type'],
                'entity_id': mutations[i]['entity_id'],
                'status': i == 0 ? 'applied' : 'duplicate_ignored',
                'server_seq': 10 + i,
              },
          ];
          return http.Response(
            jsonEncode({
              'server_instance_id': 'srv-1',
              'server_seq': 11,
              'results': acks,
            }),
            200,
          );
        }
        if (request.url.path == '/api/v1/sync/pull') {
          seenSinceSeq.add(request.url.queryParameters['since_seq'] ?? '');
          return http.Response(
            jsonEncode({
              'server_instance_id': 'srv-1',
              'next_seq': 42,
              'has_more': false,
              'changes': [],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final service = SyncService(
        db,
        configService,
        LaravelApiClient(httpClient: mockClient),
        () async => tempImgDir,
        Random(0),
      );

      final result = await service.sync();
      expect(result.status, equals(SyncStatus.success));
      expect(result.lastServerSeq, equals(42));
      expect(result.pendingOutboxCount, equals(0));
      expect(pushedOrders.single, equals(['sales', 'sale_items']));
      expect(await db.select(db.outboxItems).get(), isEmpty);

      // New SyncService instance must resume from persisted server_seq = 42!
      final service2 = SyncService(
        db,
        configService,
        LaravelApiClient(httpClient: mockClient),
        () async => tempImgDir,
      );
      final res2 = await service2.sync();
      expect(res2.status, equals(SyncStatus.success));
      expect(seenSinceSeq, equals(['0', '42']));
    });

    test('backs off safely during 10pm-8am server downtime without dropping outbox rows', () async {
      await configureAuthenticatedSession(instanceId: 'srv-1');
      final prodRepo = ProductRepository(db);
      await prodRepo.createProduct(
        name: 'Lakatan',
        defaultPriceCentavos: 4500,
        capitalCentavos: 3000,
      );

      int pushAttempts = 0;
      bool serverAwake = false;

      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/v1/sync/push') {
          pushAttempts++;
          if (!serverAwake) {
            return http.Response('Service Unavailable', 503);
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final muts = (body['mutations'] as List).cast<Map<String, dynamic>>();
          return http.Response(
            jsonEncode({
              'server_instance_id': 'srv-1',
              'server_seq': 5,
              'results': [
                for (final m in muts)
                  {
                    'client_mutation_id': m['client_mutation_id'],
                    'entity_type': m['entity_type'],
                    'entity_id': m['entity_id'],
                    'status': 'applied',
                  },
              ],
            }),
            200,
          );
        }
        if (!serverAwake) {
          return http.Response('Service Unavailable', 503);
        }
        return http.Response(
          jsonEncode({
            'server_instance_id': 'srv-1',
            'next_seq': 5,
            'has_more': false,
            'changes': [],
          }),
          200,
        );
      });

      final service = SyncService(
        db,
        configService,
        LaravelApiClient(httpClient: mockClient),
        () async => tempImgDir,
        Random(0),
      );

      // Overnight failure increments attemptCount and sets future nextRetryAt
      final offlineRes = await service.sync();
      expect(offlineRes.status, equals(SyncStatus.error));
      final outbox = await db.select(db.outboxItems).get();
      expect(outbox.length, equals(1));
      expect(outbox.single.attemptCount, equals(1));
      expect(outbox.single.nextRetryAt, isNotNull);
      expect(pushAttempts, equals(1));

      // Automatic background sync respects backoff window (does not re-push yet)
      final silentSkipped = await service.sync();
      expect(pushAttempts, equals(1));
      expect(silentSkipped.status, equals(SyncStatus.error));
      final stillOnce = await db.select(db.outboxItems).get();
      expect(stillOnce.single.attemptCount, equals(1));

      // Morning 8am recovery + manual ignoreBackoff drains outbox cleanly
      serverAwake = true;
      final morningRes = await service.sync(ignoreBackoff: true);
      expect(morningRes.status, equals(SyncStatus.success));
      expect(pushAttempts, equals(2));
      expect(await db.select(db.outboxItems).get(), isEmpty);
    });

    test('enforces LWW conflict rules, protects newer local outbox edits, unions append-only sale_edits, and applies soft-deletes', () async {
      await configureAuthenticatedSession(instanceId: 'srv-1');
      final prodRepo = ProductRepository(db);
      final saleRepo = SaleRepository(db);
      final cardava = (await prodRepo.getActiveProducts()).first;
      final binanggay = (await prodRepo.getActiveProducts())[1];

      // Local pending edit on Binanggay (newer than remote)
      final nowUtc = DateTime.now().toUtc();
      final localNewerUpdated = nowUtc.add(const Duration(minutes: 30));
      await (db.update(
        db.products,
      )..where((p) => p.id.equals(binanggay.id))).write(
        ProductsCompanion(
          defaultPriceCentavos: const Value(4200),
          updatedAt: Value(localNewerUpdated),
        ),
      );
      await OutboxWriter(db).enqueueUpsert(
        entityType: 'products',
        entityId: binanggay.id,
        payload: OutboxWriter.productPayload(
          (await prodRepo.getProductById(binanggay.id))!,
        ),
        baseUpdatedAt: localNewerUpdated,
      );

      // Create a sale locally so remote concurrent sale_edit can reference it
      final saleRes = await saleRepo.completeSale(
        lines: [
          SaleLineInput(
            productId: cardava.id,
            productName: cardava.name,
            weight: Weight.fromGrams(1000),
            pricePerKgCentavos: 3000,
            capitalPerKgCentavos: 2000,
          ),
        ],
        chargedCentavos: 3000,
        paidCentavos: 3000,
      );
      // Clear push queue for clean pull-conflict isolation
      await db.delete(db.outboxItems).go();

      final staleBinanggayTs = nowUtc.add(const Duration(minutes: 10));
      final newerCardavaTs = nowUtc.add(const Duration(hours: 1));
      final remoteProductUuid = serviceUuid();
      final remoteEditUuid = serviceUuid();
      final deletedExpenseUuid = serviceUuid();

      // Seed an expense that remote deletes
      await db
          .into(db.expenses)
          .insert(
            ExpensesCompanion.insert(
              id: Value(deletedExpenseUuid),
              date: DateTime.utc(2026, 12, 3, 9, 0),
              type: 'transport',
              amountCentavos: 5000,
              updatedAt: Value(DateTime.utc(2026, 12, 3, 9, 0)),
            ),
          );

      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/v1/sync/push') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final muts = (body['mutations'] as List).cast<Map<String, dynamic>>();
          // Keep Binanggay pending by ignoring or test pull-before-push?
          // Simulate push returning empty/server_offline? Wait: test pull
          // directly by returning conflict/applied. Better: don't consume pending outbox
          // by testing newer local edit already pushed? No, test pull protection by
          // simulating Binanggay outbox item with future nextRetryAt (skipped by push)!
          return http.Response(
            jsonEncode({
              'server_instance_id': 'srv-1',
              'server_seq': 10,
              'results': [
                for (final m in muts)
                  {
                    'client_mutation_id': m['client_mutation_id'],
                    'entity_type': m['entity_type'],
                    'entity_id': m['entity_id'],
                    'status': 'applied',
                  },
              ],
            }),
            200,
          );
        }
        if (request.url.path == '/api/v1/sync/pull') {
          return http.Response(
            jsonEncode({
              'server_instance_id': 'srv-1',
              'next_seq': 100,
              'has_more': false,
              'changes': [
                // 1. Stale update to Binanggay (11:00 < local 12:00) -> MUST be ignored
                {
                  'server_seq': 90,
                  'entity_type': 'products',
                  'entity_id': binanggay.id,
                  'updated_at': staleBinanggayTs.toIso8601String(),
                  'deleted_at': null,
                  'payload': {
                    'id': binanggay.id,
                    'name': 'Binanggay Stale Remote',
                    'default_price_centavos': 1000,
                    'capital_centavos': 900,
                    'sort_order': 1,
                    'archived': false,
                  },
                },
                // 2. Newer remote update to Cardava (13:00 > local) -> MUST apply
                {
                  'server_seq': 91,
                  'entity_type': 'products',
                  'entity_id': cardava.id,
                  'updated_at': newerCardavaTs.toIso8601String(),
                  'deleted_at': null,
                  'payload': {
                    'id': cardava.id,
                    'name': 'Cardava Remote Price',
                    'default_price_centavos': 3600,
                    'capital_centavos': 2000,
                    'sort_order': 0,
                    'archived': false,
                  },
                },
                // 3. New remote product -> inserted
                {
                  'server_seq': 92,
                  'entity_type': 'products',
                  'entity_id': remoteProductUuid,
                  'updated_at': newerCardavaTs.toIso8601String(),
                  'deleted_at': null,
                  'payload': {
                    'id': remoteProductUuid,
                    'name': 'Senorita',
                    'default_price_centavos': 5000,
                    'capital_centavos': 3200,
                    'sort_order': 9,
                    'archived': false,
                  },
                },
                // 4. Append-only remote sale_edit -> union merged
                {
                  'server_seq': 93,
                  'entity_type': 'sale_edits',
                  'entity_id': remoteEditUuid,
                  'updated_at': newerCardavaTs.toIso8601String(),
                  'deleted_at': null,
                  'payload': {
                    'id': remoteEditUuid,
                    'sale_id': saleRes.sale.id,
                    'edited_at': newerCardavaTs.toIso8601String(),
                    'before_json': {'charged_centavos': 3000},
                    'after_json': {'charged_centavos': 2900},
                    'reason': 'Other device edit',
                  },
                },
                // 5. Remote soft-delete tombstone for expense
                {
                  'server_seq': 94,
                  'entity_type': 'expenses',
                  'entity_id': deletedExpenseUuid,
                  'updated_at': newerCardavaTs.toIso8601String(),
                  'deleted_at': newerCardavaTs.toIso8601String(),
                  'payload': {
                    'id': deletedExpenseUuid,
                    'date': DateTime.utc(2026, 12, 3, 9, 0).toIso8601String(),
                    'type': 'transport',
                    'amount_centavos': 5000,
                  },
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      // Delay Binanggay outbox item slightly so push skips it and pull must protect local!
      await db
          .update(db.outboxItems)
          .write(
            OutboxItemsCompanion(
              nextRetryAt: Value(
                DateTime.now().toUtc().add(const Duration(minutes: 5)),
              ),
            ),
          );

      final service = SyncService(
        db,
        configService,
        LaravelApiClient(httpClient: mockClient),
        () async => tempImgDir,
      );

      final res = await service.sync();
      expect(res.status, equals(SyncStatus.success));

      final localBinanggay = (await prodRepo.getProductById(binanggay.id))!;
      expect(localBinanggay.defaultPriceCentavos, equals(4200));
      expect(localBinanggay.name, equals('Binanggay'));

      final localCardava = (await prodRepo.getProductById(cardava.id))!;
      expect(localCardava.name, equals('Cardava Remote Price'));
      expect(localCardava.defaultPriceCentavos, equals(3600));

      final addedRemote = await prodRepo.getProductById(remoteProductUuid);
      expect(addedRemote?.name, equals('Senorita'));

      final edits = await saleRepo.getSaleEdits(saleRes.sale.id);
      expect(edits.length, equals(1));
      expect(edits.single.reason, equals('Other device edit'));

      final tombstonedExp = await (db.select(
        db.expenses,
      )..where((e) => e.id.equals(deletedExpenseUuid))).getSingle();
      expect(tombstonedExp.deletedAt, isNotNull);
    });

    test('detects replaced empty server (401 + has_users=false) without data loss and re-uploads all local data to recreated account', () async {
      await configureAuthenticatedSession(instanceId: 'old-srv');
      final prodRepo = ProductRepository(db);
      final saleRepo = SaleRepository(db);
      final cardava = (await prodRepo.getActiveProducts()).first;
      await saleRepo.completeSale(
        lines: [
          SaleLineInput(
            productId: cardava.id,
            productName: cardava.name,
            weight: Weight.fromGrams(1000),
            pricePerKgCentavos: 3000,
            capitalPerKgCentavos: 2000,
          ),
        ],
        chargedCentavos: 3000,
        paidCentavos: 3000,
      );

      bool wipedServerRecovered = false;
      final reuploadedEntities = <String>[];

      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/v1/health') {
          return http.Response(
            jsonEncode({
              'status': 'ok',
              'server_instance_id': 'new-empty-srv',
              'api_version': '1',
              'has_users': wipedServerRecovered,
            }),
            200,
          );
        }
        if (request.url.path == '/api/v1/auth/register') {
          wipedServerRecovered = true;
          return http.Response(
            jsonEncode({
              'token': '2|recreated-sanctum-token',
              'server_instance_id': 'new-empty-srv',
              'user': {
                'uuid': 'new-user-uuid',
                'email': 'owner@stall.local',
                'name': 'Owner',
              },
            }),
            201,
          );
        }
        if (!wipedServerRecovered) {
          return http.Response('{"message":"Unauthenticated."}', 401);
        }
        if (request.url.path == '/api/v1/sync/push') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final muts = (body['mutations'] as List).cast<Map<String, dynamic>>();
          for (final m in muts) {
            reuploadedEntities.add(m['entity_type'] as String);
          }
          return http.Response(
            jsonEncode({
              'server_instance_id': 'new-empty-srv',
              'server_seq': 50,
              'results': [
                for (final m in muts)
                  {
                    'client_mutation_id': m['client_mutation_id'],
                    'entity_type': m['entity_type'],
                    'entity_id': m['entity_id'],
                    'status': 'applied',
                  },
              ],
            }),
            200,
          );
        }
        if (request.url.path == '/api/v1/sync/pull') {
          return http.Response(
            jsonEncode({
              'server_instance_id': 'new-empty-srv',
              'next_seq': 50,
              'has_more': false,
              'changes': [],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final service = SyncService(
        db,
        configService,
        LaravelApiClient(httpClient: mockClient),
        () async => tempImgDir,
      );

      // 1. Old server replaced by empty server -> 401 triggers needsRelink safely
      final relinkState = await service.sync();
      expect(relinkState.status, equals(SyncStatus.needsRelink));
      expect(relinkState.needsServerRelink, isTrue);

      // All local data stays 100% intact
      expect((await db.select(db.products).get()).length, equals(6));
      expect((await db.select(db.sales).get()).length, equals(1));

      // 2. User recreates account on empty server
      final authed = await service.register(
        name: 'Owner',
        email: 'owner@stall.local',
        password: 'password123',
      );
      expect(authed.userEmail, equals('owner@stall.local'));
      expect(authed.serverInstanceId, equals('new-empty-srv'));

      // 3. Full re-upload drains ALL local tables in topological FK order
      final finalState = await service.reuploadAllLocalData();
      expect(finalState.status, equals(SyncStatus.success));
      expect(finalState.pendingOutboxCount, equals(0));
      expect(
        reuploadedEntities,
        containsAll(['products', 'sales', 'sale_items', 'settings']),
      );
      expect(
        reuploadedEntities.indexOf('products'),
        lessThan(reuploadedEntities.indexOf('sales')),
      );
      expect(
        reuploadedEntities.indexOf('sales'),
        lessThan(reuploadedEntities.indexOf('sale_items')),
      );
    });
  });
}

int _uuidCounter = 1;
String serviceUuid() =>
    '11111111-1111-4111-8111-${(_uuidCounter++).toString().padLeft(12, '0')}';
