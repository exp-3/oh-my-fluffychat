// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'legacy_migration_lock.dart';

abstract class LegacyMigration {
  static const legacyProductDefault = 'FluffyChat';
  static const applicationDefault = 'FluffyChat+';
  static const productNameKey = 'chat.fluffy.product_name';
  static const applicationNameKey = 'chat.fluffy.application_name';
  static const _pendingNamesKey = 'chat.fluffy.legacy.name_split_pending';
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
        if (store.getString(productNameKey) != null) {
          await _clearPendingNames(store);
          return;
        }

        final pending = store.getString(_pendingNamesKey);
        final localName = pending == null
            ? store.getString(applicationNameKey)
            : null;
        final productName =
            localName ?? configuredApplicationName ?? legacyProductDefault;
        final applicationName = productName == legacyProductDefault
            ? applicationDefault
            : productName;
        final names = pending == null
            ? (productName: productName, applicationName: applicationName)
            : _readNames(pending);
        if (pending == null) {
          // Preserve the original name if startup stops between these writes.
          await _saveString(
            store,
            _pendingNamesKey,
            jsonEncode({
              'productName': names.productName,
              'applicationName': names.applicationName,
            }),
          );
        }

        await _saveString(store, applicationNameKey, names.applicationName);
        await _saveString(store, productNameKey, names.productName);
        await _clearPendingNames(store);
      });
    } finally {
      completed.complete();
    }
  }

  static ({String productName, String applicationName}) _readNames(
    String pending,
  ) {
    final decoded = jsonDecode(pending);
    if (decoded case {
      'productName': final String productName,
      'applicationName': final String applicationName,
    }) {
      return (productName: productName, applicationName: applicationName);
    }
    throw const FormatException('Invalid pending application name migration');
  }

  static Future<void> _saveString(
    SharedPreferences store,
    String key,
    String value,
  ) async {
    if (!await store.setString(key, value)) {
      throw StateError('Unable to save application name migration');
    }
  }

  static Future<void> _clearPendingNames(SharedPreferences store) async {
    if (!store.containsKey(_pendingNamesKey)) return;
    if (!await store.remove(_pendingNamesKey)) {
      throw StateError('Unable to finish application name migration');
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
