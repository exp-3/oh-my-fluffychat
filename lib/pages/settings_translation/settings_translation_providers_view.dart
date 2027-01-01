// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/position_from_build_context.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/widgets/layouts/max_width_body.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
    final theme = Theme.of(context);
    const listPadding = EdgeInsets.symmetric(vertical: SettingsSpacing.inset);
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
            final enabledProviders = controller.enabledProviders;
            final disabledProviders = controller.disabledProviders;
            if (enabledProviders.isEmpty && disabledProviders.isEmpty) {
              return ListView(
                padding: listPadding,
                children: [
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(l10n.noTranslationProviders),
                  ),
                ],
              );
            }
            final canReorder = enabledProviders.length > 1;
            return ReorderableListView.builder(
              padding: listPadding,
              buildDefaultDragHandles: false,
              onReorderItem: controller.reorder,
              header: enabledProviders.isEmpty
                  ? null
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (canReorder)
                          Padding(
                            padding: const EdgeInsetsDirectional.fromSTEB(
                              SettingsSpacing.inset,
                              0,
                              SettingsSpacing.inset,
                              SettingsSpacing.section,
                            ),
                            child: Text(
                              l10n.translationProviderOrderHint,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        _ProviderSectionTitle(l10n.enabledTranslationProviders),
                      ],
                    ),
              itemCount: enabledProviders.length,
              itemBuilder: (context, index) {
                final provider = enabledProviders[index];
                return _ProviderTile(
                  key: ValueKey(provider.id),
                  controller: controller,
                  provider: provider,
                  dragIndex: canReorder ? index : null,
                );
              },
              footer: disabledProviders.isEmpty
                  ? null
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (enabledProviders.isNotEmpty)
                          Divider(
                            height: SettingsSpacing.section,
                            color: theme.dividerColor,
                          ),
                        _ProviderSectionTitle(
                          l10n.disabledTranslationProviders,
                        ),
                        for (final provider in disabledProviders)
                          _ProviderTile(
                            key: ValueKey(provider.id),
                            controller: controller,
                            provider: provider,
                          ),
                      ],
                    ),
            );
          },
        ),
      ),
    );
  }
}

class _ProviderTile extends StatelessWidget {
  final SettingsTranslationProvidersController controller;
  final TranslationProviderConfig provider;
  final int? dragIndex;

  const _ProviderTile({
    super.key,
    required this.controller,
    required this.provider,
    this.dragIndex,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final index = dragIndex;
    final details = [
      provider.isCache
          ? translationApiTypeLabel(provider.apiType, l10n)
          : provider.model,
      translationPurposeLabel(provider.purpose, l10n),
      if (provider.cacheConfig?.supportedOnPlatform == false)
        l10n.translationProviderUnavailable,
    ].join(' · ');
    final status = provider.enabled
        ? l10n.translationProviderEnabled
        : l10n.translationProviderDisabled;
    final saving = controller.saving;
    Future<void> openMenu() =>
        controller.showProviderMenu(provider.id, context.position);

    return CallbackShortcuts(
      bindings: saving
          ? const {}
          : {
              const SingleActivator(
                LogicalKeyboardKey.contextMenu,
                includeRepeats: false,
              ): openMenu,
              const SingleActivator(
                LogicalKeyboardKey.f10,
                shift: true,
                includeRepeats: false,
              ): openMenu,
            },
      child: GestureDetector(
        onSecondaryTapUp: kIsWeb || saving
            ? null
            : (details) => controller.showProviderMenu(
                provider.id,
                context.positionAt(details.globalPosition),
              ),
        child: ListTile(
          title: Text(provider.name),
          subtitle: Text(details, semanticsLabel: '$details · $status'),
          onTap: saving ? null : () => controller.openProvider(provider.id),
          onLongPress: saving ? null : openMenu,
          trailing: index == null
              ? null
              : ReorderableDragStartListener(
                  index: index,
                  enabled: !saving,
                  child: Tooltip(
                    message: l10n.translationProviderReorder,
                    child: const SizedBox.square(
                      dimension: 48,
                      child: Icon(Icons.drag_handle),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

class _ProviderSectionTitle extends StatelessWidget {
  final String text;

  const _ProviderSectionTitle(this.text);

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: ListTile(
      title: Text(
        text,
        style: TextStyle(
          color: Theme.of(context).colorScheme.secondary,
          fontWeight: FontWeight.bold,
        ),
      ),
    ),
  );
}
