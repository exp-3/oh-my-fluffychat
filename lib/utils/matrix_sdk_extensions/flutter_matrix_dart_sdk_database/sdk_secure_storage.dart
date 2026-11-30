// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:fluffychat/utils/secure_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:matrix/encryption/ssss.dart' show cacheTypes;
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DatabaseSdkSecureStorage {
  final String _clientName;
  final SharedPreferences _preferences;
  final FlutterSecureStorage? _storage;
  var _enabled = false;

  DatabaseSdkSecureStorage({
    required String clientName,
    required SharedPreferences preferences,
    FlutterSecureStorage? storage,
  }) : _clientName = clientName,
       _preferences = preferences,
       _storage = storage;

  String get _pendingKey =>
      'chat.fluffy.database.sdk_pending.${Uri.encodeComponent(_clientName)}';

  ({
    Future<String?> Function(String key) read,
    Future<void> Function(String key, String value) write,
    Future<void> Function(String key) delete,
  })
  get callbacks => (read: _read, write: _write, delete: _delete);

  Future<void> initialize(MatrixSdkDatabase database) async {
    _enabled = false;
    final pending = _pending;
    final storage = _storage;
    if (storage == null) {
      if (!pending) await _setPending(true);
      return;
    }
    if (!pending) {
      _enabled = true;
      return;
    }

    // Secure storage may still contain credentials from before the fallback.
    // Read the database while callbacks are disabled before replacing them.
    final client = await database.getClient(_clientName);
    final clientData = _clientData(client);
    final values = <String, String?>{
      'client_data_$_clientName': clientData == null
          ? null
          : jsonEncode(clientData),
      'olm_account_$_clientName': clientData == null
          ? null
          : client?['olm_account'] as String?,
    };
    for (final type in cacheTypes) {
      final cache = clientData == null
          ? null
          : await database.getSSSSCache(type);
      values['ssss_cache_${_clientName}_$type'] = cache == null
          ? null
          : jsonEncode(cache.toJson());
    }

    try {
      for (final entry in values.entries) {
        final value = entry.value;
        await (value == null
            ? storage.delete(key: entry.key)
            : storage.write(key: entry.key, value: value));
        if (await storage.read(key: entry.key) != value) {
          throw StateError('Secure storage verification failed.');
        }
      }
    } catch (error, stackTrace) {
      Logs().w(
        'Unable to synchronize the database with secure storage',
        error,
        stackTrace,
      );
      return;
    }

    await _setPending(false);
    _enabled = true;
  }

  bool get _pending {
    try {
      return _preferences.getBool(_pendingKey) ?? false;
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        SecureStorageInitializationFailure(error),
        stackTrace,
      );
    }
  }

  Future<void> _setPending(bool pending) async {
    try {
      final saved = pending
          ? await _preferences.setBool(_pendingKey, true)
          : await _preferences.remove(_pendingKey);
      if (!saved) {
        throw StateError('Unable to save the database synchronization state.');
      }
      await _preferences.reload();
      if (_preferences.getBool(_pendingKey) != (pending ? true : null)) {
        throw StateError(
          'Unable to verify the database synchronization state.',
        );
      }
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        SecureStorageInitializationFailure(error),
        stackTrace,
      );
    }
  }

  static Map<String, String>? _clientData(Map<String, Object?>? client) {
    if (client == null) return null;
    for (final key in const ['homeserver_url', 'token', 'user_id']) {
      final value = client[key];
      if (value is! String || value.isEmpty) return null;
    }
    return {
      for (final key in const [
        'homeserver_url',
        'token',
        'token_expires_at',
        'user_id',
        'refresh_token',
        'oidc_client_id',
        'device_id',
        'device_name',
      ])
        if (client[key] case final String value) key: value,
    };
  }

  Future<String?> _read(String key) async {
    if (!_enabled) return null;
    return _storage!.read(key: key);
  }

  Future<void> _write(String key, String value) async {
    if (!_enabled) return;
    await _storage!.write(key: key, value: value);
  }

  Future<void> _delete(String key) async {
    if (!_enabled) return;
    await _storage!.delete(key: key);
  }
}
