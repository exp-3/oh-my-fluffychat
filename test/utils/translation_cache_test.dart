// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fluffychat/utils/translation/translation_cache.dart';
import 'package:fluffychat/utils/translation/translation_cache_backend_interface.dart';
import 'package:fluffychat/utils/translation/translation_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'translation_test_backend.dart';

const masterKeyName = 'chat.fluffy.translation.cache_master_key';
TranslationCacheKey key({
  String user = '@alice:test',
  String room = '!room:test',
  String event = r'$event',
  String source = 'private source',
  String target = 'en',
  String sourceLanguage = 'auto',
  String type = 'm.text',
  String model = 'first-model',
  String? originalId,
}) => TranslationCacheKey(
  userId: user,
  roomId: room,
  eventId: event,
  source: source,
  sourceLanguage: sourceLanguage,
  targetLanguage: target,
  messageType: type,
  model: model,
  originalEventId: originalId,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MemorySecrets secrets;
  late MemoryTranslationBackend backend, legacyBackend;
  late TranslationCache cache;
  setUp(() {
    secrets = MemorySecrets();
    backend = MemoryTranslationBackend();
    legacyBackend = MemoryTranslationBackend();
    cache = TranslationCache(secrets, backend, legacyBackend);
  });

  test(
    'never-used cache creates no database, key, or secure-storage reads',
    () async {
      expect(
        (await cache.lookup(key())).status,
        TranslationCacheLookupStatus.miss,
      );
      await cache.invalidateEventIfExists('!room:test', r'$event');
      await cache.invalidateRoomIfExists('!room:test');
      final result = await cache.cleanInvalid(
        (_, _, _) async => throw StateError('must not resolve source'),
      );
      final exported = await cache.exportPage(
        (_, _, _) async => throw StateError('must not resolve source'),
      );
      expect(result.cacheExisted, isFalse);
      expect(exported.entries, isEmpty);
      expect(exported.nextCursor, isNull);
      expect(backend.createCalls, 0);
      expect(backend.openExistingCalls, 0);
      expect(secrets.readCalls, 0);
      expect(secrets.values, isEmpty);
    },
  );

  test('export pages skip invalid rows without writes', () async {
    final sentAt = DateTime.utc(2026, 1, 1);
    for (final event in [r'$a', r'$b', r'$c', r'$d']) {
      await cache.write(key(event: event), 'translated');
    }
    final persisted = jsonEncode(
      backend.rows.map((store, rows) => MapEntry(store.name, rows)),
    );
    Future<TranslationLocalSource> resolve(
      String user,
      String room,
      String event,
    ) async => switch (event) {
      r'$a' => const TranslationLocalSource.valid('private source'),
      r'$b' => TranslationLocalSource.obsolete,
      r'$c' => TranslationLocalSource.valid(
        'changed source',
        messageTimestamp: sentAt,
      ),
      _ => TranslationLocalSource.valid(
        'private source',
        messageTimestamp: sentAt,
        userId: '@alice:test',
      ),
    };
    Object? cursor;
    final entries = <TranslationCacheExportEntry>[];
    var pages = 0;
    do {
      final page = await cache.exportPage(resolve, after: cursor, pageSize: 1);
      entries.addAll(page.entries);
      cursor = page.nextCursor;
      pages++;
    } while (cursor != null);
    expect(pages, 5);
    expect(entries, hasLength(1));
    final entry = entries.single;
    expect(entry.reference.eventId, r'$d');
    expect(entry.reference.referenceKey, key(event: r'$d').referenceKey);
    expect(entry.reference.userId, '@alice:test');
    expect(entry.reference.roomId, '!room:test');
    expect(entry.key.source, 'private source');
    expect(entry.translation, 'translated');
    expect(entry.messageTimestamp, sentAt);
    expect(entry.writtenAt, isNotNull);
    expect(
      jsonEncode(backend.rows.map((store, rows) => MapEntry(store.name, rows))),
      persisted,
    );
  });

  test('a persisted preview survives clearing translations', () async {
    final item = key();
    final previewKey = (
      roomId: item.roomId,
      eventId: item.eventId,
      variant: 'original',
    );
    const preview = (signature: 'layout', cutoff: 120, foldedLines: 4);
    await cache.write(item, 'translation');
    cache.rememberMessagePreview(previewKey, preview);
    await Future<void>.delayed(Duration.zero);
    await cache.clearTranslations();

    final restarted = TranslationCache(secrets, backend);
    await restarted.warmMessagePreviews();
    expect(restarted.messagePreview(previewKey), preview);
    expect(backend.records, isEmpty);
    expect(backend.rows[CacheStore.messageMetadata], hasLength(1));
    await restarted.invalidateEventIfExists(item.roomId, item.eventId);
    expect(restarted.messagePreview(previewKey), isNull);
    expect(backend.rows[CacheStore.messageMetadata], isEmpty);
  });

  test(
    'v5 migration resumes after a committed page and merges accounts',
    () async {
      final previous = MemoryTranslationBackend();
      final item = key();
      await cache.write(item, 'kept translation');
      final row = backend.rows[CacheStore.messageMetadata]!.values.single;
      previous.present = true;
      previous.rows[CacheStore.metadata]!['format'] = {
        'cache_key': 'format',
        'value': '5',
      };
      previous.rows[CacheStore.sharedContents]!.addAll(
        backend.rows[CacheStore.sharedContents]!,
      );
      for (final user in ['@alice:test', '@bob:test']) {
        final id = jsonEncode([
          user,
          item.roomId,
          item.eventId,
          item.targetLanguage,
        ]);
        previous.rows[CacheStore.messageRefs]![id] = {
          ...row,
          'cache_key': id,
          'user_id': user,
        };
      }
      final destination = MemoryTranslationBackend();
      final migration = TranslationCache(
        secrets,
        destination,
        null,
        null,
        previous,
      );
      var calls = 0;
      await expectLater(
        migration.upgrade((_, _, _) async {
          if (++calls == 2) throw StateError('migration interrupted');
          return TranslationLocalSource.valid(item.source);
        }, pageSize: 1),
        throwsStateError,
      );
      expect(previous.present, isTrue);
      expect(destination.rows[CacheStore.messageMetadata], hasLength(1));

      await migration.upgrade((_, _, _) async {
        calls++;
        return TranslationLocalSource.valid(item.source);
      }, pageSize: 1);
      expect(calls, 3);
      expect(await migration.read(key(user: '@bob:test')), 'kept translation');
      expect(destination.rows[CacheStore.messageMetadata], hasLength(1));
      expect(destination.records.single, backend.records.single);
      expect(previous.present, isFalse);
    },
  );

  test('matching source round-trips through cache and export', () async {
    final item = key(source: '１２３\n👍');
    await cache.write(item, item.source);
    expect(backend.records.single['ciphertext'], '=');
    expect(backend.records.single['nonce'], isEmpty);
    expect(await cache.read(item), item.source);

    Future<TranslationLocalSource> resolve(
      String user,
      String room,
      String event,
    ) async => TranslationLocalSource.valid(
      item.source,
      messageTimestamp: DateTime.utc(2026),
    );

    expect(
      (await cache.exportPage(resolve)).entries.single.translation,
      item.source,
    );
    expect((await cache.cleanInvalid(resolve)).retained, 1);

    await cache.write(item, '=');
    expect(backend.records.single['ciphertext'], isNot('='));
    expect(await cache.read(item), '=');
  });

  test('refresh clears shared content and rejects stale writes', () async {
    final item = key();
    final alias = key(user: '@bob:test', event: r'$alias');
    final unrelated = key(event: r'$other', source: 'unrelated');
    await cache.writeAll({item: 'old', unrelated: 'keep'});
    final export = await cache.exportPage(
      (_, _, event) async => TranslationLocalSource.valid(
        event == item.eventId ? item.source : unrelated.source,
        messageTimestamp: DateTime.utc(2026),
      ),
    );
    final oldReference = export.entries
        .singleWhere((entry) => entry.reference.eventId == item.eventId)
        .reference;
    final hits = await cache.lookupAll([item, alias]);
    final refresh = await cache.clearForRefresh(
      item,
      hits.first.ticket!,
      isValid: () => true,
    );
    expect(backend.rows[CacheStore.messageMetadata], hasLength(3));
    expect(cache.isExportReferenceCurrent(oldReference), isFalse);
    expect(await cache.read(item), isNull);
    expect(await cache.read(unrelated), 'keep');
    await expectLater(
      cache.write(alias, 'stale', ticket: hits.last.ticket),
      throwsA(isA<TranslationCacheWriteInvalidated>()),
    );
    await cache.write(item, 'fresh', ticket: refresh);
    expect(await cache.read(alias), 'fresh');
  });

  test('export refresh reads the latest translation', () async {
    final sentAt = DateTime.utc(2026, 1, 1);
    Future<TranslationLocalSource> resolve(
      String _,
      String _,
      String _,
    ) async => TranslationLocalSource.valid(
      'private source',
      messageTimestamp: sentAt,
    );
    await cache.write(key(), 'first');
    final exported = (await cache.exportPage(resolve)).entries.single;
    await cache.write(key(), 'latest');
    final refreshed = await cache.refreshExportEntry(
      exported.reference,
      resolve,
    );
    expect(exported.translation, 'first');
    expect(refreshed?.translation, 'latest');
    expect(refreshed?.messageTimestamp, sentAt);
  });

  test('export refresh rejects edits and invalidated generations', () async {
    final sentAt = DateTime.utc(2026, 1, 1);
    var source = 'private source';
    Future<TranslationLocalSource> resolve(
      String _,
      String _,
      String _,
    ) async => TranslationLocalSource.valid(source, messageTimestamp: sentAt);
    await cache.write(key(), 'first');
    final exported = (await cache.exportPage(resolve)).entries.single;
    source = 'edited source';
    expect(await cache.refreshExportEntry(exported.reference, resolve), isNull);
    await cache.write(key(source: source), 'edited');
    expect(await cache.refreshExportEntry(exported.reference, resolve), isNull);

    final edited = (await cache.exportPage(resolve)).entries.single;
    final other = TranslationCache(secrets, backend);
    await other.invalidateEventIfExists('!room:test', r'$event');
    await other.write(key(source: source), 'recreated');
    expect(await cache.refreshExportEntry(edited.reference, resolve), isNull);
  });

  test('export references cannot survive clearing translations', () async {
    final sentAt = DateTime.utc(2026, 1, 1);
    Future<TranslationLocalSource> resolve(
      String _,
      String _,
      String _,
    ) async => TranslationLocalSource.valid(
      'private source',
      messageTimestamp: sentAt,
    );
    await cache.write(key(), 'first');
    final exported = (await cache.exportPage(resolve)).entries.single;
    final other = TranslationCache(secrets, backend);
    await other.clearTranslations();
    await other.write(key(), 'replacement');
    expect(await cache.refreshExportEntry(exported.reference, resolve), isNull);
  });

  test('export respects cancellation during source resolution', () async {
    final sentAt = DateTime.utc(2026, 1, 1);
    await cache.write(key(), 'first');
    var current = true;
    final page = await cache.exportPage((_, _, _) async {
      current = false;
      return TranslationLocalSource.valid(
        'private source',
        messageTimestamp: sentAt,
      );
    }, isValid: () => current);
    expect(page.entries, isEmpty);
    expect(await cache.read(key()), 'first');
  });

  test(
    'export guard rejects synchronous invalidation before cleanup',
    () async {
      final sentAt = DateTime.utc(2026, 1, 1);
      Future<TranslationLocalSource> resolve(
        String _,
        String _,
        String _,
      ) async => TranslationLocalSource.valid(
        'private source',
        messageTimestamp: sentAt,
      );
      await cache.write(key(), 'first');
      final reference = (await cache.exportPage(
        resolve,
      )).entries.single.reference;
      expect(cache.isExportReferenceCurrent(reference), isTrue);
      final cleanup = cache.invalidateEventIfExists('!room:test', r'$event');
      expect(cache.isExportReferenceCurrent(reference), isFalse);
      await cleanup;
      expect(await cache.refreshExportEntry(reference, resolve), isNull);
    },
  );

  test(
    'content shares across accounts, rooms, models, source languages and types',
    () async {
      await cache.write(key(), 'translated');
      expect(
        await cache.read(
          key(room: '!other:test', event: r'$alias', model: 'new-model'),
        ),
        'translated',
      );
      expect(await cache.read(key(user: '@bob:test')), 'translated');
      expect(backend.records, hasLength(1));
      expect(backend.rows[CacheStore.messageMetadata], hasLength(2));
      expect(await cache.read(key(target: 'de')), isNull);
      expect(await cache.read(key(type: 'm.notice')), 'translated');
      expect(await cache.read(key(sourceLanguage: 'zh')), 'translated');
      final persisted = jsonEncode(backend.records);
      expect(persisted, isNot(contains('private source')));
      expect(persisted, isNot(contains('translated')));
      expect(persisted, isNot(contains('first-model')));
      expect(persisted, isNot(contains('user_id')));
      expect(persisted, isNot(contains('@alice:test')));
      expect(persisted, isNot(contains('@bob:test')));
    },
  );

  test('V5 ID and ciphertext retain the original-source binding', () async {
    final root = Uint8List.fromList(List.generate(32, (i) => i));
    secrets.values[masterKeyName] = base64UrlEncode(root);
    await cache.write(key(), 'translated');
    final row = backend.records.single;
    final idKey = Hmac(
      sha256,
      root,
    ).convert(utf8.encode('fluffychat-translation-v5-id')).bytes;
    final expectedId = base64UrlEncode(
      Hmac(
        sha1,
        idKey,
      ).convert(utf8.encode(jsonEncode(['en', 'private source']))).bytes,
    ).replaceAll('=', '');
    expect(row['cache_key'], expectedId);
    expect(expectedId.length, 27);
    expect(row.keys.toSet(), {
      'cache_key',
      'target_language',
      'nonce',
      'ciphertext',
    });
    final derived = Hmac(sha256, root)
        .convert(
          utf8.encode(
            jsonEncode(['fluffychat-translation-v5-text', 'private source']),
          ),
        )
        .bytes;
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
        false,
        AEADParameters(
          KeyParameter(Uint8List.fromList(derived)),
          128,
          Uint8List.fromList(base64Url.decode(row['nonce']! as String)),
          Uint8List.fromList(utf8.encode(jsonEncode([5, expectedId, 'en']))),
        ),
      );
    final payload =
        jsonDecode(
              utf8.decode(
                cipher.process(
                  Uint8List.fromList(
                    base64Url.decode(row['ciphertext']! as String),
                  ),
                ),
              ),
            )
            as Map<String, Object?>;
    expect(payload['v'], 5);
    expect(payload['text'], 'translated');
    final firstNonce = row['nonce'];
    await cache.write(key(), 'updated');
    expect(backend.records.single['nonce'], isNot(firstNonce));
    expect(await cache.read(key(source: 'different source')), isNull);
  });

  test(
    'queued aliases share a transaction but register every reference',
    () async {
      await cache.write(key(), 'translated');
      final before = backend.transactions;
      final results = await Future.wait([
        cache.lookup(key()),
        cache.lookup(
          key(event: r'$alias', type: 'm.notice', sourceLanguage: 'zh'),
        ),
      ]);
      expect(results.map((result) => result.translation), [
        'translated',
        'translated',
      ]);
      expect(backend.transactions - before, 1);
      expect(backend.rows[CacheStore.messageMetadata], hasLength(2));
    },
  );

  test('bulk reads preserve order and per-event tickets', () async {
    final first = key();
    final second = key(event: 'second', source: 'second');
    final missing = key(event: 'missing', source: 'missing');
    final alias = key(event: 'alias', originalId: 'original');
    await cache.writeAll({first: 'one', second: 'two'});
    await cache.invalidateEventIfExists(first.roomId, 'original');
    final results = await cache.lookupAll([
      second,
      first,
      missing,
      alias,
      first,
    ]);
    expect(results.map((result) => result.translation), [
      'two',
      'one',
      null,
      'one',
      'one',
    ]);
    expect(backend.bulkReads, [
      (CacheStore.sharedContents, 3),
      (CacheStore.revisions, 9),
      (CacheStore.messageMetadata, 4),
    ]);
    expect(backend.rows[CacheStore.messageMetadata], hasLength(4));
    expect(results[3].ticket!.generation, isNotEmpty);
    expect(results[1].ticket!.generation, isEmpty);
    await cache.write(alias, 'updated', ticket: results[3].ticket);
    expect(await cache.read(first), 'updated');
  });

  test('a detached last reference cannot leak into a later bulk hit', () async {
    await cache.write(key(), 'old');
    final results = await cache.lookupAll([
      key(source: 'replacement'),
      key(event: 'later'),
    ]);
    expect(results.map((result) => result.translation), [null, null]);
    expect(backend.records, isEmpty);
  });

  test('one revoked read rolls back without losing unrelated hits', () async {
    final first = key();
    final second = key(event: 'second', source: 'second');
    await cache.writeAll({first: 'one', second: 'two'});
    final started = Completer<void>();
    final release = Completer<void>();
    backend.beforeBulkRead = () async {
      if (!started.isCompleted) started.complete();
      await release.future;
    };
    final reads = cache.lookupAll([first, second]);
    await started.future.timeout(const Duration(seconds: 3));
    final cleanup = cache.invalidateEventIfExists(first.roomId, first.eventId);
    release.complete();
    final results = await reads;
    await cleanup;
    expect(results.first.status, TranslationCacheLookupStatus.unavailable);
    expect(results.last.translation, 'two');
    expect(backend.records, hasLength(1));
  });

  test('one stale write does not reject another item in the batch', () async {
    final validKey = key(event: r'$valid', source: 'valid source');
    await cache.write(key(), 'original');
    final entered = Completer<void>();
    final release = Completer<void>();
    var valid = true;
    backend.beforePutAll = () async {
      if (entered.isCompleted) return;
      entered.complete();
      await release.future;
    };
    final writes = Future.wait([
      expectLater(
        cache.write(key(), 'expired', isValid: () => valid),
        throwsStateError,
      ),
      cache.write(validKey, 'valid'),
    ]);
    await entered.future;
    valid = false;
    release.complete();
    await writes;
    expect(await cache.read(key()), 'original');
    expect(await cache.read(validKey), 'valid');
  });

  test(
    'main database password is reused and survives cache deletion',
    () async {
      secrets.values['database_password'] = 'main-password';
      final native = TranslationCache(
        secrets,
        backend,
        null,
        () async => secrets.values['database_password'],
      );
      await native.write(key(), 'translated');
      expect(backend.lastDatabaseKey, 'main-password');
      expect(secrets.values.containsKey(masterKeyName), isFalse);
      await backend.deleteIfExists();
      expect(secrets.values['database_password'], 'main-password');
      final unavailable = TranslationCache(
        secrets,
        backend,
        null,
        () async => null,
      );
      await expectLater(
        unavailable.write(key(), 'replacement'),
        throwsStateError,
      );
      expect(backend.present, isFalse);
    },
  );

  test(
    'redaction removes the message for all accounts but retains other references',
    () async {
      await cache.write(key(), 'translated');
      await cache.read(key(user: '@bob:test'));
      await cache.read(key(room: '!other:test', event: r'$alias'));
      await cache.write(key(target: 'de'), 'übersetzt');
      await cache.write(key(type: 'm.notice'), 'translated');
      final restarted = TranslationCache(secrets, backend);
      await restarted.invalidateEventIfExists('!room:test', r'$event');
      expect(backend.records, hasLength(1));
      expect(
        backend.rows[CacheStore.messageMetadata]!.values.every(
          (row) => row['room_id'] == '!other:test',
        ),
        isTrue,
      );
      expect(
        await restarted.read(key(room: '!other:test', event: r'$alias')),
        'translated',
      );
      await restarted.invalidateEventIfExists('!other:test', r'$alias');
      expect(backend.records, isEmpty);
      expect(backend.rows[CacheStore.messageMetadata], isEmpty);
    },
  );

  test(
    'disk generations prevent a late write from a different cache instance',
    () async {
      await cache.write(key(), 'old');
      final other = TranslationCache(secrets, backend);
      final ticket = (await other.lookup(key())).ticket!;
      await cache.invalidateEventIfExists('!room:test', r'$event');
      await expectLater(
        other.write(key(), 'late', ticket: ticket),
        throwsStateError,
      );
      expect(await cache.read(key()), isNull);
      final fresh = (await cache.lookup(key())).ticket!;
      await cache.write(key(), 'new', ticket: fresh);
      expect(await cache.read(key()), 'new');
    },
  );

  test(
    'shared metadata survives until the last room reference is removed',
    () async {
      await cache.write(key(), 'shared');
      expect(await cache.read(key(user: '@bob:test')), 'shared');
      final otherRoom = key(user: '@bob:test', room: '!other:test');
      expect(await cache.read(otherRoom), 'shared');
      expect(backend.rows[CacheStore.messageMetadata], hasLength(2));

      await cache.invalidateRoomIfExists('!room:test');
      expect(backend.records, hasLength(1));
      expect(await cache.read(otherRoom), 'shared');

      await cache.invalidateRoomIfExists(otherRoom.roomId);
      expect(backend.records, isEmpty);
      expect(backend.rows[CacheStore.messageMetadata], isEmpty);
    },
  );

  test(
    'changing a mapped source retains another message translation',
    () async {
      await cache.write(key(), 'old');
      final alias = key(user: '@bob:test', room: '!other:test');
      expect(await cache.read(alias), 'old');

      expect(await cache.read(key(source: 'edited source')), isNull);
      await cache.write(key(source: 'edited source'), 'new');
      expect(await cache.read(key(source: 'edited source')), 'new');
      expect(await cache.read(alias), 'old');
      expect(backend.records, hasLength(2));
    },
  );

  test(
    'deleted message cannot write late while shared content survives',
    () async {
      await cache.write(key(), 'shared');
      final alias = key(user: '@bob:test', room: '!other:test');
      expect(await cache.read(alias), 'shared');
      final other = TranslationCache(secrets, backend);
      final ticket = (await other.lookup(key())).ticket!;
      final survivingTicket = (await other.lookup(alias)).ticket!;

      await cache.invalidateEventIfExists('!room:test', r'$event');
      await expectLater(
        other.write(key(), 'late', ticket: ticket),
        throwsStateError,
      );
      expect(await cache.read(alias), 'shared');
      await other.write(alias, 'fresh', ticket: survivingTicket);
      expect(await cache.read(alias), 'fresh');
      expect(backend.records, hasLength(1));
      expect(
        backend.rows[CacheStore.messageMetadata]!.values.every(
          (row) => row['room_id'] == '!other:test',
        ),
        isTrue,
      );
    },
  );

  test(
    'redacting an edit destroys original and every historical edit binding',
    () async {
      await cache.write(key(), 'original translation');
      await cache.write(
        key(event: r'$edit1', source: 'first edit', originalId: r'$event'),
        'first edit translation',
      );
      await cache.write(
        key(event: r'$edit2', source: 'latest edit', originalId: r'$event'),
        'latest edit translation',
      );
      await TranslationCache(
        secrets,
        backend,
      ).invalidateEventIfExists('!room:test', r'$edit1');
      expect(backend.records, isEmpty);
      expect(backend.rows[CacheStore.messageMetadata], isEmpty);
    },
  );

  test('a mapped hit records an edit relationship learned later', () async {
    final edit = key(event: r'$edit', source: 'edited source');
    await cache.write(edit, 'edit translation');
    expect(
      await cache.read(
        key(event: r'$edit', source: 'edited source', originalId: r'$original'),
      ),
      'edit translation',
    );

    await cache.invalidateEventIfExists('!room:test', r'$original');
    expect(backend.rows[CacheStore.messageMetadata], isEmpty);
    expect(backend.records, isEmpty);
  });

  test('redaction discovers edit roots from every account mapping', () async {
    await cache.write(
      key(event: r'$original', source: 'original source'),
      'original translation',
    );
    await cache.write(
      key(event: r'$edit', source: 'edited source'),
      'edit translation',
    );
    expect(
      await cache.read(
        key(
          user: '@bob:test',
          event: r'$edit',
          source: 'edited source',
          originalId: r'$original',
        ),
      ),
      'edit translation',
    );
    await cache.write(
      key(event: r'$sibling', source: 'another edit', originalId: r'$original'),
      'another translation',
    );

    await TranslationCache(
      secrets,
      backend,
    ).invalidateEventIfExists('!room:test', r'$edit');
    expect(backend.rows[CacheStore.messageMetadata], isEmpty);
    expect(backend.records, isEmpty);
  });

  test(
    'redacting a root rejects a pending edit with a learned relationship',
    () async {
      await cache.write(
        key(event: r'$edit1', source: 'first edit', originalId: r'$original'),
        'first translation',
      );
      final edit = key(event: r'$edit2', source: 'second edit');
      await cache.write(edit, 'second translation');
      expect(
        await cache.read(
          key(
            event: r'$edit2',
            source: 'second edit',
            originalId: r'$original',
          ),
        ),
        'second translation',
      );
      final other = TranslationCache(secrets, backend);
      final ticket = (await other.lookup(edit)).ticket!;

      await cache.invalidateEventIfExists('!room:test', r'$original');
      await expectLater(
        other.write(edit, 'late', ticket: ticket),
        throwsStateError,
      );
      expect(backend.rows[CacheStore.messageMetadata], isEmpty);
      expect(backend.records, isEmpty);
    },
  );

  test(
    'a missing database still invalidates a relevant in-flight memory ticket',
    () async {
      final ticket = (await cache.lookup(key())).ticket!;
      await cache.invalidateEventIfExists('!room:test', r'$event');
      await expectLater(
        cache.write(key(), 'late', ticket: ticket),
        throwsStateError,
      );
      expect(backend.createCalls, 0);
      expect(secrets.values, isEmpty);
    },
  );

  test(
    'missing or locked master key preserves the existing encrypted database',
    () async {
      await cache.write(key(), 'old');
      secrets.values.clear();
      final restarted = TranslationCache(secrets, backend);
      expect(
        (await restarted.lookup(key())).status,
        TranslationCacheLookupStatus.unavailable,
      );
      await expectLater(
        restarted.write(key(), 'replacement'),
        throwsStateError,
      );
      await restarted.invalidateEventIfExists('!room:test', r'$event');
      expect(backend.records, hasLength(1));
      expect(backend.deleteCalls, 0);
      expect(secrets.values, isEmpty);
    },
  );

  test(
    'locked storage queues minimal cleanup and replays before another hit',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = TranslationPreferences(
        await SharedPreferences.getInstance(),
        secrets,
      );
      cache.safetyPreferences = preferences;
      await cache.write(key(), 'old');
      backend.unavailable = true;
      await cache.invalidateEventIfExists('!room:test', r'$event');
      expect(
        (await cache.lookup(key())).status,
        TranslationCacheLookupStatus.unavailable,
      );
      expect(preferences.pendingCacheCleanup, hasLength(1));
      final queue = jsonEncode(preferences.pendingCacheCleanup);
      expect(queue, isNot(contains(key().source)));
      expect(queue, isNot(contains('old')));
      backend.unavailable = false;
      final restarted = TranslationCache(secrets, backend)
        ..safetyPreferences = preferences;
      expect(await restarted.read(key()), isNull);
      expect(preferences.pendingCacheCleanup, isEmpty);
    },
  );

  test(
    'temporarily unavailable local source is retained; confirmed obsolete is deleted',
    () async {
      await cache.write(key(), 'old');
      final unavailable = await cache.cleanInvalid(
        (_, _, _) async => TranslationLocalSource.unavailable,
      );
      expect(unavailable.deleted, 0);
      expect(await cache.read(key()), 'old');
      final obsolete = await cache.cleanInvalid(
        (_, _, _) async => TranslationLocalSource.obsolete,
      );
      expect(obsolete.deleted, 1);
      expect(await cache.read(key()), isNull);
    },
  );

  test('corrupt row is isolated from other valid entries', () async {
    await cache.write(key(), 'old');
    await cache.write(key(source: 'another source', event: r'$other'), 'valid');
    backend.rows[CacheStore.sharedContents]!.values.first['nonce'] = 123;
    expect(await cache.read(key()), isNull);
    expect(
      await cache.read(key(source: 'another source', event: r'$other')),
      'valid',
    );
  });

  test(
    'transaction cancellation aborts every record without restoring obsolete snapshots',
    () async {
      await cache.write(key(), 'old');
      var valid = true;
      backend.afterPutAll = () => valid = false;
      await expectLater(
        cache.write(key(), 'replacement', isValid: () => valid),
        throwsStateError,
      );
      backend.afterPutAll = null;
      expect(await cache.read(key()), 'old');
    },
  );

  test(
    'canceled first write removes its empty new database and master key',
    () async {
      var valid = true;
      backend.afterOpenOrCreate = () => valid = false;
      await expectLater(
        cache.write(key(), 'late', isValid: () => valid),
        throwsStateError,
      );
      expect(backend.present, isFalse);
      expect(secrets.values, isEmpty);
    },
  );

  test(
    'startup upgrade merges account copies using the latest valid write',
    () async {
      final master = Uint8List.fromList(List.generate(32, (i) => i));
      secrets.values[masterKeyName] = base64UrlEncode(master);
      seedAccountCache(legacyBackend, master, [
        accountEnvelope(
          master,
          text: 'older',
          writtenAt: '2026-01-01T00:00:00Z',
        ),
        accountEnvelope(
          master,
          user: '@bob:test',
          text: 'latest',
          writtenAt: '2026-02-01T00:00:00Z',
        ),
      ]);

      expect(await cache.needsUpgrade(), isTrue);
      await cache.upgrade(
        (_, _, _) async => const TranslationLocalSource.valid('private source'),
        pageSize: 1,
      );

      expect(await cache.needsUpgrade(), isFalse);
      expect(await cache.read(key()), 'latest');
      expect(await cache.read(key(user: '@bob:test')), 'latest');
      expect(backend.records, hasLength(1));
      expect(backend.rows[CacheStore.messageMetadata], hasLength(1));
      expect(backend.rows[CacheStore.contents], isEmpty);
      expect(backend.rows[CacheStore.refs], isEmpty);
      final persisted = jsonEncode(backend.records);
      expect(persisted, isNot(contains('user_id')));
      expect(persisted, isNot(contains('@alice:test')));
      expect(persisted, isNot(contains('@bob:test')));
    },
  );

  test(
    'startup upgrade drops unavailable originals and deletes the legacy database',
    () async {
      final master = Uint8List.fromList(List.generate(32, (i) => i));
      secrets.values[masterKeyName] = base64UrlEncode(master);
      final corrupt = accountEnvelope(
        master,
        event: r'$corrupt',
        source: 'corrupt source',
      )..['ciphertext'] = 'invalid';
      seedAccountCache(legacyBackend, master, [
        accountEnvelope(master),
        accountEnvelope(master, event: r'$missing', source: 'missing source'),
        corrupt,
      ]);

      await cache.upgrade((_, _, event) async {
        if (event == r'$missing') return TranslationLocalSource.unavailable;
        return TranslationLocalSource.valid(
          event == r'$corrupt' ? 'corrupt source' : 'private source',
        );
      });

      expect(await cache.needsUpgrade(), isFalse);
      expect(await cache.read(key()), 'legacy account translation');
      expect(backend.records, hasLength(1));
      expect(legacyBackend.rows[CacheStore.contents], isEmpty);
      expect(legacyBackend.present, isFalse);
    },
  );

  test(
    'V4 types and source languages merge by write time and retain references',
    () async {
      final root = Uint8List.fromList(List.generate(32, (i) => i));
      secrets.values[masterKeyName] = base64UrlEncode(root);
      seedV4Cache(legacyBackend, root, [
        (key(), 'older', '2026-01-01T00:00:00Z'),
        (
          key(event: r'$other', type: 'm.notice', sourceLanguage: 'zh'),
          'latest',
          '2026-02-01T00:00:00Z',
        ),
      ]);
      await cache.upgrade(
        (_, _, _) async => const TranslationLocalSource.valid('private source'),
        pageSize: 1,
      );
      expect(await cache.read(key()), 'latest');
      expect(backend.records, hasLength(1));
      expect(backend.rows[CacheStore.messageMetadata], hasLength(2));
      expect(legacyBackend.present, isFalse);
    },
  );

  test('missing originals do not leave a legacy database to retry', () async {
    final root = Uint8List.fromList(List.generate(32, (i) => i));
    secrets.values[masterKeyName] = base64UrlEncode(root);
    seedAccountCache(legacyBackend, root, [accountEnvelope(root)]);
    await cache.upgrade((_, _, _) async => TranslationLocalSource.unavailable);
    expect(legacyBackend.present, isFalse);
    expect(backend.records, isEmpty);
    expect(backend.rows[CacheStore.messageMetadata], isEmpty);
    expect(await cache.needsUpgrade(), isFalse);
    await cache.upgrade((_, _, _) async {
      throw StateError('Deleted legacy cache must not be scanned again');
    });
  });

  test(
    'interrupted migration cannot overwrite a newly refreshed translation',
    () async {
      final root = Uint8List.fromList(List.generate(32, (i) => i));
      secrets.values[masterKeyName] = base64UrlEncode(root);
      seedV4Cache(legacyBackend, root, [
        (key(), 'old', '2026-01-01T00:00:00Z'),
        (
          key(event: r'$interrupted', type: 'm.notice'),
          'newer',
          '2026-02-01T00:00:00Z',
        ),
      ]);
      var writes = 0;
      backend.beforePutAll = () async {
        if (++writes == 2) throw StateError('disk full');
      };
      await expectLater(
        cache.upgrade(
          (_, _, _) async =>
              const TranslationLocalSource.valid('private source'),
          pageSize: 1,
        ),
        throwsStateError,
      );
      expect(legacyBackend.present, isTrue);
      backend.beforePutAll = null;
      await cache.write(key(), 'refreshed');
      await cache.upgrade(
        (_, _, _) async => const TranslationLocalSource.valid('private source'),
      );
      expect(await cache.read(key()), 'refreshed');
      expect(legacyBackend.present, isFalse);
    },
  );

  test(
    'failed startup upgrade preserves old data and can be retried',
    () async {
      final master = Uint8List.fromList(List.generate(32, (i) => i));
      secrets.values[masterKeyName] = base64UrlEncode(master);
      seedAccountCache(legacyBackend, master, [accountEnvelope(master)]);
      backend.beforePutAll = () async => throw StateError('disk full');
      await expectLater(
        cache.upgrade(
          (_, _, _) async =>
              const TranslationLocalSource.valid('private source'),
        ),
        throwsStateError,
      );
      expect(await cache.needsUpgrade(), isTrue);
      expect(legacyBackend.rows[CacheStore.contents], hasLength(1));

      backend.beforePutAll = null;
      await TranslationCache(secrets, backend, legacyBackend).upgrade(
        (_, _, _) async => const TranslationLocalSource.valid('private source'),
      );
      expect(await cache.read(key()), 'legacy account translation');
      expect(await cache.needsUpgrade(), isFalse);
    },
  );
}

