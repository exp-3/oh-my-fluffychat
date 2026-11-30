// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:path/path.dart' as path;

Future<void> coordinateLegacyMigration(Future<void> Function() action) async {
  final user = Uri.encodeComponent(
    Platform.environment['USER'] ?? Platform.environment['USERNAME'] ?? '',
  );
  final lock = await File(
    path.join(
      Directory.systemTemp.path,
      'chat.fluffy.legacy-migration.$user.lock',
    ),
  ).open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.blockingExclusive);
    await action();
  } finally {
    await lock.close();
  }
}
