// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_preferences.dart';
import 'package:fluffychat/utils/translation/translation_roaming_models.dart';
import 'package:fluffychat/utils/translation/translation_roaming_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _providers = 'chat.fluffy.translation.providers';
const _selectedProvider = 'chat.fluffy.translation.selected_provider';
const _mergeWindow = 'chat.fluffy.translation.batch.merge_ms';
const _maxMessages = 'chat.fluffy.translation.batch.max_messages';
const _maxCharacters = 'chat.fluffy.translation.batch.max_characters';
const _retries = 'chat.fluffy.translation.batch.structure_retries';

Map<String, Object?> _legacyProvider(String id) => {
  'id': id,
  'name': id,
  'endpoint': 'https://example.test/v1/responses',
  'protocol': 'responses',
  'model': 'example-model',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (selected, order) in [
    ('second', ['second', 'first', 'third']),
    ('deleted', ['first', 'second', 'third']),
    (null, ['first', 'second', 'third']),
  ]) {
    test('migrates the legacy list with selected provider $selected', () async {
      SharedPreferences.setMockInitialValues({
        _providers: jsonEncode([
          _legacyProvider('first'),
          _legacyProvider('second'),
          _legacyProvider('third'),
        ]),
        _selectedProvider: ?selected,
        _mergeWindow: 250,
        _maxCharacters: 5500,
        _retries: 0,
      });
      final store = await SharedPreferences.getInstance();
      final preferences = TranslationPreferences(
        store,
        const SecureTranslationSecretStore(),
      );

      await preferences.migrateProviders();

      final providers = preferences.providers;
      expect(providers.map((provider) => provider.id), order);
      expect(providers.map((provider) => provider.priority), [0, null, null]);
      expect(providers.map((provider) => provider.enabled), [
        true,
        false,
        false,
      ]);
      for (final provider in providers) {
        expect(provider.purpose, TranslationProviderPurpose.all);
        expect(
          provider.batchSettings,
          const TranslationBatchSettings(
            mergeWindowMs: 250,
            maxCharacters: 5500,
          ),
        );
        expect(provider.maxRetries, 2);
        expect(provider.streamResponses, isTrue);
        expect(provider.responseTimeoutSeconds, 60);
      }
      expect(store.getString(_selectedProvider), selected);
      expect(store.getInt(_mergeWindow), 250);
      expect(store.containsKey(_maxMessages), isFalse);
      expect(store.getInt(_maxCharacters), 5500);
      expect(store.containsKey(_retries), isFalse);

      await store.setInt(_mergeWindow, 1000);
      final saved = store.getString(_providers);
      await preferences.migrateProviders();
      expect(store.getString(_providers), saved);
      expect(preferences.legacyBatchSettings.mergeWindowMs, 1000);
    });
  }

  test(
    'migration clears disabled priorities and preserves saved order and fields',
    () async {
      final firstDisabled = {
        ..._legacyProvider('first-disabled'),
        'priority': 8,
        'enabled': false,
        'future_setting': {'value': true},
      };
      final secondDisabled = {
        ..._legacyProvider('second-disabled'),
        'priority': 0,
        'enabled': false,
      };
      final firstTied = {..._legacyProvider('first-tied'), 'priority': 4};
      final firstEnabled = {..._legacyProvider('first-enabled'), 'priority': 1};
      final secondTied = {..._legacyProvider('second-tied'), 'priority': 4};
      const malformed = {'id': 'bad', 'priority': 7, 'enabled': false};
      final saved = jsonEncode([
        firstDisabled,
        firstTied,
        firstEnabled,
        malformed,
        secondDisabled,
        secondTied,
      ]);
      final store = _TestPreferences({_providers: saved});
      final preferences = TranslationPreferences(
        store,
        const SecureTranslationSecretStore(),
      );

      expect(preferences.providers.map((provider) => provider.id), [
        'first-enabled',
        'first-tied',
        'second-tied',
        'first-disabled',
        'second-disabled',
      ]);
      expect(store.get(_providers), saved);

      await preferences.migrateProviders();

      final migrated = store.get(_providers) as String;
      expect(jsonDecode(migrated), [
        {...firstDisabled, 'priority': null},
        firstTied,
        firstEnabled,
        malformed,
        {...secondDisabled, 'priority': null},
        secondTied,
      ]);
      await preferences.migrateProviders();
      expect(store.get(_providers), migrated);
    },
  );

  test('a failed disabled priority cleanup can be retried', () async {
    final row = {
      ..._legacyProvider('disabled'),
      'priority': 4,
      'enabled': false,
    };
    final saved = jsonEncode([row]);
    final store = _TestPreferences({_providers: saved})
      ..failNextWriteOf = _providers;
    final preferences = TranslationPreferences(store, _TestSecrets({}));

    await preferences.migrateProviders();

    expect(store.get(_providers), saved);
    expect(preferences.providers.single.priority, isNull);

    await preferences.migrateProviders();

    expect(jsonDecode(store.get(_providers) as String), [
      {...row, 'priority': null},
    ]);
  });

  test('a current disabled provider keeps legacy providers disabled', () async {
    final store = _TestPreferences({
      _providers: jsonEncode([
        {..._legacyProvider('current'), 'priority': null, 'enabled': false},
        _legacyProvider('legacy'),
      ]),
      _selectedProvider: 'legacy',
    });
    final preferences = TranslationPreferences(store, _TestSecrets({}));

    await preferences.migrateProviders();

    final providers = preferences.providers;
    expect(providers.map((provider) => provider.id), ['current', 'legacy']);
    expect(
      providers.map((provider) => provider.enabled),
      everyElement(isFalse),
    );
    expect(
      providers.map((provider) => provider.priority),
      everyElement(isNull),
    );
  });

  test(
    'migration preserves malformed providers and removes obsolete retries',
    () async {
      const malformed = '[{"id":"bad"}]';
      for (final oldProviders in [null, '[]', malformed]) {
        final store = _TestPreferences({
          _providers: ?oldProviders,
          _retries: 3,
        });
        final preferences = TranslationPreferences(
          store,
          const SecureTranslationSecretStore(),
        );

        await preferences.migrateProviders();

        expect(preferences.providers, isEmpty);
        expect(store.get(_providers), oldProviders);
        expect(store.containsKey(_retries), isFalse);
      }
    },
  );

  test('a retry cleanup failure does not undo or repeat migration', () async {
    final store = _TestPreferences({
      _providers: jsonEncode([_legacyProvider('first')]),
      _mergeWindow: 250,
      _retries: 0,
    })..failNextWriteOf = _retries;
    final preferences = TranslationPreferences(
      store,
      const SecureTranslationSecretStore(),
    );

    await preferences.migrateProviders();

    expect(preferences.providers.single.batchSettings.mergeWindowMs, 250);
    expect(preferences.providers.single.maxRetries, 2);
    expect(store.get(_retries), 0);
    final savedProviders = store.get(_providers);
    await store.setInt(_mergeWindow, 500);

    await preferences.migrateProviders();

    expect(store.get(_providers), savedProviders);
    expect(store.containsKey(_retries), isFalse);
  });

  test('a failed legacy provider write can be migrated again', () async {
    final saved = jsonEncode([_legacyProvider('first')]);
    final store = _TestPreferences({
      _providers: saved,
      _mergeWindow: 250,
      _retries: 0,
    })..failNextWriteOf = _providers;
    final preferences = TranslationPreferences(
      store,
      const SecureTranslationSecretStore(),
    );

    await expectLater(preferences.migrateProviders(), throwsStateError);

    expect(store.get(_providers), saved);
    expect(store.get(_retries), 0);

    await preferences.migrateProviders();

    expect(preferences.providers.single.batchSettings.mergeWindowMs, 250);
    expect(store.containsKey(_retries), isFalse);
  });

  for (final type in TranslationRoamingType.values) {
    test(
      'legacy ${type.name} settings migrate once into a cache provider',
      () async {
        final config = TranslationRoamingConfig(
          type: type,
          enabled: type == TranslationRoamingType.redis,
          readOnly: true,
          host: 'redis.example.test',
          database: 7,
          endpoint: 'https://upstash.example.test',
          keyPrefix: 'existing-cache',
          retentionDays: 90,
        );
        final earlier = TranslationProviderConfig.fromJson({
          ..._legacyProvider('earlier'),
          'priority': 5,
        });
        final later = TranslationProviderConfig.fromJson({
          ..._legacyProvider('later'),
          'priority': 10,
        });
        final rawConfig = jsonEncode(config.toJson());
        final store = _TestPreferences({
          _providers: jsonEncode([
            {..._legacyProvider('disabled'), 'priority': 3, 'enabled': false},
            later.toJson(),
            earlier.toJson(),
          ]),
          TranslationRoamingPreferences.configKey: rawConfig,
          TranslationRoamingReadState.legacyDisabledKey: true,
        });
        const rawCredentials =
            '{"redisPassword":"redis-password",'
            '"restToken":"upstash-token","preSharedKey":"stored-key"}';
        final secrets = _TestSecrets({
          TranslationRoamingPreferences.secretsKey: rawCredentials,
        });
        final preferences = TranslationPreferences(store, secrets);

        await preferences.migrateProviders();

        const cacheId = TranslationPreferences.legacyRoamingProviderId;
        final providers = preferences.providers;
        expect(providers.map((provider) => provider.id), [
          if (config.enabled) cacheId,
          'earlier',
          'later',
          'disabled',
          if (!config.enabled) cacheId,
        ]);
        expect(providers.map((provider) => provider.priority), [
          0,
          1,
          if (config.enabled) 2,
          null,
          if (!config.enabled) null,
        ]);
        final cache = providers.singleWhere(
          (provider) => provider.id == cacheId,
        );
        final otherProviders = providers.where(
          (provider) => provider.id != cacheId,
        );
        expect(
          cache.cacheConfig!.toJson(includeInactiveConnection: false),
          config.toJson(includeInactiveConnection: false),
        );
        expect(cache.isCache, isTrue);
        expect(cache.supportedPurposes, {TranslationProviderPurpose.message});
        expect(cache.enabled, config.enabled);
        final cacheSecrets = await preferences.readCacheSecrets(cacheId);
        final useRedis = type == TranslationRoamingType.redis;
        final authentication = useRedis ? 'redis-password' : 'upstash-token';
        expect(cacheSecrets.redisPassword, useRedis ? authentication : '');
        expect(cacheSecrets.restToken, useRedis ? '' : authentication);
        expect(cacheSecrets.preSharedKey, 'stored-key');
        expect(await preferences.readAuthentication(cacheId), authentication);
        expect(await preferences.readCachePreSharedKey(cacheId), 'stored-key');
        expect(store.get(_providers), isNot(contains('redis-password')));
        expect(store.get(_providers), isNot(contains('upstash-token')));
        expect(store.get(_providers), isNot(contains('stored-key')));
        expect(store.get(TranslationRoamingPreferences.configKey), rawConfig);
        expect(
          secrets.values[TranslationRoamingPreferences.secretsKey],
          rawCredentials,
        );
        expect(preferences.cacheReadState(cacheId).getExDisabled, isTrue);
        expect(
          preferences.cacheReadState('different-id').getExDisabled,
          isFalse,
        );

        final edited = cache.copyWith(enabled: !cache.enabled);
        await preferences.saveProviders([edited, ...otherProviders]);
        await preferences.writeAuthentication(cacheId, 'updated-credential');
        await TranslationPreferences(store, secrets).migrateProviders();
        final reloaded = preferences.providers.singleWhere(
          (provider) => provider.id == cacheId,
        );
        expect(reloaded.enabled, edited.enabled);
        expect(
          await preferences.readAuthentication(cacheId),
          'updated-credential',
        );
        expect(await preferences.readCachePreSharedKey(cacheId), 'stored-key');

        await preferences.deleteAuthentication(cacheId);
        await preferences.setCachePreSharedKey(cacheId, null);
        await preferences.saveProviders(otherProviders.toList());
        await TranslationPreferences(store, secrets).migrateProviders();
        expect(preferences.providers.map((provider) => provider.id), [
          'earlier',
          'later',
          'disabled',
        ]);
        expect(await preferences.readAuthentication(cacheId), isNull);
        expect(await preferences.readCachePreSharedKey(cacheId), isNull);
      },
    );
  }

  test(
    'a legacy cache credential read failure is retried on startup',
    () async {
      final store = _TestPreferences({
        TranslationRoamingPreferences.configKey: '{"enabled":true}',
      });
      final secrets = _TestSecrets({})..failLegacyRead = true;
      final preferences = TranslationPreferences(store, secrets);

      await preferences.migrateProviders();
      expect(preferences.providers, isEmpty);

      await preferences.migrateProviders();
      final cache = preferences.providers.single;
      expect(cache.enabled, isTrue);
      expect(cache.cacheConfig!.isValid, isFalse);
    },
  );

  test(
    'a failed legacy cache migration leaves credentials recoverable',
    () async {
      const oldCredentials =
          '{"redisPassword":"old-password","preSharedKey":"legacy-key"}';
      final store = _TestPreferences({
        TranslationRoamingPreferences.configKey: '{"enabled":true}',
      })..failNextWriteOf = _providers;
      final secrets = _TestSecrets({
        TranslationRoamingPreferences.secretsKey: oldCredentials,
      });
      final preferences = TranslationPreferences(store, secrets);
      const cacheId = TranslationPreferences.legacyRoamingProviderId;

      await preferences.migrateProviders();
      expect(preferences.providers, isEmpty);
      expect(await preferences.readAuthentication(cacheId), isNull);
      expect(await preferences.readCachePreSharedKey(cacheId), isNull);
      expect(
        secrets.values[TranslationRoamingPreferences.secretsKey],
        oldCredentials,
      );

      await preferences.migrateProviders();
      expect(preferences.providers.single.id, cacheId);
      expect(await preferences.readAuthentication(cacheId), 'old-password');
      expect(await preferences.readCachePreSharedKey(cacheId), 'legacy-key');
    },
  );

  test(
    'malformed and credential-bearing legacy configurations stay intact',
    () async {
      for (final raw in [
        'not JSON',
        '{"type":"future-cache","host":"example.test"}',
        '{"type":"upstash","endpoint":"https://user:password@example.test"}',
      ]) {
        final store = _TestPreferences({
          TranslationRoamingPreferences.configKey: raw,
        });
        final preferences = TranslationPreferences(store, _TestSecrets({}));

        await preferences.migrateProviders();

        expect(store.get(TranslationRoamingPreferences.configKey), raw);
        expect(store.containsKey(_providers), isFalse);
      }
    },
  );

  test('legacy cache migration preserves a malformed provider list', () async {
    const malformed = 'invalid list';
    final store = _TestPreferences({
      _providers: malformed,
      TranslationRoamingPreferences.configKey: '{"enabled":true}',
    });
    final preferences = TranslationPreferences(store, _TestSecrets({}));

    await preferences.migrateProviders();

    expect(store.get(_providers), malformed);
    expect(preferences.providers, isEmpty);
  });

  test('apply to all persists both providers and batch defaults', () async {
    SharedPreferences.setMockInitialValues({
      _providers: jsonEncode([_legacyProvider('first')]),
      _mergeWindow: 'invalid',
      _maxMessages: 8,
    });
    final store = await SharedPreferences.getInstance();
    final preferences = TranslationPreferences(
      store,
      const SecureTranslationSecretStore(),
    );

    await preferences.migrateProviders();
    expect(
      preferences.legacyBatchSettings,
      const TranslationBatchSettings(maxMessages: 8),
    );
    const newSettings = TranslationBatchSettings(
      mergeWindowMs: 500,
      maxMessages: 20,
      maxCharacters: 2000,
    );
    final provider = preferences.providers.single;
    await preferences.saveProviders([
      provider.copyWith(batchSettings: newSettings, maxRetries: 1),
    ], legacyBatchSettings: newSettings);

    expect(preferences.providers.single.batchSettings, newSettings);
    expect(preferences.providers.single.maxRetries, 1);
    expect(preferences.legacyBatchSettings, newSettings);
    expect(store.containsKey(_retries), isFalse);
  });

  test('a failed provider save restores legacy batch defaults', () async {
    final saved = jsonEncode([_legacyProvider('first')]);
    final store = _TestPreferences({
      _providers: saved,
      _mergeWindow: 250,
      _maxMessages: 'invalid',
    })..failNextWriteOf = _providers;
    final preferences = TranslationPreferences(
      store,
      const SecureTranslationSecretStore(),
    );
    const newSettings = TranslationBatchSettings(
      mergeWindowMs: 500,
      maxMessages: 20,
      maxCharacters: 2000,
    );

    await expectLater(
      preferences.saveProviders([
        preferences.providers.single.copyWith(batchSettings: newSettings),
      ], legacyBatchSettings: newSettings),
      throwsStateError,
    );

    expect(store.get(_providers), saved);
    expect(store.get(_mergeWindow), 250);
    expect(store.get(_maxMessages), 'invalid');
    expect(store.containsKey(_maxCharacters), isFalse);
  });
}