class MemorySecrets implements TranslationSecretStore {
  final values = <String, String>{};
  int readCalls = 0;
  @override
  Future<String?> read(String key) async {
    readCalls++;
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void seedAccountCache(
  MemoryTranslationBackend backend,
  Uint8List master,
  List<CacheRow> envelopes,
) {
  backend.present = true;
  backend.rows[CacheStore.metadata]!['format'] = {
    'cache_key': 'format',
    'value': 'pending',
  };
  for (final envelope in envelopes) {
    final contentKey = cacheString(envelope, 'cache_key');
    backend.rows[CacheStore.contents]![contentKey] = envelope;
    final reference = {
      'cache_key': base64UrlEncode(
        Hmac(sha256, master)
            .convert(
              utf8.encode(
                jsonEncode([
                  envelope['user_id'],
                  '!room:test',
                  envelope['event_id'],
                  contentKey,
                ]),
              ),
            )
            .bytes,
      ),
      'user_id': envelope['user_id'],
      'room_id': '!room:test',
      'event_id': envelope['event_id'],
      'source_binding': envelope['source_binding'],
      'content_key': contentKey,
      'original_event_id': envelope['event_id'],
    };
    backend.rows[CacheStore.refs]![cacheString(reference, 'cache_key')] =
        reference;
  }
}

/// Account-bound v2 envelope produced independently of the current cache.
CacheRow accountEnvelope(
  Uint8List master, {
  String user = '@alice:test',
  String event = r'$event',
  String source = 'private source',
  String text = 'legacy account translation',
  String writtenAt = '2026-01-01T00:00:00Z',
}) {
  final binding = base64UrlEncode(
    Hmac(sha256, master).convert(utf8.encode('source-binding:$source')).bytes,
  );
  final identity = [user, binding, 'auto', 'en', 'm.text'];
  final aad = jsonEncode([2, ...identity]);
  final digest = sha256.convert(utf8.encode(source)).bytes;
  final hkdf = HKDFKeyDerivator(SHA256Digest())
    ..init(
      HkdfParameters(
        master,
        32,
        Uint8List.fromList(digest),
        Uint8List.fromList(utf8.encode('fluffychat-translation-v1')),
      ),
    );
  final derived = Uint8List(32);
  hkdf.deriveKey(null, 0, derived, 0);
  final payload = jsonEncode({
    'v': 2,
    'text': text,
    'model': 'old-model',
    'written_at': writtenAt,
  });
  final nonce = Uint8List.fromList(
    sha256
        .convert(utf8.encode('$user:$source:$payload'))
        .bytes
        .take(12)
        .toList(),
  );
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      true,
      AEADParameters(
        KeyParameter(derived),
        128,
        nonce,
        Uint8List.fromList(utf8.encode(aad)),
      ),
    );
  return {
    'cache_key': base64UrlEncode(
      Hmac(sha256, master).convert(utf8.encode(jsonEncode(identity))).bytes,
    ),
    'user_id': user,
    'source_binding': binding,
    'nonce': base64UrlEncode(nonce),
    'ciphertext': base64UrlEncode(
      cipher.process(Uint8List.fromList(utf8.encode(payload))),
    ),
    'aad': aad,
    'generation': '',
    'legacy': 0,
    'rank': '',
    'room_id': '',
    'event_id': event,
  };
}

/// Exact v1 encryption, independent of the new cache implementation.
CacheRow legacyEnvelope(
  Uint8List master, {
  String event = r'$event',
  String text = 'legacy',
  String revision = 'provider:protocol:model:endpoint:1',
}) {
  const source = 'private source';
  final aad = jsonEncode([
    1,
    '!room:test',
    event,
    'auto',
    'en',
    revision,
    'm.text',
  ]);
  final digest = sha256.convert(utf8.encode(source)).bytes;
  final hkdf = HKDFKeyDerivator(SHA256Digest())
    ..init(
      HkdfParameters(
        master,
        32,
        Uint8List.fromList(digest),
        Uint8List.fromList(utf8.encode('fluffychat-translation-v1')),
      ),
    );
  final derived = Uint8List(32);
  hkdf.deriveKey(null, 0, derived, 0);
  final nonce = Uint8List.fromList(List.generate(12, (i) => i));
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      true,
      AEADParameters(
        KeyParameter(derived),
        128,
        nonce,
        Uint8List.fromList(utf8.encode(aad)),
      ),
    );
  return {
    'cache_key': base64UrlEncode(
      Hmac(sha256, master).convert(utf8.encode(aad) + digest).bytes,
    ),
    'room_id': '!room:test',
    'event_id': event,
    'source_binding': base64UrlEncode(
      Hmac(sha256, master).convert(utf8.encode('source-binding:$source')).bytes,
    ),
    'aad': aad,
    'nonce': base64UrlEncode(nonce),
    'ciphertext': base64UrlEncode(
      cipher.process(Uint8List.fromList(utf8.encode(text))),
    ),
  };
}

