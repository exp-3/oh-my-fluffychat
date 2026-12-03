// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:fluffychat/config/app_config.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/utils/client_manager.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path_provider_foundation/path_provider_foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:universal_html/html.dart' as html;

import 'cipher.dart';
import 'failure.dart';
import 'reset_database_store.dart';
import 'sdk_secure_storage.dart';

export 'failure.dart';

Future<DatabaseApi> flutterMatrixSdkDatabaseBuilder(String clientName) async {
  try {
    return await _constructDatabase(clientName);
  } catch (e, s) {
    Logs().wtf('Unable to construct database!', e, s);
    if (e is MatrixDatabaseInitializationFailure) rethrow;
    Error.throwWithStackTrace(
      MatrixDatabaseInitializationFailure(
        clientName,
        switch (e) {
          DatabaseEncryptionKeyUnavailable(:final cause) => cause,
          SecureStorageInitializationFailure(:final cause) => cause,
          _ => e,
        },
        reason: switch (e) {
          DatabaseEncryptionKeyUnavailable() =>
            DatabaseFailureReason.encryptionKeyUnavailable,
          SecureStorageInitializationFailure() =>
            DatabaseFailureReason.secureStorageUnavailable,
          _ => DatabaseFailureReason.initializationFailed,
        },
        stackTrace: s,
      ),
      s,
    );
  }
}

Future<void> resetMatrixSdkDatabase(String clientName) async {
  if (kIsWeb) {
    await resetDatabaseStore(clientName);
    return;
  }
  final paths = {
    await _getDatabasePath(clientName),
    await _getLegacyDatabasePath(clientName),
  };
  for (final path in paths) {
    await resetDatabaseStore(clientName, nativePath: path);
  }
}

Future<Directory?> getFileStorageLocation() async {
  try {
    late final Directory temporaryDirectory;
    if (PlatformInfos.isIOS) {
      final containerPath = await PathProviderFoundation().getContainerPath(
        appGroupIdentifier: AppConfig.iosAppGroupId,
      );
      temporaryDirectory = Directory(containerPath!);
    } else if (PlatformInfos.isLinux) {
      temporaryDirectory = await getApplicationCacheDirectory();
    } else {
      temporaryDirectory = await getTemporaryDirectory();
    }
    return await Directory(
      join(temporaryDirectory.path, 'fluffychat_download_cache'),
    ).create(recursive: true);
  } on MissingPlatformDirectoryException catch (_) {
    Logs().w(
      'No temporary directory for file cache available on this platform.',
    );
  }
  return null;
}

Future<MatrixSdkDatabase> _constructDatabase(String clientName) async {
  if (kIsWeb) {
    html.window.navigator.storage?.persist();
    return await MatrixSdkDatabase.init(clientName);
  }

  return coordinateDatabaseInitialization(
    () => _constructNativeDatabase(clientName),
  );
}

Future<MatrixSdkDatabase> _constructNativeDatabase(String clientName) async {
  final path = await _getDatabasePath(clientName);

  // import the SQLite / SQLCipher shared objects / dynamic libraries
  final factory = createDatabaseFactoryFfi();

  // required for [getDatabasesPath]
  databaseFactory = factory;

  final cipher = await getDatabaseCipher(
    databaseState: () => _getDatabaseState(clientName),
    requiresExistingCipher: () => _requiresExistingCipher(clientName),
  );

  final fileStorageLocation = await getFileStorageLocation();

  // migrate from potential previous SQLite database path to current one
  await _migrateLegacyLocation(path, clientName);

  late final Database database;
  try {
    final password = cipher.password;
    final helper = password == null
        ? null
        : SQfLiteEncryptionHelper(
            factory: factory,
            path: path,
            cipher: password,
          );
    await helper?.ensureDatabaseFileEncrypted();

    final openDatabaseOptions = OpenDatabaseOptions(
      version: 1,
      onConfigure: (db) =>
          helper?.applyPragmaKey(db, ensureIncrementalAutoVacuum: true),
    );
    database = await factory.openDatabase(path, options: openDatabaseOptions);
  } catch (e, s) {
    Error.throwWithStackTrace(
      MatrixDatabaseInitializationFailure(
        clientName,
        e,
        reason: DatabaseFailureReason.databaseOpenFailed,
        stackTrace: s,
      ),
      s,
    );
  }

  try {
    final secureStorage = DatabaseSdkSecureStorage(
      clientName: clientName,
      preferences: AppSettings.store,
      storage: cipher.secureStorage,
    );
    final sdkDatabase = await MatrixSdkDatabase.init(
      clientName,
      database: database,
      maxFileSize: 1000 * 1000 * 10,
      fileStorageLocation: fileStorageLocation?.uri,
      deleteFilesAfterDuration: const Duration(days: 30),
      secureStorage: (
        read: (key) => _accessSecureStorage(
          clientName,
          () => secureStorage.callbacks.read(key),
        ),
        write: (key, value) => _accessSecureStorage(
          clientName,
          () => secureStorage.callbacks.write(key, value),
        ),
        delete: (key) => _accessSecureStorage(
          clientName,
          () => secureStorage.callbacks.delete(key),
        ),
      ),
    );
    await secureStorage.initialize(sdkDatabase);
    return sdkDatabase;
  } catch (e, s) {
    try {
      await database.close();
    } catch (closeError, closeStackTrace) {
      Logs().e(
        'Unable to close the database after initialization failed',
        closeError,
        closeStackTrace,
      );
    }
    Error.throwWithStackTrace(e, s);
  }
}

