import 'package:flutter_test/flutter_test.dart';
import 'package:pos/data/services/sync_config_service.dart';

class _InMemoryPrefsStore implements SyncPrefsStore {
  final Map<String, String> _data = {};

  @override
  Future<String?> getString(String key) async => _data[key];

  @override
  Future<void> setString(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    _data.remove(key);
  }
}

class _InMemoryTokenStore implements SecureTokenStore {
  String? _token;
  int readCount = 0;
  int writeCount = 0;
  int deleteCount = 0;

  @override
  Future<String?> readToken() async {
    readCount++;
    return _token;
  }

  @override
  Future<void> writeToken(String token) async {
    writeCount++;
    _token = token;
  }

  @override
  Future<void> deleteToken() async {
    deleteCount++;
    _token = null;
  }
}

void main() {
  group('SyncConfigService.validateApiBaseUrl', () {
    test('accepts valid https API base URLs with or without subpath', () {
      expect(
        SyncConfigService.validateApiBaseUrl('https://pos.example.com'),
        isNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl('  https://pos.example.com/  '),
        isNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl('https://api.example.com/banana'),
        isNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl('https://pos.example.com:8443'),
        isNull,
      );
    });

    test('rejects empty, http, credentialed, query, fragment, and DB URLs', () {
      expect(SyncConfigService.validateApiBaseUrl(''), isNotNull);
      expect(SyncConfigService.validateApiBaseUrl('   '), isNotNull);
      expect(
        SyncConfigService.validateApiBaseUrl('http://pos.example.com'),
        isNotNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl('pos.example.com'),
        isNotNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl(
          'https://user:pass@pos.example.com',
        ),
        isNotNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl('https://pos.example.com?token=1'),
        isNotNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl('https://pos.example.com#frag'),
        isNotNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl(
          'mysql://root:secret@db.example.com:3306/pos',
        ),
        isNotNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl('https://db.example.com:3306'),
        isNotNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl('https://db.example.com:5432'),
        isNotNull,
      );
    });

    test('allows http localhost only when explicitly opted in for tests', () {
      expect(
        SyncConfigService.validateApiBaseUrl('http://127.0.0.1:8000'),
        isNotNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl(
          'http://127.0.0.1:8000',
          allowHttpLocalhost: true,
        ),
        isNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl(
          'http://localhost:8000',
          allowHttpLocalhost: true,
        ),
        isNull,
      );
      expect(
        SyncConfigService.validateApiBaseUrl(
          'http://example.com',
          allowHttpLocalhost: true,
        ),
        isNotNull,
      );
    });
  });

  group('SyncConfigService persistence and secure token storage', () {
    late _InMemoryPrefsStore prefs;
    late _InMemoryTokenStore tokenStore;
    late SyncConfigService service;

    setUp(() {
      prefs = _InMemoryPrefsStore();
      tokenStore = _InMemoryTokenStore();
      service = SyncConfigService(prefsStore: prefs, tokenStore: tokenStore);
    });

    test(
      'starts unconfigured with persistent UUID deviceId on first load',
      () async {
        final cfg1 = await service.loadConfig();
        expect(cfg1.isServerConfigured, isFalse);
        expect(cfg1.isAuthenticated, isFalse);
        expect(cfg1.isReadyToSync, isFalse);
        expect(cfg1.deviceId, isNotEmpty);

        final cfg2 = await service.loadConfig();
        expect(cfg2.deviceId, equals(cfg1.deviceId));
      },
    );

    test(
      'persists normalized API base URL at runtime and validates input',
      () async {
        await service.setApiBaseUrl('  https://stall.example.com/api-host/  ');
        final cfg = await service.loadConfig();
        expect(cfg.apiBaseUrl, equals('https://stall.example.com/api-host'));
        expect(cfg.isServerConfigured, isTrue);

        expect(
          () => service.setApiBaseUrl('http://insecure.example.com'),
          throwsArgumentError,
        );
      },
    );

    test('stores Sanctum token exclusively in secure store and clears session cleanly', () async {
      await service.setApiBaseUrl('https://stall.example.com');
      await service.saveSession(
        token: '1|sanctum_secret_token_abc',
        userUuid: '11111111-1111-4111-8111-111111111111',
        userEmail: 'owner@stall.local',
        userName: 'Stall Owner',
        serverInstanceId: 'srv-uuid-1',
      );

      expect(tokenStore.writeCount, equals(1));
      expect(prefs._data.values, isNot(contains('1|sanctum_secret_token_abc')));

      final loaded = await service.loadConfig();
      expect(loaded.isReadyToSync, isTrue);
      expect(loaded.sanctumToken, equals('1|sanctum_secret_token_abc'));
      expect(loaded.userEmail, equals('owner@stall.local'));
      expect(loaded.serverInstanceId, equals('srv-uuid-1'));

      await service.clearSession();
      expect(tokenStore.deleteCount, equals(1));

      final afterClear = await service.loadConfig();
      expect(afterClear.isServerConfigured, isTrue);
      expect(afterClear.isAuthenticated, isFalse);
      expect(afterClear.sanctumToken, isNull);
      expect(afterClear.userEmail, isNull);
      // serverInstanceId stays until replaced by a new server or re-upload
      expect(afterClear.serverInstanceId, equals('srv-uuid-1'));
    });
  });
}
