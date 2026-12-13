// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/utils/matrix_sdk_extensions/key_backup_extension.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart';
import 'package:matrix/matrix.dart';

void main() {
  test(
    'disabling backup deletes older versions exposed by the server',
    () async {
      final client = _BackupClient(['old', 'current']);

      await client.disableKeyBackup('current');

      expect(client.versions, isEmpty);
      expect(client.changes, ['delete:current', 'delete:old', 'clear secret']);
      expect(await client.getActiveKeyBackup(), isNull);
    },
  );

  test('disabling backup keeps the secret until deletion can finish', () async {
    final client = _BackupClient(['old', 'current'])..failDeleting = 'old';

    await expectLater(
      client.disableKeyBackup('current'),
      throwsA(isA<MatrixException>()),
    );
    expect(client.versions, ['old']);
    expect(client.changes, ['delete:current']);

    client.failDeleting = null;
    await client.disableKeyBackup('old');

    expect(client.versions, isEmpty);
    expect(client.changes, ['delete:current', 'delete:old', 'clear secret']);
  });

  test(
    'a stale confirmation cannot delete a different current backup',
    () async {
      final client = _BackupClient(['old', 'current']);

      await expectLater(client.disableKeyBackup('old'), throwsStateError);

      expect(client.versions, ['old', 'current']);
      expect(client.changes, isEmpty);
    },
  );
}

class _BackupClient implements Client {
  final List<String> versions;
  final changes = <String>[];
  String? failDeleting;

  _BackupClient(this.versions);

  @override
  UserId get userID => UserId('@backup:example.org');

  @override
  Future<void>? get accountDataLoading => null;

  @override
  Encryption? get encryption => null;

  @override
  Future<GetRoomKeysVersionCurrentResponse> getRoomKeysVersionCurrent() async {
    if (versions.isEmpty) {
      throw MatrixException.fromJson({'errcode': 'M_NOT_FOUND'});
    }
    return GetRoomKeysVersionCurrentResponse(
      algorithm: BackupAlgorithm.mMegolmBackupV1Curve25519AesSha2,
      authData: const {},
      count: 0,
      etag: '0',
      version: versions.last,
    );
  }

  @override
  Future<void> deleteRoomKeysVersion(String version) async {
    if (version == failDeleting) {
      throw MatrixException.fromJson({'errcode': 'M_FORBIDDEN'});
    }
    expect(versions.remove(version), isTrue);
    changes.add('delete:$version');
  }

  @override
  Future<void> setAccountData(
    UserId userId,
    String type,
    Map<String, Object?> body,
  ) async {
    expect(userId, userID);
    expect(type, EventTypes.MegolmBackup);
    expect(body, isEmpty);
    expect(versions, isEmpty);
    changes.add('clear secret');
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
