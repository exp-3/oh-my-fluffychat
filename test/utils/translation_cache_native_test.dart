// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-License-Identifier: AGPL-3.0-or-later
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fluffychat/utils/translation/translation_cache.dart';
import 'package:fluffychat/utils/translation/translation_cache_backend_interface.dart';
import 'package:fluffychat/utils/translation/translation_cache_backend_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'translation_cache_test.dart'
    show MemorySecrets, key, legacyEnvelope, masterKeyName;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late String dbPath, databaseKey;
  late MemorySecrets secrets;
  late NativeTranslationCacheBackend backend, legacyBackend;
  late TranslationCache cache;
  late Uint8List master;
  final factory = createDatabaseFactoryFfi();
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'translation-cache-test-',
    );
    dbPath = '${directory.path}/cache.db';
    secrets = MemorySecrets();
    master = Uint8List.fromList(List.generate(32, (i) => i));
    secrets.values[masterKeyName] = base64UrlEncode(master);
    databaseKey = sha256.convert(master + utf8.encode('database')).toString();
    backend = NativeTranslationCacheBackend(
      databasePath: dbPath,
      factory: factory,
    );
    legacyBackend = NativeTranslationCacheBackend(
      databasePath: '$dbPath.legacy',
      factory: factory,
      legacy: true,
    );
    cache = TranslationCache(
      secrets,
      backend,
      legacyBackend,
      () async => 'shared-main-database-password',
    );
  });
  tearDown(() async {
    await backend.close();
    await legacyBackend.close();
    await directory.delete(recursive: true);
  });

  Future<void> seedV2(List<CacheRow> rows, {bool encrypt = true}) async {
    final db = await factory.openDatabase(
      '$dbPath.legacy',
      options: OpenDatabaseOptions(
        version: 2,
        onCreate: (db, _) => db.execute(
          '''CREATE TABLE translations (
cache_key TEXT PRIMARY KEY, room_id TEXT NOT NULL, event_id TEXT NOT NULL,
nonce TEXT NOT NULL, ciphertext TEXT NOT NULL, source_binding TEXT NOT NULL, aad TEXT NOT NULL)''',
        ),
      ),
    );
    for (final row in rows) {
      await db.insert('translations', row);
    }
    await db.close();
    if (encrypt) {
      await SQfLiteEncryptionHelper(
        factory: factory,
        path: '$dbPath.legacy',
        cipher: databaseKey,
      ).ensureDatabaseFileEncrypted();
    }
  }

  test('bulk lookups preserve request order and misses', () async {
    final first = key();
    final second = key(event: 'second', source: 'second');
    await cache.writeAll({first: 'one', second: 'two'});
    final results = await cache.lookupAll([
      second,
      key(event: 'missing', source: 'not cached'),
      first,
      key(event: 'alias'),
    ]);
    expect(results.map((result) => result.translation), [
      'two',
      null,
      'one',
      'one',
    ]);
    expect(
      await backend.transaction((tx) => tx.count(CacheStore.messageMetadata)),
      4,
    );
  });

  test('native missing-store probes never create a file', () async {
    expect(await cache.read(key()), isNull);
    await cache.invalidateEventIfExists('!room:test', r'$event');
    expect(await File(dbPath).exists(), isFalse);
    expect(secrets.readCalls, 0);
  });

  test('native v5 migration copies a shared translation into v6', () async {
    final item = key();
    await cache.write(item, 'existing translation');
    final snapshot = await backend.transaction(
      (tx) async => (
        content: (await tx.query(CacheStore.sharedContents)).single,
        reference: (await tx.query(CacheStore.messageMetadata)).single,
      ),
    );
    await backend.deleteIfExists();
    final previousPath = '$dbPath.v5';
    final previous = NativeTranslationCacheBackend(
      databasePath: previousPath,
      factory: factory,
      previous: true,
    );
    addTearDown(previous.close);
    const password = 'shared-main-database-password';
    final encryption = SQfLiteEncryptionHelper(
      factory: factory,
      path: previousPath,
      cipher: password,
    );
    final db = await factory.openDatabase(
      previousPath,
      options: OpenDatabaseOptions(
        version: 5,
        onConfigure: encryption.applyPragmaKey,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE metadata (cache_key TEXT PRIMARY KEY, value TEXT)',
          );
          await db.execute(
            'CREATE TABLE shared_contents (cache_key TEXT PRIMARY KEY, '
            'target_language TEXT, nonce TEXT, ciphertext TEXT)',
          );
          await db.execute(
            'CREATE TABLE message_refs (cache_key TEXT PRIMARY KEY, '
            'room_id TEXT, user_id TEXT, event_id TEXT, original_event_id TEXT, '
            'source_language TEXT, target_language TEXT, message_type TEXT, '
            'content_key TEXT)',
          );
        },
      ),
    );
    await db.insert('metadata', {'cache_key': 'format', 'value': '5'});
    await db.insert('shared_contents', snapshot.content..remove('_cursor'));
    await db.insert('message_refs', {
      for (final field in [
        'room_id',
        'event_id',
        'original_event_id',
        'source_language',
        'target_language',
        'message_type',
        'content_key',
      ])
        field: snapshot.reference[field],
      'cache_key': 'v5-reference',
      'user_id': item.userId,
    });
    await db.close();
    final migrated = TranslationCache(
      secrets,
      backend,
      legacyBackend,
      () async => password,
      previous,
    );
    expect(await migrated.needsUpgrade(), isTrue);
    await migrated.upgrade(
      (_, _, _) async => TranslationLocalSource.valid(item.source),
    );
    expect(await migrated.read(key(user: '@bob:test')), 'existing translation');
    expect(await previous.exists(), isFalse);
  });

  for (final encrypted in [false, true]) {
    test(
      'native startup upgrade preserves v2 translation (encrypted: $encrypted)',
      () async {
        await seedV2([legacyEnvelope(master)], encrypt: encrypted);
        expect(await legacyBackend.openExisting(databaseKey), isTrue);
        expect(
          await legacyBackend.transaction(
            (tx) async => tx.hasStore(CacheStore.sharedContents),
          ),
          isFalse,
        );
        expect(await cache.needsUpgrade(), isTrue);
        if (!encrypted) {
          expect(
            (await File('$dbPath.legacy').readAsBytes()).take(16),
            utf8.encode('SQLite format 3\u0000'),
          );
        }
        await cache.upgrade(
          (_, _, _) async =>
              const TranslationLocalSource.valid('private source'),
          userIds: ['@alice:test'],
        );
        expect(await cache.needsUpgrade(), isFalse);
        expect(await cache.read(key()), 'legacy');
        expect(await File('$dbPath.legacy').exists(), isFalse);
        expect(await legacyBackend.exists(), isFalse);
        expect(
          await backend.transaction(
            (tx) => tx.count(CacheStore.sharedContents),
          ),
          1,
        );
        expect(
          await backend.transaction(
            (tx) async => tx.hasStore(CacheStore.translations),
          ),
          isFalse,
        );
      },
    );
  }

  test('native migration deletes the old file without originals', () async {
    await seedV2([legacyEnvelope(master)]);
    await cache.upgrade(
      (_, _, _) async => TranslationLocalSource.unavailable,
      userIds: ['@alice:test'],
    );
    expect(await File('$dbPath.legacy').exists(), isFalse);
    expect(await legacyBackend.exists(), isFalse);
    expect(await cache.needsUpgrade(), isFalse);
    expect(await cache.read(key()), isNull);
  });

  test(
    'native transaction rollback and revision protect deleted message',
    () async {
      await cache.write(key(), 'old');
      final ticket = (await cache.lookup(key())).ticket!;
      await cache.invalidateEventIfExists('!room:test', r'$event');
      await expectLater(
        cache.write(key(), 'late', ticket: ticket),
        throwsStateError,
      );
      expect(
        await backend.transaction((tx) => tx.count(CacheStore.sharedContents)),
        0,
      );
    },
  );
}
