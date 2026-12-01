// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:matrix/encryption.dart';
import 'package:matrix/matrix.dart';

class BootstrapViewModelState {
  String? recoveryKey;
  bool isLoading = false;
  Object? unlockWithError;
  bool loaded = false;
  Object? loadError;
  bool hasCryptoIdentity = false;
  bool cloudBackupEnabled = false;
  bool hasBackupSecret = false;
  bool connected = false;

  bool get restoresVerificationOnly =>
      hasCryptoIdentity && (!cloudBackupEnabled || !hasBackupSecret);

  bool reset = false;
  KeyVerification? keyVerification;
  List<DeviceKeys>? connectedDevices;
  bool obscureText = true;
  bool waitingForSecrets = false;
  bool noSecretsreceived = false;

  bool newPassphraseEqualsRepeatPassphrase = false;
  bool newPassphraseLongEnough = false;
  bool newPassphraseUpperAndLowerCase = false;
  bool newPassphraseSpecialCharacters = false;
  bool newPassphraseNumbers = false;
  bool passphraseOrRecoveryKeyEntered = false;
  bool recoveryKeyDownloaded = false;
  bool recoveryKeyStoredInSecureStorage = false;
}
