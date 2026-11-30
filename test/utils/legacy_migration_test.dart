// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:fluffychat/utils/legacy_migration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _pendingNamesKey = 'chat.fluffy.legacy.name_split_pending';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('new installs retain product and rename the application', () async {
    final store = await _store();

    await _migrate(store);

    expect(store.getString(LegacyMigration.productNameKey), 'FluffyChat');
    expect(store.getString(LegacyMigration.applicationNameKey), 'FluffyChat+');
    expect(store.containsKey(_pendingNamesKey), isFalse);
  });

  for (final oldName in ['FluffyChat', 'Company Chat', 'FluffyChat+', '']) {
    test('local "$oldName" takes precedence over configuration', () async {
      final store = await _store({LegacyMigration.applicationNameKey: oldName});

      await _migrate(store, configuredApplicationName: 'Managed App');

      expect(store.getString(LegacyMigration.productNameKey), oldName);
      expect(
        store.getString(LegacyMigration.applicationNameKey),
        oldName == 'FluffyChat' ? 'FluffyChat+' : oldName,
      );
    });
  }

  for (final configuredName in [
    'FluffyChat',
    'Company Chat',
    'FluffyChat+',
    '',
  ]) {
    test('configured "$configuredName" supplies the original name', () async {
      final store = await _store();

      await _migrate(store, configuredApplicationName: configuredName);

      expect(store.getString(LegacyMigration.productNameKey), configuredName);
      expect(
        store.getString(LegacyMigration.applicationNameKey),
        configuredName == 'FluffyChat' ? 'FluffyChat+' : configuredName,
      );
      expect(store.containsKey(_pendingNamesKey), isFalse);
    });
  }

  for (final productName in ['Original Product', '']) {
    test('existing "$productName" skips migration after reset', () async {
      final store = await _store({LegacyMigration.productNameKey: productName});

      await _migrate(store, configuredApplicationName: 'Changed App');

      expect(store.getString(LegacyMigration.productNameKey), productName);
      expect(store.containsKey(LegacyMigration.applicationNameKey), isFalse);
    });
  }

  test('changing the application name never runs the split again', () async {
    final store = await _store();
    await _migrate(store);
    await store.setString(LegacyMigration.applicationNameKey, 'Another App');

    await _migrate(store, configuredApplicationName: 'Changed App');

    expect(store.getString(LegacyMigration.productNameKey), 'FluffyChat');
    expect(store.getString(LegacyMigration.applicationNameKey), 'Another App');
  });

  test('an invalid product type fails without changing names', () async {
    final store = await _store({
      LegacyMigration.productNameKey: true,
      LegacyMigration.applicationNameKey: 'Existing App',
    });

    await expectLater(_migrate(store), throwsA(isA<TypeError>()));

    expect(store.getBool(LegacyMigration.productNameKey), isTrue);
    expect(store.getString(LegacyMigration.applicationNameKey), 'Existing App');
    expect(store.containsKey(_pendingNamesKey), isFalse);
  });

  for (final displayWritten in [false, true]) {
    test('interrupted split resumes its snapshot ($displayWritten)', () async {
      final store = await _store({
        LegacyMigration.applicationNameKey: displayWritten
            ? 'FluffyChat+'
            : 'FluffyChat',
        _pendingNamesKey: jsonEncode({
          'productName': 'FluffyChat',
          'applicationName': 'FluffyChat+',
        }),
      });

      await _migrate(store, configuredApplicationName: 'Changed App');

      expect(store.getString(LegacyMigration.productNameKey), 'FluffyChat');
      expect(
        store.getString(LegacyMigration.applicationNameKey),
        'FluffyChat+',
      );
      expect(store.containsKey(_pendingNamesKey), isFalse);
    });
  }

  test('a completed split only clears its stale journal', () async {
    final store = await _store({
      LegacyMigration.productNameKey: 'Original Product',
      LegacyMigration.applicationNameKey: 'User Edited App',
      _pendingNamesKey: jsonEncode({
        'productName': 'Old Snapshot',
        'applicationName': 'Old App',
      }),
    });

    await _migrate(store);

    expect(store.getString(LegacyMigration.productNameKey), 'Original Product');
    expect(
      store.getString(LegacyMigration.applicationNameKey),
      'User Edited App',
    );
    expect(store.containsKey(_pendingNamesKey), isFalse);
  });

  for (final invalidSnapshot in [
    '{',
    '{"productName":42,"applicationName":"App"}',
    '{"productName":"Product","applicationName":42}',
  ]) {
    test('invalid snapshot preserves names: $invalidSnapshot', () async {
      final store = await _store({
        LegacyMigration.applicationNameKey: 'Partially Written App',
        _pendingNamesKey: invalidSnapshot,
      });

      await expectLater(_migrate(store), throwsFormatException);

      expect(store.containsKey(LegacyMigration.productNameKey), isFalse);
      expect(
        store.getString(LegacyMigration.applicationNameKey),
        'Partially Written App',
      );
      expect(store.getString(_pendingNamesKey), invalidSnapshot);
    });
  }

  test('reloads preferences inside the migration lock', () async {
    final store = await _store();
    var locked = false;

    await LegacyMigration.migrateSettings(
      store,
      coordinate: (action) async {
        locked = true;
        await action();
        locked = false;
      },
      reload: () async {
        expect(locked, isTrue);
        await store.setString(LegacyMigration.productNameKey, 'Other Startup');
        await store.setString(LegacyMigration.applicationNameKey, 'Other App');
      },
    );

    expect(locked, isFalse);
    expect(store.getString(LegacyMigration.productNameKey), 'Other Startup');
    expect(store.getString(LegacyMigration.applicationNameKey), 'Other App');
  });

  test('overlapping starts wait for the previous migration', () async {
    final store = await _store();
    final entered = Completer<void>();
    final release = Completer<void>();
    var secondEntered = false;
    final first = LegacyMigration.migrateSettings(
      store,
      coordinate: (action) async {
        entered.complete();
        await release.future;
        await action();
      },
      reload: () async {},
    );
    await entered.future;
    final second = LegacyMigration.migrateSettings(
      store,
      coordinate: (action) async {
        secondEntered = true;
        await action();
      },
      reload: () async {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(secondEntered, isFalse);
    release.complete();
    await Future.wait([first, second]);

    expect(secondEntered, isTrue);
    expect(store.getString(LegacyMigration.productNameKey), 'FluffyChat');
  });

  test('a failed start releases the queue for a later retry', () async {
    final store = await _store();

    await expectLater(
      LegacyMigration.migrateSettings(
        store,
        coordinate: _unlocked,
        reload: () async => throw StateError('Preferences unavailable'),
      ),
      throwsStateError,
    );
    await _migrate(store);

    expect(store.getString(LegacyMigration.productNameKey), 'FluffyChat');
  });

  test('cache checks remain independent of the completed name split', () async {
    final store = await _store({
      LegacyMigration.productNameKey: 'Existing Product',
    });
    await _migrate(store);
    final events = <String>[];

    for (final needsUpgrade in [false, true, true]) {
      await LegacyMigration.migrateTranslationCache(
        needsUpgrade: () async {
          events.add('check');
          return needsUpgrade;
        },
        onUpgrade: () async => events.add('show'),
        upgrade: () async => events.add('upgrade'),
      );
    }

    expect(events, [
      'check',
      'check',
      'show',
      'upgrade',
      'check',
      'show',
      'upgrade',
    ]);
  });

  test('cache upgrade failures propagate so startup can retry', () async {
    var upgrades = 0;

    Future<void> prepare() => LegacyMigration.migrateTranslationCache(
      needsUpgrade: () async => true,
      onUpgrade: () async {},
      upgrade: () async {
        upgrades++;
        if (upgrades == 1) throw StateError('Cache unavailable');
      },
    );

    await expectLater(prepare(), throwsStateError);
    await prepare();
    expect(upgrades, 2);
  });
}

Future<SharedPreferences> _store([Map<String, Object> values = const {}]) {
  SharedPreferences.setMockInitialValues(values);
  return SharedPreferences.getInstance();
}

Future<void> _unlocked(Future<void> Function() action) => action();

Future<void> _migrate(
  SharedPreferences store, {
  String? configuredApplicationName,
}) => LegacyMigration.migrateSettings(
  store,
  configuredApplicationName: configuredApplicationName,
  coordinate: _unlocked,
  reload: () async {},
);
