// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:file_picker/file_picker.dart';
import 'package:fluffychat/utils/error_reporter.dart';
import 'package:fluffychat/utils/localized_exception_extension.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/key_backup_extension.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/encryption.dart';
import 'package:matrix/matrix.dart';

import 'bootstrap_state.dart';

class BootstrapViewModel extends ValueNotifier<BootstrapViewModelState> {
  final Client client;
  final bool reset;
  bool _disposed = false;

  final TextEditingController enterPassphraseOrRecovController =
      TextEditingController();
  final TextEditingController newPassphraseController = TextEditingController();
  final TextEditingController repeatPassphraseController =
      TextEditingController();
  final ScrollController devicesScrollController = ScrollController();

  BootstrapViewModel({required this.client, required this.reset})
    : super(BootstrapViewModelState()..reset = reset) {
    newPassphraseController.addListener(_checkCanCreatePassphrase);
    repeatPassphraseController.addListener(_checkCanCreatePassphrase);
    enterPassphraseOrRecovController.addListener(
      _passphraseOrRecoveryKeyEntered,
    );
    initialize();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelKeyVerification();
    enterPassphraseOrRecovController.dispose();
    newPassphraseController.dispose();
    repeatPassphraseController.dispose();
    devicesScrollController.dispose();
    super.dispose();
  }

  void _checkCanCreatePassphrase([_]) {
    final passphrase = newPassphraseController.text;
    value.newPassphraseEqualsRepeatPassphrase =
        passphrase.isNotEmpty && passphrase == repeatPassphraseController.text;
    value.newPassphraseLongEnough = passphrase.length >= 12;
    value.newPassphraseUpperAndLowerCase =
        passphrase.contains(RegExp(r'[A-Z]')) &&
        passphrase.contains(RegExp(r'[a-z]'));
    value.newPassphraseSpecialCharacters = passphrase.contains(
      RegExp(r'[!@#$%^&*(),.?":{}|<>]'),
    );
    value.newPassphraseNumbers = passphrase.contains(RegExp(r'\d'));
    notifyListeners();
  }

  Future<void> retryKeyVerification() async {
    value.noSecretsreceived = false;
    await _startKeyVerification();
    if (!_disposed) notifyListeners();
  }

  Future<void> _startKeyVerification() async {
    final verification = await client.userDeviceKeys[client.userID!]!
        .startVerification();
    if (_disposed) {
      await verification.cancel();
      return;
    }
    value.keyVerification = verification;
    verification.onUpdate = _onKeyVerificationUpdate;
  }

  Future<void> _refreshCryptoIdentity({bool checkServer = false}) async {
    final state = await client.getCryptoIdentityState();
    if (checkServer) {
      value.cloudBackupEnabled =
          state.keyBackupEnabled && await client.getActiveKeyBackup() != null;
    }
    value.hasCryptoIdentity = state.crossSigningEnabled;
    value.hasBackupSecret = state.keyBackupEnabled;
    value.connected = value.restoresVerificationOnly
        ? await client.encryption?.crossSigning.isCached() == true
        : state.connected;
  }

