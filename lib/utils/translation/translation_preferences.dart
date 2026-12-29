// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:fluffychat/utils/legacy_migration.dart';
import 'package:fluffychat/utils/legacy_migration_lock.dart';
import 'package:fluffychat/utils/secure_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:matrix/matrix.dart' show Logs;
import 'package:shared_preferences/shared_preferences.dart';

import 'translation_models.dart';
import 'translation_roaming_models.dart';
import 'translation_roaming_preferences.dart';

abstract interface class TranslationSecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureTranslationSecretStore implements TranslationSecretStore {
  final FlutterSecureStorage? storage;

  const SecureTranslationSecretStore([this.storage]);

  @override
  Future<String?> read(String key) async {
    final storage = this.storage ?? await getAppSecureStorage();
    return storage.read(key: key);
  }

  @override
  Future<void> write(String key, String value) async {
    final storage = this.storage ?? await getAppSecureStorage();
    await storage.write(key: key, value: value);
  }

  @override
  Future<void> delete(String key) async {
    final storage = this.storage ?? await getAppSecureStorage();
    await storage.delete(key: key);
  }
}

class TranslationPreferences {
  static const legacyRoamingProviderId = 'legacy-roaming';
  static const _legacyRoamingMigrated =
      'chat.fluffy.translation.roaming.provider_migrated';

  static const _enabledKey = 'chat.fluffy.translation.enabled';
  static const _skipUnnecessaryTranslationKey =
      'chat.fluffy.translation.skip_unnecessary';
  static const _scopeKey = 'chat.fluffy.translation.scope';
  static const _displayModeKey = 'chat.fluffy.translation.display_mode';
  static const _bilingualColorKey = 'chat.fluffy.translation.bilingual_color';
  static const _bilingualStyleKey = LegacyMigration.bilingualLayoutKey;
  static const _legacyBilingualStyleKey =
      'chat.fluffy.translation.bilingual_style';
  static const _targetLanguageKey = 'chat.fluffy.translation.target_language';
  static const _sourceLanguageKey = 'chat.fluffy.translation.source_language';
  static const _preferRoomLanguageForSourceKey =
      'chat.fluffy.translation.prefer_room_language_source';
  static const _preferRoomLanguageForInputTargetKey =
      'chat.fluffy.translation.prefer_room_language_input_target';
  static const _inputModeKey = 'chat.fluffy.translation.input.mode';
  static const _inputScopeKey = 'chat.fluffy.translation.input.scope';
  static const _inputSourceLanguageKey =
      'chat.fluffy.translation.input.source_language';
  static const _inputTargetLanguageKey =
      'chat.fluffy.translation.input.target_language';
  static const _inputTriggerKey = 'chat.fluffy.translation.input.trigger';
  static const _inputSendModeKey = 'chat.fluffy.translation.input.send_mode';
  static const _providersKey = 'chat.fluffy.translation.providers';
  static const _selectedProviderKey =
      'chat.fluffy.translation.selected_provider';
  static const _privacyAcceptedKey = 'chat.fluffy.translation.privacy_accepted';
  static const _roomSelectionPrefix = 'chat.fluffy.translation.selected_room.';
  static const _roomLanguagePrefix = 'chat.fluffy.translation.room_language.';
  static const _mergeWindowKey = 'chat.fluffy.translation.batch.merge_ms';
  static const _maxMessagesKey = 'chat.fluffy.translation.batch.max_messages';
  static const _maxCharactersKey =
      'chat.fluffy.translation.batch.max_characters';
  static const _retryKey = 'chat.fluffy.translation.batch.structure_retries';
  static const _authenticationPrefix =
      'chat.fluffy.translation.provider_api_key.';
  static const _cachePreSharedKeyPrefix =
      'chat.fluffy.translation.provider_cache_pre_shared_key.';

  final SharedPreferences store;
  final TranslationSecretStore secrets;
  final _cacheReadStates = <String, TranslationRoamingReadState>{};

  TranslationPreferences(this.store, this.secrets);

  static const _pendingCleanupKey =
      'chat.fluffy.translation.pending_cache_cleanup';
  static const _pendingCleanupPrefix =
      'chat.fluffy.translation.pending_cleanup.';
  final Set<String> _knownPendingCleanupKeys = {};

