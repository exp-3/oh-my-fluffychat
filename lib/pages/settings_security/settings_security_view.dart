// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/config/themes.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/pages/settings_backup/settings_backup.dart';
import 'package:fluffychat/utils/beautify_string_extension.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/widgets/app_lock.dart';
import 'package:fluffychat/widgets/layouts/max_width_body.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:fluffychat/widgets/settings_switch_list_tile.dart';
import 'package:go_router/go_router.dart';
import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';

import 'settings_security.dart';

class SettingsSecurityView extends StatelessWidget {
  final SettingsSecurityController controller;

  const SettingsSecurityView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final client = controller.client;
    final publicMasterKey =
        client.userDeviceKeys[client.userID]?.masterKey?.publicKey;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.security),
        automaticallyImplyLeading: !FluffyThemes.isColumnMode(context),
        centerTitle: FluffyThemes.isColumnMode(context),
      ),
      body: ListTileTheme(
        iconColor: theme.colorScheme.onSurface,
        child: MaxWidthBody(
          contentPadding: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              vertical: SettingsSpacing.inset,
            ),
            child: Column(
              children: [
                ListTile(
                  title: Text(
                    l10n.privacy,
                    style: TextStyle(
                      color: theme.colorScheme.secondary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                SettingsSwitchListTile.adaptive(
                  title: l10n.sendTypingNotifications,
                  subtitle: l10n.sendTypingNotificationsDescription,
                  setting: AppSettings.sendTypingNotifications,
                ),
                SettingsSwitchListTile.adaptive(
                  title: l10n.sendReadReceipts,
                  subtitle: l10n.sendReadReceiptsDescription,
                  setting: AppSettings.sendPublicReadReceipts,
                ),
                SettingsSwitchListTile.adaptive(
                  title: l10n.shareCrashReports,
                  subtitle: l10n.shareCrashReportsDescription,
                  setting: AppSettings.autoSendErrorReports,
                  defaultValue: false,
                ),
                ListTile(
                  trailing: const Icon(Icons.chevron_right_outlined),
                  title: Text(l10n.blockedUsers),
                  subtitle: Text(
                    l10n.thereAreCountUsersBlocked(client.ignoredUsers.length),
                  ),
                  onTap: () =>
                      context.go('/rooms/settings/security/ignorelist'),
                ),
                if (PlatformInfos.supportsAppLock) ...[
                  Divider(
                    height: SettingsSpacing.section,
                    color: theme.dividerColor,
                  ),
                  ListTile(
                    title: Text(
                      l10n.appLock,
                      style: TextStyle(
                        color: theme.colorScheme.secondary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    subtitle: Text(l10n.appLockDescription),
                  ),
                  SwitchListTile.adaptive(
                    value: AppLock.of(context).isActive,
                    title: Text(l10n.useAppLock),
                    onChanged: (active) => active
                        ? controller.setAppLockAction()
                        : controller.disableAppLockAction(),
                  ),
                  if (AppLock.of(context).isActive) ...[
                    FutureBuilder(
                      future: LocalAuthentication().canCheckBiometrics,
                      builder: (context, snapshot) {
                        if (snapshot.data != true) return SizedBox.shrink();
                        return SwitchListTile.adaptive(
                          value: AppLock.of(context).useBiometrics,
                          onChanged: (_) => controller.toggleBiometrics(),
                          title: Text(l10n.unlockWithBiometrics),
                        );
                      },
                    ),
                    ListTile(
                      trailing: const Icon(Icons.lock_reset_outlined),
                      title: Text(l10n.resetPin),
                      onTap: controller.setAppLockAction,
                    ),
                  ],
                ],

                Divider(
                  height: SettingsSpacing.section,
                  color: theme.dividerColor,
                ),
                ListTile(
                  title: Text(
                    l10n.messageEncryptionAndBackup,
                    style: TextStyle(
                      color: theme.colorScheme.secondary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                SettingsBackup(client: client),
                ListTile(
                  leading: const Icon(Icons.devices_outlined),
                  trailing: const Icon(Icons.chevron_right_outlined),
                  title: Text(l10n.shareKeysWith),
                  subtitle: Text(client.shareKeysWith.localized(l10n)),
                  onTap: controller.chooseShareKeysWith,
                ),
                Divider(
                  height: SettingsSpacing.section,
                  color: theme.dividerColor,
                ),
                ListTile(
                  title: Text(
                    l10n.account,
                    style: TextStyle(
                      color: theme.colorScheme.secondary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (publicMasterKey != null)
                  ListTile(
                    title: Text(l10n.yourPublicKey),
                    leading: const Icon(Icons.verified_user_outlined),
                    subtitle: SelectableText(
                      publicMasterKey.beautified,
                      style: const TextStyle(fontFamily: 'RobotoMono'),
                    ),
                  ),
                ListTile(
                  title: Text(l10n.deviceIdentityKey),
                  leading: const Icon(Icons.mobile_friendly_outlined),
                  subtitle: SelectableText(
                    client.fingerprintKey.beautified,
                    style: const TextStyle(fontFamily: 'RobotoMono'),
                  ),
                ),
                FutureBuilder(
                  future: controller.capabilities,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done ||
                        snapshot.data?.mChangePassword?.enabled == false) {
                      return const SizedBox.shrink();
                    }
                    return ListTile(
                      leading: const Icon(Icons.password_outlined),
                      trailing: const Icon(Icons.chevron_right_outlined),
                      title: Text(l10n.changePassword),
                      onTap: () =>
                          context.go('/rooms/settings/security/password'),
                    );
                  },
                ),
                Divider(
                  height: SettingsSpacing.section,
                  color: theme.dividerColor,
                ),
                ListTile(
                  iconColor: Colors.orange,
                  leading: const Icon(Icons.delete_sweep_outlined),
                  title: Text(
                    l10n.dehydrate,
                    style: const TextStyle(color: Colors.orange),
                  ),
                  onTap: controller.dehydrateAction,
                ),
                ListTile(
                  iconColor: Colors.red,
                  leading: const Icon(Icons.delete_outlined),
                  title: Text(
                    l10n.deleteAccount,
                    style: const TextStyle(color: Colors.red),
                  ),
                  onTap: controller.deleteAccountAction,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<ShareKeysWith?> showShareKeysWithDialog(
  BuildContext context,
  ShareKeysWith current,
) {
  final l10n = L10n.of(context);
  return showDialog<ShareKeysWith>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(l10n.shareKeysWith),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.shareKeysWithDescription),
          const SizedBox(height: SettingsSpacing.actions),
          RadioGroup<ShareKeysWith>(
            groupValue: current,
            onChanged: (value) =>
                Navigator.of(context).pop<ShareKeysWith>(value),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final policy in ShareKeysWith.values)
                  RadioListTile<ShareKeysWith>.adaptive(
                    contentPadding: EdgeInsets.zero,
                    value: policy,
                    title: Text(policy.localized(l10n)),
                  ),
              ],
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
      ],
    ),
  );
}

extension on ShareKeysWith {
  String localized(L10n l10n) {
    switch (this) {
      case ShareKeysWith.all:
        return l10n.allDevices;
      case ShareKeysWith.crossVerifiedIfEnabled:
        return l10n.crossVerifiedDevicesIfEnabled;
      case ShareKeysWith.crossVerified:
        return l10n.crossVerifiedDevices;
      case ShareKeysWith.verifiedOnly:
        return l10n.verifiedDevicesOnly;
      // ignore: deprecated_member_use
      case ShareKeysWith.directlyVerifiedOnly:
        return l10n.directlyVerifiedDevicesOnly;
    }
  }
}
