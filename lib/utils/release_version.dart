// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

final class ReleaseVersion implements Comparable<ReleaseVersion> {
  static final _pattern = RegExp(
    r'^v?([0-9]+)\.([0-9]+)\.([0-9]+)(?:-([A-Z]+))?$',
  );

  final String version;
  final List<int> _numbers;
  final String _suffix;

  const ReleaseVersion._(this.version, this._numbers, this._suffix);

  static ReleaseVersion? tryParse(Object? value) {
    if (value is! String) return null;
    final text = value.trim();
    final match = _pattern.firstMatch(text);
    if (match == null || match.end != text.length) return null;

    final numbers = <int>[];
    for (var i = 1; i <= 3; i++) {
      final number = int.tryParse(match.group(i)!);
      if (number == null) return null;
      numbers.add(number);
    }

    return ReleaseVersion._(
      text.startsWith('v') ? text.substring(1) : text,
      numbers,
      match.group(4) ?? '',
    );
  }

  static ReleaseVersion? fromRelease(Map<String, Object?> release) =>
      tryParse(release['name']) ?? tryParse(release['tag_name']);

  @override
  int compareTo(ReleaseVersion other) {
    for (var i = 0; i < _numbers.length; i++) {
      final comparison = _numbers[i].compareTo(other._numbers[i]);
      if (comparison != 0) return comparison;
    }

    final lengthComparison = _suffix.length.compareTo(other._suffix.length);
    if (lengthComparison != 0) return lengthComparison;
    return _suffix.compareTo(other._suffix);
  }
}
