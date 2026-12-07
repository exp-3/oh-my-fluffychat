// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/chat_key_sync.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/key_backup_extension.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/show_modal_action_popup.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/show_ok_cancel_alert_dialog.dart';
import 'package:fluffychat/widgets/adaptive_dialogs/show_text_input_dialog.dart';
import 'package:fluffychat/widgets/future_loading_dialog.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/encryption.dart';
import 'package:matrix/matrix.dart';

import 'settings_backup_view.dart';

typedef BackupStatus = ({
  String? version,
  bool hasBackupSecret,
  bool hasCryptoIdentity,
  bool connected,
});

class SettingsBackup extends StatefulWidget {
  final Client client;

  const SettingsBackup({required this.client, super.key});

  @override
  SettingsBackupController createState() => SettingsBackupController();
}

class SettingsBackupController extends State<SettingsBackup> {
  late Future<BackupStatus> status;
  late final StreamSubscription<SyncUpdate> _backupSyncSubscription;
  bool busy = false;

  Client get _client => widget.client;
  bool get supported => _client.encryptionEnabled;

  String? get _recoveryStorageKeyId {
    final storage = _client.encryption?.ssss;
    return storage?.defaultKeyId ??
        storage?.keyIdFromType(EventTypes.CrossSigningMasterKey);
  }

  @override
  void initState() {
    super.initState();
    status = _loadStatus();
    _backupSyncSubscription = _client.onSync.stream
        .where(
          (sync) =>
              sync.accountData?.any(
                (event) => event.type == EventTypes.MegolmBackup,
              ) ??
              false,
        )
        .listen((_) {
          if (mounted && !busy) refresh();
        });
  }

  @override
  void dispose() {
    unawaited(_backupSyncSubscription.cancel());
    super.dispose();
  }

  Future<BackupStatus> _loadStatus() async {
    if (!supported) {
      return (
        version: null,
        hasBackupSecret: false,
        hasCryptoIdentity: false,
        connected: false,
      );
    }
    final backup = await _client.getActiveKeyBackup();
    final identity = await _client.getCryptoIdentityState();
    final crossSigning = _client.encryption?.crossSigning;
    final hasUsableBackup = backup != null && identity.keyBackupEnabled;
    return (
      version: backup?.version,
      hasBackupSecret: identity.keyBackupEnabled,
      hasCryptoIdentity: identity.crossSigningEnabled,
      connected: hasUsableBackup
          ? identity.connected
          : await crossSigning?.isCached() == true,
    );
  }

  void refresh() => setState(() => status = _loadStatus());

