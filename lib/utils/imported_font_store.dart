// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

const _importedFontPrefix = '__omfc_imported_font_';
const _maxFontBytes = 64 * 1024 * 1024;
const _invalidFont = FormatException(
  'The font file is invalid or unsupported.',
);

bool isImportedFontFamily(String? family) =>
    family?.startsWith(_importedFontPrefix) ?? false;

String importedFontFamily(Uint8List bytes) =>
    '$_importedFontPrefix${sha256.convert(bytes)}';

Future<Uint8List> readImportedFont(XFile source) async {
  if (!['.ttf', '.otf'].contains(path.extension(source.name).toLowerCase())) {
    throw const FormatException('Select a TrueType or OpenType font file.');
  }
  if (await source.length() > _maxFontBytes) {
    throw const FormatException('Font files must be 64 MB or smaller.');
  }
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in source.openRead()) {
    if (buffer.length + chunk.length > _maxFontBytes) {
      throw const FormatException('Font files must be 64 MB or smaller.');
    }
    buffer.add(chunk);
  }
  final bytes = buffer.takeBytes();
  validateImportedFont(bytes);
  return bytes;
}

void validateImportedFont(Uint8List bytes) {
  if (bytes.length < 12 || bytes.length > _maxFontBytes) throw _invalidFont;
  final font = ByteData.sublistView(bytes);
  final format = font.getUint32(0);
  final trueType = format == 0x00010000 || format == 0x74727565;
  if (!trueType && format != 0x4f54544f) throw _invalidFont;

  final directoryEnd = 12 + 16 * font.getUint16(4);
  if (directoryEnd > bytes.length) throw _invalidFont;
  final tables = <String, ByteData>{};
  for (var entry = 12; entry < directoryEnd; entry += 16) {
    final tag = String.fromCharCodes(bytes, entry, entry + 4);
    final start = font.getUint32(entry + 8);
    final length = font.getUint32(entry + 12);
    if (start < directoryEnd ||
        start > bytes.length ||
        length > bytes.length - start ||
        tables.containsKey(tag)) {
      throw _invalidFont;
    }
    tables[tag] = ByteData.sublistView(bytes, start, start + length);
  }

  final head = tables['head'];
  final maxp = tables['maxp'];
  final hhea = tables['hhea'];
  final hmtx = tables['hmtx'];
  final name = tables['name'];
  final cmap = tables['cmap'];
  if (head == null ||
      head.lengthInBytes < 54 ||
      head.getUint32(12) != 0x5f0f3cf5 ||
      maxp == null ||
      maxp.lengthInBytes < 6 ||
      hhea == null ||
      hhea.lengthInBytes < 36 ||
      hmtx == null ||
      name == null ||
      name.lengthInBytes < 6 ||
      cmap == null ||
      cmap.lengthInBytes < 4) {
    throw _invalidFont;
  }

  final glyphCount = maxp.getUint16(4);
  final metrics = hhea.getUint16(34);
  if (glyphCount == 0 ||
      metrics == 0 ||
      metrics > glyphCount ||
      hmtx.lengthInBytes < 4 * metrics + 2 * (glyphCount - metrics)) {
    throw _invalidFont;
  }

  _validateNameTable(name);
  _validateCharacterMap(cmap);
  if (trueType) {
    _validateGlyphOffsets(tables, glyphCount, head.getInt16(50));
    return;
  }
  final cff = tables['CFF '];
  final cff2 = tables['CFF2'];
  if ((cff == null || cff.lengthInBytes < 4 || cff.getUint8(0) != 1) &&
      (cff2 == null || cff2.lengthInBytes < 5 || cff2.getUint8(0) != 2)) {
    throw _invalidFont;
  }
}

void _validateNameTable(ByteData name) {
  final nameCount = name.getUint16(2);
  final nameDataOffset = name.getUint16(4);
  if (nameCount == 0 ||
      nameDataOffset < 6 + 12 * nameCount ||
      nameDataOffset > name.lengthInBytes) {
    throw _invalidFont;
  }
  for (var i = 0; i < nameCount; i++) {
    final entry = 6 + 12 * i;
    final length = name.getUint16(entry + 8);
    final offset = nameDataOffset + name.getUint16(entry + 10);
    if (offset + length > name.lengthInBytes) throw _invalidFont;
  }
}

