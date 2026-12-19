// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/utils/platform_infos.dart';
import 'package:system_fonts/system_fonts.dart';

Future<List<String>> loadSystemFontFamilies() async {
  if (!PlatformInfos.isDesktop) return [];
  try {
    return SystemFonts().getFontList()..sort();
  } catch (_) {
    return [];
  }
}

Future<void> loadSystemFontFamily(String family) async {
  if (!PlatformInfos.isDesktop) return;
  try {
    await SystemFonts().loadFont(family);
  } catch (_) {
    // Let Flutter resolve the requested family and fall back if necessary.
  }
}
