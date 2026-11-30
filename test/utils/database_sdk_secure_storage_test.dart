// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:fluffychat/utils/matrix_sdk_extensions/flutter_matrix_dart_sdk_database/sdk_secure_storage.dart';
import 'package:fluffychat/utils/secure_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption/ssss.dart' show cacheTypes;
import 'package:matrix/encryption/utils/ssss_cache.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('normal startup retains secure storage without copying data', () async {
    final preferences = _Preferences();
    final storage = _Storage()..values['token'] = 'secure-token';
    final database = _Database();
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
      storage: storage,
    );

    expect(await bridge.callbacks.read('token'), isNull);
    await bridge.initialize(database);

    expect(await bridge.callbacks.read('token'), 'secure-token');
    await bridge.callbacks.write('new', 'value');
    expect(storage.values['new'], 'value');
    await bridge.callbacks.delete('new');
    expect(storage.values.containsKey('new'), isFalse);
    expect(preferences.values, isEmpty);
    expect(database.reads, isEmpty);
  });

  test('fallback persists only a per-client synchronization marker', () async {
    final preferences = _Preferences();
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
    );

    await bridge.initialize(_Database());
    await bridge.callbacks.write('client_data_first', 'secret');
    await bridge.callbacks.delete('olm_account_first');

    expect(await bridge.callbacks.read('client_data_first'), isNull);
    expect(preferences.values.values, everyElement(isTrue));
    expect(preferences.values, hasLength(1));

    final second = DatabaseSdkSecureStorage(
      clientName: 'second',
      preferences: preferences,
    );
    await second.initialize(_Database());
    expect(preferences.values, hasLength(2));
  });

  test('runtime secure storage failures still propagate', () async {
    final preferences = _Preferences();
    final storage = _Storage()..failingWriteKey = 'client_data_first';
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
      storage: storage,
    );
    await bridge.initialize(_Database());

    await expectLater(
      bridge.callbacks.write('client_data_first', 'new-client'),
      throwsStateError,
    );
    expect(preferences.values, isEmpty);
  });

  test('fallback marker persistence failures stop initialization', () async {
    final preferences = _Preferences()..writeResult = false;
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
    );

    await expectLater(
      bridge.initialize(_Database()),
      throwsA(isA<SecureStorageInitializationFailure>()),
    );
    expect(await bridge.callbacks.read('client_data_first'), isNull);
  });

  test('fallback marker exceptions stop initialization', () async {
    final preferences = _Preferences()..writeError = StateError('read-only');
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
    );

    await expectLater(
      bridge.initialize(_Database()),
      throwsA(isA<SecureStorageInitializationFailure>()),
    );
  });

  test('fallback verifies the marker after reloading preferences', () async {
    final preferences = _Preferences()..reloadError = StateError('unreadable');
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
    );

    await expectLater(
      bridge.initialize(_Database()),
      throwsA(isA<SecureStorageInitializationFailure>()),
    );
    expect(preferences.reloads, 1);
    expect(await bridge.callbacks.read('client_data_first'), isNull);
  });

  test('restarting in fallback reuses an existing marker', () async {
    final preferences = await _pendingPreferences();
    preferences.writeResult = false;
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
    );

    await bridge.initialize(_Database());

    expect(preferences.values.values, [true]);
    expect(await bridge.callbacks.read('client_data_first'), isNull);
  });

  test('recovery replaces stale credentials before enabling reads', () async {
    final preferences = await _pendingPreferences();
    final storage = _Storage()
      ..values['client_data_first'] = jsonEncode({
        'token': 'old-token',
        'refresh_token': 'old-refresh',
      })
      ..values['olm_account_first'] = 'old-olm';
    final database = _Database()
      ..client = {
        'homeserver_url': 'https://example.org',
        'token': 'new-token',
        'user_id': '@user:example.org',
        'device_id': 'DEVICE',
        'olm_account': 'new-olm',
        'prev_batch': 'sync-position',
      };
    for (final type in cacheTypes) {
      database.caches[type] = SSSSCache(
        type: type,
        keyId: 'current-key',
        ciphertext: 'ciphertext',
        content: 'current-$type',
      );
      storage.values['ssss_cache_first_$type'] = 'old-cache';
    }
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
      storage: storage,
    );
    database.beforeRead = () async {
      expect(await bridge.callbacks.read('client_data_first'), isNull);
    };

    await bridge.initialize(database);

    expect(preferences.values, isEmpty);
    expect(jsonDecode(storage.values['client_data_first']!), {
      'homeserver_url': 'https://example.org',
      'token': 'new-token',
      'user_id': '@user:example.org',
      'device_id': 'DEVICE',
    });
    expect(await bridge.callbacks.read('olm_account_first'), 'new-olm');
    for (final type in cacheTypes) {
      expect(
        jsonDecode(storage.values['ssss_cache_first_$type']!),
        database.caches[type]!.toJson(),
      );
    }
  });

  test('recovery removes absent Olm and SSSS records', () async {
    final preferences = await _pendingPreferences();
    final storage = _Storage()..values['olm_account_first'] = 'old-olm';
    for (final type in cacheTypes) {
      storage.values['ssss_cache_first_$type'] = 'old-cache';
    }
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
      storage: storage,
    );
    final database = _Database()
      ..client = {
        'homeserver_url': 'https://example.org',
        'token': 'new-token',
        'user_id': '@user:example.org',
      };

    await bridge.initialize(database);

    expect(storage.values.keys, ['client_data_first']);
    expect(preferences.values, isEmpty);
  });

  for (final client in <Map<String, Object?>?>[
    null,
    {'user_id': '@user:example.org', 'token': ''},
  ]) {
    test('recovery deletes old secrets after logout: $client', () async {
      final preferences = await _pendingPreferences();
      final storage = _Storage()
        ..values['client_data_first'] = 'old-client'
        ..values['olm_account_first'] = 'old-olm';
      for (final type in cacheTypes) {
        storage.values['ssss_cache_first_$type'] = 'old-cache';
      }
      final bridge = DatabaseSdkSecureStorage(
        clientName: 'first',
        preferences: preferences,
        storage: storage,
      );

      await bridge.initialize(_Database()..client = client);

      expect(storage.values, isEmpty);
      expect(preferences.values, isEmpty);
    });
  }

  test('partial synchronization stays disabled and retries', () async {
    final preferences = await _pendingPreferences();
    final storage = _Storage()..failingWriteKey = 'olm_account_first';
    final database = _Database()
      ..client = {
        'homeserver_url': 'https://example.org',
        'token': 'new-token',
        'user_id': '@user:example.org',
        'olm_account': 'new-olm',
      };
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
      storage: storage,
    );

    await bridge.initialize(database);

    expect(preferences.values.values, [true]);
    expect(storage.values.containsKey('client_data_first'), isTrue);
    expect(await bridge.callbacks.read('client_data_first'), isNull);
    await bridge.callbacks.write('client_data_first', 'should-not-write');
    expect(storage.values['client_data_first'], isNot('should-not-write'));

    storage.failingWriteKey = null;
    final retry = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
      storage: storage,
    );
    await retry.initialize(database);
    expect(preferences.values, isEmpty);
    expect(await retry.callbacks.read('olm_account_first'), 'new-olm');
  });

  test('verification failure keeps callbacks disabled', () async {
    final preferences = await _pendingPreferences();
    final storage = _Storage()..ignoreDeletes = true;
    storage.values['client_data_first'] = 'stale-client';
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
      storage: storage,
    );

    await bridge.initialize(_Database());

    expect(preferences.values.values, [true]);
    expect(await bridge.callbacks.read('client_data_first'), isNull);
  });

  test('marker removal failure does not enable secure callbacks', () async {
    final preferences = await _pendingPreferences();
    preferences.removeResult = false;
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
      storage: _Storage(),
    );

    await expectLater(
      bridge.initialize(_Database()),
      throwsA(isA<SecureStorageInitializationFailure>()),
    );
    expect(preferences.values.values, [true]);
    expect(await bridge.callbacks.read('client_data_first'), isNull);
  });

  test('database read errors preserve the pending marker', () async {
    final preferences = await _pendingPreferences();
    final bridge = DatabaseSdkSecureStorage(
      clientName: 'first',
      preferences: preferences,
      storage: _Storage(),
    );

    await expectLater(
      bridge.initialize(_Database()..readError = StateError('unreadable')),
      throwsStateError,
    );
    expect(preferences.values.values, [true]);
  });
}

