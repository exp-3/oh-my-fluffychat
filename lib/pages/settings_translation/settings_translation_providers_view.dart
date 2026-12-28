// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/widgets/layouts/max_width_body.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_translation_providers.dart';

String translationPurposeLabel(TranslationProviderPurpose purpose, L10n l10n) =>
    switch (purpose) {
      TranslationProviderPurpose.all => l10n.translationPurposeAll,
      TranslationProviderPurpose.message => l10n.translationPurposeMessage,
      TranslationProviderPurpose.input => l10n.inputTranslation,
    };

String translationApiTypeLabel(TranslationProviderApiType type, L10n l10n) =>
    switch (type) {
      TranslationProviderApiType.chatCompletions => 'Chat Completions',
      TranslationProviderApiType.responses => 'Responses',
      TranslationProviderApiType.anthropicMessages => 'Anthropic Messages',
      TranslationProviderApiType.redisCache => l10n.translationRedisCache,
      TranslationProviderApiType.upstashCache => l10n.translationUpstashCache,
    };

class SettingsTranslationProvidersView extends StatelessWidget {
  final SettingsTranslationProvidersController controller;

  const SettingsTranslationProvidersView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(onPressed: controller.back),
        title: Text(l10n.translationProviders),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: l10n.addTranslationProvider,
            onPressed: controller.saving ? null : controller.openProvider,
          ),
        ],
      ),
      body: MaxWidthBody(
        contentPadding: EdgeInsets.zero,
        withScrolling: false,
        child: ListenableBuilder(
          listenable: controller.runtime,
          builder: (context, _) {
            final providers = controller.providers;
            if (providers.isEmpty) {
              return ListView(
                padding: const EdgeInsets.symmetric(
                  vertical: SettingsSpacing.inset,
                ),
                children: [
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(l10n.noTranslationProviders),
                  ),
                ],
              );
            }
            return ReorderableListView.builder(
              padding: const EdgeInsets.symmetric(
                vertical: SettingsSpacing.inset,
              ),
              buildDefaultDragHandles: false,
              onReorderItem: controller.reorder,
              header: providers.length < 2
                  ? null
                  : Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        SettingsSpacing.inset,
                        0,
                        SettingsSpacing.inset,
                        SettingsSpacing.related,
                      ),
                      child: Text(l10n.translationProviderOrderHint),
                    ),
              itemCount: providers.length,
              itemBuilder: (context, index) {
                final provider = providers[index];
                final cacheConfig = provider.cacheConfig;
                final status = provider.enabled
                    ? l10n.translationProviderEnabled
                    : l10n.translationProviderDisabled;
                final purpose = translationPurposeLabel(provider.purpose, l10n);
                final details = [
                  if (cacheConfig != null)
                    translationApiTypeLabel(provider.apiType, l10n)
                  else
                    provider.model,
                  purpose,
                  if (cacheConfig?.supportedOnPlatform == false)
                    l10n.translationProviderUnavailable
                  else
                    status,
                ];
                return ListTile(
                  key: ValueKey(provider.id),
                  title: Text(provider.name),
                  subtitle: Text(details.join(' · ')),
                  onTap: controller.saving
                      ? null
                      : () => controller.openProvider(provider.id),
                  trailing: providers.length < 2
                      ? null
                      : ReorderableDragStartListener(
                          index: index,
                          enabled: !controller.saving,
                          child: Tooltip(
                            message: l10n.translationProviderReorder,
                            child: const SizedBox.square(
                              dimension: 48,
                              child: Icon(Icons.drag_handle),
                            ),
                          ),
                        ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
