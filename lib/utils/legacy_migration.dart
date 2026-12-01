// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:collection/collection.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'legacy_migration_lock.dart';
import 'translation/translation_models.dart';

abstract class LegacyMigration {
  static const legacyProductDefault = 'FluffyChat';
  static const applicationDefault = 'FluffyChat+';
  static const logoUrlDefault = 'https://fluffychat.im/img/logo.png';
  static const productNameKey = 'chat.fluffy.product_name';
  static const applicationNameKey = 'chat.fluffy.application_name';
  static const logoUrlKey = 'chat.fluffy.logo_url';
  static const bilingualLayoutKey = 'chat.fluffy.translation.bilingual_layout';
  static Future<void> _settingsTail = Future.value();

  static Future<void> migrateSettings(
    SharedPreferences store, {
    String? configuredApplicationName,
    Future<void> Function(Future<void> Function())? coordinate,
    Future<void> Function()? reload,
  }) async {
    final previous = _settingsTail;
    final completed = Completer<void>();
    _settingsTail = completed.future;
    try {
      await previous;
      await (coordinate ?? coordinateLegacyMigration)(() async {
        await (reload ?? store.reload)();
        await updateSettingIf(
          store,
          logoUrlKey,
          'https://fluffychat.im/assets/favicon.png',
          logoUrlKey,
          logoUrlDefault,
        );
        await updateSettingIf(
          store,
          bilingualLayoutKey,
          'outsideBubble',
          bilingualLayoutKey,
          TranslationBilingualStyle.outside.name,
        );
        if (store.containsKey(productNameKey)) return;

        final storedApplicationName = store.get(applicationNameKey);
        final productName = storedApplicationName is String
            ? storedApplicationName
            : configuredApplicationName ?? legacyProductDefault;
        final applicationName = productName == legacyProductDefault
            ? applicationDefault
            : productName;
        await updateSettingIf(
          store,
          productNameKey,
          null,
          applicationNameKey,
          applicationName,
        );
        await updateSettingIf(
          store,
          productNameKey,
          null,
          productNameKey,
          productName,
        );
      });
    } finally {
      completed.complete();
    }
  }

  static Future<bool> updateSettingIf(
    SharedPreferences store,
    String sourceKey,
    Object? expectedValue,
    String targetKey,
    Object value,
  ) async {
    if (!const DeepCollectionEquality().equals(
      store.get(sourceKey),
      expectedValue,
    )) {
      return false;
    }

    await _saveSetting(store, targetKey, value);
    return true;
  }

  static Future<void> _saveSetting(
    SharedPreferences store,
    String key,
    Object value,
  ) async {
    final saved = await switch (value) {
      final String value => store.setString(key, value),
      final bool value => store.setBool(key, value),
      final int value => store.setInt(key, value),
      final double value => store.setDouble(key, value),
      final List<String> value => store.setStringList(key, value),
      _ => throw ArgumentError.value(
        value,
        'value',
        'Unsupported setting type',
      ),
    };
    if (!saved) {
      throw StateError('Unable to save migrated setting $key');
    }
  }

  static Future<void> migrateTranslationCache({
    required Future<bool> Function() needsUpgrade,
    required Future<void> Function() onUpgrade,
    required Future<void> Function() upgrade,
  }) async {
    if (!await needsUpgrade()) return;
    await onUpgrade();
    await upgrade();
  }
}