  /// Separate setting keys prevent concurrent Web tabs from overwriting each
  /// other's queue entries. Values contain only IDs/digests, never content.
  List<Map<String, Object?>> get pendingCacheCleanup {
    try {
      final keys = store
          .getKeys()
          .where((key) => key.startsWith(_pendingCleanupPrefix))
          .toSet();
      _knownPendingCleanupKeys.addAll(keys);
      return [
        ...((jsonDecode(store.getString(_pendingCleanupKey) ?? '[]') as List)
            .map((row) => (row as Map).cast<String, Object?>())),
        for (final key in keys)
          (jsonDecode(store.getString(key)!) as Map).cast<String, Object?>(),
      ];
    } catch (_) {
      return [
        {'suspended': true},
      ];
    }
  }

  Future<void> setPendingCacheCleanup(
    List<Map<String, Object?>> identifiers,
  ) async {
    final entries = {
      for (final row in identifiers)
        '$_pendingCleanupPrefix${base64UrlEncode(utf8.encode(jsonEncode(row)))}':
            jsonEncode(row),
    };
    for (final entry in entries.entries) {
      if (!await store.setString(entry.key, entry.value)) {
        throw StateError('Unable to persist translation cleanup');
      }
    }
    for (final key in _knownPendingCleanupKeys.difference(
      entries.keys.toSet(),
    )) {
      if (!await store.remove(key)) {
        throw StateError('Unable to acknowledge translation cleanup');
      }
    }
    _knownPendingCleanupKeys
      ..clear()
      ..addAll(entries.keys);
    if (!await store.remove(_pendingCleanupKey)) {
      throw StateError('Unable to acknowledge legacy translation cleanup');
    }
  }

  bool get enabled => store.getBool(_enabledKey) ?? false;
  bool get skipUnnecessaryTranslation {
    try {
      return store.getBool(_skipUnnecessaryTranslationKey) ?? true;
    } on TypeError {
      return true;
    }
  }

  TranslationScope get scope {
    final saved = _enumValue(
      TranslationScope.values,
      store.getString(_scopeKey),
      TranslationScope.none,
    );
    return switch (saved) {
      TranslationScope.allRooms => TranslationScope.allRooms,
      TranslationScope.unencryptedRooms => TranslationScope.unencryptedRooms,
      TranslationScope.none => TranslationScope.none,
    };
  }

  TranslationDisplayMode get displayMode => _enumValue(
    TranslationDisplayMode.values,
    store.getString(_displayModeKey),
    TranslationDisplayMode.bilingual,
  );
  TranslationBilingualColor get bilingualColor => _enumValue(
    TranslationBilingualColor.values,
    store.getString(_bilingualColorKey) ??
        store.getString(_legacyBilingualStyleKey),
    TranslationBilingualColor.tertiary,
  );
  TranslationBilingualStyle get bilingualStyle {
    final saved = store.getString(_bilingualStyleKey);
    if (saved != null) {
      return _enumValue(
        TranslationBilingualStyle.values,
        saved,
        TranslationBilingualStyle.divider,
      );
    }
    return store.getString(_legacyBilingualStyleKey) == 'background'
        ? TranslationBilingualStyle.background
        : TranslationBilingualStyle.divider;
  }

  String get sourceLanguage => store.getString(_sourceLanguageKey) ?? 'auto';
  bool get preferRoomLanguageForSource =>
      store.getBool(_preferRoomLanguageForSourceKey) ?? false;
  bool get preferRoomLanguageForInputTarget =>
      store.getBool(_preferRoomLanguageForInputTargetKey) ?? true;
  String? get targetLanguage => store.getString(_targetLanguageKey);
  InputTranslationMode get inputMode => _enumValue(
    InputTranslationMode.values,
    store.getString(_inputModeKey),
    InputTranslationMode.disabled,
  );
  InputTranslationScope get inputScope => _enumValue(
    InputTranslationScope.values,
    store.getString(_inputScopeKey),
    InputTranslationScope.automaticRooms,
  );
  String get inputSourceLanguage =>
      store.getString(_inputSourceLanguageKey) ?? 'auto';
  String? get inputTargetLanguage => store.getString(_inputTargetLanguageKey);
  InputTranslationTrigger get inputTrigger => _enumValue(
    InputTranslationTrigger.values,
    store.getString(_inputTriggerKey),
    InputTranslationTrigger.button,
  );
  InputTranslationSendMode get inputSendMode => _enumValue(
    InputTranslationSendMode.values,
    store.getString(_inputSendModeKey),
    InputTranslationSendMode.shortOriginalLongTranslated,
  );
  bool get privacyAccepted => store.getBool(_privacyAcceptedKey) ?? false;

