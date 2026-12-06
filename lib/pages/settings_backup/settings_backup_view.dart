// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/config/themes.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/localized_exception_extension.dart';
import 'package:fluffychat/widgets/layouts/max_width_body.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_backup.dart';

class SettingsBackupView extends StatelessWidget {
  final SettingsBackupController controller;

  const SettingsBackupView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final columnMode = FluffyThemes.isColumnMode(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.backupSettings),
        automaticallyImplyLeading: !columnMode,
        centerTitle: columnMode,
      ),
      body: MaxWidthBody(
        contentPadding: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: SettingsSpacing.inset),
          child: FutureBuilder<BackupStatus>(
            future: controller.status,
            builder: (context, snapshot) {
              final status = snapshot.data;
              final pending =
                  snapshot.connectionState != ConnectionState.done ||
                  controller.busy;
              final error = snapshot.error;

              if (status == null && error == null) {
                return const Center(
                  child: CircularProgressIndicator.adaptive(),
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (status != null)
                    SwitchListTile.adaptive(
                      title: Text(l10n.chatBackup),
                      subtitle: Text(l10n.keyBackupDescription),
                      value: status.version != null,
                      onChanged: pending || !controller.supported
                          ? null
                          : (enabled) =>
                                controller.toggleBackup(enabled, status),
                    ),
                  if (!controller.supported)
                    ListTile(title: Text(l10n.notSupportedOnThisDevice)),
                  if (error != null)
                    ListTile(
                      title: Text(error.toLocalizedString(context)),
                      subtitle: Text(l10n.tryAgain),
                      onTap: pending ? null : controller.refresh,
                    ),
                  if (status != null) ...[
                    if (status.version != null && !status.hasBackupSecret)
                      ListTile(
                        leading: const Icon(Icons.warning_amber_outlined),
                        title: Text(l10n.keyBackupMissingSecret),
                      ),
                    if (status.version == null && status.hasBackupSecret)
                      ListTile(
                        leading: const Icon(Icons.cloud_off_outlined),
                        title: Text(l10n.finishDisablingKeyBackup),
                        onTap: pending
                            ? null
                            : controller.finishDisablingBackup,
                      ),
                    if (status.hasCryptoIdentity && !status.connected)
                      ListTile(
                        leading: const Icon(Icons.key_outlined),
                        title: Text(l10n.restoreCryptoIdentity),
                        subtitle:
                            status.version != null && status.hasBackupSecret
                            ? Text(l10n.onlineKeyBackupEnabled)
                            : null,
                        onTap: pending ? null : controller.restoreIdentity,
                      ),
                    if (status.version != null &&
                        status.hasBackupSecret &&
                        status.connected)
                      ListTile(
                        leading: const Icon(Icons.lock_reset_outlined),
                        title: Text(l10n.resetRecoveryKey),
                        onTap: pending ? null : controller.resetRecoveryKey,
                      ),
                  ],
                  if (controller.supported)
                    ListTile(
                      leading: const Icon(Icons.sync),
                      title: Text(l10n.syncChatKeys),
                      subtitle: Text(l10n.syncChatKeysDescription),
                      onTap: pending ? null : controller.synchronizeChatKeys,
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
