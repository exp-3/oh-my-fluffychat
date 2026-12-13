// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fluffychat/config/app_config.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/client_manager.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:matrix/matrix.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

import 'failure.dart';

const _passwordStorageKey = 'database_password';
const _fallbackPasswordKey = 'chat.fluffy.database_password_fallback';
const _fallbackWarningKey = 'chat.fluffy.database_key_storage_warning_shown';
final _databaseCipherLock = Lock();
Object? _pendingDatabaseEncryptionWarning;
Object? _pendingDatabaseKeyStorageWarning;

void clearPendingDatabaseEncryptionWarning() {
  _pendingDatabaseEncryptionWarning = null;
  _pendingDatabaseKeyStorageWarning = null;
}

Future<void> showPendingDatabaseEncryptionWarning() async {
  final plaintextWarning = _pendingDatabaseEncryptionWarning;
  final keyStorageWarning = _pendingDatabaseKeyStorageWarning;
  clearPendingDatabaseEncryptionWarning();
  if (plaintextWarning != null) {
    try {
      await _sendNoEncryptionWarning(plaintextWarning);
    } catch (error, stackTrace) {
      Logs().w('Unable to show database encryption warning', error, stackTrace);
    }
  }
  try {
    if (keyStorageWarning != null &&
        AppSettings.store.getBool(_fallbackWarningKey) != true) {
      final l10n = await lookupL10n(PlatformDispatcher.instance.locale);
      final shown = await ClientManager.sendInitNotification(
        l10n.databaseKeyStorageUnavailable,
        '',
        id: 1,
      );
      if (shown) await AppSettings.store.setBool(_fallbackWarningKey, true);
    }
  } catch (error, stackTrace) {
    Logs().w('Unable to show database key storage warning', error, stackTrace);
  }
}

const iosOptions = IOSOptions(
  groupId: AppConfig.iosAppGroupId,
  accessibility: .first_unlock,
);

Future<FlutterSecureStorage> getDatabaseSecureStorage() async {
  if (PlatformInfos.isMacOS || !PlatformInfos.canUseSecureStorage) {
    return getAppSecureStorage();
  }
  return const FlutterSecureStorage(iOptions: iosOptions);
}

enum DatabaseFileState { absent, plaintext, encrypted }

enum DatabaseStorageMode { secure, settings, plaintext }

class DatabaseCipher {
  final String? password;
  final FlutterSecureStorage? secureStorage;
  final DatabaseStorageMode mode;
  final Object? cause;

  const DatabaseCipher({
    required this.password,
    required this.mode,
    this.secureStorage,
    this.cause,
  });
}

Future<T> coordinateDatabaseInitialization<T>(Future<T> Function() action) =>
    _databaseCipherLock.synchronized(() async {
      final directory = await getApplicationSupportDirectory();
      await directory.create(recursive: true);
      final lock = await File(
        path.join(directory.path, 'database-key.lock'),
      ).open(mode: FileMode.append);
      try {
        await lock.lock(FileLock.blockingExclusive);
        await AppSettings.store.reload();
        return await action();
      } finally {
        await lock.close();
      }
    });

Future<DatabaseCipher> getDatabaseCipher({
  required Future<DatabaseFileState> Function() databaseState,
  required Future<bool> Function() requiresExistingCipher,
}) async {
  final result =
      await DatabaseCipherResolver(
        preferences: AppSettings.store,
        secureStorage: getDatabaseSecureStorage,
        legacySecureStorage: PlatformInfos.isIOS ? getAppSecureStorage : null,
      ).resolve(
        databaseState: await databaseState(),
        requiresExistingCipher: requiresExistingCipher,
      );
  switch (result.mode) {
    case DatabaseStorageMode.settings:
      _pendingDatabaseKeyStorageWarning ??= result.cause;
    case DatabaseStorageMode.plaintext:
      _pendingDatabaseEncryptionWarning ??= result.cause;
    case DatabaseStorageMode.secure:
      break;
  }
  return result;
}

class DatabaseCipherResolver {
  final SharedPreferences preferences;
  final Future<FlutterSecureStorage> Function() secureStorage;
  final Future<FlutterSecureStorage> Function()? legacySecureStorage;

  const DatabaseCipherResolver({
    required this.preferences,
    required this.secureStorage,
    this.legacySecureStorage,
  });

