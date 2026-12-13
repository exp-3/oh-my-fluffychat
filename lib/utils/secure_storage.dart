// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:fluffychat/utils/platform_infos.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:matrix/matrix.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

const _dataProtectionStorage = FlutterSecureStorage(
  mOptions: MacOsOptions(
    accountName: 'chat.fluffy.promax',
    usesDataProtectionKeychain: true,
  ),
);

// The traditional macOS keychain supports distribution without a provisioning
// profile: https://github.com/juliansteenbakker/flutter_secure_storage/tree/develop/flutter_secure_storage_darwin#macos-keychain-sharing-requires-provisioning
const _traditionalStorage = FlutterSecureStorage(
  mOptions: MacOsOptions(
    accountName: 'chat.fluffy.promax',
    usesDataProtectionKeychain: false,
  ),
);

final _macOsStorage = MacOsSecureStorageSelector(
  stateFile: () async => File(
    path.join(
      (await getApplicationSupportDirectory()).path,
      'secure_storage.json',
    ),
  ),
  dataProtectionStorage: _dataProtectionStorage,
  traditionalStorage: _traditionalStorage,
);

Future<FlutterSecureStorage> getAppSecureStorage() async {
  if (!PlatformInfos.canUseSecureStorage) {
    throw SecureStorageInitializationFailure(
      StateError('The Snap password-manager-service plug is disconnected.'),
    );
  }
  if (!PlatformInfos.isMacOS) return const FlutterSecureStorage();
  return _macOsStorage.getStorage();
}

class SecureStorageInitializationFailure implements Exception {
  final Object cause;

  const SecureStorageInitializationFailure(this.cause);

  @override
  String toString() => 'Unable to prepare secure storage: $cause';
}

enum _MacOsKeychainBackend { dataProtection, traditional }

class MacOsSecureStorageSelector {
  static const _probePrefix = 'chat.fluffy.promax.secure_storage_probe.';

  final Future<File> Function() stateFile;
  final FlutterSecureStorage dataProtectionStorage;
  final FlutterSecureStorage traditionalStorage;
  Future<FlutterSecureStorage>? _initialization;
  _MacOsKeychainBackend? _pendingBackend;

  MacOsSecureStorageSelector({
    required this.stateFile,
    required this.dataProtectionStorage,
    required this.traditionalStorage,
  });

  Future<FlutterSecureStorage> getStorage() {
    final initialization = _initialization;
    if (initialization != null) return initialization;

    late final Future<FlutterSecureStorage> operation;
    operation = _initialize().catchError((Object error, StackTrace stackTrace) {
      if (identical(_initialization, operation)) _initialization = null;
      Error.throwWithStackTrace(error, stackTrace);
    });
    return _initialization = operation;
  }

  Future<FlutterSecureStorage> _initialize() async {
    try {
      final file = await stateFile();
      await file.parent.create(recursive: true);
      final lock = await File('${file.path}.lock').open(mode: FileMode.append);
      try {
        await lock.lock(FileLock.blockingExclusive);
        final savedBackend = await _readBackend(file);
        if (savedBackend != null) return _storageFor(savedBackend);

        final backend = _pendingBackend ??= await _selectBackend();
        await _saveBackend(file, backend);
        return _storageFor(backend);
      } finally {
        await lock.close();
      }
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        SecureStorageInitializationFailure(error),
        stackTrace,
      );
    }
  }

  FlutterSecureStorage _storageFor(_MacOsKeychainBackend backend) =>
      switch (backend) {
        _MacOsKeychainBackend.dataProtection => dataProtectionStorage,
        _MacOsKeychainBackend.traditional => traditionalStorage,
      };

  Future<_MacOsKeychainBackend?> _readBackend(File file) async {
    late final String contents;
    try {
      contents = await file.readAsString();
    } on FileSystemException catch (error) {
      if (error.osError?.errorCode == 2) return null;
      rethrow;
    }
    final data = jsonDecode(contents);
    if (data is! Map<String, Object?> || data['version'] != 1) {
      throw const FormatException('Invalid secure storage mode file.');
    }
    return switch (data['backend']) {
      'dataProtection' => _MacOsKeychainBackend.dataProtection,
      'traditional' => _MacOsKeychainBackend.traditional,
      _ => throw const FormatException('Unknown secure storage mode.'),
    };
  }

  Future<_MacOsKeychainBackend> _selectBackend() async {
    final oldEntries = await traditionalStorage.readAll();
    if (oldEntries.keys.any((key) => !key.startsWith(_probePrefix))) {
      return _MacOsKeychainBackend.traditional;
    }

    if (await _probe(dataProtectionStorage, allowMissingEntitlement: true)) {
      return _MacOsKeychainBackend.dataProtection;
    }
    await _probe(traditionalStorage);
    return _MacOsKeychainBackend.traditional;
  }

  Future<bool> _probe(
    FlutterSecureStorage storage, {
    bool allowMissingEntitlement = false,
  }) async {
    final key = '$_probePrefix${const Uuid().v4()}';
    final value = const Uuid().v4();
    var written = false;
    try {
      await storage.write(key: key, value: value);
      written = true;
      if (await storage.read(key: key) != value) {
        throw StateError('Secure storage did not return the probe value.');
      }
    } catch (error, stackTrace) {
      if (written) {
        try {
          await storage.delete(key: key);
        } catch (cleanupError, cleanupStackTrace) {
          Logs().w(
            'Unable to remove keychain probe',
            cleanupError,
            cleanupStackTrace,
          );
        }
      }
      if (allowMissingEntitlement &&
          error is PlatformException &&
          error.details == -34018) {
        return false;
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
    await storage.delete(key: key);
    return true;
  }

  Future<void> _saveBackend(File file, _MacOsKeychainBackend backend) async {
    final temporaryFile = File('${file.path}.${const Uuid().v4()}.tmp');
    try {
      await temporaryFile.writeAsString(
        jsonEncode({'version': 1, 'backend': backend.name}),
        flush: true,
      );
      await temporaryFile.rename(file.path);
    } catch (error, stackTrace) {
      try {
        if (await temporaryFile.exists()) await temporaryFile.delete();
      } catch (cleanupError, cleanupStackTrace) {
        Logs().w(
          'Unable to remove keychain mode temporary file',
          cleanupError,
          cleanupStackTrace,
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }
}
