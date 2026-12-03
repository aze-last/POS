import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pos/data/database/app_database.dart';
import 'package:pos/data/repositories/payout_repository.dart';
import 'package:pos/data/services/backup_service.dart';
import 'package:pos/data/services/laravel_api_client.dart';
import 'package:pos/data/services/sync_config_service.dart';
import 'package:pos/presentation/providers/backup_providers.dart';
import 'package:pos/presentation/providers/database_provider.dart';
import 'package:pos/presentation/providers/sync_providers.dart';
import 'package:pos/presentation/screens/settings/settings_screen.dart';

class _TestPrefsStore implements SyncPrefsStore {
  final Map<String, String> _map = {};
  @override
  Future<String?> getString(String key) async => _map[key];
  @override
  Future<void> setString(String key, String value) async => _map[key] = value;
  @override
  Future<void> remove(String key) async => _map.remove(key);
}

class _TestTokenStore implements SecureTokenStore {
  String? token;
  @override
  Future<String?> readToken() async => token;
  @override
  Future<void> writeToken(String t) async => token = t;
  @override
  Future<void> deleteToken() async => token = null;
}

class TestBackupService extends BackupService {
  DateTime? lastBackup;
  bool shareCalled = false;
  bool restoreCalled = false;

  TestBackupService(super.db, {this.lastBackup});

  @override
  Future<DateTime?> getLastBackupTime() async => lastBackup;

  @override
  Future<void> shareBackupFile() async {
    shareCalled = true;
    lastBackup = DateTime.now();
  }

  @override
  Future<bool> pickAndRestoreBackupFile() async {
    restoreCalled = true;
    return true;
  }
}