  List<TranslationProviderConfig> get providers {
    final decoded = TranslationProviderConfig.decodeList(_storedProviders);
    final enabled = decoded.indexed.where((entry) => entry.$2.enabled).toList()
      ..sort((a, b) {
        final priority = a.$2.priority!.compareTo(b.$2.priority!);
        return priority != 0 ? priority : a.$1.compareTo(b.$1);
      });
    return [
      for (final (_, provider) in enabled) provider,
      for (final provider in decoded)
        if (!provider.enabled) provider,
    ];
  }

  TranslationBatchSettings get legacyBatchSettings =>
      TranslationBatchSettings.fromJson({
        'merge_ms': store.get(_mergeWindowKey),
        'max_messages': store.get(_maxMessagesKey),
        'max_characters': store.get(_maxCharactersKey),
      });

  Future<void> migrateProviders() async {
    final rows = _providerRows;
    if (!store.containsKey(_retryKey) &&
        !rows.any(_isLegacyProvider) &&
        !_hasLegacyRoaming &&
        !rows.any(_hasDisabledProviderPriority)) {
      return;
    }
    await coordinateLegacyMigration(() async {
      await store.reload();
      await _migrateLegacyProviders();
      if (_hasLegacyRoaming) {
        try {
          await _migrateLegacyRoaming();
        } catch (error) {
          Logs().w(
            '[Translation] Unable to migrate legacy cache provider: '
            '${error.runtimeType}',
          );
        }
      }
      try {
        await _clearDisabledProviderPriorities();
      } catch (error) {
        Logs().w(
          '[Translation] Unable to clear disabled provider priorities: '
          '${error.runtimeType}',
        );
      }
      if (store.containsKey(_retryKey)) {
        try {
          await _saveProviderSettings({_retryKey: null});
        } catch (error) {
          Logs().w(
            '[Translation] Unable to remove legacy retry setting',
            error,
          );
        }
      }
    });
  }

  Future<void> _migrateLegacyProviders() async {
    final legacyRows = <(Map<String, Object?>, TranslationProviderConfig)>[];
    final currentRows = <Object?>[];
    var hasCurrentProvider = false;
    for (final row in _providerRows) {
      final provider = TranslationProviderConfig.tryFromJson(row);
      if (row is Map<String, Object?> &&
          !row.containsKey('priority') &&
          provider != null &&
          !provider.isCache) {
        legacyRows.add((row, provider));
        continue;
      }
      currentRows.add(row);
      hasCurrentProvider = hasCurrentProvider || provider != null;
    }
    if (legacyRows.isEmpty) return;

    final selectedId = store.get(_selectedProviderKey);
    final selected = legacyRows.indexWhere((row) => row.$2.id == selectedId);
    if (selected > 0) legacyRows.insert(0, legacyRows.removeAt(selected));
    final batchSettings = legacyBatchSettings;
    final updated = [
      ...currentRows,
      for (final (index, row) in legacyRows.indexed)
        {
          ...row.$1,
          ...row.$2
              .copyWith(
                batchSettings: batchSettings,
                maxRetries: TranslationProviderConfig.defaultMaxRetries,
                purpose: TranslationProviderPurpose.all,
                enabled: !hasCurrentProvider && index == 0,
                streamResponses:
                    TranslationProviderConfig.defaultStreamResponses,
                responseTimeoutSeconds:
                    TranslationProviderConfig.defaultResponseTimeoutSeconds,
              )
              .toJson(),
        },
    ];
    await _saveProviderSettings({_providersKey: jsonEncode(updated)});
  }

  String? get _storedProviders => switch (store.get(_providersKey)) {
    final String value => value,
    _ => null,
  };

  List<Object?> get _providerRows => _tryReadProviderRows() ?? const [];

