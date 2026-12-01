// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:fluffychat/utils/legacy_migration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (oldValue, newValue) in <(Object, Object)>[
    ('old', 'new'),
    (false, true),
    (1, 2),
    (1.0, 2.5),
    (1, 1.0),
    (<String>['old'], <String>['new']),
  ]) {
    test('obsolete setting replaces $oldValue with $newValue', () async {
      final store = await _store({'source': oldValue});
      final expectedValue = oldValue is List<String>
          ? List<String>.of(oldValue)
          : oldValue;

      final updated = await LegacyMigration.updateSettingIf(
        store,
        'source',
        expectedValue,
        'source',
        newValue,
      );

      expect(updated, isTrue);
      expect(store.get('source'), newValue);
      if (newValue is double) {
        expect(store.getDouble('source'), newValue);
      }
    });
  }

  test('conditional update preserves source and replaces target', () async {
    final store = await _store({'source': 'old', 'target': false});

    final updated = await LegacyMigration.updateSettingIf(
      store,
      'source',
      'old',
      'target',
      true,
    );

    expect(updated, isTrue);
    expect(store.getString('source'), 'old');
    expect(store.getBool('target'), isTrue);

    await LegacyMigration.updateSettingIf(
      store,
      'source',
      'old',
      'target',
      true,
    );

    expect(store.getString('source'), 'old');
    expect(store.getBool('target'), isTrue);
  });

  test('unmatched rules preserve source and target settings', () async {
    final store = await _store({'source': 'custom', 'target': 'custom target'});

    expect(
      await LegacyMigration.updateSettingIf(
        store,
        'source',
        'old',
        'source',
        'new',
      ),
      isFalse,
    );
    expect(
      await LegacyMigration.updateSettingIf(
        store,
        'source',
        'old',
        'target',
        'new',
      ),
      isFalse,
    );
    expect(store.getString('source'), 'custom');
    expect(store.getString('target'), 'custom target');
  });

  test('a null condition matches a missing setting', () async {
    final store = await _store();

    expect(
      await LegacyMigration.updateSettingIf(
        store,
        'missing',
        null,
        'target',
        'new',
      ),
      isTrue,
    );
    expect(store.containsKey('missing'), isFalse);
    expect(store.getString('target'), 'new');
  });

  test('invalid migration rules preserve settings', () async {
    final store = await _store({'source': 'old'});

    await expectLater(
      LegacyMigration.updateSettingIf(
        store,
        'source',
        'old',
        'target',
        const Object(),
      ),
      throwsArgumentError,
    );
    await expectLater(
      LegacyMigration.updateSettingIf(
        store,
        'source',
        'old',
        'source',
        <String, String>{},
      ),
      throwsArgumentError,
    );
    expect(store.getKeys(), {'source'});
    expect(store.getString('source'), 'old');
  });

  test('a failed obsolete setting write propagates', () async {
    await expectLater(
      LegacyMigration.updateSettingIf(
        _FailingPreferences(),
        'source',
        'old',
        'source',
        'new',
      ),
      throwsStateError,
    );
  });

  test('new installs retain product and rename the application', () async {
    final store = await _store();

    await _migrate(store);

    expect(store.getString(LegacyMigration.productNameKey), 'FluffyChat');
    expect(store.getString(LegacyMigration.applicationNameKey), 'FluffyChat+');
    expect(store.getKeys(), {
      LegacyMigration.productNameKey,
      LegacyMigration.applicationNameKey,
    });
  });

  for (final namesMigrated in [false, true]) {
    test('obsolete logo updates with names migrated: $namesMigrated', () async {
      final store = await _store({
        if (namesMigrated) LegacyMigration.productNameKey: 'Existing Product',
        LegacyMigration.applicationNameKey: 'Custom App',
        LegacyMigration.logoUrlKey: 'https://fluffychat.im/assets/favicon.png',
      });

      await _migrate(store);

      expect(
        store.getString(LegacyMigration.logoUrlKey),
        'https://fluffychat.im/img/logo.png',
      );
      expect(
        store.getString(LegacyMigration.productNameKey),
        namesMigrated ? 'Existing Product' : 'Custom App',
      );
      expect(store.getString(LegacyMigration.applicationNameKey), 'Custom App');

      await _migrate(store);

      expect(
        store.getString(LegacyMigration.logoUrlKey),
        'https://fluffychat.im/img/logo.png',
      );

      await store.setString(
        LegacyMigration.logoUrlKey,
        'https://example.org/custom-logo.png',
      );
      await _migrate(store);

      expect(
        store.getString(LegacyMigration.logoUrlKey),
        'https://example.org/custom-logo.png',
      );
    });
  }

  test('logo migration preserves missing and unrelated values', () async {
    for (final logo in <Object?>[
      null,
      '',
      'https://example.org/custom-logo.png',
      'https://fluffychat.im/img/logo.png',
      'http://fluffychat.im/assets/favicon.png',
      'https://fluffychat.im/assets/favicon.png/',
      'https://fluffychat.im/assets/favicon.png?custom=1',
      true,
    ]) {
      final store = await _store({
        LegacyMigration.productNameKey: 'Existing Product',
        LegacyMigration.logoUrlKey: ?logo,
      });

      await _migrate(store);

      expect(store.get(LegacyMigration.logoUrlKey), logo);
    }
  });

  test('startup migrates the saved outside bilingual layout', () async {
    const key = 'chat.fluffy.translation.bilingual_layout';
    final store = await _store({
      LegacyMigration.productNameKey: 'Existing Product',
      key: 'outsideBubble',
    });

    await _migrate(store);
    expect(store.getString(key), 'outside');
    await _migrate(store);
    expect(store.getString(key), 'outside');

    for (final value in ['divider', 'flip', 'tapToSwitch']) {
      await store.setString(key, value);
      await _migrate(store);
      expect(store.getString(key), value);
    }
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

  test('an invalid old application name uses the configured name', () async {
    final store = await _store({LegacyMigration.applicationNameKey: true});

    await _migrate(store, configuredApplicationName: 'Managed App');

    expect(store.getString(LegacyMigration.productNameKey), 'Managed App');
    expect(store.getString(LegacyMigration.applicationNameKey), 'Managed App');
  });

  test('changing the application name never runs the split again', () async {
    final store = await _store();
    await _migrate(store);
    await store.setString(LegacyMigration.applicationNameKey, 'Another App');

    await _migrate(store, configuredApplicationName: 'Changed App');

    expect(store.getString(LegacyMigration.productNameKey), 'FluffyChat');
    expect(store.getString(LegacyMigration.applicationNameKey), 'Another App');
  });

  test('an existing non-string product skips name migration', () async {
    final store = await _store({
      LegacyMigration.productNameKey: true,
      LegacyMigration.applicationNameKey: 'Existing App',
    });

    await _migrate(store);

    expect(store.getBool(LegacyMigration.productNameKey), isTrue);
    expect(store.getString(LegacyMigration.applicationNameKey), 'Existing App');
  });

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
        await store.setString(
          LegacyMigration.logoUrlKey,
          'https://fluffychat.im/assets/favicon.png',
        );
      },
    );

    expect(locked, isFalse);
    expect(store.getString(LegacyMigration.productNameKey), 'Other Startup');
    expect(store.getString(LegacyMigration.applicationNameKey), 'Other App');
    expect(
      store.getString(LegacyMigration.logoUrlKey),
      'https://fluffychat.im/img/logo.png',
    );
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

class _FailingPreferences implements SharedPreferences {
  @override
  Object? get(String key) => 'old';

  @override
  Future<bool> setString(String key, String value) async => false;

  @override
  Never noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected preference call: ${invocation.memberName}',
  );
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
