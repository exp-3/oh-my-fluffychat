// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:file_picker/file_picker.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/account_config.dart';
import 'package:fluffychat/utils/file_selector.dart';
import 'package:fluffychat/utils/imported_font_store.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/system_font_families.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/show_modal_action_popup.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/show_text_input_dialog.dart';
import 'package:fluffychat/widgets/app_lock.dart';
import 'package:fluffychat/widgets/future_loading_dialog.dart';
import 'package:fluffychat/widgets/theme_builder.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../widgets/matrix.dart';
import 'settings_style_view.dart';

enum _FontEditAction { enterName, importFile }

class SettingsStyle extends StatefulWidget {
  const SettingsStyle({super.key});

  @override
  SettingsStyleController createState() => SettingsStyleController();
}

class SettingsStyleController extends State<SettingsStyle> {
  Future<List<String>>? _fontFamilies;
  int _fontMenuRevision = 0;

  Future<List<String>> get fontFamilies =>
      _fontFamilies ??= loadSystemFontFamilies();

  String? get currentFontFamily => ThemeController.of(context).fontFamily;
  int get fontMenuRevision => _fontMenuRevision;

  void setChatColor(Color? color) {
    AppSettings.colorSchemeSeedInt.setItem(
      color?.toARGB32() ?? AppSettings.colorSchemeSeedInt.defaultValue,
    );
    ThemeController.of(context).setPrimaryColor(color);
  }

  Future<void> setMessageBubbleGradient(bool enabled) async {
    await AppSettings.messageBubbleGradient.setItem(enabled);
  }

  Future<void> setWallpaper() async {
    final client = Matrix.of(context).client;
    final picked = await selectFiles(context, type: FileType.image);
    final pickedFile = picked.firstOrNull;
    if (pickedFile == null) return;
    if (!mounted) return;

    await showFutureLoadingDialog(
      context: context,
      future: () async {
        final url = await client.uploadContent(
          await pickedFile.readAsBytes(),
          filename: pickedFile.name,
        );
        await client.updateApplicationAccountConfig(
          ApplicationAccountConfig(wallpaperUrl: url),
        );
      },
    );
  }

  double get wallpaperOpacity =>
      _wallpaperOpacity ??
      Matrix.of(context).client.applicationAccountConfig.wallpaperOpacity ??
      0.5;

  double? _wallpaperOpacity;

  Future<void> saveWallpaperOpacity(double opacity) async {
    final client = Matrix.of(context).client;
    final result = await showFutureLoadingDialog(
      context: context,
      future: () => client.updateApplicationAccountConfig(
        ApplicationAccountConfig(wallpaperOpacity: opacity),
      ),
    );
    if (result.isValue) return;

    setState(() {
      _wallpaperOpacity = client.applicationAccountConfig.wallpaperOpacity;
    });
  }

  void updateWallpaperOpacity(double opacity) {
    setState(() {
      _wallpaperOpacity = opacity;
    });
  }

  double get wallpaperBlur =>
      _wallpaperBlur ??
      Matrix.of(context).client.applicationAccountConfig.wallpaperBlur ??
      0.5;
  double? _wallpaperBlur;

  Future<void> saveWallpaperBlur(double blur) async {
    final client = Matrix.of(context).client;
    final result = await showFutureLoadingDialog(
      context: context,
      future: () => client.updateApplicationAccountConfig(
        ApplicationAccountConfig(wallpaperBlur: blur),
      ),
    );
    if (result.isValue) return;

    setState(() {
      _wallpaperBlur = client.applicationAccountConfig.wallpaperBlur;
    });
  }

  void updateWallpaperBlur(double blur) {
    setState(() {
      _wallpaperBlur = blur;
    });
  }

  void deleteChatWallpaper() => showFutureLoadingDialog(
    context: context,
    future: () => Matrix.of(context).client.setApplicationAccountConfig(
      const ApplicationAccountConfig(wallpaperUrl: null, wallpaperBlur: null),
    ),
  );

