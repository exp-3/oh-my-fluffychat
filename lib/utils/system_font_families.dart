// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:fluffychat/utils/platform_infos.dart';
import 'package:system_fonts/system_fonts.dart';
import 'package:xml/xml.dart';

Future<List<String>> loadSystemFontFamilies() async {
  if (PlatformInfos.isAndroid) return _loadAndroidSystemFontFamilies();
  if (!PlatformInfos.isDesktop) return [];
  try {
    return SystemFonts().getFontList()..sort();
  } catch (_) {
    return [];
  }
}

Future<List<String>> _loadAndroidSystemFontFamilies() async {
  final system =
      await _readFontConfig('/system/etc/font_fallback.xml') ??
      await _readFontConfig('/system/etc/fonts.xml');
  final configurations = [
    ?system,
    ...await Future.wait([
      _readFontConfig('/product/etc/fonts.xml'),
      _readFontConfig('/product/etc/fonts_customization.xml'),
      _readFontConfig('/system_ext/etc/fonts.xml'),
      _readFontConfig('/system_ext/etc/fonts_customization.xml'),
      _readFontConfig('/vendor/etc/fonts.xml'),
    ]),
  ];
  return androidFontFamilies(configurations.nonNulls);
}

Future<XmlDocument?> _readFontConfig(String absolutePath) async {
  try {
    final document = XmlDocument.parse(await File(absolutePath).readAsString());
    return document.childElements.isEmpty ? null : document;
  } on FileSystemException {
    return null;
  } on XmlException {
    return null;
  } on FormatException {
    return null;
  }
}

List<String> androidFontFamilies(Iterable<XmlDocument> configurations) {
  final families = <String>{'monospace', 'sans-serif', 'serif'};
  final aliases = <String, String>{};
  for (final config in configurations) {
    for (final element in config.rootElement.childElements) {
      final name = element.getAttribute('name')?.trim();
      if (name == null || name.isEmpty) continue;
      switch (element.name.local) {
        case 'family':
        case 'family-list':
          families.add(name);
        case 'alias':
          final target = element.getAttribute('to')?.trim();
          if (target != null && target.isNotEmpty) aliases[name] = target;
      }
    }
  }
  for (final name in aliases.keys) {
    var target = name;
    final visited = <String>{};
    while (!families.contains(target) && visited.add(target)) {
      final next = aliases[target];
      if (next == null) break;
      target = next;
    }
    if (families.contains(target)) families.add(name);
  }
  return families.toList()..sort();
}

Future<void> loadSystemFontFamily(String family) async {
  if (!PlatformInfos.isDesktop) return;
  try {
    await SystemFonts().loadFont(family);
  } catch (_) {}
}