Future<_Preferences> _pendingPreferences() async {
  final preferences = _Preferences();
  await DatabaseSdkSecureStorage(
    clientName: 'first',
    preferences: preferences,
  ).initialize(_Database());
  return preferences;
}

class _Preferences extends Fake implements SharedPreferences {
  final values = <String, bool>{};
  var writeResult = true;
  var removeResult = true;
  var reloads = 0;
  Object? writeError;
  Object? reloadError;

  @override
  Future<void> reload() async {
    reloads++;
    final error = reloadError;
    if (error != null) throw error;
  }

  @override
  bool? getBool(String key) => values[key];

  @override
  Future<bool> setBool(String key, bool value) async {
    final error = writeError;
    if (error != null) throw error;
    if (!writeResult) return false;
    values[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    if (!removeResult) return false;
    values.remove(key);
    return true;
  }
}

class _Database extends Fake implements MatrixSdkDatabase {
  Map<String, Object?>? client;
  final caches = <String, SSSSCache>{};
  final reads = <String>[];
  Future<void> Function()? beforeRead;
  Object? readError;

  @override
  Future<Map<String, Object?>?> getClient(String name) async {
    reads.add(name);
    await beforeRead?.call();
    final error = readError;
    if (error != null) throw error;
    return client;
  }

  @override
  Future<SSSSCache?> getSSSSCache(String type) async {
    reads.add(type);
    await beforeRead?.call();
    return caches[type];
  }
}

class _Storage extends FlutterSecureStorage {
  final values = <String, String>{};
  String? failingWriteKey;
  var ignoreDeletes = false;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => values[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (key == failingWriteKey) throw StateError('storage unavailable');
    if (value == null) {
      values.remove(key);
      return;
    }
    values[key] = value;
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (!ignoreDeletes) values.remove(key);
  }
}