  List<Object?>? _tryReadProviderRows() {
    final stored = _storedProviders;
    if (stored == null) {
      return store.containsKey(_providersKey) ? null : const [];
    }
    try {
      final rows = jsonDecode(stored);
      return rows is List<Object?> ? rows : null;
    } on FormatException {
      return null;
    }
  }

  static bool _isLegacyProvider(Object? row) =>
      row is Map<String, Object?> &&
      !row.containsKey('priority') &&
      TranslationProviderConfig.tryFromJson(row)?.isCache == false;

  static bool _hasDisabledProviderPriority(Object? row) =>
      row is Map<String, Object?> &&
      row['enabled'] == false &&
      row['priority'] != null &&
      TranslationProviderConfig.tryFromJson(row) != null;

  Future<void> _clearDisabledProviderPriorities() async {
    final rows = _providerRows;
    if (!rows.any(_hasDisabledProviderPriority)) return;
    final updated = [
      for (final row in rows)
        switch (row) {
          final Map<String, Object?> row
              when _hasDisabledProviderPriority(row) =>
            {...row, 'priority': null},
          final row => row,
        },
    ];
    await _saveProviderSettings({_providersKey: jsonEncode(updated)});
  }

  bool get _hasLegacyRoaming =>
      store.containsKey(TranslationRoamingPreferences.configKey) &&
      store.get(_legacyRoamingMigrated) != true;

  Future<void> _migrateLegacyRoaming() async {
    final old = TranslationRoamingPreferences.readLegacyConfig(store);
    if (old == null || !old.hasSafeEndpoint) return;

    final rows = _tryReadProviderRows();
    if (rows == null) return;
    if (rows.any(_isMigratedCacheRow)) {
      await _saveProviderSettings({_legacyRoamingMigrated: true});
      return;
    }

    final encodedCredentials = await secrets.read(
      TranslationRoamingPreferences.secretsKey,
    );
    final credentials = TranslationRoamingPreferences.decodeSecrets(
      encodedCredentials,
    );
    final provider = TranslationProviderConfig.cache(
      id: legacyRoamingProviderId,
      name: switch (old.type) {
        TranslationRoamingType.redis => 'Redis',
        TranslationRoamingType.upstash => 'Upstash',
      },
      cacheConfig: old,
      enabled: old.enabled,
    );
    final orderedRows = rows.indexed.toList()
      ..sort((a, b) {
        final priority = _storedPriority(a.$2).compareTo(_storedPriority(b.$2));
        return priority != 0 ? priority : a.$1.compareTo(b.$1);
      });
    var nextPriority = provider.enabled ? 1 : 0;
    final updated = [
      if (provider.enabled) provider.toJson(),
      for (final (_, entry) in orderedRows)
        switch (entry) {
          final Map<String, Object?> row
              when TranslationProviderConfig.tryFromJson(row) != null =>
            {
              ...row,
              'priority': row['enabled'] == false ? null : nextPriority++,
            },
          final row => row,
        },
      if (!provider.enabled) provider.toJson(),
    ];
    final disabledKey = TranslationRoamingReadState.disabledKeyForProvider(
      legacyRoamingProviderId,
    );
    final credential = switch (old.type) {
      TranslationRoamingType.redis => credentials.redisPassword,
      TranslationRoamingType.upstash => credentials.restToken,
    };
    final preSharedKey = credentials.preSharedKey.trim();
    final previousCredential = credential.isEmpty
        ? null
        : await readAuthentication(legacyRoamingProviderId);
    final previousPreSharedKey = preSharedKey.isEmpty
        ? null
        : await readCachePreSharedKey(legacyRoamingProviderId);
    var credentialChanged = false;
    var preSharedKeyChanged = false;
    try {
      if (credential.isNotEmpty && credential != previousCredential) {
        credentialChanged = true;
        await writeAuthentication(legacyRoamingProviderId, credential);
      }
      if (preSharedKey.isNotEmpty && preSharedKey != previousPreSharedKey) {
        preSharedKeyChanged = true;
        await setCachePreSharedKey(legacyRoamingProviderId, preSharedKey);
      }
      await _saveProviderSettings({
        if (store.get(TranslationRoamingReadState.legacyDisabledKey) == true)
          disabledKey: true,
        _providersKey: jsonEncode(updated),
        _legacyRoamingMigrated: true,
      });
    } catch (_) {
      if (!_providerRows.any(_isMigratedCacheRow)) {
        await Future.wait([
          if (credentialChanged)
            previousCredential == null
                ? deleteAuthentication(legacyRoamingProviderId)
                : writeAuthentication(
                    legacyRoamingProviderId,
                    previousCredential,
                  ),
          if (preSharedKeyChanged)
            setCachePreSharedKey(legacyRoamingProviderId, previousPreSharedKey),
        ]);
      }
      rethrow;
    }
  }

