// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:ui';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/config/themes.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/account_config.dart';
import 'package:fluffychat/utils/color_value.dart';
import 'package:fluffychat/widgets/avatar.dart';
import 'package:fluffychat/widgets/layouts/max_width_body.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:fluffychat/widgets/matrix.dart';
import 'package:fluffychat/widgets/mxc_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../config/app_config.dart';
import 'settings_style.dart';

class SettingsStyleView extends StatelessWidget {
  final SettingsStyleController controller;

  const SettingsStyleView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    const colorPickerSize = 32.0;
    final client = Matrix.of(context).client;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !FluffyThemes.isColumnMode(context),
        centerTitle: FluffyThemes.isColumnMode(context),
        title: Text(L10n.of(context).changeTheme),
      ),
      backgroundColor: theme.colorScheme.surface,
      body: MaxWidthBody(
        contentPadding: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: SettingsSpacing.inset),
          child: Column(
            crossAxisAlignment: .stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SettingsSpacing.inset,
                ),
                child: SegmentedButton<ThemeMode>(
                  selected: {controller.currentTheme},
                  onSelectionChanged: (selected) =>
                      controller.switchTheme(selected.single),
                  segments: [
                    ButtonSegment(
                      value: ThemeMode.light,
                      label: Text(L10n.of(context).lightTheme),
                      icon: const Icon(Icons.light_mode_outlined),
                    ),
                    ButtonSegment(
                      value: ThemeMode.dark,
                      label: Text(L10n.of(context).darkTheme),
                      icon: const Icon(Icons.dark_mode_outlined),
                    ),
                    ButtonSegment(
                      value: ThemeMode.system,
                      label: Text(L10n.of(context).systemTheme),
                      icon: const Icon(Icons.auto_mode_outlined),
                    ),
                  ],
                ),
              ),
              Divider(
                height: SettingsSpacing.section,
                color: theme.dividerColor,
              ),
              ListTile(
                title: Text(
                  L10n.of(context).setColorTheme,
                  style: TextStyle(
                    color: theme.colorScheme.secondary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              DynamicColorBuilder(
                builder: (light, dark) {
                  final systemColor =
                      Theme.of(context).brightness == Brightness.light
                      ? light?.primary
                      : dark?.primary;
                  final colors = [
                    null,
                    AppConfig.chatColor,
                    ...Colors.primaries,
                  ];
                  if (systemColor == null) {
                    colors.remove(null);
                  }
                  return GridView.builder(
                    shrinkWrap: true,
                    physics: NeverScrollableScrollPhysics(),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 64,
                        ),
                    itemCount: colors.length,
                    itemBuilder: (context, i) {
                      final color = colors[i];
                      return Padding(
                        padding: const EdgeInsets.all(12.0),
                        child: Tooltip(
                          message: color == null
                              ? L10n.of(context).systemTheme
                              : '#${color.hexValue.toRadixString(16).toUpperCase()}',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(
                              colorPickerSize,
                            ),
                            onTap: () => controller.setChatColor(color),
                            child: Material(
                              color: color ?? systemColor,
                              elevation: 6,
                              borderRadius: BorderRadius.circular(
                                colorPickerSize,
                              ),
                              child: SizedBox(
                                width: colorPickerSize,
                                height: colorPickerSize,
                                child: controller.currentColor == color
                                    ? Center(
                                        child: Icon(
                                          Icons.check,
                                          size: 16,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.onPrimary,
                                        ),
                                      )
                                    : null,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
              Divider(
                height: SettingsSpacing.section,
                color: theme.dividerColor,
              ),
              ListTile(
                title: Text(
                  L10n.of(context).messagesStyle,
                  style: TextStyle(
                    color: theme.colorScheme.secondary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              StreamBuilder(
                stream: client.onSync.stream.where(
                  (syncUpdate) =>
                      syncUpdate.accountData?.any(
                        (accountData) =>
                            accountData.type ==
                            ApplicationAccountConfigExtension.accountDataKey,
                      ) ??
                      false,
                ),
                builder: (context, snapshot) {
                  final accountConfig = client.applicationAccountConfig;

                  return Column(
                    mainAxisSize: .min,
                    children: [
                      MediaQuery(
                        data: MediaQuery.of(context).copyWith(
                          textScaler: TextScaler.linear(
                            AppSettings.fontSizeFactor.value,
                          ),
                        ),
                        child: AnimatedContainer(
                          duration: FluffyThemes.animationDuration,
                          curve: FluffyThemes.animationCurve,
                          decoration: const BoxDecoration(),
                          clipBehavior: Clip.hardEdge,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              if (accountConfig.wallpaperUrl != null)
                                Opacity(
                                  opacity: controller.wallpaperOpacity,
                                  child: ImageFiltered(
                                    imageFilter: ImageFilter.blur(
                                      sigmaX: controller.wallpaperBlur,
                                      sigmaY: controller.wallpaperBlur,
                                    ),
                                    child: MxcImage(
                                      key: ValueKey(accountConfig.wallpaperUrl),
                                      uri: accountConfig.wallpaperUrl,
                                      fit: BoxFit.cover,
                                      isThumbnail: true,
                                      width: FluffyThemes.columnWidth * 2,
                                      height: 212,
                                    ),
                                  ),
                                ),
                              Column(
                                mainAxisSize: .min,
                                children: [
                                  const SizedBox(
                                    height: SettingsSpacing.actions,
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.only(
                                      left: 12 + 12 + Avatar.defaultSize,
                                      right: 12,
                                      bottom: 12,
                                    ),
                                    child: ValueListenableBuilder<bool>(
                                      valueListenable:
                                          messageBubbleGradientNotifier,
                                      builder: (context, enabled, _) => DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: enabled
                                              ? null
                                              : theme.bubbleColor,
                                          gradient: enabled
                                              ? LinearGradient(
                                                  begin: Alignment.topCenter,
                                                  end: Alignment.bottomCenter,
                                                  colors: [
                                                    Color.lerp(
                                                      theme
                                                          .secondaryBubbleColor,
                                                      theme.bubbleColor,
                                                      0.45,
                                                    )!,
                                                    Color.lerp(
                                                      theme
                                                          .secondaryBubbleColor,
                                                      theme.bubbleColor,
                                                      0.55,
                                                    )!,
                                                  ],
                                                )
                                              : null,
                                          borderRadius: BorderRadius.circular(
                                            AppConfig.borderRadius,
                                          ),
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 8,
                                          ),
                                          child: Text(
                                            'Lorem ipsum dolor sit amet, consetetur sadipscing elitr, sed diam nonumy eirmod tempor',
                                            style: TextStyle(
                                              color: theme.onBubbleColor,
                                              fontSize:
                                                  AppConfig.messageFontSize,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: Padding(
                                      padding: EdgeInsets.only(
                                        right: 12,
                                        left: 12,
                                        top: accountConfig.wallpaperUrl == null
                                            ? 0
                                            : 12,
                                        bottom: 12,
                                      ),
                                      child: Material(
                                        color: theme
                                            .colorScheme
                                            .surfaceContainerHigh,
                                        borderRadius: BorderRadius.circular(
                                          AppConfig.borderRadius,
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 8,
                                          ),
                                          child: Text(
                                            'Lorem ipsum dolor sit amet',
                                            style: TextStyle(
                                              color:
                                                  theme.colorScheme.onSurface,
                                              fontSize:
                                                  AppConfig.messageFontSize,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      ValueListenableBuilder<bool>(
                        valueListenable: messageBubbleGradientNotifier,
                        builder: (context, enabled, _) =>
                            SwitchListTile.adaptive(
                              value: enabled,
                              onChanged: controller.setMessageBubbleGradient,
                              secondary: const Icon(Icons.gradient_outlined),
                              title: Text(
                                L10n.of(context).messageBubbleGradient,
                              ),
                              contentPadding: const EdgeInsets.only(
                                left: 16,
                                right: 8,
                              ),
                            ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          SettingsSpacing.inset,
                          SettingsSpacing.related,
                          SettingsSpacing.inset,
                          0,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                L10n.of(context).fontSize,
                                style: theme.textTheme.bodyLarge,
                              ),
                            ),
                            const SizedBox(width: SettingsSpacing.actions),
                            Text('× ${AppSettings.fontSizeFactor.value}'),
                          ],
                        ),
                      ),
                      Slider.adaptive(
                        min: 0.5,
                        max: 2.5,
                        divisions: 20,
                        value: AppSettings.fontSizeFactor.value,
                        semanticFormatterCallback: (d) => d.toString(),
                        onChanged: controller.changeFontSizeFactor,
                      ),
                      ListTile(
                        title: Text(L10n.of(context).fontFamily),
                        subtitle: Text(
                          controller.currentFontFamily ??
                              L10n.of(context).systemDefault,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: SettingsSpacing.inset,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: FutureBuilder<List<String>>(
                                future: controller.fontFamilies,
                                builder: (context, snapshot) {
                                  final current = controller.currentFontFamily;
                                  final entries = [
                                    DropdownMenuEntry<String>(
                                      value: 'system',
                                      label: L10n.of(context).systemDefault,
                                    ),
                                    ...?snapshot.data?.map(
                                      (family) => DropdownMenuEntry<String>(
                                        value: family,
                                        label: family,
                                      ),
                                    ),
                                  ];
                                  if (current != null &&
                                      !entries.any(
                                        (entry) => entry.value == current,
                                      )) {
                                    entries.add(
                                      DropdownMenuEntry<String>(
                                        value: current,
                                        label: current,
                                      ),
                                    );
                                  }
                                  return DropdownMenu<String>(
                                    expandedInsets: EdgeInsets.zero,
                                    initialSelection: current ?? 'system',
                                    dropdownMenuEntries: entries,
                                    onSelected: controller.changeFontFamily,
                                  );
                                },
                              ),
                            ),
                            const SizedBox(width: SettingsSpacing.actions),
                            IconButton(
                              tooltip: L10n.of(context).enterFontFamily,
                              onPressed: controller.enterFontFamily,
                              icon: const Icon(Icons.edit_outlined),
                            ),
                          ],
                        ),
                      ),
                      Divider(
                        height: SettingsSpacing.section,
                        color: theme.dividerColor,
                      ),
                      if (accountConfig.wallpaperUrl != null) ...[
                        ListTile(title: Text(L10n.of(context).opacity)),
                        Slider.adaptive(
                          min: 0.1,
                          max: 1.0,
                          divisions: 9,
                          semanticFormatterCallback: (d) => d.toString(),
                          value: controller.wallpaperOpacity,
                          onChanged: controller.updateWallpaperOpacity,
                          onChangeEnd: controller.saveWallpaperOpacity,
                        ),
                        ListTile(title: Text(L10n.of(context).blur)),
                        Slider.adaptive(
                          min: 0.0,
                          max: 10.0,
                          divisions: 10,
                          semanticFormatterCallback: (d) => d.toString(),
                          value: controller.wallpaperBlur,
                          onChanged: controller.updateWallpaperBlur,
                          onChangeEnd: controller.saveWallpaperBlur,
                        ),
                      ],
                      ListTile(
                        title: TextButton.icon(
                          style: TextButton.styleFrom(
                            backgroundColor:
                                theme.colorScheme.secondaryContainer,
                            foregroundColor:
                                theme.colorScheme.onSecondaryContainer,
                          ),
                          onPressed: controller.setWallpaper,
                          icon: const Icon(Icons.edit_outlined),
                          label: Text(L10n.of(context).setWallpaper),
                        ),
                        trailing: accountConfig.wallpaperUrl == null
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.delete_outlined),
                                color: theme.colorScheme.error,
                                onPressed: controller.deleteChatWallpaper,
                              ),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