  Future<void> _runAction(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          status = _loadStatus();
        });
      }
    }
  }

  Future<void> toggleBackup(bool enabled, BackupStatus current) => _runAction(
    () => enabled ? _enableBackup(current) : _disableBackup(current.version!),
  );

  Future<void> _enableBackup(BackupStatus current) async {
    final l10n = L10n.of(context);
    final keyId = _recoveryStorageKeyId;
    if (!current.hasCryptoIdentity && keyId == null) {
      if (current.hasBackupSecret) {
        final cleared = await showFutureLoadingDialog(
          context: context,
          future: _client.clearInactiveKeyBackupSecret,
        );
        if (!cleared.isValue || !mounted) return;
      }
      await _openBootstrap();
      return;
    }

    final credential = await showTextInputDialog(
      context: context,
      title: l10n.chatBackup,
      hintText: l10n.passphraseOrKey,
      obscureText: true,
      validator: (input) => input.trim().isEmpty ? l10n.invalidInput : null,
    );
    if (credential == null || !mounted) return;

    await showFutureLoadingDialog(
      context: context,
      future: () async {
        if (await _client.getActiveKeyBackup() != null) return;
        if (current.hasBackupSecret) {
          await _client.clearInactiveKeyBackupSecret();
        }
        await _client.initCryptoIdentity(
          reuseExistingStorageRecoveryKeyOrPassphrase: credential.trim(),
          keyIdentifier: keyId,
          selfSign: false,
          setupMasterKey: false,
          setupSelfSigningKey: false,
          setupUserSigningKey: false,
        );
      },
    );
  }

  Future<void> _disableBackup(String version) async {
    final l10n = L10n.of(context);
    final consent = await showOkCancelAlertDialog(
      context: context,
      title: l10n.disableKeyBackup,
      message: l10n.disableKeyBackupDescription,
      okLabel: l10n.delete,
      isDestructive: true,
    );
    if (consent != OkCancelResult.ok || !mounted) return;
    await showFutureLoadingDialog(
      context: context,
      future: () => _client.disableKeyBackup(version),
    );
  }

  Future<void> finishDisablingBackup() => _runAction(() async {
    await showFutureLoadingDialog(
      context: context,
      future: _client.clearInactiveKeyBackupSecret,
    );
  });

  Future<void> synchronizeChatKeys() => _runAction(() async {
    final userId = _client.userID;
    if (!supported || userId == null) return;

    final result = await showFutureLoadingDialog(
      context: context,
      future: () async {
        await _client.updateUserDeviceKeys(additionalUsers: {userId});
        return _client.userDeviceKeys[userId]?.deviceKeys.values
                .where(
                  (device) =>
                      device.userId == userId &&
                      device.deviceId != _client.deviceID &&
                      device.verified &&
                      !device.blocked &&
                      device.curve25519Key != null &&
                      device.encryptToDevice,
                )
                .toList() ??
            <DeviceKeys>[];
      },
    );
    final devices = result.asValue?.value;
    if (devices == null || !mounted) return;

    final l10n = L10n.of(context);
    if (devices.isEmpty) {
      await showOkAlertDialog(
        context: context,
        title: l10n.syncChatKeys,
        message: l10n.noChatKeySyncDevices,
      );
      return;
    }

    final device = await showModalActionPopup<DeviceKeys>(
      context: context,
      title: l10n.syncChatKeys,
      message: l10n.chooseChatKeySyncDevice,
      cancelLabel: l10n.cancel,
      actions: devices.map((device) {
        final id = device.deviceId ?? l10n.unknownDevice;
        final name = device.deviceDisplayName?.trim();
        return AdaptiveModalAction(
          label: name == null || name.isEmpty ? id : '$name ($id)',
          value: device,
        );
      }).toList(),
    );
    if (device == null || !mounted) return;

    final syncResult = await showFutureLoadingDialog(
      context: context,
      title: l10n.synchronizingPleaseWait,
      future: () async {
        try {
          final counts = await ChatKeySync.of(_client).syncWith(device);
          return l10n.chatKeySyncResult(counts.received, counts.sent);
        } on TimeoutException {
          return l10n.chatKeySyncTimedOut;
        } catch (_) {
          return l10n.chatKeySyncFailed;
        }
      },
    );
    final message = syncResult.asValue?.value;
    if (message == null || !mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  });

  Future<void> restoreIdentity() => _runAction(_openBootstrap);

  bool canResetRecoveryKey(BackupStatus current) {
    if (current.version != null) {
      return current.hasBackupSecret && current.connected;
    }
    return current.hasCryptoIdentity
        ? current.connected
        : _recoveryStorageKeyId != null;
  }

  Future<void> resetRecoveryKey() => _runAction(() async {
    final l10n = L10n.of(context);
    final consent = await showOkCancelAlertDialog(
      context: context,
      title: l10n.resetRecoveryKey,
      message: l10n.resetBackupRecoveryKeyDescription,
      okLabel: l10n.resetRecoveryKey,
      isDestructive: true,
    );
    if (consent != OkCancelResult.ok || !mounted) return;
    await _openBootstrap(reset: true);
  });

  Future<void> _openBootstrap({bool reset = false}) async {
    await context.push(
      '/backup?fromBackupSettings=true${reset ? '&reset=true' : ''}',
    );
  }

  @override
  Widget build(BuildContext context) => SettingsBackupView(this);
}
