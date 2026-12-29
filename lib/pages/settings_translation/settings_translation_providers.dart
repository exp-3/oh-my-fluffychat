// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_translation_providers_view.dart';

class SettingsTranslationProviders extends StatefulWidget {
  static const location = '/rooms/settings/translation/providers';

  const SettingsTranslationProviders({super.key});

  static String providerLocation(String? id, {bool upload = false}) => Uri(
    path: upload ? '$location/edit/upload' : '$location/edit',
    queryParameters: id == null ? null : {'id': id},
  ).toString();

  @override
  State<SettingsTranslationProviders> createState() =>
      SettingsTranslationProvidersController();
}

class SettingsTranslationProvidersController
    extends State<SettingsTranslationProviders> {
  final runtime = TranslationRuntime.instance;
  List<TranslationProviderConfig>? _pendingEnabledOrder;

  List<TranslationProviderConfig> get enabledProviders =>
      _pendingEnabledOrder ??
      runtime.providers.where((provider) => provider.enabled).toList();
  List<TranslationProviderConfig> get disabledProviders =>
      runtime.providers.where((provider) => !provider.enabled).toList();
  bool get saving => _pendingEnabledOrder != null;

  void back() => context.go('/rooms/settings/translation');

  void openProvider([String? id]) =>
      context.go(SettingsTranslationProviders.providerLocation(id));

  Future<void> reorder(int oldIndex, int newIndex) async {
    if (saving || oldIndex == newIndex) return;
    final providers = enabledProviders;
    if (oldIndex < 0 ||
        oldIndex >= providers.length ||
        newIndex < 0 ||
        newIndex >= providers.length) {
      return;
    }
    final reordered = [...providers];
    final provider = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, provider);
    setState(() => _pendingEnabledOrder = reordered);
    try {
      await runtime.reorderProviders([
        for (final provider in reordered) provider.id,
      ]);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).oopsSomethingWentWrong)),
      );
    } finally {
      if (mounted) setState(() => _pendingEnabledOrder = null);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsTranslationProvidersView(this);
}
