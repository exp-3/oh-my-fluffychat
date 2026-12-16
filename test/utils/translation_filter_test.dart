// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/utils/translation/translation_filter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('excludes nonverbal text and a single Latin letter', () {
    for (final text in [
      '123',
      '+１,２３４.５\n−٥، 👩🏽‍💻 🇨🇳 !#️⃣ 12️⃣',
      '👍🏾🙂',
      '！？…',
      'A',
      ' é ',
      'e\u0301',
      '=',
    ]) {
      expect(shouldSkipTranslation(text), isTrue, reason: text);
    }
    for (final text in [' \n', 'ab', '字', 'Я', 'A!', '42 kg', '❤️ hello']) {
      expect(shouldSkipTranslation(text), isFalse, reason: text);
    }
  });

  test('excludes one URL only if it covers the whole text', () {
    for (final text in ['https://example.com/?q=7', 'www.example.com/a']) {
      expect(shouldSkipTranslation(text), isTrue, reason: text);
    }
    for (final text in [
      'Read https://example.com',
      'https://example.com.',
      ' https://example.com',
      'https://example.com\nhttps://example.org',
      'person@example.com',
      'example.com',
    ]) {
      expect(shouldSkipTranslation(text), isFalse, reason: text);
    }
  });
}