  ThemeMode get currentTheme => ThemeController.of(context).themeMode;
  Color? get currentColor => ThemeController.of(context).primaryColor;

  void switchTheme(ThemeMode? newTheme) {
    if (newTheme == null) return;
    switch (newTheme) {
      case ThemeMode.light:
        ThemeController.of(context).setThemeMode(ThemeMode.light);
        break;
      case ThemeMode.dark:
        ThemeController.of(context).setThemeMode(ThemeMode.dark);
        break;
      case ThemeMode.system:
        ThemeController.of(context).setThemeMode(ThemeMode.system);
        break;
    }
    setState(() {});
  }

  Future<void> changeFontSizeFactor(double d) async {
    await AppSettings.fontSizeFactor.setItem(d);
    setState(() {});
  }

  String get currentFontFamilyLabel => _fontFamilyLabel(currentFontFamily);

  String _fontFamilyLabel(String? family) {
    if (family == null) return L10n.of(context).systemDefault;
    if (isImportedFontFamily(family)) return L10n.of(context).custom;
    return family;
  }

  Map<String, String> fontMenuOptions(List<String> systemFamilies) {
    final current = currentFontFamily;
    return {
      'system': L10n.of(context).systemDefault,
      for (final family in systemFamilies)
        if (family != 'system') family: family,
      ?current: _fontFamilyLabel(current),
    };
  }

  Future<void> changeFontFamily(String? family) async {
    final theme = ThemeController.of(context);
    final result = await showFutureLoadingDialog(
      context: context,
      future: () => theme.setFontFamily(family),
    );
    if (!mounted) return;
    setState(() {
      if (result.isError) _fontMenuRevision++;
    });
  }

  Future<void> _enterFontFamily() async {
    final current = currentFontFamily;
    final family = await showTextInputDialog(
      context: context,
      title: L10n.of(context).enterSystemFontName,
      hintText: L10n.of(context).fontFamilyHint,
      labelText: L10n.of(context).fontFamily,
      initialText: isImportedFontFamily(current) ? null : current,
      validator: (value) =>
          value.trim().isEmpty ? L10n.of(context).fontFamilyRequired : null,
    );
    if (!mounted || family == null) return;
    await changeFontFamily(family);
  }

  Future<void> _importFont() async {
    final theme = ThemeController.of(context);
    final appLock = AppLock.of(context);
    final title = L10n.of(context).importExternalFontFile;
    await showFutureLoadingDialog(
      context: context,
      future: () async {
        final selection = await appLock.pauseWhile(
          FilePicker.pickFile(
            dialogTitle: title,
            type: FileType.custom,
            allowedExtensions: ['ttf', 'otf'],
          ),
        );
        if (selection == null) return;
        final source = selection.xFile;
        try {
          if (mounted) await theme.importFont(source);
        } finally {
          if (PlatformInfos.isAndroid) {
            final cache = await getTemporaryDirectory();
            await deleteAndroidFilePickerCopy(source, cache);
          }
        }
      },
    );
    if (mounted) setState(() {});
  }

  Future<void> editFontFamily() async {
    if (PlatformInfos.isWeb) return _enterFontFamily();
    final action = await showModalActionPopup<_FontEditAction>(
      context: context,
      title: L10n.of(context).fontFamily,
      actions: [
        AdaptiveModalAction(
          value: _FontEditAction.enterName,
          label: L10n.of(context).enterSystemFontName,
          icon: const Icon(Icons.edit_outlined),
        ),
        AdaptiveModalAction(
          value: _FontEditAction.importFile,
          label: L10n.of(context).importExternalFontFile,
          icon: const Icon(Icons.file_open_outlined),
        ),
      ],
      cancelLabel: L10n.of(context).cancel,
    );
    if (!mounted || action == null) return;
    await switch (action) {
      _FontEditAction.enterName => _enterFontFamily(),
      _FontEditAction.importFile => _importFont(),
    };
  }

  @override
  Widget build(BuildContext context) => SettingsStyleView(this);
}
