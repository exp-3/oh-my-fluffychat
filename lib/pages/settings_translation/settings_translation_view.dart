// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/config/themes.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_languages.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_roaming_models.dart';
import 'package:fluffychat/widgets/layouts/max_width_body.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:fluffychat/widgets/settings_checkbox_list_tile.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_translation.dart';
import 'translation_settings_layout.dart';

class SettingsTranslationView extends StatelessWidget {
  final SettingsTranslationController controller;

  const SettingsTranslationView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final runtime = controller.runtime;
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: runtime,
      builder: (context, _) {
        final enabled = runtime.enabled;
        final inputSource = controller.languageLabel(
          runtime.inputSourceLanguage,
          l10n,
        );
        final inputTarget = controller.languageLabel(
          runtime.inputTargetLanguage,
          l10n,
        );
        return Scaffold(
          appBar: AppBar(
            title: Text(l10n.translation),
            automaticallyImplyLeading: !FluffyThemes.isColumnMode(context),
            centerTitle: FluffyThemes.isColumnMode(context),
          ),
          body: MaxWidthBody(
            contentPadding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: SettingsSpacing.inset),
                SwitchListTile.adaptive(
                  secondary: const Icon(Icons.translate_outlined),
                  title: Text(l10n.enableTranslation),
                  subtitle: Text(l10n.translationPrivacyNotice),
                  value: enabled,
                  onChanged: controller.toggleEnabled,
                ),
                const SizedBox(height: SettingsSpacing.section),
                _SectionTitle(l10n.translationProviders),
                for (final provider in runtime.providers)
                  ListTile(
                    onTap: () => controller.selectProvider(provider.id),
                    leading: Icon(
                      runtime.activeProvider?.id == provider.id
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                    ),
                    title: Text(provider.name),
                    subtitle: Text(provider.model),
                    trailing: IconButton(
                      icon: const Icon(Icons.edit_outlined),
                      tooltip: l10n.edit,
                      onPressed: () => controller.openProvider(provider.id),
                    ),
                  ),
                if (runtime.providers.isEmpty)
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(l10n.noTranslationProviders),
                  ),
                ListTile(
                  leading: const Icon(Icons.add),
                  title: Text(l10n.addTranslationProvider),
                  trailing: const Icon(Icons.chevron_right_outlined),
                  onTap: controller.openProvider,
                ),
                if (enabled) ...[
                  Divider(
                    height: SettingsSpacing.section,
                    color: theme.dividerColor,
                  ),
                  Column(
                    children: [
                      _SectionTitle(l10n.automaticTranslation),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: SettingsSpacing.inset,
                        ),
                        child: DropdownButtonFormField<TranslationScope>(
                          initialValue: runtime.scope,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: l10n.automaticTranslationScope,
                            prefixIcon: const Icon(Icons.auto_awesome_outlined),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                          ),
                          items: [
                            DropdownMenuItem(
                              value: TranslationScope.none,
                              child: Text(
                                l10n.translationScopeNone,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: TranslationScope.allRooms,
                              child: Text(
                                l10n.translationScopeAllRooms,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: TranslationScope.unencryptedRooms,
                              child: Text(
                                l10n.translationScopeUnencryptedRooms,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                          onChanged: controller.changeScope,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          SettingsSpacing.inset,
                          SettingsSpacing.related,
                          SettingsSpacing.inset,
                          SettingsSpacing.field,
                        ),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            l10n.translationScopeOverrideHint,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          SettingsSpacing.inset,
                          0,
                          SettingsSpacing.inset,
                          SettingsSpacing.related,
                        ),
                        child: TranslationSettingsLayout(
                          padding: EdgeInsets.zero,
                          children: [
                            DropdownButtonFormField<String>(
                              initialValue: controller.sourceLanguage,
                              isExpanded: true,
                              decoration: InputDecoration(
                                labelText: l10n.sourceLanguage,
                              ),
                              items: [
                                DropdownMenuItem(
                                  value: 'auto',
                                  child: Text(l10n.translationAutoDetect),
                                ),
                                for (final language in translationLanguages)
                                  DropdownMenuItem(
                                    value: language.code,
                                    child: Text(
                                      language.name,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: controller.changeSourceLanguage,
                            ),
                            DropdownButtonFormField<String>(
                              initialValue: controller.targetLanguage,
                              isExpanded: true,
                              decoration: InputDecoration(
                                labelText: l10n.targetLanguage,
                              ),
                              items: [
                                DropdownMenuItem(
                                  value: systemTranslationLanguageCode,
                                  child: Text(l10n.systemTheme),
                                ),
                                for (final language in translationLanguages)
                                  DropdownMenuItem(
                                    value: language.code,
                                    child: Text(
                                      language.name,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: controller.changeTargetLanguage,
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: SettingsSpacing.inset,
                        ),
                        child: SettingsCheckboxListTile(
                          title: Text(l10n.preferRoomLanguageForSource),
                          value: runtime.preferRoomLanguageForSource,
                          onChanged: controller.changePreferRoomLanguage,
                        ),
                      ),
                      const SizedBox(height: SettingsSpacing.section),
                      SwitchListTile.adaptive(
                        secondary: const Icon(Icons.view_agenda_outlined),
                        title: Text(l10n.bilingual),
                        value:
                            runtime.displayMode ==
                            TranslationDisplayMode.bilingual,
                        onChanged: controller.changeBilingual,
                      ),
                      if (runtime.displayMode ==
                          TranslationDisplayMode.bilingual)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(
                            start: SettingsSpacing.inset * 2,
                            top: SettingsSpacing.related,
                            end: SettingsSpacing.inset,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              TranslationSettingsLayout(
                                padding: EdgeInsets.zero,
                                minimumColumnWidth: 180,
                                children: [
                                  DropdownButtonFormField<
                                    SecondMessageTextColor
                                  >(
                                    initialValue:
                                        runtime.secondMessageTextColor,
                                    isExpanded: true,
                                    decoration: InputDecoration(
                                      labelText: l10n.secondMessageTextColor,
                                      prefixIcon: const Icon(
                                        Icons.palette_outlined,
                                      ),
                                    ),
                                    items: [
                                      DropdownMenuItem(
                                        value: SecondMessageTextColor.body,
                                        child: _ColorOption(
                                          color: theme.colorScheme.onSurface,
                                          label:
                                              l10n.secondMessageTextStyleBody,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: SecondMessageTextColor.accent,
                                        child: _ColorOption(
                                          color: theme.colorScheme.primary,
                                          label:
                                              l10n.secondMessageTextStyleAccent,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: SecondMessageTextColor.secondary,
                                        child: _ColorOption(
                                          color: theme.colorScheme.secondary,
                                          label: l10n
                                              .secondMessageTextStyleSecondary,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: SecondMessageTextColor.tertiary,
                                        child: _ColorOption(
                                          color: theme.colorScheme.tertiary,
                                          label: l10n
                                              .secondMessageTextStyleTertiary,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: SecondMessageTextColor.muted,
                                        child: _ColorOption(
                                          color: theme.colorScheme.onSurface
                                              .withAlpha(170),
                                          label:
                                              l10n.secondMessageTextStyleMuted,
                                        ),
                                      ),
                                    ],
                                    onChanged:
                                        controller.changeSecondMessageTextColor,
                                  ),
                                  DropdownButtonFormField<
                                    SecondMessageTextStyle
                                  >(
                                    initialValue:
                                        runtime.secondMessageTextStyle,
                                    isExpanded: true,
                                    decoration: InputDecoration(
                                      labelText: l10n.secondMessageTextStyle,
                                      prefixIcon: const Icon(
                                        Icons.view_stream_outlined,
                                      ),
                                    ),
                                    items: [
                                      DropdownMenuItem(
                                        value: SecondMessageTextStyle.plain,
                                        child: Text(
                                          l10n.secondMessageTextStylePlain,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: SecondMessageTextStyle.divider,
                                        child: Text(
                                          l10n.secondMessageTextStyleDivider,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value:
                                            SecondMessageTextStyle.background,
                                        child: Text(
                                          l10n.secondMessageTextStyleBackground,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: SecondMessageTextStyle.duotone,
                                        child: Text(
                                          l10n.secondMessageTextStyleDuotone,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: SecondMessageTextStyle.glow,
                                        child: Text(
                                          l10n.secondMessageTextStyleGlow,
                                        ),
                                      ),
                                      DropdownMenuItem(
                                        value: SecondMessageTextStyle
                                            .outsideBubble,
                                        child: Text(
                                          l10n.secondMessageTextStyleOutsideBubble,
                                        ),
                                      ),
                                    ],
                                    onChanged:
                                        controller.changeSecondMessageTextStyle,
                                  ),
                                ],
                              ),
                              const SizedBox(height: SettingsSpacing.related),
                              SettingsCheckboxListTile(
                                title: Text(l10n.swapOriginalAndTranslation),
                                value: runtime.swapOriginalAndTranslation,
                                onChanged:
                                    controller.changeSwapOriginalAndTranslation,
                              ),
                            ],
                          ),
                        ),
                      Divider(
                        height: SettingsSpacing.section,
                        color: theme.dividerColor,
                      ),
                      ListTile(
                        leading: const Icon(Icons.edit_note_outlined),
                        title: Text(l10n.inputTranslation),
                        subtitle: Text(
                          !runtime.manualInputTranslationEnabled &&
                                  !runtime.automaticInputTranslationEnabled
                              ? l10n.roomTranslationAlwaysOff
                              : '$inputSource → $inputTarget',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(Icons.chevron_right_outlined),
                        onTap: controller.openInput,
                      ),
                      ListTile(
                        leading: const Icon(Icons.layers_outlined),
                        title: Text(l10n.batchTranslation),
                        subtitle: Text(
                          '${l10n.translationMaxMessages}: '
                          '${runtime.batchSettings.maxMessages}\n'
                          '${l10n.translationMaxCharacters}: '
                          '${runtime.batchSettings.maxCharacters}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(Icons.chevron_right_outlined),
                        onTap: controller.openBatch,
                      ),
                    ],
                  ),
                ],
                Divider(
                  height: SettingsSpacing.section,
                  color: theme.dividerColor,
                ),
                ListTile(
                  leading: Icon(
                    runtime.roamingConfig.enabled
                        ? Icons.cloud_sync_outlined
                        : Icons.cloud_off_outlined,
                  ),
                  title: Text(l10n.translationRoaming),
                  subtitle: Text(
                    !runtime.roamingConfig.enabled
                        ? l10n.roomTranslationAlwaysOff
                        : switch (runtime.roamingConfig.type) {
                            TranslationRoamingType.redis =>
                              l10n.translationRoamingNative,
                            TranslationRoamingType.upstash =>
                              l10n.translationRoamingUpstash,
                          },
                  ),
                  trailing: const Icon(Icons.chevron_right_outlined),
                  onTap: controller.openRoaming,
                ),
                Divider(
                  height: SettingsSpacing.section,
                  color: theme.dividerColor,
                ),
                _SectionTitle(l10n.translationCache),
                ListTile(
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: Text(l10n.cleanInvalidTranslationCache),
                  onTap: controller.cacheBusy ? null : controller.cleanCache,
                  enabled: !controller.cacheBusy,
                ),
                ListTile(
                  leading: const Icon(Icons.delete_sweep_outlined),
                  title: Text(l10n.clearTranslationCache),
                  onTap: controller.cacheBusy ? null : controller.clearCache,
                  enabled: !controller.cacheBusy,
                ),
                Divider(
                  height: SettingsSpacing.section,
                  color: theme.dividerColor,
                ),
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: Text(l10n.translationPrivacyDetails),
                ),
                const SizedBox(height: SettingsSpacing.inset),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(
      text,
      style: TextStyle(
        color: Theme.of(context).colorScheme.secondary,
        fontWeight: FontWeight.bold,
      ),
    ),
  );
}

class _ColorOption extends StatelessWidget {
  final Color color;
  final String label;

  const _ColorOption({required this.color, required this.label});

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(Icons.circle, size: 16, color: color),
      const SizedBox(width: SettingsSpacing.actions),
      Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
    ],
  );
}
