// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart';
import 'package:fluffychat/widgets/app_lock.dart';
import 'package:fluffychat/widgets/future_loading_dialog.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as path;

Future<List<XFile>> selectFiles(
  BuildContext context, {
  String? title,
  FileType type = FileType.any,
  bool allowMultiple = false,
}) async {
  final result = await AppLock.of(context).pauseWhile(
    showFutureLoadingDialog(
      context: context,
      future: () async {
        if (allowMultiple) {
          final result = await FilePicker.pickFiles(
            type: type,
            dialogTitle: title,
          );
          return result.map((file) => file.xFile).toList();
        }
        final result = await FilePicker.pickFile(
          type: type,
          dialogTitle: title,
        );
        return [?result?.xFile];
      },
    ),
  );
  return result.result ?? [];
}

Future<void> deleteAndroidFilePickerCopy(
  XFile source,
  Directory cacheDirectory,
) async {
  final selected = File(source.path);
  if (await FileSystemEntity.type(selected.path, followLinks: false) !=
      FileSystemEntityType.file) {
    return;
  }
  final root = path.join(
    await cacheDirectory.resolveSymbolicLinks(),
    'file_picker',
  );
  final resolved = await selected.resolveSymbolicLinks();
  if (!path.isWithin(root, resolved)) return;
  final segments = path.split(path.relative(resolved, from: root));
  final uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );
  if (segments.length < 2 || !uuid.hasMatch(segments.first)) return;

  final file = File(resolved);
  await file.delete();
  var directory = file.parent;
  while (path.isWithin(root, directory.path) &&
      await directory.list(followLinks: false).isEmpty) {
    await directory.delete();
    directory = directory.parent;
  }
}