  Future<DatabaseCipher> resolve({
    required DatabaseFileState databaseState,
    required Future<bool> Function() requiresExistingCipher,
  }) async {
    final fallback = _readFallback();
    String? password;
    Object? failure;
    FlutterSecureStorage? storage;

    try {
      storage = await secureStorage();
      password = await storage.read(key: _passwordStorageKey);
      if (password == null && legacySecureStorage != null) {
        final legacy = await legacySecureStorage!();
        password = await legacy.read(key: _passwordStorageKey);
        if (password != null) {
          _checkConflict(password, fallback);
          await _writeSecurePassword(storage, password);
        }
      }
      _checkPassword(password);
      _checkConflict(password, fallback);
      if (fallback != null) {
        password = fallback;
        await _writeSecurePassword(storage, password);
      }
      if (password == null) {
        if (await requiresExistingCipher()) {
          throw DatabaseEncryptionKeyUnavailable(
            StateError('The existing database key is unavailable.'),
          );
        }
        password = _newPassword();
        await _writeSecurePassword(storage, password);
      }
    } on DatabaseEncryptionKeyUnavailable {
      rethrow;
    } catch (error) {
      failure = error;
    }

    if (failure == null) {
      if (fallback != null) {
        try {
          if (!await preferences.remove(_fallbackPasswordKey)) {
            throw StateError('Unable to remove the fallback database key.');
          }
          await preferences.reload();
          if (preferences.containsKey(_fallbackPasswordKey)) {
            throw StateError('The migrated fallback database key remains.');
          }
        } catch (_) {
          Logs().w('Unable to remove the migrated fallback database key');
        }
      }
      return DatabaseCipher(
        password: password,
        mode: DatabaseStorageMode.secure,
        secureStorage: storage,
      );
    }

    if (databaseState == DatabaseFileState.plaintext) {
      return DatabaseCipher(
        password: null,
        mode: DatabaseStorageMode.plaintext,
        cause: failure,
      );
    }

    password = fallback ?? password;
    if (password == null) {
      if (await requiresExistingCipher()) {
        throw DatabaseEncryptionKeyUnavailable(failure);
      }
      password = _newPassword();
    }
    if (fallback == null) await _saveFallback(password);
    return DatabaseCipher(
      password: password,
      mode: DatabaseStorageMode.settings,
      cause: failure,
    );
  }

  String? _readFallback() {
    try {
      final password = preferences.getString(_fallbackPasswordKey);
      _checkPassword(password);
      return password;
    } on DatabaseEncryptionKeyUnavailable {
      rethrow;
    } catch (_) {
      throw DatabaseEncryptionKeyUnavailable(
        StateError('The saved fallback database key is invalid.'),
      );
    }
  }

  static void _checkPassword(String? password) {
    if (password != null && password.isEmpty) {
      throw DatabaseEncryptionKeyUnavailable(
        StateError('The stored database key is empty.'),
      );
    }
  }

  static void _checkConflict(String? password, String? fallback) {
    if (password != null && fallback != null && password != fallback) {
      throw DatabaseEncryptionKeyUnavailable(
        StateError('The secure and fallback database keys conflict.'),
      );
    }
  }

  static Future<void> _writeSecurePassword(
    FlutterSecureStorage storage,
    String password,
  ) async {
    await storage.write(key: _passwordStorageKey, value: password);
    final saved = await storage.read(key: _passwordStorageKey);
    if (saved == null) throw StateError('The database key was not saved.');
    if (saved != password) {
      throw DatabaseEncryptionKeyUnavailable(
        StateError('The saved database key does not match the original key.'),
      );
    }
  }

  Future<void> _saveFallback(String password) async {
    try {
      if (!await preferences.setString(_fallbackPasswordKey, password)) {
        throw StateError('Unable to save the fallback database key.');
      }
      await preferences.reload();
      if (preferences.getString(_fallbackPasswordKey) != password) {
        throw StateError('Unable to verify the fallback database key.');
      }
    } catch (_) {
      throw DatabaseEncryptionKeyUnavailable(
        StateError('Unable to persist the fallback database key in settings.'),
      );
    }
  }

  static String _newPassword() {
    final rng = Random.secure();
    return base64UrlEncode(List<int>.generate(32, (_) => rng.nextInt(256)));
  }
}

Future<void> _sendNoEncryptionWarning(Object exception) async {
  final isStored = AppSettings.noEncryptionWarningShown.value;

  if (isStored == true) return;

  final l10n = await lookupL10n(PlatformDispatcher.instance.locale);
  final shown = await ClientManager.sendInitNotification(
    l10n.noDatabaseEncryption,
    exception.toString(),
  );
  if (shown) await AppSettings.noEncryptionWarningShown.setItem(true);
}
