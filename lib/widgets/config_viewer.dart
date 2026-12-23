// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/show_ok_cancel_alert_dialog.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/show_text_input_dialog.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:fluffychat/widgets/theme_builder.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

class ConfigViewer extends StatefulWidget {
  const ConfigViewer({super.key});

  @override
  State<ConfigViewer> createState() => _ConfigViewerState();
}

class _ConfigViewerState extends State<ConfigViewer> {
  String _searchQuery = '';

  Future<void> _saveSetting<T>(AppSettings<T> appSetting, T value) async {
    try {
      final theme = ThemeController.maybeOf(context);
      await (appSetting == AppSettings.fontFamily &&
              value is String &&
              theme != null
          ? theme.setFontFamily(value)
          : appSetting.setItem(value));
      if (mounted) setState(() {});
    } catch (_) {
      _showSaveError();
    }
  }

  Future<void> _changeSetting<T>(AppSettings<T> appSetting) async {
    final currentValue = appSetting.value;
    final isSystemPrompt = appSetting == AppSettings.translationSystemPrompt;
    final value = await showTextInputDialog(
      context: context,
      title: appSetting.name,
      hintText: isSystemPrompt ? null : appSetting.defaultValue.toString(),
      initialText: currentValue is List<String>
          ? jsonEncode(currentValue)
          : currentValue.toString(),
      minLines: isSystemPrompt ? 3 : null,
      maxLines: isSystemPrompt ? 6 : null,
      keyboardType: isSystemPrompt ? TextInputType.multiline : null,
      validator: (input) {
        try {
          appSetting.parseInput(input);
          return null;
        } on FormatException {
          return L10n.of(context).invalidInput;
        }
      },
    );
    if (value == null || !mounted) return;

    await _saveSetting(appSetting, appSetting.parseInput(value));
  }

  Future<void> _reset() async {
    final confirmed = await showOkCancelAlertDialog(
      context: context,
      title: 'Reset settings?',
      message: 'Reset advanced settings to their default values?',
      okLabel: 'Reset',
      cancelLabel: 'Cancel',
      isDestructive: true,
    );
    if (confirmed != OkCancelResult.ok || !mounted) return;

    try {
      final theme = ThemeController.maybeOf(context);
      await (theme?.resetSettings() ?? AppSettings.reset());
      if (mounted) setState(() {});
    } catch (_) {
      _showSaveError();
    }
  }

  void _showSaveError() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(L10n.of(context).oopsSomethingWentWrong)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final normalizedQuery = _searchQuery.trim().toLowerCase();
    final filteredSettings = AppSettings.values
        .where((setting) {
          if (normalizedQuery.isEmpty) return true;
          return setting.name.toLowerCase().contains(normalizedQuery);
        })
        .toList(growable: false);

    return Scaffold(
      appBar: AppBar(
        title: Text(L10n.of(context).advancedConfigurations),
        leading: BackButton(onPressed: () => context.go('/')),
        actions: [
          TextButton(onPressed: _reset, child: Text(L10n.of(context).reset)),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            Container(
              margin: const EdgeInsets.fromLTRB(
                SettingsSpacing.inset,
                SettingsSpacing.inset,
                SettingsSpacing.inset,
                SettingsSpacing.section,
              ),
              padding: const EdgeInsets.all(16),
              color: theme.colorScheme.errorContainer,
              child: Text(
                'Changing configs by hand is untested! Use without any warranty!',
                style: TextStyle(color: theme.colorScheme.onErrorContainer),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SettingsSpacing.inset,
              ),
              child: TextField(
                onChanged: (value) => setState(() => _searchQuery = value),
                decoration: InputDecoration(
                  hintText: 'Search config key',
                  prefixIcon: const Icon(Icons.search),
                  border: const OutlineInputBorder(),
                  isDense: true,
                  filled: true,
                  fillColor: theme.colorScheme.surfaceContainerHighest
                      .withAlpha(128),
                ),
              ),
            ),
            const SizedBox(height: SettingsSpacing.field),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.only(bottom: SettingsSpacing.inset),
                itemCount: filteredSettings.length,
                itemBuilder: (context, i) {
                  final appSetting = filteredSettings[i];
                  final value = appSetting.value;
                  if (appSetting is AppSettings<bool>) {
                    return SwitchListTile.adaptive(
                      title: Text(appSetting.name),
                      subtitle: Text(appSetting.value.toString()),
                      value: appSetting.value,
                      onChanged: (value) => _saveSetting(appSetting, value),
                    );
                  }
                  final isSystemPrompt =
                      appSetting == AppSettings.translationSystemPrompt;
                  return ListTile(
                    title: Text(appSetting.name),
                    subtitle: Text(
                      value is List<String>
                          ? jsonEncode(value)
                          : value.toString(),
                      maxLines: isSystemPrompt ? 2 : null,
                      overflow: isSystemPrompt ? TextOverflow.ellipsis : null,
                    ),
                    onTap: () => _changeSetting(appSetting),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