void main() {
  late AppDatabase db;
  late PayoutRepository payoutRepo;
  late TestBackupService testBackupService;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    payoutRepo = PayoutRepository(db);
    testBackupService = TestBackupService(db);
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildTestWidget({TestBackupService? backupService}) {
    final service = backupService ?? testBackupService;
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        backupServiceProvider.overrideWithValue(service),
      ],
      child: const MaterialApp(home: SettingsScreen()),
    );
  }

  Future<void> cleanUpWidget(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 50));
  }

  group('SettingsScreen & BackupView Widget Tests', () {
    testWidgets(
      'renders default settings and weekly backup reminder when unbacked',
      (tester) async {
        await tester.pumpWidget(buildTestWidget());
        await tester.pumpAndSettle();

        expect(find.text('Settings & Backup'), findsOneWidget);
        expect(find.text('Daily Salary Calculation Mode'), findsOneWidget);
        expect(find.text('% of Net Profit'), findsOneWidget);
        expect(find.text('Fixed Daily (₱)'), findsOneWidget);

        // Default percent is 30%
        expect(find.text('30'), findsOneWidget);

        // Weekly backup reminder banner
        expect(find.text('Weekly Backup Recommended'), findsOneWidget);
        expect(find.text('Export & Share Backup'), findsOneWidget);
        expect(find.text('Restore from Backup File'), findsOneWidget);

        await cleanUpWidget(tester);
      },
    );

    testWidgets('saves updated salary percent in database', (tester) async {
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      // Clear percent and type 35
      final percentField = find.widgetWithText(
        TextFormField,
        'Salary Percentage (%)',
      );
      expect(percentField, findsOneWidget);
      await tester.enterText(percentField, '35');
      await tester.pumpAndSettle();

      // Tap Save
      await tester.tap(find.text('Save Salary Mode'));
      await tester.pumpAndSettle();

      // Verify SnackBar
      expect(find.text('Salary settings saved successfully!'), findsOneWidget);

      // Verify DB settings
      final setting = await payoutRepo.getSettings();
      expect(setting.salaryMode, equals('percent'));
      expect(setting.salaryPercentBasisPoints, equals(3500));

      await cleanUpWidget(tester);
    });

    testWidgets('switches to fixed daily salary mode and saves centavos', (
      tester,
    ) async {
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      // Tap 'Fixed Daily (₱)' segment
      await tester.tap(find.text('Fixed Daily (₱)'));
      await tester.pumpAndSettle();

      // Enter 450.50 pesos
      final fixedField = find.widgetWithText(
        TextFormField,
        'Fixed Daily Salary (₱)',
      );
      expect(fixedField, findsOneWidget);
      await tester.enterText(fixedField, '450.50');
      await tester.pumpAndSettle();

      // Tap Save
      await tester.tap(find.text('Save Salary Mode'));
      await tester.pumpAndSettle();

      expect(find.text('Salary settings saved successfully!'), findsOneWidget);

      final setting = await payoutRepo.getSettings();
      expect(setting.salaryMode, equals('fixed'));
      expect(setting.fixedDailySalaryCentavos, equals(45050));

      await cleanUpWidget(tester);
    });

    testWidgets('triggers export and refreshes status', (tester) async {
      await tester.pumpWidget(buildTestWidget());
      await tester.pumpAndSettle();

      // Scroll to reveal backup buttons
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -400),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Export & Share Backup'));
      await tester.pumpAndSettle();

      expect(testBackupService.shareCalled, isTrue);
      expect(find.text('Backup file ready and shared!'), findsOneWidget);

      await cleanUpWidget(tester);
    });

    testWidgets(
      'restores database only upon explicit confirmation in warning dialog',
      (tester) async {
        await tester.pumpWidget(buildTestWidget());
        await tester.pumpAndSettle();

        // Scroll to reveal backup buttons
        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -400),
        );
        await tester.pumpAndSettle();

        // 1. Tap restore button
        await tester.tap(find.text('Restore from Backup File'));
        await tester.pumpAndSettle();

        // 2. Verify warning dialog content
        expect(find.text('Restore Database?'), findsOneWidget);
        expect(
          find.textContaining(
            'Restoring will OVERWRITE and completely replace',
          ),
          findsOneWidget,
        );

        // 3. Cancel first
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(testBackupService.restoreCalled, isFalse);

        // 4. Open dialog again and confirm
        await tester.tap(find.text('Restore from Backup File'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Yes, Overwrite & Restore'));
        await tester.pumpAndSettle();

        expect(testBackupService.restoreCalled, isTrue);
        expect(find.text('Database successfully restored!'), findsOneWidget);

        await cleanUpWidget(tester);
      },
    );

    testWidgets(
      're-syncs controller fields when settings stream updates externally',
      (tester) async {
        await tester.pumpWidget(buildTestWidget());
        await tester.pumpAndSettle();

        expect(find.text('30'), findsOneWidget);

        // Update settings in database directly
        await payoutRepo.updateSettings(
          salaryMode: 'percent',
          salaryPercentBasisPoints: 4500,
          fixedDailySalaryCentavos: 0,
        );
        await tester.pumpAndSettle();

        expect(find.text('45'), findsOneWidget);

        await cleanUpWidget(tester);
      },
    );

    testWidgets(
      'renders multi-device sync card with offline status when unconfigured',
      (tester) async {
        await tester.pumpWidget(buildTestWidget());
        await tester.pumpAndSettle();

        expect(find.text('Multi-Device Sync'), findsOneWidget);
        expect(
          find.text('Offline only. Sync server not configured.'),
          findsOneWidget,
        );
        expect(find.text('Configure Sync Server'), findsOneWidget);

        await cleanUpWidget(tester);
      },
    );

    testWidgets(
      'configures API base URL at runtime, creates account, and triggers full re-upload recovery',
      (tester) async {
        final prefs = _TestPrefsStore();
        final tokens = _TestTokenStore();
        final configService = SyncConfigService(
          prefsStore: prefs,
          tokenStore: tokens,
        );
        bool pushCalled = false;

        final mockHttp = MockClient((request) async {
          if (request.url.path == '/api/v1/health') {
            return http.Response(
              jsonEncode({
                'status': 'ok',
                'server_instance_id': 'srv-fresh-1',
                'api_version': '1',
                'has_users': false,
              }),
              200,
            );
          }
          if (request.url.path == '/api/v1/auth/register') {
            return http.Response(
              jsonEncode({
                'token': '1|new-sanctum-token',
                'server_instance_id': 'srv-fresh-1',
                'user': {
                  'uuid': 'u-1',
                  'email': 'stall@example.com',
                  'name': 'Stall Owner',
                },
              }),
              201,
            );
          }
          if (request.url.path == '/api/v1/sync/push') {
            pushCalled = true;
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final muts = (body['mutations'] as List)
                .cast<Map<String, dynamic>>();
            return http.Response(
              jsonEncode({
                'server_instance_id': 'srv-fresh-1',
                'server_seq': 7,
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
                'server_instance_id': 'srv-fresh-1',
                'next_seq': 7,
                'has_more': false,
                'changes': [],
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              databaseProvider.overrideWithValue(db),
              backupServiceProvider.overrideWithValue(testBackupService),
              syncConfigServiceProvider.overrideWithValue(configService),
              laravelApiClientProvider.overrideWithValue(
                LaravelApiClient(httpClient: mockHttp),
              ),
            ],
            child: const MaterialApp(home: SettingsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Configure Server URL at runtime
        await tester.scrollUntilVisible(
          find.text('Configure Sync Server'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Configure Sync Server'));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('sync_url_field')),
          'https://pos-api.example.com',
        );
        await tester.tap(find.text('Test & Save'));
        await tester.pumpAndSettle();

        expect(find.text('Create Account'), findsOneWidget);

        // 2. Create Account on fresh server
        await tester.tap(find.text('Create Account'));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('sync_name_field')),
          'Stall Owner',
        );
        await tester.enterText(
          find.byKey(const Key('sync_email_field')),
          'stall@example.com',
        );
        await tester.enterText(
          find.byKey(const Key('sync_password_field')),
          'password123',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Create Account'));
        await tester.pumpAndSettle();

        expect(find.text('Sync Now'), findsOneWidget);
        expect(find.text('Re-upload All Data'), findsOneWidget);
        expect(tokens.token, equals('1|new-sanctum-token'));

        // 3. Re-upload All Data
        await tester.tap(find.text('Re-upload All Data'));
        await tester.pumpAndSettle();

        expect(find.text('Re-upload All Local Data?'), findsOneWidget);
        await tester.tap(find.text('Upload All'));
        await tester.pumpAndSettle();

        expect(pushCalled, isTrue);

        await cleanUpWidget(tester);
      },
    );
  });
}