class _TestPreferences extends Fake implements SharedPreferences {
  final Map<String, Object> values;
  String? failNextWriteOf;

  _TestPreferences(Map<String, Object> initial) : values = {...initial};

  @override
  Object? get(String key) => values[key];

  @override
  bool containsKey(String key) => values.containsKey(key);

  @override
  bool? getBool(String key) => values[key] as bool?;

  @override
  Future<void> reload() async {}

  @override
  Future<bool> remove(String key) => _write(key, null);

  @override
  Future<bool> setBool(String key, bool value) => _write(key, value);

  @override
  Future<bool> setInt(String key, int value) => _write(key, value);

  @override
  Future<bool> setString(String key, String value) => _write(key, value);

  Future<bool> _write(String key, Object? value) async {
    if (value == null) {
      values.remove(key);
    }
    if (value != null) values[key] = value;
    if (failNextWriteOf != key) return true;

    failNextWriteOf = null;
    return false;
  }
}

class _TestSecrets implements TranslationSecretStore {
  final Map<String, String> values;
  bool failLegacyRead = false;

  _TestSecrets(this.values);

  @override
  Future<String?> read(String key) async {
    if (failLegacyRead && key == TranslationRoamingPreferences.secretsKey) {
      failLegacyRead = false;
      throw StateError('Secure storage unavailable');
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}
