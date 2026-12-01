// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/utils/legacy_migration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('invalid startup preferences do not prevent initialization', () async {
    SharedPreferences.setMockInitialValues({
      AppSettings.sendOnEnter.key: 'not-a-boolean',
      AppSettings.doubleTapToReact.key: 42,
      AppSettings.fontSizeFactor.key: 'not-a-number',
      AppSettings.messageBubbleGradient.key: 'not-a-boolean',
      LegacyMigration.applicationNameKey: true,
    });

    await AppSettings.init(loadWebConfigFile: false);

    expect(AppSettings.sendOnEnter.value, isA<bool>());
    expect(AppSettings.doubleTapToReact.value, isA<bool>());
    expect(AppSettings.fontSizeFactor.value, 1.0);
    expect(AppSettings.applicationName.value, 'FluffyChat+');
    expect(AppSettings.productName.value, 'FluffyChat');
    expect(messageBubbleGradientNotifier.value, isTrue);
  });
}