Future<T> _accessSecureStorage<T>(
  String clientName,
  Future<T> Function() action,
) async {
  try {
    return await action();
  } catch (error, stackTrace) {
    if (!PlatformInfos.isMacOS) rethrow;
    Error.throwWithStackTrace(
      MatrixDatabaseInitializationFailure(
        clientName,
        error,
        reason: DatabaseFailureReason.secureStorageUnavailable,
        stackTrace: stackTrace,
      ),
      stackTrace,
    );
  }
}

Future<String> _getDatabaseDirectory() async {
  if (PlatformInfos.isIOS) {
    final containerPath = await PathProviderFoundation().getContainerPath(
      appGroupIdentifier: AppConfig.iosAppGroupId,
    );
    if (containerPath == null) {
      Logs().w('No container path found for iOS app!');
      return (await getLibraryDirectory()).path;
    }
    return containerPath;
  }
  if (PlatformInfos.isMacOS) {
    return (await getLibraryDirectory()).path;
  }
  return (await getApplicationSupportDirectory()).path;
}

Future<String> _getDatabasePath(String clientName) async {
  final databaseDirectory = await _getDatabaseDirectory();

  return join(databaseDirectory, '$clientName.sqlite');
}

Future<DatabaseFileState> _getDatabaseState(String clientName) async {
  final path = await _getDatabasePath(clientName);
  final currentState = await _readDatabaseState(path);
  if (currentState != DatabaseFileState.absent) return currentState;
  return _readDatabaseState(await _getLegacyDatabasePath(clientName));
}

Future<DatabaseFileState> _readDatabaseState(String path) async {
  final file = File(path);
  if (!await file.exists()) return DatabaseFileState.absent;
  final reader = await file.open();
  try {
    final header = await reader.read(16);
    return listEquals(header, 'SQLite format 3\u0000'.codeUnits)
        ? DatabaseFileState.plaintext
        : DatabaseFileState.encrypted;
  } finally {
    await reader.close();
  }
}

Future<bool> _requiresExistingCipher(String clientName) async {
  final clientNames = {
    ...?AppSettings.store.getStringList(ClientManager.clientNamespace),
    clientName,
  };
  for (final name in clientNames) {
    final paths = {
      await _getDatabasePath(name),
      await _getLegacyDatabasePath(name),
    };
    for (final path in paths) {
      if (await _readDatabaseState(path) == DatabaseFileState.encrypted) {
        return true;
      }
    }
  }
  return false;
}

Future<String> _getLegacyDatabasePath(String clientName) async {
  final oldPath = PlatformInfos.isDesktop
      ? (await getApplicationSupportDirectory()).path
      : PlatformInfos.isIOS
      ? (await getLibraryDirectory()).path
      : await getDatabasesPath();

  return join(oldPath, '$clientName.sqlite');
}

Future<void> _migrateLegacyLocation(
  String sqlFilePath,
  String clientName,
) async {
  final oldFilePath = await _getLegacyDatabasePath(clientName);
  if (oldFilePath == sqlFilePath) return;
  if (await File(sqlFilePath).exists()) return;

  final maybeOldFile = File(oldFilePath);
  if (await maybeOldFile.exists()) {
    Logs().i(
      'Migrate legacy location for database from "$oldFilePath" to "$sqlFilePath"',
    );
    await maybeOldFile.copy(sqlFilePath);
    await maybeOldFile.delete();
  }
}
