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

  test('wrong storage types fall back and preserve raw values', () async {
    final store = AppSettings.store;
    await store.setInt(AppSettings.imageFormatPolicy.key, 12);
    await store.setString(AppSettings.checkForUpdates.key, 'false');
    await store.setString(AppSettings.imageMaxDimension.key, '2048');
    await store.setInt(AppSettings.fontSizeFactor.key, 2);
    await store.setString(AppSettings.knownErrorHashes.key, '["hash"]');
    await store.setString(AppSettings.autoSendErrorReports.key, 'true');

    expect(AppSettings.imageFormatPolicy.value, 'legacyOnly');
    expect(AppSettings.checkForUpdates.value, isTrue);
    expect(AppSettings.imageMaxDimension.value, 1600);
    expect(AppSettings.fontSizeFactor.value, 1.0);
    expect(AppSettings.knownErrorHashes.value, isEmpty);
    expect(AppSettings.autoSendErrorReports.value, isNull);

    expect(store.get(AppSettings.imageFormatPolicy.key), 12);
    expect(store.get(AppSettings.checkForUpdates.key), 'false');
    expect(store.get(AppSettings.imageMaxDimension.key), '2048');
    expect(store.get(AppSettings.fontSizeFactor.key), 2);
    expect(store.get(AppSettings.knownErrorHashes.key), '["hash"]');
    expect(store.get(AppSettings.autoSendErrorReports.key), 'true');
  });

  test('values of the setting type round trip without domain rules', () async {
    await AppSettings.imageFormatPolicy.setItem('unknown');
    await AppSettings.latestReleaseApiUrl.setItem('not a URL');
    await AppSettings.imageMaxDimension.setItem(-5);
    await AppSettings.fontSizeFactor.setItem(3.0);

    expect(AppSettings.imageFormatPolicy.value, 'unknown');
    expect(AppSettings.latestReleaseApiUrl.value, 'not a URL');
    expect(AppSettings.imageMaxDimension.value, -5);
    expect(AppSettings.fontSizeFactor.value, 3.0);
  });

  test('numeric input rejects malformed values', () {
    for (final input in ['', 'abc', '1.5', '0x100', 'NaN', 'Infinity']) {
      expect(
        () => AppSettings.imageMaxDimension.parseInput(input),
        throwsFormatException,
      );
    }
    for (final input in ['', 'abc', '0x10']) {
      expect(
        () => AppSettings.fontSizeFactor.parseInput(input),
        throwsFormatException,
      );
    }

    expect(AppSettings.imageMaxDimension.parseInput(' 2048\n'), 2048);
    expect(AppSettings.fontSizeFactor.parseInput(' 1.5\t'), 1.5);
    expect(AppSettings.imageMaxDimension.parseInput('0'), 0);
    expect(AppSettings.textMessageMaxLength.parseInput('-2'), -2);
    expect(AppSettings.fontSizeFactor.parseInput('NaN'), isNaN);
    expect(AppSettings.fontSizeFactor.parseInput('Infinity'), double.infinity);
    expect(AppSettings.imageFormatPolicy.parseInput(' custom '), ' custom ');
  });

  test('nullable booleans support true, false and clearing to null', () async {
    for (final (input, expected) in <(String, bool?)>[
      ('true', true),
      (' false ', false),
      ('null', null),
    ]) {
      final value = AppSettings.autoSendErrorReports.parseInput(input);
      expect(value, expected);
      await AppSettings.autoSendErrorReports.setItem(value);
      expect(AppSettings.autoSendErrorReports.value, expected);
      expect(
        AppSettings.store.containsKey(AppSettings.autoSendErrorReports.key),
        expected != null,
      );
    }
    for (final input in ['"true"', '1', '[]', 'TRUE', '']) {
      expect(
        () => AppSettings.autoSendErrorReports.parseInput(input),
        throwsFormatException,
      );
    }
    expect(
      () => AppSettings.checkForUpdates.parseInput('null'),
      throwsFormatException,
    );
  });

  test('lists use JSON and reject non-string elements', () async {
    final values = AppSettings.knownErrorHashes.parseInput('["one", "two"]');
    await AppSettings.knownErrorHashes.setItem(values);
    expect(AppSettings.knownErrorHashes.value, ['one', 'two']);
    expect(AppSettings.knownErrorHashes.parseInput('[]'), isEmpty);

    for (final input in ['["one", 2]', '[null]', '{}', 'null', 'not JSON']) {
      expect(
        () => AppSettings.knownErrorHashes.parseInput(input),
        throwsFormatException,
      );
    }
    expect(AppSettings.knownErrorHashes.value, ['one', 'two']);
  });

  test('valid writes still update their existing notifiers', () async {
    await AppSettings.applicationName.setItem('Custom App');
    await AppSettings.messageBubbleGradient.setItem(false);
    expect(applicationNameNotifier.value, 'Custom App');
    expect(messageBubbleGradientNotifier.value, isFalse);
    expect(AppSettings.applicationName.value, 'Custom App');
    expect(AppSettings.messageBubbleGradient.value, isFalse);
  });
}
