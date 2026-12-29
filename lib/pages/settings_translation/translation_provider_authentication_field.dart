// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_roaming_models.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_translation.dart';

class TranslationProviderAuthenticationField extends StatelessWidget {
  final SettingsTranslationProviderController controller;

  const TranslationProviderAuthenticationField(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final cacheType = controller.apiType.cacheType;
    final label = switch (cacheType) {
      TranslationRoamingType.redis => l10n.password,
      TranslationRoamingType.upstash => l10n.translationRoamingToken,
      null => l10n.apiKey,
    };
    final visible = controller.authenticationVisible;
    final enabled = controller.authenticationEnabled;
    return TextField(
      controller: controller.authentication,
      enabled: enabled,
      obscureText: !visible,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(
        labelText: label,
        helperText: cacheType == null && controller.existing?.isCache == false
            ? l10n.leaveEmptyToKeepCurrent
            : null,
        suffixIcon: IconButton(
          tooltip: visible ? l10n.showLess : l10n.showMore,
          onPressed: enabled ? controller.toggleAuthenticationVisibility : null,
          icon: Icon(
            visible ? Icons.visibility_off_outlined : Icons.visibility_outlined,
          ),
        ),
      ),
      onChanged: (_) => controller.formChanged(),
    );
  }
}
