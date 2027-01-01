// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/adaptive_dialog_action.dart';
import 'package:material_ui/material_ui.dart';

Future<bool> confirmTranslationProviderDeletion(
  BuildContext context,
  String providerName,
) async {
  final confirmed = await showAdaptiveDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _TranslationProviderDeleteDialog(providerName),
  );
  return confirmed ?? false;
}

class _TranslationProviderDeleteDialog extends StatefulWidget {
  final String providerName;

  const _TranslationProviderDeleteDialog(this.providerName);

  @override
  State<_TranslationProviderDeleteDialog> createState() =>
      _TranslationProviderDeleteDialogState();
}

class _TranslationProviderDeleteDialogState
    extends State<_TranslationProviderDeleteDialog> {
  static const _countdownSeconds = 3;

  late final Timer _timer;
  int _secondsRemaining = _countdownSeconds;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final finished = timer.tick >= _countdownSeconds;
      if (finished) timer.cancel();
      setState(() {
        _secondsRemaining = finished ? 0 : _countdownSeconds - timer.tick;
      });
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final canDelete = _secondsRemaining == 0;
    return AlertDialog.adaptive(
      title: Text(l10n.deleteTranslationProvider),
      scrollable: true,
      content: Text(l10n.translationDeleteProviderConfirm(widget.providerName)),
      actions: [
        AdaptiveDialogAction(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.cancel),
        ),
        AdaptiveDialogAction(
          onPressed: canDelete ? () => Navigator.of(context).pop(true) : null,
          child: Text(
            canDelete
                ? l10n.delete
                : l10n.translationDeleteProviderCountdown(_secondsRemaining),
            style: canDelete
                ? TextStyle(color: Theme.of(context).colorScheme.error)
                : null,
          ),
        ),
      ],
    );
  }
}
