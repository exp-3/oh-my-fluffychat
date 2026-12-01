// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/utils/release_version.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('release version ordering', () {
    for (final (older, newer) in [
      ('2.11.6', '2.11.6-A'),
      ('2.11.6-H', '2.11.6-I'),
      ('2.11.6-Z', '2.11.6-AA'),
      ('2.11.6-AZ', '2.11.6-BA'),
      ('2.11.6-ZZ', '2.11.6-AAA'),
      ('2.11.6-I', '2.11.7'),
      ('2.9.99-Z', '2.10.0'),
      ('2.99.99-Z', '3.0.0'),
    ]) {
      test('$older is older than $newer', () {
        final oldVersion = ReleaseVersion.tryParse(older)!;
        final newVersion = ReleaseVersion.tryParse(newer)!;

        expect(oldVersion.compareTo(newVersion), lessThan(0));
        expect(newVersion.compareTo(oldVersion), greaterThan(0));
      });
    }

    test('identical versions compare equally', () {
      for (final value in ['2.11.6', '2.11.6-I', '0.0.0', '2.11.6-AA']) {
        final version = ReleaseVersion.tryParse(value)!;
        expect(version.compareTo(ReleaseVersion.tryParse(value)!), 0);
      }
    });

    test('prefix and surrounding whitespace do not affect the version', () {
      final version = ReleaseVersion.tryParse(' \tv2.11.6-I\r\n')!;

      expect(version.version, '2.11.6-I');
      expect(version.compareTo(ReleaseVersion.tryParse('2.11.6-I')!), 0);
    });
  });

  group('release version parsing', () {
    for (final value in <Object?>[
      null,
      2116,
      '',
      'v',
      '2.11',
      '2.11.6.9',
      '-2.11.6',
      '2.-11.6',
      '2.11.-6',
      '2.11.6-',
      '2.11.6-i',
      '2.11.6-rc1',
      '2.11.6-9',
      '2.11.6-I-J',
      '2.11.6-I+3580',
      '2.11.6+3580',
      'V2.11.6-I',
      'Release 2.11.6-I',
      '2.11.6-I\nextra',
      '2.11.6\n-I',
      '2.11.6-I extra',
      '999999999999999999999999999999999999999999.11.6',
    ]) {
      test('rejects $value', () {
        expect(ReleaseVersion.tryParse(value), isNull);
      });
    }

    test('uses the release title when it contains a valid version', () {
      final version = ReleaseVersion.fromRelease({
        'name': 'v2.11.6-I',
        'tag_name': 'v2.11.6-H',
      });

      expect(version?.version, '2.11.6-I');
    });

    test('falls back to the tag for missing or invalid titles', () {
      for (final title in <Object?>[null, '', 'Latest release', 2116]) {
        final version = ReleaseVersion.fromRelease({
          'name': title,
          'tag_name': 'v2.11.6-I',
        });

        expect(version?.version, '2.11.6-I');
      }
    });

    test('returns null when neither title nor tag is a valid version', () {
      expect(
        ReleaseVersion.fromRelease({
          'name': 'Latest release',
          'tag_name': 'not-a-version',
        }),
        isNull,
      );
      expect(ReleaseVersion.fromRelease({}), isNull);
    });
  });
}
