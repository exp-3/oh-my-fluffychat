// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:fluffychat/utils/file_selector.dart';
import 'package:fluffychat/utils/imported_font_store.dart';
import 'package:fluffychat/utils/system_font_families.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:xml/xml.dart';

void main() {
  late Directory directory;
  late File active;
  late File backup;
  late File staging;
  late ImportedFontStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('omfc-font-test');
    active = File(path.join(directory.path, 'font.ttf'));
    backup = File('${active.path}.bak');
    staging = File('${active.path}.tmp');
    store = ImportedFontStore(active);
  });

  tearDown(() => directory.delete(recursive: true));

  test('failed settings write restores the previous font', () async {
    final original = _font(65);
    await active.writeAsBytes(original);
    await expectLater(
      store.replace(
        previousFamily: importedFontFamily(original),
        replacement: _font(66),
        save: () async => throw StateError('preferences write failed'),
      ),
      throwsStateError,
    );
    expect(await active.readAsBytes(), original);
    expect(await backup.exists(), isFalse);
    expect(await staging.exists(), isFalse);
  });

  test('recovery chooses the file matching the saved selection', () async {
    final original = _font(65);
    final replacement = _font(66);
    await backup.writeAsBytes(original);
    await active.writeAsBytes(replacement);
    await staging.writeAsBytes([1, 2, 3]);

    expect(await store.recover(importedFontFamily(original)), original);
    expect(await active.readAsBytes(), original);
    expect(await backup.exists(), isFalse);
    expect(await staging.exists(), isFalse);

    await active.rename(backup.path);
    await active.writeAsBytes(replacement);
    expect(await store.recover(importedFontFamily(replacement)), replacement);
    expect(await backup.exists(), isFalse);
    expect(await store.recover(importedFontFamily(original)), isNull);
    expect(await active.exists(), isFalse);
  });

  test('replacing and clearing a font leaves only the selected file', () async {
    final original = _font(65);
    final replacement = _font(66);
    await active.writeAsBytes(original);
    await store.replace(
      previousFamily: importedFontFamily(original),
      replacement: replacement,
      save: () async {},
    );
    expect(await active.readAsBytes(), replacement);
    expect(await backup.exists(), isFalse);
    expect(await staging.exists(), isFalse);

    await store.replace(
      previousFamily: importedFontFamily(replacement),
      save: () async {},
    );
    expect(await directory.list().isEmpty, isTrue);
  });

  test('rejects a fake font and tables outside the file', () async {
    await expectLater(
      readImportedFont(XFile.fromData(Uint8List(48), name: 'fake.ttf')),
      throwsFormatException,
    );
    final truncated = _font(65);
    expect(
      () => validateImportedFont(truncated.sublist(0, 64)),
      throwsFormatException,
    );
    ByteData.sublistView(truncated).setUint32(20, truncated.length);
    expect(() => validateImportedFont(truncated), throwsFormatException);
  });

  test('Android picker cleanup removes only the selected copy', () async {
    const selection = '15cd290a-a5fe-4a94-a4c0-7d706f463400';
    const other = '15cd290a-a5fe-4a94-a4c0-7d706f463401';
    final parent = path.join(directory.path, 'file_picker');
    final original = File(path.join(directory.path, 'original.ttf'));
    final picked = File(path.join(parent, selection, 'selected.ttf'));
    final unrelated = File(path.join(parent, other, 'unrelated.ttf'));
    for (final file in [original, picked, unrelated]) {
      await file.parent.create(recursive: true);
      await file.writeAsBytes([1]);
    }

    await deleteAndroidFilePickerCopy(XFile(original.path), directory);
    await deleteAndroidFilePickerCopy(XFile(picked.path), directory);
    expect(await picked.exists(), isFalse);
    expect(await picked.parent.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
    expect(await original.exists(), isTrue);
  });

  test('Android configuration merges families and resolvable aliases', () {
    final families = androidFontFamilies([
      XmlDocument.parse('''
        <familyset>
          <family name="sans-serif"/>
          <family-list name="serif"><family/></family-list>
          <!-- <family name="commented"/> -->
          <alias name="book" to="oem"/>
          <alias name="reading" to="book"/>
          <alias name="orphan" to="missing"/>
          <alias name="cycle-a" to="cycle-b"/>
          <alias name="cycle-b" to="cycle-a"/>
        </familyset>
      '''),
      XmlDocument.parse('''
        <fonts-modification>
          <family name="sans-serif"/>
          <family name="oem" customizationType="new-named-family"/>
        </fonts-modification>
      '''),
    ]);
    expect(families, [
      'book',
      'monospace',
      'oem',
      'reading',
      'sans-serif',
      'serif',
    ]);
    expect(androidFontFamilies([]), ['monospace', 'sans-serif', 'serif']);
  });
}

Uint8List _font(int nameCodePoint) {
  final tables = {
    'head': ByteData(54)..setUint32(12, 0x5f0f3cf5),
    'maxp': ByteData(6)..setUint16(4, 1),
    'hhea': ByteData(36)..setUint16(34, 1),
    'hmtx': ByteData(4),
    'name': ByteData(20)
      ..setUint16(2, 1)
      ..setUint16(4, 18)
      ..setUint16(14, 2)
      ..setUint16(18, nameCodePoint),
    'cmap': ByteData(24)
      ..setUint16(2, 1)
      ..setUint32(8, 12)
      ..setUint16(12, 6)
      ..setUint16(14, 12)
      ..setUint16(20, 1),
    'loca': ByteData(4),
    'glyf': ByteData(0),
  };
  var offset = 12 + 16 * tables.length;
  final header = ByteData(offset)
    ..setUint32(0, 0x00010000)
    ..setUint16(4, tables.length);
  final payload = BytesBuilder(copy: false);
  var record = 12;
  for (final entry in tables.entries) {
    final tag = entry.key.codeUnits;
    for (var i = 0; i < tag.length; i++) {
      header.setUint8(record + i, tag[i]);
    }
    final length = entry.value.lengthInBytes;
    header
      ..setUint32(record + 8, offset)
      ..setUint32(record + 12, length);
    payload.add(entry.value.buffer.asUint8List());
    offset += length;
    record += 16;
  }
  return (BytesBuilder(copy: false)
        ..add(header.buffer.asUint8List())
        ..add(payload.takeBytes()))
      .takeBytes();
}
