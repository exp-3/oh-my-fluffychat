// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:fluffychat/widgets/settings_checkbox_list_tile.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_translation.dart';
import 'translation_settings_layout.dart';

class TranslationRoamingSettingsView extends StatelessWidget {
  final SettingsTranslationProviderController controller;

  const TranslationRoamingSettingsView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final cache = controller.cache;
    final editable = !controller.cacheFieldsDisabled;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: SettingsSpacing.inset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.translationRoamingDescription),
          if (controller.unsupportedCache) ...[
            const SizedBox(height: SettingsSpacing.related),
            Text(
              l10n.translationRoamingWebUnsupported,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: SettingsSpacing.field),
          if (controller.loadingApiKey)
            const LinearProgressIndicator()
          else if (controller.credentialLoadFailed)
            OutlinedButton.icon(
              onPressed: controller.loadCredentials,
              icon: const Icon(Icons.refresh),
              label: Text(l10n.tryAgain),
            ),
          if (controller.loadingApiKey || controller.credentialLoadFailed)
            const SizedBox(height: SettingsSpacing.field),
          if (controller.apiType == TranslationProviderApiType.redisCache)
            TranslationSettingsLayout(
              padding: EdgeInsets.zero,
              children: [
                _CacheTextField(
                  controller: cache.host,
                  enabled: editable,
                  label: l10n.translationRoamingHost,
                  keyboardType: TextInputType.url,
                  onChanged: controller.formChanged,
                ),
                _CacheTextField(
                  controller: cache.port,
                  enabled: editable,
                  label: l10n.translationRoamingPort,
                  keyboardType: TextInputType.number,
                  onChanged: controller.formChanged,
                ),
                _CacheTextField(
                  controller: cache.username,
                  enabled: editable,
                  label: l10n.translationRoamingUsername,
                  onChanged: controller.formChanged,
                ),
                _CacheTextField(
                  controller: cache.password,
                  enabled: editable,
                  label: l10n.password,
                  secretVisible: cache.passwordVisible,
                  toggleVisibility: controller.toggleCachePasswordVisibility,
                  onChanged: controller.formChanged,
                ),
                _CacheTextField(
                  controller: cache.database,
                  enabled: editable,
                  label: l10n.translationRoamingDatabase,
                  keyboardType: TextInputType.number,
                  onChanged: controller.formChanged,
                ),
                DropdownButtonFormField<bool>(
                  initialValue: cache.tls,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'TLS'),
                  items: [
                    DropdownMenuItem(value: true, child: Text(l10n.open)),
                    DropdownMenuItem(value: false, child: Text(l10n.close)),
                  ],
                  onChanged: editable ? controller.changeCacheTls : null,
                ),
              ],
            )
          else
            Column(
              spacing: SettingsSpacing.field,
              children: [
                _CacheTextField(
                  controller: cache.endpoint,
                  enabled: editable,
                  label: l10n.translationEndpoint,
                  hintText: 'https://example.upstash.io',
                  keyboardType: TextInputType.url,
                  onChanged: controller.formChanged,
                ),
                _CacheTextField(
                  controller: cache.token,
                  enabled: editable,
                  label: l10n.translationRoamingToken,
                  secretVisible: cache.tokenVisible,
                  toggleVisibility: controller.toggleCacheTokenVisibility,
                  onChanged: controller.formChanged,
                ),
              ],
            ),
          const Divider(height: SettingsSpacing.section),
          TranslationSettingsLayout(
            padding: EdgeInsets.zero,
            children: [
              _CacheTextField(
                controller: cache.prefix,
                enabled: editable,
                label: l10n.translationRoamingKeyPrefix,
                onChanged: controller.formChanged,
              ),
              _CacheTextField(
                controller: cache.days,
                enabled: editable,
                label: l10n.translationRoamingRetentionDays,
                keyboardType: TextInputType.number,
                onChanged: controller.formChanged,
              ),
            ],
          ),
          const SizedBox(height: SettingsSpacing.field),
          _CacheTextField(
            controller: cache.psk,
            enabled: editable,
            label: l10n.translationRoamingPreSharedKey,
            secretVisible: cache.pskVisible,
            toggleVisibility: controller.toggleCacheKeyVisibility,
            onChanged: controller.formChanged,
          ),
          if (controller.invalidCacheInput) ...[
            const SizedBox(height: SettingsSpacing.related),
            Text(
              l10n.invalidInput,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: SettingsSpacing.actions),
          Wrap(
            spacing: SettingsSpacing.actions,
            runSpacing: SettingsSpacing.actions,
            children: [
              TextButton.icon(
                onPressed: editable ? controller.generateCacheKey : null,
                icon: const Icon(Icons.key_outlined, size: 18),
                label: Text(l10n.translationRoamingGenerateKey),
              ),
              TextButton.icon(
                onPressed: editable && cache.psk.text.isNotEmpty
                    ? controller.copyCacheKey
                    : null,
                icon: const Icon(Icons.copy_outlined, size: 18),
                label: Text(l10n.copyToClipboard),
              ),
            ],
          ),
          const SizedBox(height: SettingsSpacing.field),
          SettingsCheckboxListTile(
            title: Text(l10n.translationRoamingReadOnly),
            value: cache.readOnly,
            onChanged: editable ? controller.changeCacheReadOnly : null,
          ),
        ],
      ),
    );
  }
}

class _CacheTextField extends StatelessWidget {
  final TextEditingController controller;
  final bool enabled;
  final String label;
  final String? hintText;
  final TextInputType? keyboardType;
  final bool? secretVisible;
  final VoidCallback? toggleVisibility;
  final VoidCallback onChanged;

  const _CacheTextField({
    required this.controller,
    required this.enabled,
    required this.label,
    required this.onChanged,
    this.hintText,
    this.keyboardType,
    this.secretVisible,
    this.toggleVisibility,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return TextField(
      controller: controller,
      enabled: enabled,
      keyboardType: keyboardType,
      obscureText: secretVisible == false,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      onChanged: (_) => onChanged(),
      decoration: InputDecoration(
        labelText: label,
        hintText: hintText,
        suffixIcon: secretVisible == null
            ? null
            : IconButton(
                tooltip: secretVisible == true ? l10n.showLess : l10n.showMore,
                onPressed: enabled ? toggleVisibility : null,
                icon: Icon(
                  secretVisible == true
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
              ),
      ),
    );
  }
}
