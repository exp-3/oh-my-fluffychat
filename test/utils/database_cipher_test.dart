// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/flutter_matrix_dart_sdk_database/cipher.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/flutter_matrix_dart_sdk_database/failure.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _passwordKey = 'database_password';
const _fallbackKey = 'chat.fluffy.database_password_fallback';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('normal initialization keeps the password in secure storage', () async {
    final fixture = _Fixture();
    fixture.secure.values[_passwordKey] = 'existing-password';

    final result = await fixture.resolve(state: DatabaseFileState.encrypted);

    expect(result.mode, DatabaseStorageMode.secure);
    expect(result.password, 'existing-password');
    expect(result.secureStorage, same(fixture.secure));
    expect(fixture.preferences.values, isEmpty);
  });

  test('a new installation generates a 32 byte secure password', () async {
    final fixture = _Fixture();

    final result = await fixture.resolve();

    expect(result.mode, DatabaseStorageMode.secure);
    expect(base64Url.decode(result.password!), hasLength(32));
    expect(fixture.secure.values[_passwordKey], result.password);
    expect(fixture.preferences.values, isEmpty);
  });

  for (final failure in <Object>[
    MissingPluginException(),
    PlatformException(code: 'keychain-locked'),
    StateError('Secure storage cannot be initialized'),
  ]) {
    test('secure failure uses fallback: $failure', () async {
      final fixture = _Fixture()..secureLoadError = failure;

      final result = await fixture.resolve();

      expect(result.mode, DatabaseStorageMode.settings);
      expect(base64Url.decode(result.password!), hasLength(32));
      expect(fixture.preferences.values[_fallbackKey], result.password);
      expect(result.secureStorage, isNull);
    });
  }

  test('an encrypted database reuses its fallback after a restart', () async {
    final fixture = _Fixture()..secureLoadError = MissingPluginException();
    final first = await fixture.resolve();

    final restarted = await fixture.resolve(
      state: DatabaseFileState.encrypted,
      requiresExisting: true,
    );

    expect(restarted.mode, DatabaseStorageMode.settings);
    expect(restarted.password, first.password);
    expect(fixture.preferences.values[_fallbackKey], first.password);
  });

  test('a secure read failure uses the existing fallback password', () async {
    final fixture = _Fixture();
    fixture.secure.readError = PlatformException(code: 'read-failed');
    fixture.preferences.values[_fallbackKey] = 'saved-password';

    final result = await fixture.resolve(
      state: DatabaseFileState.encrypted,
      requiresExisting: true,
    );

    expect(result.mode, DatabaseStorageMode.settings);
    expect(result.password, 'saved-password');
    expect(fixture.preferences.values[_fallbackKey], 'saved-password');
  });

  test('failed secure writes preserve the generated password', () async {
    final fixture = _Fixture();
    fixture.secure.writeError = PlatformException(code: 'write-failed');

    final result = await fixture.resolve();

    expect(result.mode, DatabaseStorageMode.settings);
    expect(fixture.secure.writes.single.$2, result.password);
    expect(fixture.preferences.values[_fallbackKey], result.password);
  });

  test('a missing secure readback preserves the generated password', () async {
    final fixture = _Fixture();
    fixture.secure.persistWrites = false;

    final result = await fixture.resolve();

    expect(result.mode, DatabaseStorageMode.settings);
    expect(fixture.preferences.values[_fallbackKey], result.password);
    expect(fixture.secure.writes.single.$2, result.password);
  });

  test('an encrypted database without either password is preserved', () async {
    final fixture = _Fixture()..secureLoadError = MissingPluginException();

    await expectLater(
      fixture.resolve(
        state: DatabaseFileState.encrypted,
        requiresExisting: true,
      ),
      throwsA(isA<DatabaseEncryptionKeyUnavailable>()),
    );

    expect(fixture.preferences.values, isEmpty);
    expect(fixture.secure.writes, isEmpty);
  });

  test('another encrypted account blocks new shared passwords', () async {
    final fixture = _Fixture()..secureLoadError = MissingPluginException();

    await expectLater(
      fixture.resolve(requiresExisting: true),
      throwsA(isA<DatabaseEncryptionKeyUnavailable>()),
    );

    expect(fixture.preferences.values, isEmpty);
  });

  test('missing secure passwords preserve existing encrypted data', () async {
    final fixture = _Fixture();

    await expectLater(
      fixture.resolve(
        state: DatabaseFileState.encrypted,
        requiresExisting: true,
      ),
      throwsA(isA<DatabaseEncryptionKeyUnavailable>()),
    );

    expect(fixture.secure.writes, isEmpty);
    expect(fixture.preferences.values, isEmpty);
  });

  test('old plaintext data does not acquire a fallback password', () async {
    final fixture = _Fixture()..secureLoadError = MissingPluginException();

    final result = await fixture.resolve(state: DatabaseFileState.plaintext);

    expect(result.mode, DatabaseStorageMode.plaintext);
    expect(result.password, isNull);
    expect(result.secureStorage, isNull);
    expect(fixture.preferences.values, isEmpty);
  });

  test('failed secure writes leave old plaintext data unchanged', () async {
    final fixture = _Fixture();
    fixture.secure.writeError = PlatformException(code: 'write-failed');

    final result = await fixture.resolve(state: DatabaseFileState.plaintext);

    expect(result.mode, DatabaseStorageMode.plaintext);
    expect(result.password, isNull);
    expect(fixture.preferences.values, isEmpty);
  });

  test('old plaintext data ignores another account fallback', () async {
    final fixture = _Fixture()..secureLoadError = MissingPluginException();
    fixture.preferences.values[_fallbackKey] = 'other-account-password';

    final result = await fixture.resolve(
      state: DatabaseFileState.plaintext,
      requiresExisting: true,
    );

    expect(result.mode, DatabaseStorageMode.plaintext);
    expect(result.password, isNull);
    expect(fixture.preferences.values[_fallbackKey], 'other-account-password');
  });

  test('trusted storage recovery allows plaintext migration', () async {
    final fixture = _Fixture();
    fixture.secure.values[_passwordKey] = 'trusted-password';

    final result = await fixture.resolve(state: DatabaseFileState.plaintext);

    expect(result.mode, DatabaseStorageMode.secure);
    expect(result.password, 'trusted-password');
    expect(fixture.preferences.values, isEmpty);
  });

  test('plaintext migration waits for a verified secure copy', () async {
    final fixture = _Fixture();
    fixture.preferences.values[_fallbackKey] = 'saved-password';
    fixture.secure.persistWrites = false;

    final waiting = await fixture.resolve(state: DatabaseFileState.plaintext);

    expect(waiting.mode, DatabaseStorageMode.plaintext);
    expect(waiting.password, isNull);
    expect(fixture.preferences.values[_fallbackKey], 'saved-password');
    fixture.secure.persistWrites = true;

    final restored = await fixture.resolve(state: DatabaseFileState.plaintext);

    expect(restored.mode, DatabaseStorageMode.secure);
    expect(restored.password, 'saved-password');
    expect(fixture.secure.values[_passwordKey], 'saved-password');
    expect(fixture.preferences.values.containsKey(_fallbackKey), isFalse);
  });

  test('recovery moves the fallback password to secure storage', () async {
    final fixture = _Fixture();
    fixture.preferences.values[_fallbackKey] = 'saved-password';

    final result = await fixture.resolve(
      state: DatabaseFileState.encrypted,
      requiresExisting: true,
    );

    expect(result.mode, DatabaseStorageMode.secure);
    expect(result.password, 'saved-password');
    expect(fixture.secure.values[_passwordKey], 'saved-password');
    expect(fixture.preferences.values.containsKey(_fallbackKey), isFalse);
  });

  test('failed recovery retains the usable fallback password', () async {
    final fixture = _Fixture();
    fixture.preferences.values[_fallbackKey] = 'saved-password';
    fixture.secure.writeError = PlatformException(code: 'write-failed');

    final result = await fixture.resolve(
      state: DatabaseFileState.encrypted,
      requiresExisting: true,
    );

    expect(result.mode, DatabaseStorageMode.settings);
    expect(result.password, 'saved-password');
    expect(fixture.preferences.values[_fallbackKey], 'saved-password');
  });

  test('failed fallback removal can be retried safely', () async {
    final fixture = _Fixture();
    fixture.preferences.values[_fallbackKey] = 'saved-password';
    fixture.preferences.removeResult = false;

    final result = await fixture.resolve(state: DatabaseFileState.encrypted);

    expect(result.password, 'saved-password');
    expect(fixture.preferences.values[_fallbackKey], 'saved-password');
    fixture.preferences.removeResult = true;

    final retried = await fixture.resolve(state: DatabaseFileState.encrypted);

    expect(retried.mode, DatabaseStorageMode.secure);
    expect(retried.password, result.password);
    expect(fixture.preferences.values.containsKey(_fallbackKey), isFalse);
  });

  test('conflicting passwords stay intact and undisclosed', () async {
    final fixture = _Fixture();
    fixture.secure.values[_passwordKey] = 'secure-password';
    fixture.preferences.values[_fallbackKey] = 'saved-password';

    await expectLater(
      fixture.resolve(state: DatabaseFileState.encrypted),
      throwsA(
        isA<DatabaseEncryptionKeyUnavailable>().having(
          (failure) => failure.toString(),
          'message',
          allOf(
            isNot(contains('secure-password')),
            isNot(contains('saved-password')),
          ),
        ),
      ),
    );

    expect(fixture.secure.values[_passwordKey], 'secure-password');
    expect(fixture.preferences.values[_fallbackKey], 'saved-password');
    expect(fixture.secure.writes, isEmpty);
  });

  test('conflicting readback preserves the fallback password', () async {
    final fixture = _Fixture();
    fixture.preferences.values[_fallbackKey] = 'saved-password';
    fixture.secure.readOverride = (count) =>
        count == 1 ? null : 'different-password';

    await expectLater(
      fixture.resolve(state: DatabaseFileState.encrypted),
      throwsA(isA<DatabaseEncryptionKeyUnavailable>()),
    );

    expect(fixture.preferences.values[_fallbackKey], 'saved-password');
  });

  for (final failWithException in [false, true]) {
    test('unpersisted fallback blocks creation: $failWithException', () async {
      final fixture = _Fixture()..secureLoadError = MissingPluginException();
      fixture.preferences.writeResult = false;
      if (failWithException) {
        fixture.preferences.writeError = StateError('Settings are read only');
      }

      await expectLater(
        fixture.resolve(),
        throwsA(isA<DatabaseEncryptionKeyUnavailable>()),
      );

      expect(fixture.preferences.values, isEmpty);
    });
  }

  test('failed fallback verification blocks database creation', () async {
    final fixture = _Fixture()..secureLoadError = MissingPluginException();
    fixture.preferences.beforeReload = () {
      fixture.preferences.values[_fallbackKey] = 'different-password';
    };

    await expectLater(
      fixture.resolve(),
      throwsA(isA<DatabaseEncryptionKeyUnavailable>()),
    );
  });

  test('failed iOS keychain migration retains the legacy password', () async {
    final fixture = _Fixture();
    fixture.legacy = _MemorySecureStorage()
      ..values[_passwordKey] = 'legacy-password';
    fixture.secure.writeError = PlatformException(
      code: 'group-keychain-failed',
    );

    final result = await fixture.resolve(
      state: DatabaseFileState.encrypted,
      requiresExisting: true,
    );

    expect(result.mode, DatabaseStorageMode.settings);
    expect(result.password, 'legacy-password');
    expect(fixture.preferences.values[_fallbackKey], 'legacy-password');
    expect(fixture.legacy!.values[_passwordKey], 'legacy-password');
  });

  test('conflicting iOS passwords block before any migration write', () async {
    final fixture = _Fixture();
    fixture.legacy = _MemorySecureStorage()
      ..values[_passwordKey] = 'legacy-password';
    fixture.preferences.values[_fallbackKey] = 'saved-password';

    await expectLater(
      fixture.resolve(state: DatabaseFileState.encrypted),
      throwsA(isA<DatabaseEncryptionKeyUnavailable>()),
    );

    expect(fixture.secure.writes, isEmpty);
    expect(fixture.legacy!.values[_passwordKey], 'legacy-password');
    expect(fixture.preferences.values[_fallbackKey], 'saved-password');
  });

  test('resetting settings preserves the private fallback password', () async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    await AppSettings.store.setString(_fallbackKey, 'saved-password');

    await AppSettings.reset(loadWebConfigFile: false);

    expect(AppSettings.store.getString(_fallbackKey), 'saved-password');
    expect(
      AppSettings.values.any((setting) => setting.key == _fallbackKey),
      isFalse,
    );
  });
}