  static bool _isMigratedCacheRow(Object? row) =>
      row is Map<String, Object?> && row['id'] == legacyRoamingProviderId;

  static int _storedPriority(Object? row) => switch (row) {
    {'enabled': false} => 0,
    {'priority': final int priority} when priority >= 0 => priority,
    _ => 0,
  };

  bool? roomTranslationOverride(String userId, String roomId) =>
      store.getBool(_roomKey(userId, roomId));

  @Deprecated('Use roomTranslationOverride')
  bool roomSelected(String userId, String roomId) =>
      roomTranslationOverride(userId, roomId) ?? false;

  String? roomLanguage(String userId, String roomId) =>
      store.getString(_roomLanguageKey(userId, roomId));

  Future<void> setEnabled(bool value) => store.setBool(_enabledKey, value);
  Future<void> setSkipUnnecessaryTranslation(bool value) async {
    if (!await store.setBool(_skipUnnecessaryTranslationKey, value)) {
      throw StateError('Could not save translation filter preference');
    }
  }

  Future<void> setScope(TranslationScope value) =>
      store.setString(_scopeKey, value.name);
  Future<void> setDisplayMode(TranslationDisplayMode value) =>
      store.setString(_displayModeKey, value.name);
  Future<void> setBilingualColor(TranslationBilingualColor value) =>
      store.setString(_bilingualColorKey, value.name);
  Future<void> setBilingualStyle(TranslationBilingualStyle value) =>
      store.setString(_bilingualStyleKey, value.name);
  Future<void> setSourceLanguage(String value) =>
      store.setString(_sourceLanguageKey, value);
  Future<void> setPreferRoomLanguageForSource(bool value) =>
      store.setBool(_preferRoomLanguageForSourceKey, value);
  Future<void> setPreferRoomLanguageForInputTarget(bool value) =>
      store.setBool(_preferRoomLanguageForInputTargetKey, value);
  Future<void> setTargetLanguage(String value) =>
      store.setString(_targetLanguageKey, value);
  Future<void> setInputMode(InputTranslationMode value) =>
      store.setString(_inputModeKey, value.name);
  Future<void> setInputScope(InputTranslationScope value) =>
      store.setString(_inputScopeKey, value.name);
  Future<void> setInputSourceLanguage(String value) =>
      store.setString(_inputSourceLanguageKey, value);
  Future<void> setInputTargetLanguage(String value) =>
      store.setString(_inputTargetLanguageKey, value);
  Future<void> setInputTrigger(InputTranslationTrigger value) =>
      store.setString(_inputTriggerKey, value.name);
  Future<void> setInputSendMode(InputTranslationSendMode value) =>
      store.setString(_inputSendModeKey, value.name);
  Future<void> acceptPrivacyNotice() =>
      store.setBool(_privacyAcceptedKey, true);
  Future<void> saveProviders(
    List<TranslationProviderConfig> value, {
    TranslationBatchSettings? legacyBatchSettings,
  }) async {
    if (value.any((provider) => !provider.isValid)) {
      throw ArgumentError('Invalid translation provider settings');
    }
    if (legacyBatchSettings != null && !legacyBatchSettings.isValid) {
      throw ArgumentError.value(legacyBatchSettings, 'legacyBatchSettings');
    }
    await _saveProviderSettings({
      if (legacyBatchSettings != null) ...{
        _mergeWindowKey: legacyBatchSettings.mergeWindowMs,
        _maxMessagesKey: legacyBatchSettings.maxMessages,
        _maxCharactersKey: legacyBatchSettings.maxCharacters,
      },
      _providersKey: TranslationProviderConfig.encodeList(value),
    });
  }

