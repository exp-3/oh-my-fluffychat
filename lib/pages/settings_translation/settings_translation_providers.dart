// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_provider_clipboard.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_translation_providers_view.dart';
import 'translation_provider_delete_dialog.dart';
import 'translation_provider_export_sheet.dart';

enum _ProviderAction { enable, disable, export, delete }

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
  bool _handlingProviderAction = false;
  bool _savingProvider = false;

  List<TranslationProviderConfig> get enabledProviders =>
      _pendingEnabledOrder ??
      runtime.providers.where((provider) => provider.enabled).toList();
  List<TranslationProviderConfig> get disabledProviders =>
      runtime.providers.where((provider) => !provider.enabled).toList();
  bool get saving => _pendingEnabledOrder != null || _savingProvider;

  void back() => context.go('/rooms/settings/translation');

  void openProvider([String? id]) {
    if (saving || _handlingProviderAction) return;
    final clipboard = kIsWeb && id == null
        ? TranslationProviderClipboard.read()
        : null;
    context.go(
      SettingsTranslationProviders.providerLocation(id),
      extra: clipboard,
    );
  }

  TranslationProviderConfig? _findProvider(String id) =>
      runtime.providers.where((provider) => provider.id == id).firstOrNull;

  Future<void> showProviderMenu(String id, RelativeRect position) async {
    if (saving || _handlingProviderAction) return;
    final provider = _findProvider(id);
    if (provider == null) return;
    final l10n = L10n.of(context);
    _handlingProviderAction = true;
    try {
      final action = await showMenu<_ProviderAction>(
        context: context,
        position: position,
        requestFocus: true,
        items: [
          PopupMenuItem(
            value: provider.enabled
                ? _ProviderAction.disable
                : _ProviderAction.enable,
            child: Text(
              provider.enabled
                  ? l10n.translationDisableProvider
                  : l10n.translationEnableProvider,
            ),
          ),
          PopupMenuItem(
            value: _ProviderAction.export,
            child: Text(l10n.translationExportProviderConfig),
          ),
          PopupMenuItem(
            value: _ProviderAction.delete,
            child: Text(l10n.deleteTranslationProvider),
          ),
        ],
      );
      if (!mounted || action == null) return;
      final current = _findProvider(id);
      if (current == null) return;
      switch (action) {
        case _ProviderAction.enable:
        case _ProviderAction.disable:
          final enabled = action == _ProviderAction.enable;
          if (enabled == current.enabled) return;
          setState(() => _savingProvider = true);
          await runtime.saveProvider(current.copyWith(enabled: enabled));
        case _ProviderAction.export:
          final copied = await showTranslationProviderExportSheet(
            context,
            runtime: runtime,
            provider: current,
          );
          if (copied == true && mounted) _showFeedback(l10n.copiedToClipboard);
        case _ProviderAction.delete:
          final confirmed = await confirmTranslationProviderDeletion(
            context,
            current.name,
          );
          if (!confirmed || !mounted) return;
          setState(() => _savingProvider = true);
          await runtime.deleteProvider(id);
      }
    } catch (_) {
      if (mounted) _showFeedback(l10n.oopsSomethingWentWrong);
    } finally {
      _handlingProviderAction = false;
      if (mounted && _savingProvider) setState(() => _savingProvider = false);
    }
  }

  void _showFeedback(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  Future<void> reorder(int oldIndex, int newIndex) async {
    if (saving || _handlingProviderAction || oldIndex == newIndex) return;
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
      _showFeedback(L10n.of(context).oopsSomethingWentWrong);
    } finally {
      if (mounted) setState(() => _pendingEnabledOrder = null);
    }
  }

  @override
  Widget build(BuildContext context) => SettingsTranslationProvidersView(this);
}
