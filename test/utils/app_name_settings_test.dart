// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/utils/client_manager.dart';
import 'package:fluffychat/utils/legacy_migration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
  });

  setUp(() async {
    await AppSettings.store.clear();
    await AppSettings.store.setString(
      LegacyMigration.productNameKey,
      'Original Product',
    );
  });

  test(
    'editing app names preserves accounts and generated name format',
    () async {
      await AppSettings.store.setStringList(ClientManager.clientNamespace, [
        'Original Product linux',
        'user-123',
      ]);

      for (final name in ['FluffyChat+', 'Another App', 'FluffyChat', '']) {
        await AppSettings.applicationName.setItem(name);

        expect(AppSettings.applicationName.value, name);
        expect(applicationNameNotifier.value, name);
        expect(AppSettings.productName.value, 'Original Product');
        expect(
          ClientManager.generateClientName(),
          matches(r'^Original Product-\d+$'),
        );
        expect(AppSettings.store.getStringList(ClientManager.clientNamespace), [
          'Original Product linux',
          'user-123',
        ]);
      }
    },
  );

  test('editing the product name retains the app name and accounts', () async {
    await AppSettings.applicationName.setItem('Custom App');
    await AppSettings.store.setStringList(ClientManager.clientNamespace, [
      'Original Product linux',
      'Original Product-123',
    ]);

    await AppSettings.productName.setItem('Changed Product');
    await LegacyMigration.migrateSettings(
      AppSettings.store,
      coordinate: (action) => action(),
    );

    expect(AppSettings.productName.value, 'Changed Product');
    expect(
      AppSettings.store.getString('chat.fluffy.product_name'),
      'Changed Product',
    );
    expect(
      ClientManager.generateClientName(),
      matches(r'^Changed Product-\d+$'),
    );
    expect(AppSettings.applicationName.value, 'Custom App');
    expect(applicationNameNotifier.value, 'Custom App');
    expect(AppSettings.store.getStringList(ClientManager.clientNamespace), [
      'Original Product linux',
      'Original Product-123',
    ]);
  });

  test(
    'reset restores the app name and retains products and accounts',
    () async {
      await AppSettings.applicationName.setItem('Custom App');
      await AppSettings.productName.setItem('Changed Product');
      await AppSettings.store.setStringList(ClientManager.clientNamespace, [
        'Original Product linux',
        'Original Product-123',
      ]);

      await AppSettings.reset(loadWebConfigFile: false);
      await LegacyMigration.migrateSettings(
        AppSettings.store,
        coordinate: (action) => action(),
      );

      expect(AppSettings.productName.value, 'Changed Product');
      expect(AppSettings.applicationName.value, 'FluffyChat+');
      expect(applicationNameNotifier.value, 'FluffyChat+');
      expect(
        ClientManager.generateClientName(),
        matches(r'^Changed Product-\d+$'),
      );
      expect(AppSettings.store.getStringList(ClientManager.clientNamespace), [
        'Original Product linux',
        'Original Product-123',
      ]);
    },
  );

  test('rapid client creation produces distinct increasing names', () {
    final prefix = '${AppSettings.productName.value}-';
    final first = ClientManager.generateClientName();
    final second = ClientManager.generateClientName();

    expect(first, startsWith(prefix));
    expect(second, startsWith(prefix));
    expect(second, isNot(first));
    expect(
      int.parse(second.substring(prefix.length)),
      greaterThan(int.parse(first.substring(prefix.length))),
    );
  });
}
