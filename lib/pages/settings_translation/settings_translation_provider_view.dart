// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/widgets/layouts/max_width_body.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:fluffychat/widgets/settings_checkbox_list_tile.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_translation.dart';
import 'settings_translation_providers_view.dart';
import 'translation_roaming_settings_view.dart';
import 'translation_settings_layout.dart';

class SettingsTranslationProviderView extends StatelessWidget {
  final SettingsTranslationProviderController controller;

  const SettingsTranslationProviderView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final previewEndpoint = controller.previewEndpoint;
    final busy = controller.busy;
    if (controller.providerMissing) {
      return Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: controller.requestExit),
          title: Text(l10n.editTranslationProvider),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(SettingsSpacing.inset),
            child: Text(l10n.oopsSomethingWentWrong),
          ),
        ),
      );
    }
    final testButton = FilledButton.tonalIcon(
      onPressed: controller.canTest ? controller.test : null,
      icon: controller.testing
          ? const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.science_outlined),
      label: Text(l10n.test),
    );
    final isCache = controller.isCache;
    final uploadHint = switch ((
      controller.cacheFieldsDisabled,
      controller.unsupportedCache,
      controller.cache.readOnly,
      controller.uploadNeedsSave,
    )) {
      (true, _, _, _) => '',
      (_, true, _, _) => l10n.translationRoamingWebUnsupported,
      (_, _, true, _) => l10n.translationRoamingReadOnlyUploadUnavailable,
      (_, _, _, true) => l10n.translationSaveBeforeUse,
      _ when isCache && !controller.canUpload =>
        l10n.translationCacheProviderUploadUnavailable,
      _ => '',
    };
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: controller.onPopInvoked,
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: controller.requestExit),
          title: Text(
            controller.existing == null
                ? l10n.addTranslationProvider
                : l10n.editTranslationProvider,
          ),
          actions: [
            Padding(
              padding: const EdgeInsetsDirectional.only(
                end: SettingsSpacing.inset,
              ),
              child: FilledButton(
                onPressed: controller.canSave ? controller.save : null,
                child: controller.saving
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(l10n.save),
              ),
            ),
          ],
        ),
        body: MaxWidthBody(
          contentPadding: EdgeInsets.zero,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: SettingsSpacing.inset),
              SwitchListTile.adaptive(
                title: Text(l10n.translationEnableProvider),
                value: controller.enabled,
                onChanged: busy ? null : controller.changeEnabled,
              ),
              const SizedBox(height: SettingsSpacing.field),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SettingsSpacing.inset,
                ),
                child: Column(
                  spacing: SettingsSpacing.field,
                  children: [
                    DropdownButtonFormField<TranslationProviderPurpose>(
                      key: ValueKey(isCache),
                      initialValue: controller.displayedPurpose,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: l10n.translationProviderPurpose,
                      ),
                      items: [
                        if (controller.availablePurposes.length > 1)
                          DropdownMenuItem(
                            value: TranslationProviderPurpose.all,
                            child: Text(l10n.translationPurposeAll),
                          ),
                        for (final purpose in controller.availablePurposes)
                          DropdownMenuItem(
                            value: purpose,
                            child: Text(translationPurposeLabel(purpose, l10n)),
                          ),
                      ],
                      onChanged:
                          busy || controller.availablePurposes.length == 1
                          ? null
                          : controller.changePurpose,
                    ),
                    DropdownButtonFormField<TranslationProviderApiType>(
                      initialValue: controller.apiType,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: l10n.translationProviderApiType,
                      ),
                      items: [
                        for (final type in TranslationProviderApiType.values)
                          DropdownMenuItem(
                            value: type,
                            enabled:
                                controller.supportsApiType(type) ||
                                controller.existing?.apiType == type,
                            child: Text(translationApiTypeLabel(type, l10n)),
                          ),
                      ],
                      onChanged: busy ? null : controller.changeApiType,
                    ),
                    TextField(
                      controller: controller.name,
                      enabled: !busy,
                      decoration: InputDecoration(labelText: l10n.providerName),
                      onChanged: (_) => controller.formChanged(),
                    ),
                    if (!isCache) ...[
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: SettingsSpacing.related,
                        children: [
                          TextField(
                            controller: controller.endpoint,
                            enabled: !busy,
                            decoration: InputDecoration(
                              labelText: 'URL',
                              hintText: controller.useFullEndpoint
                                  ? switch (controller.protocol) {
                                      TranslationProtocol.chatCompletions =>
                                        'https://api.example/v1/chat/completions',
                                      TranslationProtocol.responses =>
                                        'https://api.example/v1/responses',
                                      TranslationProtocol.anthropicMessages =>
                                        'https://api.anthropic.com/v1/messages',
                                    }
                                  : 'https://api.example/v1',
                              helperText: previewEndpoint == null
                                  ? null
                                  : '${l10n.translationEndpoint}: '
                                        '$previewEndpoint',
                              helperMaxLines: 3,
                            ),
                            keyboardType: TextInputType.url,
                            onChanged: (_) => controller.formChanged(),
                          ),
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              start: SettingsSpacing.inset,
                            ),
                            child: SettingsCheckboxListTile(
                              value: controller.useFullEndpoint,
                              title: Text(l10n.translationEndpointIsComplete),
                              onChanged: busy
                                  ? null
                                  : controller.changeUseFullEndpoint,
                            ),
                          ),
                        ],
                      ),
                      TextField(
                        controller: controller.model,
                        enabled: !busy,
                        decoration: InputDecoration(labelText: l10n.model),
                        onChanged: (_) => controller.formChanged(),
                      ),
                      DropdownButtonFormField<TranslationReasoningEffort>(
                        initialValue: controller.reasoningEffort,
                        decoration: InputDecoration(
                          labelText: l10n.translationReasoningEffort,
                        ),
                        items: TranslationReasoningEffort.values
                            .map(
                              (value) => DropdownMenuItem(
                                value: value,
                                child: Text(
                                  value ==
                                          TranslationReasoningEffort.unspecified
                                      ? l10n.translationReasoningUnspecified
                                      : value.name,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: busy
                            ? null
                            : controller.changeReasoningEffort,
                      ),
                      TextField(
                        controller: controller.apiKey,
                        enabled: !busy && !controller.loadingApiKey,
                        obscureText: !controller.apiKeyVisible,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        decoration: InputDecoration(
                          labelText: l10n.apiKey,
                          helperText: controller.existing?.isCache == false
                              ? l10n.leaveEmptyToKeepCurrent
                              : null,
                          suffixIcon: IconButton(
                            tooltip: controller.apiKeyVisible
                                ? l10n.showLess
                                : l10n.showMore,
                            onPressed: busy || controller.loadingApiKey
                                ? null
                                : controller.toggleApiKeyVisibility,
                            icon: Icon(
                              controller.apiKeyVisible
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                            ),
                          ),
                        ),
                        onChanged: (_) => controller.formChanged(),
                      ),
                    ],
                  ],
                ),
              ),
              Divider(
                height: SettingsSpacing.section,
                color: theme.dividerColor,
              ),
              if (isCache)
                TranslationRoamingSettingsView(controller)
              else ...[
                TranslationSettingsLayout(
                  children: [
                    TextField(
                      controller: controller.maxRetries,
                      enabled: !busy,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => controller.formChanged(),
                      decoration: InputDecoration(
                        labelText: l10n.translationMaxRetries,
                        helperText:
                            '0–${TranslationProviderConfig.maxAllowedRetries}',
                        errorText: controller.retriesValid
                            ? null
                            : l10n.invalidInput,
                      ),
                    ),
                    TextField(
                      controller: controller.responseTimeout,
                      enabled: !busy,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => controller.formChanged(),
                      decoration: InputDecoration(
                        labelText: l10n.translationResponseTimeout,
                        helperText:
                            '${TranslationProviderConfig.minResponseTimeoutSeconds}–'
                            '${TranslationProviderConfig.maxResponseTimeoutSeconds}',
                        errorText: controller.timeoutValid
                            ? null
                            : l10n.invalidInput,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: SettingsSpacing.related),
                SwitchListTile.adaptive(
                  title: Text(l10n.translationStreamResponses),
                  value: controller.streamResponses,
                  onChanged: busy ? null : controller.changeStreamResponses,
                ),
                ListTile(
                  leading: const Icon(Icons.layers_outlined),
                  title: Text(l10n.batchTranslation),
                  trailing: const Icon(Icons.chevron_right_outlined),
                  onTap: busy ? null : controller.editBatchSettings,
                ),
              ],
              if (isCache)
                const Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: SettingsSpacing.inset,
                  ),
                  child: Divider(
                    key: Key('cache_provider_actions_divider'),
                    height: SettingsSpacing.section,
                  ),
                ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  SettingsSpacing.inset,
                  isCache ? 0 : SettingsSpacing.section,
                  SettingsSpacing.inset,
                  0,
                ),
                child: controller.existing == null && !isCache
                    ? testButton
                    : TranslationSettingsLayout(
                        padding: EdgeInsets.zero,
                        spacing: SettingsSpacing.actions,
                        runSpacing: SettingsSpacing.actions,
                        children: [
                          testButton,
                          if (isCache)
                            Tooltip(
                              key: controller.uploadTooltip,
                              message: uploadHint,
                              triggerMode: TooltipTriggerMode.manual,
                              excludeFromSemantics: uploadHint.isEmpty,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: uploadHint.isNotEmpty
                                    ? controller.showUploadHint
                                    : null,
                                child: OutlinedButton.icon(
                                  onPressed: controller.canUpload
                                      ? controller.openUpload
                                      : null,
                                  icon: const Icon(Icons.cloud_upload_outlined),
                                  label: Text(
                                    l10n.translationRoamingUploadLocal,
                                  ),
                                ),
                              ),
                            ),
                          if (controller.existing != null)
                            OutlinedButton.icon(
                              onPressed: busy ? null : controller.delete,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: theme.colorScheme.error,
                                side: BorderSide(
                                  color: theme.colorScheme.error,
                                ),
                                shape: const StadiumBorder(),
                              ),
                              icon: controller.deleting
                                  ? const SizedBox.square(
                                      dimension: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.delete_outline),
                              label: Text(l10n.deleteTranslationProvider),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: SettingsSpacing.inset),
            ],
          ),
        ),
      ),
    );
  }
}