  Future<void> initialize() async {
    if (value.loadError != null) {
      value.loadError = null;
      notifyListeners();
    }
    try {
      await _refreshCryptoIdentity(checkServer: true);
      if (_disposed) return;
      if (value.hasCryptoIdentity && !value.connected && !reset) {
        await _prepareRestore();
      }
      value.loaded = true;
    } catch (e) {
      value.loadError = e;
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> _prepareRestore() async {
    await client.updateUserDeviceKeys();
    if (_disposed) return;

    final devices = value.connectedDevices =
        client.userDeviceKeys[client.userID!]?.deviceKeys.values
            .where(
              (device) =>
                  device.hasValidSignatureChain(verifiedByTheirMasterKey: true),
            )
            .toList() ??
        [];
    if (devices.isNotEmpty) {
      await _startKeyVerification();
      if (_disposed) return;
    }
    if (!supportsSecureStorage) return;
    try {
      final storage = await getAppSecureStorage();
      final keyFromSecureStorage = await storage.read(key: _secureStorageKey);
      if (!_disposed && keyFromSecureStorage != null) {
        enterPassphraseOrRecovController.text = keyFromSecureStorage;
      }
    } catch (e, s) {
      Logs().e('Unable to read key from secure storage', e, s);
    }
  }

  void _passphraseOrRecoveryKeyEntered() {
    final passphraseOrRecoveryKeyEntered =
        enterPassphraseOrRecovController.text.isNotEmpty;
    if (value.passphraseOrRecoveryKeyEntered !=
        passphraseOrRecoveryKeyEntered) {
      value.passphraseOrRecoveryKeyEntered = passphraseOrRecoveryKeyEntered;
      notifyListeners();
    }
  }

  Future<void> _onKeyVerificationUpdate() async {
    if (_disposed) return;
    if (value.keyVerification?.state == KeyVerificationState.done) {
      value.waitingForSecrets = true;
      value.noSecretsreceived = false;
      notifyListeners();
      try {
        await _refreshCryptoIdentity();
        for (var tries = 0; !value.connected && tries < 10; tries++) {
          if (_disposed) return;
          await Future.delayed(const Duration(seconds: 1));
          if (_disposed) return;
          await _refreshCryptoIdentity();
        }
      } catch (e, s) {
        Logs().w('Unable to check for verification keys', e, s);
      }
      value.waitingForSecrets = false;
      value.noSecretsreceived = !value.connected;
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> setOrSkipPassphrase(
    String? passphrase,
    BuildContext context,
  ) async {
    if (value.isLoading) return;
    value.isLoading = true;
    notifyListeners();
    try {
      await _refreshCryptoIdentity(checkServer: true);
      final reloadBackup = value.cloudBackupEnabled && value.connected;
      if (reloadBackup) {
        Logs().i('Download the key backup...');
        await client.encryption!.keyManager.loadAllKeys();
      }

      Logs().i('Init crypto identity...');
      value.recoveryKey = await client.initCryptoIdentity(
        passphrase: passphrase,
        setupOnlineKeyBackup:
            value.cloudBackupEnabled ||
            (!value.reset && !value.hasCryptoIdentity),
      );

      if (reloadBackup) {
        Logs().i('Mark all megolm sessions as needing upload...');
        await client.database.markInboundGroupSessionsAsNeedingUpload();
      }
    } catch (e, s) {
      if (!context.mounted) return;
      ErrorReporter(
        context,
        'Unable to init crypto identity',
      ).onErrorCallback(e, s);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.toLocalizedString(context))));
      value.isLoading = false;
    }
    if (!_disposed) notifyListeners();
  }

  void _cancelKeyVerification() {
    final keyVerification = value.keyVerification;
    if (keyVerification != null &&
        keyVerification.state != KeyVerificationState.done &&
        keyVerification.state != KeyVerificationState.error) {
      keyVerification.cancel();
    }
  }

  bool get supportsSecureStorage =>
      (PlatformInfos.isMobile || PlatformInfos.isDesktop) &&
      PlatformInfos.canUseSecureStorage;

  Future<void> unlock(BuildContext context) async {
    if (value.isLoading) return;
    final key = enterPassphraseOrRecovController.text.trim();
    if (key.isEmpty) return;

    _cancelKeyVerification();

    value.unlockWithError = null;
    value.isLoading = true;
    notifyListeners();
    try {
      if (value.restoresVerificationOnly) {
        await _restoreVerification(key);
      } else {
        await client.restoreCryptoIdentity(key);
      }
      await _refreshCryptoIdentity();
      value.isLoading = false;
      if (!_disposed) notifyListeners();
      return;
    } catch (e, s) {
      if (e is! InvalidPassphraseException) {
        const errorMessage = 'Unexpected error on unlock passphrase';
        if (context.mounted) {
          ErrorReporter(context, errorMessage).onErrorCallback(e, s);
        } else {
          Logs().wtf(errorMessage, e, s);
        }
      }
      value.isLoading = false;
      value.unlockWithError = e;
      if (!_disposed) notifyListeners();
      if (supportsSecureStorage) {
        final storage = await getAppSecureStorage();
        await storage.delete(key: _secureStorageKey);
      }
      return;
    }
  }

  Future<void> _restoreVerification(String credential) async {
    final encryption = client.encryption!;
    final storage = encryption.ssss.open(EventTypes.CrossSigningMasterKey);
    await storage.unlock(keyOrPassphrase: credential, postUnlock: false);
    await storage.maybeCacheAll();
    if (!encryption.crossSigning.isSelfSigned) {
      await encryption.crossSigning.selfSign(openSsss: storage);
    }
    if (!await encryption.crossSigning.isCached()) {
      throw StateError('Unable to restore cross-signing keys.');
    }
  }

  void requestMissingRoomKeys() {
    for (final room in client.rooms) {
      final lastEvent = room.lastEvent;
      if (lastEvent == null ||
          lastEvent.messageType != MessageTypes.BadEncrypted ||
          lastEvent.content['can_request_session'] != true) {
        continue;
      }
      final sessionId = lastEvent.content.tryGet<String>('session_id');
      final senderKey = lastEvent.content.tryGet<String>('sender_key');
      if (sessionId != null && senderKey != null) {
        client.encryption?.keyManager.maybeAutoRequest(
          room,
          sessionId,
          senderKey,
        );
      }
    }
  }

  void toggleObscureText() {
    value.obscureText = !value.obscureText;
    notifyListeners();
  }

  void startResetAccount() {
    value.reset = true;
    notifyListeners();
  }

  String get _secureStorageKey => 'ssss_recovery_key_${client.userID}';

  Future<void> openRecoveryKeyFile(BuildContext context) async {
    final result = await FilePicker.pickFile(
      allowedExtensions: ['txt'],
      type: FileType.custom,
    );
    final file = result?.xFile;
    if (file == null) return;
    try {
      final key = await file.readAsString();
      enterPassphraseOrRecovController.text = key;
    } catch (e, s) {
      Logs().d('Unable to read recovery key file', e, s);
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.toLocalizedString(context))));
      }
    }
    if (context.mounted) await unlock(context);
  }

  Future<void> toggleRecoveryKeyDownloaded(
    bool? downloaded,
    BuildContext context,
  ) async {
    final path = await FilePicker.saveFile(
      fileName:
          'FluffyChat-Recovery-Key-${DateTime.now().toIso8601String()}.txt',
      bytes: Uint8List.fromList(value.recoveryKey!.codeUnits),
    );
    if (path == null) return;
    value.recoveryKeyDownloaded = downloaded == true;
    notifyListeners();
  }

  Future<void> toggleRecoveryKeyStoredInSecureStorage(bool? stored) async {
    final storage = await getAppSecureStorage();
    if (stored == true) {
      await storage.write(key: _secureStorageKey, value: value.recoveryKey);
    } else {
      await storage.delete(key: _secureStorageKey);
    }
    value.recoveryKeyStoredInSecureStorage = stored == true;
    notifyListeners();
  }
}
