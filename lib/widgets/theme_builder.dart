// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:ui' show loadFontFromList;

import 'package:collection/collection.dart';
import 'package:cross_file/cross_file.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/utils/color_value.dart';
import 'package:fluffychat/utils/imported_font_store.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/system_font_families.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix_api_lite/utils/logs.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

class ThemeBuilder extends StatefulWidget {
  final Widget Function(
    BuildContext context,
    ThemeMode themeMode,
    Color? primaryColor,
    String? fontFamily,
  )
  builder;

  final String themeModeSettingsKey;
  final String primaryColorSettingsKey;

  const ThemeBuilder({
    required this.builder,
    this.themeModeSettingsKey = 'theme_mode',
    this.primaryColorSettingsKey = 'primary_color',
    super.key,
  });

  @override
  State<ThemeBuilder> createState() => ThemeController();
}

class ThemeController extends State<ThemeBuilder> with WidgetsBindingObserver {
  static const _windowThemeChannel = MethodChannel('fluffychat/window_theme');
  static final _fontChanges = Lock();
  static final _registeredFonts = <String>{};

  SharedPreferences? _sharedPreferences;
  ThemeMode? _themeMode;
  Color? _primaryColor;
  String? _fontFamily;

  ThemeMode get themeMode => _themeMode ?? ThemeMode.system;

  Color? get primaryColor => _primaryColor;

  String? get fontFamily => _fontFamily;

  Brightness get _effectiveBrightness {
    if (themeMode == ThemeMode.dark) return Brightness.dark;
    if (themeMode == ThemeMode.light) return Brightness.light;
    return WidgetsBinding.instance.platformDispatcher.platformBrightness;
  }

  Future<void> _updateWindowTheme() async {
    if (!PlatformInfos.isWindows) return;
    try {
      await _windowThemeChannel.invokeMethod<void>(
        'setTitleBarDarkMode',
        _effectiveBrightness == Brightness.dark,
      );
    } on MissingPluginException {
      // The Windows runner may not be available in tests or other platforms.
    }
  }

  static ThemeController of(BuildContext context) =>
      Provider.of<ThemeController>(context, listen: false);

  static ThemeController? maybeOf(BuildContext context) =>
      Provider.of<ThemeController?>(context, listen: false);

  Future<void> _loadData(Duration _) async {
    final preferences = _sharedPreferences ??=
        await SharedPreferences.getInstance();

    final rawThemeMode = preferences.getString(widget.themeModeSettingsKey);
    final rawColor = preferences.getInt(widget.primaryColorSettingsKey);

    await _fontChanges.synchronized(() async {
      final family = await _restoreFontFamily();
      if (!mounted) return;
      setState(() {
        _themeMode = ThemeMode.values.singleWhereOrNull(
          (value) => value.name == rawThemeMode,
        );
        _primaryColor = rawColor == null ? null : Color(rawColor);
        _fontFamily = family;
      });
      _updateWindowTheme();
    });
  }

  String? _readFontFamily(String value) {
    final family = value.trim();
    return family.isEmpty || family == 'system' ? null : family;
  }

  Future<void> setThemeMode(ThemeMode newThemeMode) async {
    final preferences = _sharedPreferences ??=
        await SharedPreferences.getInstance();
    await preferences.setString(widget.themeModeSettingsKey, newThemeMode.name);
    setState(() {
      _themeMode = newThemeMode;
    });
    _updateWindowTheme();
  }

  Future<void> setPrimaryColor(Color? newPrimaryColor) async {
    final preferences = _sharedPreferences ??=
        await SharedPreferences.getInstance();
    if (newPrimaryColor == null) {
      await preferences.remove(widget.primaryColorSettingsKey);
    } else {
      await preferences.setInt(
        widget.primaryColorSettingsKey,
        newPrimaryColor.hexValue,
      );
    }
    setState(() {
      _primaryColor = newPrimaryColor;
    });
  }

  Future<String?> _restoreFontFamily() async {
    final family = _readFontFamily(AppSettings.fontFamily.value);
    try {
      if (!PlatformInfos.isWeb) {
        final store = await ImportedFontStore.open();
        final bytes = await store.recover(family);
        if (bytes != null && family != null) {
          await _registerFont(family, bytes);
          return family;
        }
      }
    } catch (error, stackTrace) {
      Logs().w('Unable to restore the imported font', error, stackTrace);
    }
    if (family == null || isImportedFontFamily(family)) return null;
    await loadSystemFontFamily(family);
    return family;
  }

  Future<void> _registerFont(String family, Uint8List bytes) async {
    if (_registeredFonts.contains(family)) return;
    await loadFontFromList(bytes, fontFamily: family);
    _registeredFonts.add(family);
  }

  Future<void> setFontFamily(String? name) => _fontChanges.synchronized(() {
    final family = _readFontFamily(name ?? 'system');
    if (isImportedFontFamily(family)) {
      if (family == _fontFamily) return Future<void>.value();
      throw const FormatException('Enter a system font name.');
    }
    return _saveFontFamily(family);
  });

  Future<void> importFont(XFile source) => _fontChanges.synchronized(() async {
    final bytes = await readImportedFont(source);
    final family = importedFontFamily(bytes);
    await _registerFont(family, bytes);
    await _saveFontFamily(family, replacement: bytes);
  });

  Future<void> resetSettings() => _fontChanges.synchronized(() async {
    await _saveFontFamily(null);
    await AppSettings.reset();
    final family = await _restoreFontFamily();
    if (mounted) setState(() => _fontFamily = family);
  });

  Future<void> _saveFontFamily(String? family, {Uint8List? replacement}) async {
    if (replacement == null && family != null) {
      await loadSystemFontFamily(family);
    }

    Future<void> save() async {
      try {
        await AppSettings.fontFamily.setItem(family ?? 'system');
      } catch (_) {
        await AppSettings.store.reload();
        rethrow;
      }
      if (mounted) setState(() => _fontFamily = family);
    }

    if (PlatformInfos.isWeb) return save();
    final store = await ImportedFontStore.open();
    await store.replace(
      previousFamily: _readFontFamily(AppSettings.fontFamily.value),
      replacement: replacement,
      save: save,
    );
  }

  @override
  void initState() {
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback(_loadData);
    super.initState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    if (themeMode == ThemeMode.system) _updateWindowTheme();
  }

  @override
  Widget build(BuildContext context) {
    return Provider(
      create: (_) => this,
      child: DynamicColorBuilder(
        builder: (light, _) => widget.builder(
          context,
          themeMode,
          primaryColor ?? light?.primary,
          fontFamily,
        ),
      ),
    );
  }
}
