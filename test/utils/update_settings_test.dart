// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/config/setting_keys.dart';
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
  });

  test('persists a custom update source until settings are reset', () async {
    const defaultUrl =
        'https://api.github.com/repos/exp-3/oh-my-fluffychat/releases/latest';
    const customUrl =
        'https://api.github.com/repos/example/custom-client/releases/latest';

    expect(AppSettings.latestReleaseApiUrl.value, defaultUrl);

    await AppSettings.latestReleaseApiUrl.setItem(customUrl);
    expect(
      AppSettings.store.getString(AppSettings.latestReleaseApiUrl.key),
      customUrl,
    );
    await AppSettings.init(loadWebConfigFile: false);
    expect(AppSettings.latestReleaseApiUrl.value, customUrl);

    await AppSettings.reset(loadWebConfigFile: false);
    expect(AppSettings.latestReleaseApiUrl.value, defaultUrl);
    expect(
      AppSettings.store.containsKey(AppSettings.latestReleaseApiUrl.key),
      isFalse,
    );
  });
}