  Future<void> _saveProviderSettings(Map<String, Object?> updates) async {
    final previous = <String, Object?>{};
    try {
      for (final entry in updates.entries) {
        final value = store.get(entry.key);
        if (value == entry.value) continue;
        previous[entry.key] = value;
        await _writeProviderSetting(entry.key, entry.value);
      }
    } catch (error, stackTrace) {
      var restored = true;
      for (final entry in previous.entries.toList().reversed) {
        try {
          await _writeProviderSetting(entry.key, entry.value);
        } catch (_) {
          restored = false;
        }
      }
      if (!restored) {
        await store.reload();
        throw StateError('Unable to restore translation provider settings');
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> _writeProviderSetting(String key, Object? value) async {
    final saved = await switch (value) {
      null => store.remove(key),
      final String value => store.setString(key, value),
      final int value => store.setInt(key, value),
      final bool value => store.setBool(key, value),
      final double value => store.setDouble(key, value),
      final List<String> value => store.setStringList(key, value),
      _ => throw ArgumentError.value(value, 'value'),
    };
    if (!saved) throw StateError('Unable to save translation setting $key');
  }

  Future<void> setRoomSelected(String userId, String roomId, bool value) =>
      store.setBool(_roomKey(userId, roomId), value);

  Future<void> setRoomTranslationOverride(
    String userId,
    String roomId,
    bool? value,
  ) => value == null
      ? store.remove(_roomKey(userId, roomId))
      : store.setBool(_roomKey(userId, roomId), value);

  Future<void> setRoomLanguage(String userId, String roomId, String? value) =>
      value == null || value.trim().isEmpty
      ? store.remove(_roomLanguageKey(userId, roomId))
      : store.setString(_roomLanguageKey(userId, roomId), value.trim());

  Future<String?> readAuthentication(String providerId) =>
      secrets.read('$_authenticationPrefix$providerId');
  Future<void> writeAuthentication(String providerId, String value) =>
      secrets.write('$_authenticationPrefix$providerId', value);
  Future<void> deleteAuthentication(String providerId) =>
      secrets.delete('$_authenticationPrefix$providerId');

  Future<String?> readCachePreSharedKey(String providerId) =>
      secrets.read('$_cachePreSharedKeyPrefix$providerId');

  Future<void> setCachePreSharedKey(String providerId, String? value) {
    final key = '$_cachePreSharedKeyPrefix$providerId';
    return value == null ? secrets.delete(key) : secrets.write(key, value);
  }

  Future<TranslationRoamingSecrets> readCacheSecrets(
    String providerId, {
    TranslationRoamingType? type,
  }) async {
    final cacheType =
        type ??
        providers
            .where((provider) => provider.id == providerId)
            .firstOrNull
            ?.cacheConfig
            ?.type;
    if (cacheType == null) return const TranslationRoamingSecrets();
    try {
      final credential = await readAuthentication(providerId) ?? '';
      return TranslationRoamingSecrets(
        redisPassword: cacheType == TranslationRoamingType.redis
            ? credential
            : '',
        restToken: cacheType == TranslationRoamingType.upstash
            ? credential
            : '',
        preSharedKey: await readCachePreSharedKey(providerId) ?? '',
      );
    } catch (_) {
      throw const TranslationRoamingException(
        TranslationRoamingError.configuration,
      );
    }
  }

  TranslationRoamingReadState cacheReadState(String providerId) =>
      _cacheReadStates.putIfAbsent(
        providerId,
        () => TranslationRoamingReadState(
          store,
          TranslationRoamingReadState.disabledKeyForProvider(providerId),
        ),
      );

  static T _enumValue<T extends Enum>(
    List<T> values,
    String? name,
    T fallback,
  ) {
    for (final value in values) {
      if (value.name == name) return value;
    }
    return fallback;
  }

  static String _roomKey(String userId, String roomId) =>
      '$_roomSelectionPrefix${base64UrlEncode(utf8.encode(jsonEncode([userId, roomId])))}';

  static String _roomLanguageKey(String userId, String roomId) =>
      '$_roomLanguagePrefix${base64UrlEncode(utf8.encode(jsonEncode([userId, roomId])))}';
}