void seedV4Cache(
  MemoryTranslationBackend backend,
  Uint8List master,
  List<(TranslationCacheKey, String, String)> entries,
) {
  backend.present = true;
  for (final (key, text, writtenAt) in entries) {
    final binding = base64UrlEncode(
      Hmac(
        sha256,
        master,
      ).convert(utf8.encode('source-binding:${key.source}')).bytes,
    );
    final identity = [
      binding,
      key.sourceLanguage,
      key.targetLanguage,
      key.messageType,
    ];
    final id = base64UrlEncode(
      Hmac(sha256, master).convert(utf8.encode(jsonEncode(identity))).bytes,
    );
    final aad = jsonEncode([3, ...identity]);
    final hkdf = HKDFKeyDerivator(SHA256Digest())
      ..init(
        HkdfParameters(
          master,
          32,
          Uint8List.fromList(sha256.convert(utf8.encode(key.source)).bytes),
          Uint8List.fromList(utf8.encode('fluffychat-translation-v1')),
        ),
      );
    final derived = Uint8List(32);
    hkdf.deriveKey(null, 0, derived, 0);
    final nonce = Uint8List.fromList(
      sha256.convert(utf8.encode(id)).bytes.take(12).toList(),
    );
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
        true,
        AEADParameters(
          KeyParameter(derived),
          128,
          nonce,
          Uint8List.fromList(utf8.encode(aad)),
        ),
      );
    backend.rows[CacheStore.sharedContents]![id] = {
      'cache_key': id,
      'source_binding': binding,
      'source_language': key.sourceLanguage,
      'target_language': key.targetLanguage,
      'message_type': key.messageType,
      'aad': aad,
      'nonce': base64UrlEncode(nonce),
      'ciphertext': base64UrlEncode(
        cipher.process(
          Uint8List.fromList(
            utf8.encode(
              jsonEncode({'v': 3, 'text': text, 'written_at': writtenAt}),
            ),
          ),
        ),
      ),
    };
    final reference = {
      'cache_key': jsonEncode([
        key.userId,
        key.roomId,
        key.eventId,
        key.sourceLanguage,
        key.targetLanguage,
        key.messageType,
      ]),
      'user_id': key.userId,
      'room_id': key.roomId,
      'event_id': key.eventId,
      'original_event_id': key.originalEventId ?? key.eventId,
      'source_language': key.sourceLanguage,
      'target_language': key.targetLanguage,
      'message_type': key.messageType,
      'content_key': id,
    };
    backend.rows[CacheStore.messageRefs]![reference['cache_key']!] = reference;
  }
}
