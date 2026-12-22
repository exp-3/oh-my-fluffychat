// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-License-Identifier: AGPL-3.0-or-later
@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:fluffychat/utils/translation/translation_cache.dart';
import 'package:fluffychat/utils/translation/translation_cache_backend_interface.dart';
import 'package:fluffychat/utils/translation/translation_cache_backend_web.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

import 'translation_cache_test.dart'
    show MemorySecrets, key, legacyEnvelope, masterKeyName;

@JS('window.indexedDB')
external web.IDBFactory get factory;

void main() {
  late WebTranslationCacheBackend backend, legacyBackend;
  late TranslationCache cache;
  late MemorySecrets secrets;
  setUp(() async {
    backend = WebTranslationCacheBackend();
    legacyBackend = WebTranslationCacheBackend(legacy: true);
    await legacyBackend.deleteIfExists();
    await backend.deleteIfExists();
    secrets = MemorySecrets();
    cache = TranslationCache(secrets, backend, legacyBackend);
  });
  tearDown(() async {
    await backend.deleteIfExists();
    await backend.dispose();
    await legacyBackend.deleteIfExists();
    await legacyBackend.dispose();
  });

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

  test(
    'Web absent probes abort creation and leave secure storage untouched',
    () async {
      expect(await cache.read(key()), isNull);
      await cache.invalidateEventIfExists('!room:test', r'$event');
      expect(secrets.readCalls, 0);
      expect(secrets.values, isEmpty);
      expect(await backend.exists(), isFalse);
    },
  );

  test('Web v5 migration copies a shared translation into v6', () async {
    final previous = WebTranslationCacheBackend(previous: true);
    addTearDown(() async {
      await previous.deleteIfExists();
      await previous.dispose();
    });
    await previous.deleteIfExists();
    final item = key();
    await cache.write(item, 'existing translation');
    final snapshot = await backend.transaction(
      (tx) async => (
        content: (await tx.query(CacheStore.sharedContents)).single,
        reference: (await tx.query(CacheStore.messageMetadata)).single,
      ),
    );
    await backend.deleteIfExists();
    final request = factory.open('fluffychat_translation_cache_v5', 5);
    request.onupgradeneeded = ((web.IDBVersionChangeEvent _) {
      final db = request.result as web.IDBDatabase;
      final params = web.IDBObjectStoreParameters(keyPath: 'cache_key'.toJS);
      db
          .createObjectStore('metadata', params)
          .put({'cache_key': 'format', 'value': '5'}.jsify());
      db
          .createObjectStore('shared_contents', params)
          .put((snapshot.content..remove('_cursor')).jsify());
      db
          .createObjectStore('message_refs', params)
          .put(
            {
              ...snapshot.reference,
              'cache_key': 'v5-reference',
              'user_id': item.userId,
            }.jsify(),
          );
    }).toJS;
    (await _opened(request)).close();
    final migrated = TranslationCache(
      secrets,
      backend,
      legacyBackend,
      null,
      previous,
    );
    expect(await migrated.needsUpgrade(), isTrue);
    await migrated.upgrade(
      (_, _, _) async => TranslationLocalSource.valid(item.source),
    );
    expect(await migrated.read(key(user: '@bob:test')), 'existing translation');
    expect(await previous.exists(), isFalse);
  });

  test(
    'Web startup upgrade converts v2 and deletes its legacy database',
    () async {
      final master = Uint8List.fromList(List.generate(32, (i) => i));
      secrets.values[masterKeyName] = base64UrlEncode(master);
      final row = legacyEnvelope(master);
      final request = factory.open('fluffychat_translation_cache', 2);
      request.onupgradeneeded = ((web.IDBVersionChangeEvent _) {
        final db = request.result as web.IDBDatabase;
        final store = db.createObjectStore(
          'translations',
          web.IDBObjectStoreParameters(keyPath: 'cache_key'.toJS),
        );
        store.createIndex('room_id', 'room_id'.toJS);
        store.createIndex('event_id', ['room_id'.toJS, 'event_id'.toJS].toJS);
        store.put(row.jsify());
      }).toJS;
      final db = await _opened(request);
      db.close();
      expect(await legacyBackend.openExisting('unused'), isTrue);
      expect(
        await legacyBackend.transaction(
          (tx) async => tx.hasStore(CacheStore.sharedContents),
        ),
        isFalse,
      );
      expect(await cache.needsUpgrade(), isTrue);
      await cache.upgrade(
        (_, _, _) async => const TranslationLocalSource.valid('private source'),
        userIds: ['@alice:test'],
      );
      expect(await cache.needsUpgrade(), isFalse);
      expect(await cache.read(key()), 'legacy');
      expect(await legacyBackend.exists(), isFalse);
      expect(
        await backend.transaction((tx) => tx.count(CacheStore.translations)),
        0,
      );
      expect(
        await backend.transaction((tx) => tx.count(CacheStore.sharedContents)),
        1,
      );
    },
  );

  test(
    'Web cross-context notification and disk tombstones reject late writes',
    () async {
      await cache.write(key(), 'old');
      final secondBackend = WebTranslationCacheBackend();
      final second = TranslationCache(secrets, secondBackend);
      final ticket = (await second.lookup(key())).ticket!;
      final changed = secondBackend.externalChanges.first;
      await cache.invalidateEventIfExists('!room:test', r'$event');
      await changed.timeout(const Duration(seconds: 5));
      await expectLater(
        second.write(key(), 'late', ticket: ticket),
        throwsStateError,
      );
      expect(await second.read(key()), isNull);
      await secondBackend.dispose();
    },
  );
}

Future<web.IDBDatabase> _opened(web.IDBOpenDBRequest request) {
  final result = Completer<web.IDBDatabase>();
  request.onsuccess = ((web.Event _) {
    result.complete(request.result as web.IDBDatabase);
  }).toJS;
  request.onerror = ((web.Event _) {
    result.completeError(StateError('fixture open failed'));
  }).toJS;
  return result.future;
}
