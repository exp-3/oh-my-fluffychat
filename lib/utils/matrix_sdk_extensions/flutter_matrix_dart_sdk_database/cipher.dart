// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:math';

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/client_manager.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:matrix/matrix.dart';
import 'package:synchronized/synchronized.dart';

import 'failure.dart';

const _passwordStorageKey = 'database_password';
final _databaseCipherLock = Lock();
Object? _pendingDatabaseEncryptionWarning;

void clearPendingDatabaseEncryptionWarning() {
  _pendingDatabaseEncryptionWarning = null;
}

Future<void> showPendingDatabaseEncryptionWarning() async {
  final exception = _pendingDatabaseEncryptionWarning;
  clearPendingDatabaseEncryptionWarning();
  if (exception == null) return;
  try {
    await _sendNoEncryptionWarning(exception);
  } catch (error, stackTrace) {
    Logs().w('Unable to show database encryption warning', error, stackTrace);
  }
}

const iosOptions = IOSOptions(
  groupId: 'group.im.fluffychat.app',
  accessibility: .first_unlock,
);

Future<FlutterSecureStorage> getDatabaseSecureStorage() async {
  if (PlatformInfos.isMacOS) return getAppSecureStorage();
  return const FlutterSecureStorage(iOptions: iosOptions);
}

Future<String?> getDatabaseCipher({
  required Future<bool> Function() requiresExistingCipher,
}) => _databaseCipherLock.synchronized(
  () => _getDatabaseCipher(requiresExistingCipher: requiresExistingCipher),
);

Future<String?> _getDatabaseCipher({
  required Future<bool> Function() requiresExistingCipher,
}) async {
  String? password;

  try {
    final databaseSecureStorage = await getDatabaseSecureStorage();
    password = await databaseSecureStorage.read(key: _passwordStorageKey);
    if (password != null) return password;

    if (PlatformInfos.isIOS) {
      final appSecureStorage = await getAppSecureStorage();
      final legacyPassword = await appSecureStorage.read(
        key: _passwordStorageKey,
      );
      if (legacyPassword != null) {
        Logs().i('Migrate database key location on iOS...');
        await databaseSecureStorage.write(
          key: _passwordStorageKey,
          value: legacyPassword,
        );
        return legacyPassword;
      }
    }

    if (await requiresExistingCipher()) {
      throw DatabaseEncryptionKeyUnavailable(
        StateError('The existing database key is unavailable.'),
      );
    }

    final rng = Random.secure();
    final list = Uint8List(32);
    list.setAll(0, Iterable.generate(list.length, (i) => rng.nextInt(256)));
    final newPassword = base64UrlEncode(list);
    await databaseSecureStorage.write(
      key: _passwordStorageKey,
      value: newPassword,
    );
    // workaround for if we just wrote to the key and it still doesn't exist
    password = await databaseSecureStorage.read(key: _passwordStorageKey);
    if (password == null) throw MissingPluginException();
    return password;
  } on DatabaseEncryptionKeyUnavailable {
    rethrow;
  } on SecureStorageInitializationFailure {
    rethrow;
  } on MissingPluginException catch (e, s) {
    if (PlatformInfos.isMacOS) {
      Error.throwWithStackTrace(SecureStorageInitializationFailure(e), s);
    }
    if (await requiresExistingCipher()) {
      Error.throwWithStackTrace(DatabaseEncryptionKeyUnavailable(e), s);
    }
    Logs().w('Database encryption is not supported on this platform', e);
    _pendingDatabaseEncryptionWarning ??= e;
  } catch (e, s) {
    if (PlatformInfos.isMacOS) {
      Error.throwWithStackTrace(SecureStorageInitializationFailure(e), s);
    }
    if (await requiresExistingCipher()) {
      Error.throwWithStackTrace(DatabaseEncryptionKeyUnavailable(e), s);
    }
    Logs().w('Unable to init database encryption', e, s);
    _pendingDatabaseEncryptionWarning ??= e;
  }
  return null;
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
