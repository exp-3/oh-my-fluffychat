// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:fluffychat/utils/translation/translation_cache.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_preferences.dart';
import 'package:fluffychat/utils/translation/translation_roaming.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'translation_test_backend.dart';

const _inputSource = 'chat.fluffy.translation.input.source_language';
const _inputTarget = 'chat.fluffy.translation.input.target_language';
const _mergeWindow = 'chat.fluffy.translation.batch.merge_ms';
const _maxMessages = 'chat.fluffy.translation.batch.max_messages';
const _maxCharacters = 'chat.fluffy.translation.batch.max_characters';
const _providers = 'chat.fluffy.translation.providers';

TranslationProviderConfig _provider(String id) => TranslationProviderConfig(
  id: id,
  name: id,
  endpoint: Uri.parse('https://provider.example.test/v1/responses'),
  protocol: TranslationProtocol.responses,
  model: 'test-model',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('input saves register before notifying and preserve pairs', () async {
    final fixture = await _SettingsFixture.create();
    final runtime = fixture.runtime;
    final store = fixture.store;
    final gate = store.gate = _WriteGate(_inputTarget, 'fr');
    Future<void>? listenerSave;
    var listenerReady = false;
    runtime.addListener(() {
      listenerSave ??= runtime.waitForInputLanguageSaves().then((_) {
        listenerReady = true;
      });
    });
    final revision = runtime.revision;

    final first = runtime.setInputLanguages(source: 'de', target: 'fr');
    await gate.started.future;
    final second = runtime.setInputLanguages(source: 'ja', target: 'es');
    var reopenedReady = false;
    final reopened = runtime.waitForInputLanguageSaves().then((_) {
      reopenedReady = true;
      return (runtime.inputSourceLanguage, runtime.inputTargetLanguage);
    });
    await Future<void>.delayed(Duration.zero);

    expect(runtime.inputSourceLanguage, 'ja');
    expect(runtime.inputTargetLanguage, 'es');
    expect(runtime.revision, revision + 2);
    expect(listenerReady, isFalse);
    expect(reopenedReady, isFalse);
    expect(store.writes, [(_inputSource, 'de'), (_inputTarget, 'fr')]);

    gate.release.complete();
    await Future.wait([first, second, listenerSave!]);
    expect(await reopened, ('ja', 'es'));
    expect(store.writes, [
      (_inputSource, 'de'),
      (_inputTarget, 'fr'),
      (_inputSource, 'ja'),
      (_inputTarget, 'es'),
    ]);
    expect(store.getString(_inputSource), 'ja');
    expect(store.getString(_inputTarget), 'es');
  });

  test('batch edits can apply to one or to all providers', () async {
    final fixture = await _SettingsFixture.create();
    final runtime = fixture.runtime;
    final original = _provider('original');
    final backup = _provider('backup').copyWith(enabled: false, maxRetries: 0);
    await runtime.saveProvider(original);
    await runtime.saveProvider(backup);
    const first = TranslationBatchSettings(mergeWindowMs: 250);
    await runtime.saveProvider(original.copyWith(batchSettings: first));
    expect(runtime.providers.first.batchSettings, first);
    expect(
      runtime.providers.last.batchSettings,
      TranslationBatchSettings.defaults,
    );
    expect(fixture.store.getInt(_mergeWindow), isNull);

    const shared = TranslationBatchSettings(
      mergeWindowMs: 500,
      maxMessages: 10,
      maxCharacters: 5000,
    );
    await runtime.saveProvider(
      original.copyWith(batchSettings: shared),
      applyBatchSettingsToOthers: true,
    );
    expect(runtime.providers.map((provider) => provider.batchSettings), [
      shared,
      shared,
    ]);
    expect(runtime.providers.last.enabled, isFalse);
    expect(runtime.providers.last.maxRetries, 0);
    expect(runtime.preferences.legacyBatchSettings, shared);
    expect(fixture.store.getInt(_mergeWindow), 500);
    expect(fixture.store.getInt(_maxMessages), 10);
    expect(fixture.store.getInt(_maxCharacters), 5000);

    expect(runtime.preferences.providers.last.priority, isNull);
  });

  test(
    'only enabled providers have a saved order and re-enabling appends',
    () async {
      final fixture = await _SettingsFixture.create();
      final runtime = fixture.runtime;
      final first = _provider('first');
      final second = _provider('second');
      final disabled = _provider('disabled').copyWith(enabled: false);
      for (final provider in [first, disabled, second]) {
        await runtime.saveProvider(provider);
      }

      for (final invalidOrder in [
        [first.id],
        [first.id, first.id],
        [first.id, disabled.id],
      ]) {
        await expectLater(
          runtime.reorderProviders(invalidOrder),
          throwsArgumentError,
        );
      }

      final previous = fixture.store.getString(_providers);
      final newOrder = [second.id, first.id];
      final saved = TranslationProviderConfig.encodeList([
        second,
        first.copyWith(priority: 1),
        disabled,
      ]);
      final gate = _WriteGate(_providers, saved, fail: true);
      fixture.store.gate = gate;
      final failure = expectLater(
        runtime.reorderProviders(newOrder),
        throwsStateError,
      );
      await gate.started.future;
      gate.release.complete();
      await failure;

      expect(fixture.store.getString(_providers), previous);
      expect(runtime.providers.map((provider) => provider.id), [
        first.id,
        second.id,
        disabled.id,
      ]);

      await runtime.reorderProviders(newOrder);
      expect(fixture.store.getString(_providers), saved);
      await runtime.saveProvider(second.copyWith(enabled: false));
      expect(
        runtime.preferences.providers.map(
          (provider) => (provider.id, provider.priority),
        ),
        [(first.id, 0), (disabled.id, null), (second.id, null)],
      );

      await runtime.saveProvider(second);
      expect(
        runtime.preferences.providers.map(
          (provider) => (provider.id, provider.priority),
        ),
        [(first.id, 0), (second.id, 1), (disabled.id, null)],
      );
    },
  );

  test('input save failures do not block later saves', () async {
    final fixture = await _SettingsFixture.create();
    final runtime = fixture.runtime;
    final store = fixture.store;
    final gate = store.gate = _WriteGate(_inputSource, 'de', fail: true);
    final first = runtime.setInputLanguages(source: 'de', target: 'fr');
    final failure = expectLater(first, throwsStateError);
    await gate.started.future;
    final second = runtime.setInputLanguages(source: 'ja', target: 'es');
    final reopened = runtime.waitForInputLanguageSaves();

    gate.release.complete();
    await failure;
    await second;
    await reopened;
    expect(store.getString(_inputSource), 'ja');
    expect(store.getString(_inputTarget), 'es');
    expect(runtime.inputSourceLanguage, 'ja');
    expect(runtime.inputTargetLanguage, 'es');
  });

  test('bulk batch save rolls back the template on a write failure', () async {
    final fixture = await _SettingsFixture.create();
    final runtime = fixture.runtime;
    final original = _provider('original');
    await runtime.saveProvider(original, apiKey: 'original-key');
    fixture.store.seed(_mergeWindow, 250);

    const shared = TranslationBatchSettings(mergeWindowMs: 500);
    final updated = original.copyWith(batchSettings: shared);
    final saved = TranslationProviderConfig.encodeList([updated]);
    final gate = fixture.store.gate = _WriteGate(_providers, saved, fail: true);
    final operation = runtime.saveProvider(
      updated,
      apiKey: 'updated-key',
      applyBatchSettingsToOthers: true,
    );
    final failure = expectLater(operation, throwsStateError);
    await gate.started.future;
    expect(
      runtime.providers.single.batchSettings,
      TranslationBatchSettings.defaults,
    );
    await expectLater(runtime.reorderProviders(['original']), throwsStateError);
    gate.release.complete();
    await failure;

    expect(
      runtime.providers.single.batchSettings,
      TranslationBatchSettings.defaults,
    );
    expect(
      runtime.preferences.providers.single.batchSettings,
      TranslationBatchSettings.defaults,
    );
    expect(fixture.store.getInt(_mergeWindow), 250);
    expect(fixture.store.getInt(_maxMessages), isNull);
    expect(fixture.store.getInt(_maxCharacters), isNull);
    expect(
      await runtime.preferences.readAuthentication('original'),
      'original-key',
    );

    await runtime.saveProvider(updated, applyBatchSettingsToOthers: true);
    expect(runtime.providers.single.batchSettings, shared);
    expect(runtime.preferences.legacyBatchSettings, shared);
  });

  test(
    'a failed cache provider save restores its previous credentials',
    () async {
      final fixture = await _SettingsFixture.create();
      final runtime = fixture.runtime;
      const old = TranslationProviderConfig.cache(
        id: 'cache',
        name: 'Cache',
        cacheConfig: TranslationRoamingConfig(host: 'old.example.invalid'),
      );
      const newConfig = TranslationProviderConfig.cache(
        id: 'cache',
        name: 'Cache',
        cacheConfig: TranslationRoamingConfig(host: 'new.example.invalid'),
      );
      const credentials = TranslationRoamingSecrets(
        preSharedKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        redisPassword: 'old-password',
      );
      await runtime.saveProvider(old, cacheSecrets: credentials);
      final gate = fixture.store.gate = _WriteGate(
        _providers,
        TranslationProviderConfig.encodeList([newConfig]),
        fail: true,
      );
      final saving = runtime.saveProvider(
        newConfig,
        cacheSecrets: credentials.copyWith(
          redisPassword: 'new-password',
          preSharedKey: 'BAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        ),
      );
      final failure = expectLater(saving, throwsStateError);
      await gate.started.future;
      expect(runtime.providers.single.cacheConfig!.host, 'old.example.invalid');
      gate.release.complete();
      await failure;
      expect(
        runtime.preferences.providers.single.cacheConfig!.host,
        'old.example.invalid',
      );
      expect(
        (await runtime.readCacheSecrets('cache')).redisPassword,
        'old-password',
      );
      expect(
        await runtime.preferences.readCachePreSharedKey('cache'),
        credentials.preSharedKey,
      );
    },
  );

  test('switching type keeps auth and clears unused fields', () async {
    final fixture = await _SettingsFixture.create();
    final runtime = fixture.runtime;
    const redis = TranslationProviderConfig.cache(
      id: 'provider',
      name: 'Cache',
      cacheConfig: TranslationRoamingConfig(
        host: 'cache.example.invalid',
        endpoint: 'https://unused.example.invalid',
      ),
    );
    const upstash = TranslationProviderConfig.cache(
      id: 'provider',
      name: 'Cache',
      cacheConfig: TranslationRoamingConfig(
        type: TranslationRoamingType.upstash,
        endpoint: 'https://cache.example.invalid',
        host: 'unused.example.invalid',
        username: 'old-user',
        port: 1234,
        database: 6,
        tls: false,
      ),
    );
    const authentication = ' password-with-spaces ';
    const credentials = TranslationRoamingSecrets(
      redisPassword: authentication,
      preSharedKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    );
    final model = _provider('provider');
    await runtime.saveProvider(model, apiKey: 'model-key');
    await runtime.saveProvider(redis.copyWith(enabled: false));
    expect(
      (await runtime.readCacheSecrets('provider')).redisPassword,
      'model-key',
    );

    await runtime.saveProvider(redis, cacheSecrets: credentials);
    expect(
      await runtime.preferences.readAuthentication('provider'),
      authentication,
    );
    expect(runtime.preferences.providers.single.cacheConfig!.endpoint, isEmpty);
    expect(fixture.store.getString(_providers), isNot(contains('"endpoint"')));

    await runtime.saveProvider(upstash);
    final upstashSecrets = await runtime.readCacheSecrets('provider');
    expect(upstashSecrets.restToken, authentication);
    expect(upstashSecrets.redisPassword, isEmpty);
    expect(upstashSecrets.preSharedKey, credentials.preSharedKey);
    final config = runtime.preferences.providers.single.cacheConfig!;
    const defaults = TranslationRoamingConfig();
    expect(config.endpoint, 'https://cache.example.invalid');
    expect(config.host, isEmpty);
    expect(config.username, isEmpty);
    expect(config.port, defaults.port);
    expect(config.database, defaults.database);
    expect(config.tls, defaults.tls);
    final savedCache = fixture.store.getString(_providers);
    for (final field in ['host', 'username', 'port', 'database', 'tls']) {
      expect(savedCache, isNot(contains('"$field"')));
    }

    await runtime.saveProvider(model);
    expect(
      await runtime.preferences.readAuthentication('provider'),
      authentication,
    );
    expect(await runtime.preferences.readCachePreSharedKey('provider'), isNull);
    expect(runtime.providers.single.isCache, isFalse);
    expect(
      fixture.store.getString(_providers),
      isNot(contains('cache_config')),
    );
  });
}

class _SettingsFixture {
  final TranslationRuntime runtime;
  final _ControlledPreferences store;

  const _SettingsFixture(this.runtime, this.store);

  static Future<_SettingsFixture> create() async {
    final store = _ControlledPreferences();
    final secrets = _MemorySecrets();
    final runtime = TranslationRuntime.forTesting();
    addTearDown(runtime.dispose);
    await runtime.initialize(
      store,
      secrets: secrets,
      cache: TranslationCache(secrets, MemoryTranslationBackend()),
    );
    return _SettingsFixture(runtime, store);
  }
}

class _WriteGate {
  final String key;
  final Object value;
  final bool fail;
  final started = Completer<void>();
  final release = Completer<void>();

  _WriteGate(this.key, this.value, {this.fail = false});

  Future<void> beforeWrite(String writtenKey, Object writtenValue) async {
    if (writtenKey != key || writtenValue != value || started.isCompleted) {
      return;
    }
    started.complete();
    await release.future;
    if (fail) throw StateError('Preference write failed');
  }
}

class _ControlledPreferences implements SharedPreferences {
  final _values = <String, Object>{};
  final writes = <(String, Object)>[];
  _WriteGate? gate;

  @override
  Object? get(String key) => _values[key];

  @override
  bool containsKey(String key) => _values.containsKey(key);

  void seed(String key, Object value) => _values[key] = value;

  @override
  bool? getBool(String key) => _values[key] as bool?;

  @override
  int? getInt(String key) => _values[key] as int?;

  @override
  String? getString(String key) => _values[key] as String?;

  @override
  Set<String> getKeys() => _values.keys.toSet();

  @override
  Future<bool> remove(String key) async {
    _values.remove(key);
    return true;
  }

  @override
  Future<bool> setBool(String key, bool value) => _write(key, value);

  @override
  Future<bool> setInt(String key, int value) => _write(key, value);

  @override
  Future<bool> setString(String key, String value) => _write(key, value);

  Future<bool> _write(String key, Object value) async {
    writes.add((key, value));
    await gate?.beforeWrite(key, value);
    _values[key] = value;
    return true;
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected preference call: ${invocation.memberName}',
  );
}

class _MemorySecrets implements TranslationSecretStore {
  final _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;

  @override
  Future<void> delete(String key) async => _values.remove(key);
}