void _validateCharacterMap(ByteData cmap) {
  final cmapCount = cmap.getUint16(2);
  final cmapEnd = 4 + 8 * cmapCount;
  if (cmapCount == 0 || cmapEnd > cmap.lengthInBytes) throw _invalidFont;
  var hasCharacterMap = false;
  for (var i = 0; i < cmapCount; i++) {
    final start = cmap.getUint32(8 + 8 * i);
    if (start < cmapEnd || start > cmap.lengthInBytes - 4) throw _invalidFont;
    final kind = cmap.getUint16(start);
    final minimumLength = switch (kind) {
      0 => 262,
      2 => 526,
      4 || 12 || 13 => 16,
      6 || 14 => 10,
      8 => 8208,
      10 => 20,
      _ => null,
    };
    if (minimumLength == null) continue;
    final lengthOffset = kind < 8 || kind == 14 ? 2 : 4;
    final lengthSize = kind < 8 ? 2 : 4;
    final headerSize = lengthOffset + lengthSize;
    if (start > cmap.lengthInBytes - headerSize) throw _invalidFont;
    final length = lengthSize == 4
        ? cmap.getUint32(start + lengthOffset)
        : cmap.getUint16(start + lengthOffset);
    if (length < minimumLength || length > cmap.lengthInBytes - start) {
      throw _invalidFont;
    }
    if (kind != 14) hasCharacterMap = true;
  }
  if (!hasCharacterMap) throw _invalidFont;
}

void _validateGlyphOffsets(
  Map<String, ByteData> tables,
  int glyphCount,
  int locationFormat,
) {
  final glyf = tables['glyf'];
  final loca = tables['loca'];
  final locationSize = locationFormat == 0 ? 2 : 4;
  if (glyf == null ||
      loca == null ||
      (locationFormat != 0 && locationFormat != 1) ||
      loca.lengthInBytes < (glyphCount + 1) * locationSize) {
    throw _invalidFont;
  }
  var previous = 0;
  for (var i = 0; i <= glyphCount; i++) {
    final offset = locationFormat == 0
        ? 2 * loca.getUint16(i * locationSize)
        : loca.getUint32(i * locationSize);
    if (offset < previous || offset > glyf.lengthInBytes) throw _invalidFont;
    previous = offset;
  }
}

class ImportedFontStore {
  final File file;

  const ImportedFontStore(this.file);

  static Future<ImportedFontStore> open() async {
    final directory = await getApplicationSupportDirectory();
    return ImportedFontStore(
      File(path.join(directory.path, 'omfc_imported_font.ttf')),
    );
  }

  File get _backup => File('${file.path}.bak');
  File get _staging => File('${file.path}.tmp');

  Future<Uint8List?> recover(String? family) async {
    await _deleteIfPresent(_staging);
    if (isImportedFontFamily(family)) {
      final active = await _matchingBytes(file, family);
      if (active != null) {
        await _deleteIfPresent(_backup);
        return active;
      }
      final backup = await _matchingBytes(_backup, family);
      if (backup != null) {
        await _deleteIfPresent(file);
        await _backup.rename(file.path);
        return backup;
      }
    }
    await _deleteIfPresent(file);
    await _deleteIfPresent(_backup);
    return null;
  }

  Future<void> replace({
    required String? previousFamily,
    Uint8List? replacement,
    required Future<void> Function() save,
  }) async {
    await recover(previousFamily);
    try {
      if (replacement != null) {
        await _staging.parent.create(recursive: true);
        await _staging.writeAsBytes(replacement, flush: true);
      }
      if (await file.exists()) await file.rename(_backup.path);
      if (replacement != null) await _staging.rename(file.path);
      await save();
    } catch (_) {
      await recover(previousFamily);
      rethrow;
    }
    // The saved family identifies which file to keep if cleanup is interrupted.
    await _deleteIfPresent(_backup);
  }

  Future<Uint8List?> _matchingBytes(File source, String? family) async {
    if (!await source.exists() || await source.length() > _maxFontBytes) {
      return null;
    }
    final bytes = await source.readAsBytes();
    if (importedFontFamily(bytes) != family) return null;
    try {
      validateImportedFont(bytes);
      return bytes;
    } on FormatException {
      return null;
    }
  }

  Future<void> _deleteIfPresent(File target) async {
    if (await target.exists()) await target.delete();
  }
}
