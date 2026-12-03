// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:mime/mime.dart';

XFile clipboardImageToXFile(Uint8List image, {required bool isWindows}) {
  if (isWindows) {
    // On Windows, pasteboard serializes CF_DIB clipboard images as BMP bytes.
    return XFile.fromData(
      image,
      mimeType: 'image/bmp',
      path: 'clipboard.bmp',
      length: image.length,
    );
  }

  final mimeType = lookupMimeType('', headerBytes: image) ?? 'image/png';
  final extension = extensionFromMime(mimeType) ?? 'png';
  final name = 'image_${DateTime.now().millisecondsSinceEpoch}.$extension';
  return XFile.fromData(image, mimeType: mimeType, name: name, path: name);
}
