// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:matrix/matrix.dart';

extension KeyBackupExtension on Client {
  Future<GetRoomKeysVersionCurrentResponse?> getActiveKeyBackup() async {
    try {
      return await getRoomKeysVersionCurrent();
    } on MatrixException catch (error) {
      if (error.error == MatrixError.M_NOT_FOUND) return null;
      rethrow;
    }
  }

  Future<void> disableKeyBackup(String confirmedVersion) async {
    var backup = await getActiveKeyBackup();
    if (backup != null && backup.version != confirmedVersion) {
      throw StateError('The active key backup changed.');
    }

    final deletedVersions = <String>{};
    while (backup != null) {
      final version = backup.version;
      if (!deletedVersions.add(version)) {
        throw StateError(
          'The server still reports deleted key backup $version.',
        );
      }
      try {
        await deleteRoomKeysVersion(version);
      } on MatrixException catch (error) {
        if (error.error != MatrixError.M_NOT_FOUND) rethrow;
      }
      backup = await getActiveKeyBackup();
    }
    await clearInactiveKeyBackupSecret();
  }

  Future<void> clearInactiveKeyBackupSecret() async {
    await accountDataLoading;
    if (await getActiveKeyBackup() != null) {
      throw StateError('The active key backup changed.');
    }
    await setAccountData(userID!, EventTypes.MegolmBackup, {});
    if (encryption?.keyManager.enabled != true) return;

    await onSync.stream
        .where(
          (sync) =>
              (sync.accountData?.any(
                    (event) => event.type == EventTypes.MegolmBackup,
                  ) ??
                  false) &&
              encryption?.keyManager.enabled != true,
        )
        .timeout(const Duration(seconds: 15))
        .first;
  }
}
