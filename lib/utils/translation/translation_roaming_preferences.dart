// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'translation_roaming_models.dart';

abstract final class TranslationRoamingPreferences {
  static const configKey = 'chat.fluffy.translation.roaming.config';
  static const secretsKey = 'chat.fluffy.translation.roaming.secrets';

  static TranslationRoamingConfig? readLegacyConfig(SharedPreferences store) {
    try {
      final encoded = store.get(configKey);
      if (encoded is! String) return null;
      final decoded = jsonDecode(encoded);
      if (decoded is! Map<String, Object?>) return null;
      final type = decoded['type'];
      if (type != null &&
          !TranslationRoamingType.values.any((value) => value.name == type)) {
        return null;
      }
      return TranslationRoamingConfig.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  static TranslationRoamingSecrets decodeSecrets(String? encoded) {
    if (encoded == null) return const TranslationRoamingSecrets();
    final json = (jsonDecode(encoded) as Map).cast<String, Object?>();
    return TranslationRoamingSecrets(
      redisPassword: json['redisPassword'] is String
          ? json['redisPassword']! as String
          : '',
      restToken: json['restToken'] is String
          ? json['restToken']! as String
          : '',
      preSharedKey: json['preSharedKey'] is String
          ? json['preSharedKey']! as String
          : '',
    );
  }

  static String encodeSecrets(TranslationRoamingSecrets value) => jsonEncode({
    'redisPassword': value.redisPassword,
    'restToken': value.restToken,
    'preSharedKey': value.preSharedKey.trim(),
  });
}

class TranslationRoamingReadState {
  static const legacyDisabledKey =
      'chat.fluffy.translation.roaming.getex_disabled';

  static String disabledKeyForProvider(String providerId) =>
      '$legacyDisabledKey.$providerId';

  final SharedPreferences? _store;
  final String _disabledKey;
  int _failures = 0;
  int _generation = 0;
  bool _getExDisabled = false;
  Future<void> _writeTail = Future.value();

  TranslationRoamingReadState([
    this._store,
    this._disabledKey = legacyDisabledKey,
  ]) {
    try {
      _getExDisabled = _store?.getBool(_disabledKey) ?? false;
    } catch (_) {
      _getExDisabled = false;
    }
  }

  bool get getExDisabled => _getExDisabled;
  int get generation => _generation;

  Future<void> recordFallback(int generation) {
    if (generation != _generation || _getExDisabled) return _writeTail;
    _failures++;
    if (_failures < 10) return _writeTail;
    _getExDisabled = true;
    return _persist(true);
  }

  Future<void> reset() {
    _generation++;
    _failures = 0;
    _getExDisabled = false;
    return _persist(false);
  }

  Future<void> _persist(bool disabled) {
    final store = _store;
    if (store == null) return Future.value();
    final operation = _writeTail.then((_) async {
      if (disabled) {
        await store.setBool(_disabledKey, true);
        return;
      }
      await store.remove(_disabledKey);
    });
    return _writeTail = operation.catchError((Object _) {});
  }
}
