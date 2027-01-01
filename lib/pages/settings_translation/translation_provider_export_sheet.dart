// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_provider_clipboard.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:fluffychat/widgets/settings_checkbox_list_tile.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

Future<bool?> showTranslationProviderExportSheet(
  BuildContext context, {
  required TranslationRuntime runtime,
  required TranslationProviderConfig provider,
}) => showModalBottomSheet<bool>(
  context: context,
  useRootNavigator: true,
  useSafeArea: true,
  isScrollControlled: true,
  showDragHandle: true,
  constraints: const BoxConstraints(maxWidth: 512),
  builder: (_) => _ProviderExportSheet(runtime: runtime, provider: provider),
);

class _ProviderExportSheet extends StatefulWidget {
  final TranslationRuntime runtime;
  final TranslationProviderConfig provider;

  const _ProviderExportSheet({required this.runtime, required this.provider});

  @override
  State<_ProviderExportSheet> createState() => _ProviderExportSheetState();
}

class _ProviderExportSheetState extends State<_ProviderExportSheet> {
  bool _includeSecrets = false;
  bool _copying = false;
  bool _failed = false;
  int _loadRequest = 0;
  TranslationProviderClipboard? _withSecrets;

  bool get _providerIsCurrent =>
      widget.runtime.providers.contains(widget.provider);

  bool get _loading => _includeSecrets && _withSecrets == null && !_failed;

  Future<void> _changeIncludeSecrets(bool? value) async {
    if (value == null || _copying) return;
    final request = ++_loadRequest;
    setState(() {
      _includeSecrets = value;
      _withSecrets = null;
      _failed = false;
    });
    if (!value) return;
    try {
      final credentials = await widget.runtime.readProviderExportCredentials(
        widget.provider,
      );
      if (!mounted || request != _loadRequest) return;
      setState(() {
        _withSecrets = TranslationProviderClipboard(
          provider: widget.provider,
          authentication: credentials.authentication,
          preSharedKey: credentials.preSharedKey,
        );
      });
    } catch (_) {
      if (!mounted || request != _loadRequest) return;
      setState(() => _failed = true);
    }
  }

  Future<void> _copy() async {
    if (_copying || ModalRoute.of(context)?.isCurrent != true) return;
    final configuration = _includeSecrets
        ? _withSecrets
        : TranslationProviderClipboard(provider: widget.provider);
    if (configuration == null) return;
    if (!_providerIsCurrent) {
      setState(() => _failed = true);
      return;
    }
    setState(() {
      _copying = true;
      _failed = false;
    });
    try {
      await Clipboard.setData(ClipboardData(text: configuration.encode()));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _copying = false;
        _failed = true;
      });
      return;
    }
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) {
      setState(() => _copying = false);
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(SettingsSpacing.inset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.translationExportProviderConfig,
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: SettingsSpacing.field),
            Text(l10n.translationExportProviderIncludeSecretsPrompt),
            const SizedBox(height: SettingsSpacing.related),
            SettingsCheckboxListTile(
              title: Text(l10n.translationExportProviderIncludeSecrets),
              value: _includeSecrets,
              onChanged: _copying ? null : _changeIncludeSecrets,
            ),
            if (_loading || _failed) ...[
              const SizedBox(height: SettingsSpacing.related),
              Semantics(
                liveRegion: true,
                child: Text(
                  _failed
                      ? l10n.oopsSomethingWentWrong
                      : l10n.loadingPleaseWait,
                  style: _failed
                      ? TextStyle(color: theme.colorScheme.error)
                      : null,
                ),
              ),
            ],
            const SizedBox(height: SettingsSpacing.actions),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: SettingsSpacing.actions,
              runSpacing: SettingsSpacing.actions,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(l10n.close),
                ),
                FilledButton(
                  onPressed:
                      _copying || (_includeSecrets && _withSecrets == null)
                      ? null
                      : _copy,
                  child: Text(l10n.copyToClipboard),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
