// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/pages/bootstrap/view_model/bootstrap_view_model.dart';
import 'package:fluffychat/pages/bootstrap/widgets/new_passphrase_view.dart';
import 'package:fluffychat/pages/bootstrap/widgets/restore_bootstrap_view.dart';
import 'package:fluffychat/pages/bootstrap/widgets/store_recovery_key_view.dart';
import 'package:fluffychat/utils/localized_exception_extension.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/show_ok_cancel_alert_dialog.dart';
import 'package:fluffychat/widgets/layouts/login_scaffold.dart';
import 'package:fluffychat/widgets/matrix.dart';
import 'package:fluffychat/widgets/view_model_builder.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

class BootstrapPage extends StatelessWidget {
  final bool reset;
  final bool fromBackupSettings;

  const BootstrapPage({
    required this.reset,
    this.fromBackupSettings = false,
    super.key,
  });

  void _leave(BuildContext context) {
    if (fromBackupSettings && context.canPop()) {
      context.pop();
      return;
    }
    context.go(fromBackupSettings ? '/rooms/settings/security' : '/rooms');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    return ViewModelBuilder(
      create: () =>
          BootstrapViewModel(client: Matrix.of(context).client, reset: reset),
      builder: (context, viewModel, _) {
        final state = viewModel.value;
        final loadError = state.loadError;
        final route = ModalRoute.of(context);
        if (state.loaded &&
            state.connected &&
            !state.reset &&
            !state.isLoading &&
            route != null &&
            route.isCurrent) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted || !route.isCurrent) return;
            viewModel.requestMissingRoomKeys();
            _leave(context);
          });
        }

        final title = switch (state) {
          _ when loadError != null => l10n.backupSettings,
          _ when !state.loaded => l10n.loadingPleaseWait,
          _ when state.recoveryKey != null => l10n.youAreReadyToStart,
          _ when state.reset => l10n.resetCryptoIdentity,
          _ when state.hasCryptoIdentity => l10n.restoreCryptoIdentity,
          _ => l10n.setUpCryptoIdentity,
        };

        return LoginScaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            leading: viewModel.value.recoveryKey != null
                ? null
                : CloseButton(
                    onPressed: () async {
                      if (state.isLoading) return;
                      if (!reset && !fromBackupSettings) {
                        final consent = await showOkCancelAlertDialog(
                          context: context,
                          title: L10n.of(context).skipChatBackup,
                          message: L10n.of(context).skipChatBackupWarning,
                          okLabel: L10n.of(context).skip,
                          isDestructive: true,
                        );
                        if (consent != OkCancelResult.ok) return;
                        if (!context.mounted) return;
                      }
                      _leave(context);
                    },
                  ),
            title: Text(title),
            actions: [
              if (viewModel.value.recoveryKey != null)
                Padding(
                  padding: EdgeInsets.all(8),
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: theme.colorScheme.primary,
                      foregroundColor: theme.colorScheme.onPrimary,
                      padding: EdgeInsets.symmetric(horizontal: 16),
                    ),
                    onPressed: () => _leave(context),
                    child: Text(L10n.of(context).continueText),
                  ),
                ),
            ],
          ),

          body: switch (state) {
            _ when loadError != null => ListTile(
              title: Text(loadError.toLocalizedString(context)),
              subtitle: Text(l10n.tryAgain),
              onTap: viewModel.initialize,
            ),
            _ when !state.loaded => const Center(
              child: CircularProgressIndicator.adaptive(),
            ),
            _ when state.recoveryKey != null => StoreRecoveryKeyView(viewModel),
            _ when !state.hasCryptoIdentity || state.reset => NewPassphraseView(
              viewModel,
            ),
            _ => RestoreBootstrapView(viewModel),
          },
        );
      },
    );
  }
}