class _Fixture {
  final preferences = _MemoryPreferences();
  final secure = _MemorySecureStorage();
  _MemorySecureStorage? legacy;
  Object? secureLoadError;

  Future<DatabaseCipher> resolve({
    DatabaseFileState state = DatabaseFileState.absent,
    bool requiresExisting = false,
  }) =>
      DatabaseCipherResolver(
        preferences: preferences,
        secureStorage: () async {
          final error = secureLoadError;
          if (error != null) throw error;
          return secure;
        },
        legacySecureStorage: legacy == null ? null : () async => legacy!,
      ).resolve(
        databaseState: state,
        requiresExistingCipher: () async => requiresExisting,
      );
}

class _MemoryPreferences implements SharedPreferences {
  final values = <String, Object>{};
  var writeResult = true;
  var removeResult = true;
  Object? writeError;
  void Function()? beforeReload;

  @override
  String? getString(String key) => values[key] as String?;

  @override
  bool containsKey(String key) => values.containsKey(key);

  @override
  Future<bool> setString(String key, String value) async {
    final error = writeError;
    if (error != null) throw error;
    if (writeResult) values[key] = value;
    return writeResult;
  }

  @override
  Future<bool> remove(String key) async {
    if (removeResult) values.remove(key);
    return removeResult;
  }

  @override
  Future<void> reload() async {
    beforeReload?.call();
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected preference call: ${invocation.memberName}',
  );
}

class _MemorySecureStorage extends FlutterSecureStorage {
  final values = <String, String>{};
  final reads = <String>[];
  final writes = <(String, String?)>[];
  Object? writeError;
  Object? readError;
  String? Function(int)? readOverride;
  var persistWrites = true;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    reads.add(key);
    final error = readError;
    if (error != null) throw error;
    final override = readOverride;
    if (override != null) return override(reads.length);
    return values[key];
  }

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
    writes.add((key, value));
    final error = writeError;
    if (error != null) throw error;
    if (!persistWrites) return;
    if (value == null) {
      values.remove(key);
      return;
    }
    values[key] = value;
  }
}
