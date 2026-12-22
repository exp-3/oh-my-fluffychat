// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'translation_cache_backend_interface.dart';

@JS('window.indexedDB')
external web.IDBFactory? get _indexedDb;

@JS('navigator.locks')
external web.LockManager? get _locks;

// ignore: unused-code
TranslationCacheBackend createTranslationCacheBackend({
  bool legacy = false,
  bool previous = false,
}) => WebTranslationCacheBackend(legacy: legacy, previous: previous);

// ignore: unused-code
Future<String?> translationDatabasePassword() async => null;

class WebTranslationCacheBackend implements TranslationCacheBackend {
  final bool legacy;
  final bool previous;
  String get _name => legacy
      ? 'fluffychat_translation_cache'
      : previous
      ? 'fluffychat_translation_cache_v5'
      : 'omfc_cache_v6';
  String get _marker => legacy
      ? 'chat.fluffy.translation.cache_exists'
      : previous
      ? 'chat.fluffy.translation.cache_v5_exists'
      : 'chat.fluffy.omfc_cache_v6_exists';
  web.IDBDatabase? _database;
  final _changes = StreamController<void>.broadcast();
  web.BroadcastChannel? _channel;
  JSFunction? _reactivation;

  WebTranslationCacheBackend({this.legacy = false, this.previous = false}) {
    try {
      _channel = web.BroadcastChannel('fluffychat.translation.cache');
      _channel!.onmessage = ((web.MessageEvent _) {
        _changes.add(null);
      }).toJS;
    } catch (_) {
      // Focus/resume still rechecks persisted generations when broadcasting
      // is unavailable in this browser.
    }
    _reactivation = ((web.Event _) {
      _changes.add(null);
    }).toJS;
    web.window.addEventListener('focus', _reactivation);
    web.document.addEventListener('visibilitychange', _reactivation);
  }
  @override
  bool get supported => _locks != null && _indexedDb != null;
  @override
  Stream<void> get externalChanges => _changes.stream;
  @override
  void signalInvalidation() => _channel?.postMessage('invalidated'.toJS);

  @override
  Future<T> coordinated<T>(Future<T> Function() action) async {
    final locks = _locks;
    if (locks == null) return action();
    late T result;
    Future<JSAny?> run() async {
      result = await action();
      return null;
    }

    await locks
        .request(
          'fluffychat.translation.cache',
          ((web.Lock _) => run().toJS).toJS,
        )
        .toDart;
    return result;
  }

  Future<web.IDBDatabase?> _open({bool create = false, bool migrate = false}) {
    final factory = _indexedDb;
    if (factory == null) throw StateError('IndexedDB is unavailable');
    final completer = Completer<web.IDBDatabase?>();
    var absent = false;
    // No version on safety probes: even an upgrade would create tables.
    final request = migrate
        ? factory.open(_name, cacheFormatVersion)
        : factory.open(_name);
    request.onupgradeneeded = ((web.IDBVersionChangeEvent event) {
      try {
        if (completer.isCompleted) {
          request.transaction?.abort();
          return;
        }
        if (!create && event.oldVersion == 0) {
          absent = true;
          request.transaction!.abort();
          return;
        }
        final db = request.result as web.IDBDatabase;
        for (final store in activeCacheStores) {
          final objectStore = db.objectStoreNames.contains(store.tableName)
              ? request.transaction!.objectStore(store.tableName)
              : db.createObjectStore(
                  store.tableName,
                  web.IDBObjectStoreParameters(keyPath: 'cache_key'.toJS),
                );
          for (final index
              in (cacheIndexes[store] ?? const <String, List<String>>{})
                  .entries) {
            if (objectStore.indexNames.contains(index.key)) continue;
            objectStore.createIndex(
              index.key,
              index.value.length == 1
                  ? index.value.single.toJS
                  : index.value.map((field) => field.toJS).toList().toJS,
            );
          }
        }
        request.transaction!
            .objectStore(CacheStore.metadata.tableName)
            .put(
              {
                'cache_key': 'format',
                'value': event.oldVersion == 0
                    ? '$cacheFormatVersion'
                    : 'pending',
              }.jsify(),
            );
      } catch (error, stack) {
        request.transaction?.abort();
        if (!completer.isCompleted) completer.completeError(error, stack);
      }
    }).toJS;
    request.onerror = ((web.Event _) {
      if (completer.isCompleted) return;
      if (absent) {
        completer.complete(null);
        return;
      }
      completer.completeError(
        StateError('Unable to open translation IndexedDB'),
      );
    }).toJS;
    request.onblocked = ((web.Event _) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Translation IndexedDB is blocked'));
      }
    }).toJS;
    request.onsuccess = ((web.Event _) {
      final db = request.result as web.IDBDatabase;
      bool hasStore(CacheStore store) =>
          db.objectStoreNames.contains(store.tableName);
      final validPrevious =
          db.version == 5 &&
          {
            CacheStore.messageRefs,
            CacheStore.sharedContents,
            CacheStore.metadata,
          }.every(hasStore);
      final validLegacy =
          db.version <= 4 &&
          {
            CacheStore.translations,
            CacheStore.refs,
            CacheStore.messageRefs,
          }.any(hasStore);
      if ((previous && !validPrevious) || (legacy && !validLegacy)) {
        db.close();
        if (!completer.isCompleted) {
          completer.completeError(
            StateError('Unrecognized legacy translation cache schema'),
          );
        }
        return;
      }
      db.onversionchange = ((web.IDBVersionChangeEvent _) {
        db.close();
        if (identical(_database, db)) _database = null;
        _changes.add(null);
      }).toJS;
      if (completer.isCompleted) {
        db.close();
        return;
      }
      completer.complete(db);
    }).toJS;
    return completer.future;
  }

  @override
  Future<bool> exists() async {
    if (_locks == null) throw StateError('Translation cache lock unavailable');
    if (_database != null) return true;
    final db = await _open();
    db?.close();
    return db != null;
  }

  @override
  Future<bool> openExisting(String databaseKey, {bool migrate = false}) async {
    if (_database != null) {
      if (!migrate || _database!.version >= cacheFormatVersion) return true;
      await close();
    }
    _database = await _open(migrate: migrate);
    return _database != null;
  }

  @override
  Future<void> openOrCreate(String databaseKey) async {
    if (_database != null && _database!.version >= cacheFormatVersion) return;
    await close();
    _database = await _open(create: true, migrate: true);
    web.window.localStorage.setItem(_marker, 'true');
  }

  @override
  Future<bool> needsUpgrade() async {
    final db = _database;
    if (db == null) throw StateError('Translation cache is not open');
    if (db.version > cacheFormatVersion || db.version < 1) {
      throw StateError('Unsupported translation cache version: ${db.version}');
    }
    if (db.version < cacheFormatVersion) {
      final required = db.version < 3
          ? {CacheStore.translations}
          : {
              CacheStore.contents,
              CacheStore.refs,
              CacheStore.generations,
              CacheStore.metadata,
            };
      if (!required.every(
        (store) => db.objectStoreNames.contains(store.tableName),
      )) {
        throw StateError('Unrecognized translation cache schema');
      }
      return transaction((tx) async {
        final transaction = tx as _WebTransaction;
        for (final store in required) {
          if (transaction.tx.objectStore(store.tableName).keyPath?.dartify() !=
              'cache_key') {
            throw StateError('Invalid legacy translation cache key');
          }
        }
        return true;
      });
    }
    for (final store in activeCacheStores) {
      if (!db.objectStoreNames.contains(store.tableName)) {
        throw StateError('Missing translation cache store: ${store.tableName}');
      }
    }
    return transaction((tx) async {
      final transaction = tx as _WebTransaction;
      for (final store in activeCacheStores) {
        final objectStore = transaction.tx.objectStore(store.tableName);
        if (objectStore.keyPath?.dartify() != 'cache_key') {
          throw StateError('Invalid translation cache key: ${store.tableName}');
        }
        for (final index
            in (cacheIndexes[store] ?? const <String, List<String>>{})
                .entries) {
          if (!objectStore.indexNames.contains(index.key)) {
            throw StateError('Missing translation cache index: ${index.key}');
          }
          final value = objectStore.index(index.key).keyPath?.dartify();
          final fields = value is List ? value : [value];
          if (fields.length != index.value.length ||
              !List.generate(
                fields.length,
                (i) => fields[i] == index.value[i],
              ).every((equal) => equal)) {
            throw StateError('Invalid translation cache index: ${index.key}');
          }
        }
      }
      final marker = await tx.get(CacheStore.metadata, 'format');
      if (marker?['value'] == '$cacheFormatVersion') return false;
      if (marker?['value'] == 'pending') return true;
      throw StateError('Invalid translation cache format marker');
    });
  }

  @override
  Future<void> finishUpgrade() => transaction(
    (tx) async {
      final transaction = tx as _WebTransaction;
      for (final store in legacyCacheStores) {
        if (tx.hasStore(store)) {
          await _request(transaction.tx.objectStore(store.tableName).clear());
        }
      }
      await tx.put(CacheStore.metadata, {
        'cache_key': 'format',
        'value': '$cacheFormatVersion',
      });
    },
    write: true,
    notify: true,
  );

  @override
  Future<T> transaction<T>(
    Future<T> Function(TranslationCacheTransaction tx) action, {
    bool write = false,
    bool notify = false,
  }) async {
    final db = _database!;
    final names = CacheStore.values
        .where((store) => db.objectStoreNames.contains(store.tableName))
        .map((store) => store.tableName.toJS)
        .toList();
    final transaction = db.transaction(
      names.toJS,
      write ? 'readwrite' : 'readonly',
    );
    final completion = _completed(transaction);
    // Observe aborts immediately, even while an individual request is pending.
    unawaited(completion.catchError((Object _) {}));
    try {
      final result = await action(_WebTransaction(transaction, db));
      await completion;
      if (write && notify) _channel?.postMessage('changed'.toJS);
      return result;
    } catch (_) {
      try {
        transaction.abort();
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<void> deleteIfExists() async {
    await close();
    final factory = _indexedDb;
    if (factory == null) throw StateError('IndexedDB is unavailable');
    final request = factory.deleteDatabase(_name);
    final completed = _request(request);
    request.onblocked = ((web.Event _) {
      // Other tabs close their connection in onversionchange. Keep waiting
      // for the actual deletion before the service removes its master key.
      signalInvalidation();
    }).toJS;
    await completed.timeout(const Duration(seconds: 10));
    web.window.localStorage.removeItem(_marker);
    _channel?.postMessage('changed'.toJS);
  }

  @override
  Future<void> close() {
    _database?.close();
    _database = null;
    return Future<void>.value();
  }

  @override
  Future<void> dispose() async {
    await close();
    web.window.removeEventListener('focus', _reactivation);
    web.document.removeEventListener('visibilitychange', _reactivation);
    _channel?.close();
    _channel = null;
    await _changes.close();
  }
}

class _WebTransaction implements TranslationCacheTransaction {
  final web.IDBTransaction tx;
  final web.IDBDatabase db;
  _WebTransaction(this.tx, this.db);
  @override
  bool hasStore(CacheStore store) =>
      db.objectStoreNames.contains(store.tableName);
  @override
  Future<CacheRow?> get(CacheStore store, String key) async {
    if (!hasStore(store)) return null;
    final value = (await _request(
      tx.objectStore(store.tableName).get(key.toJS),
    ))?.dartify();
    return value is Map ? value.cast<String, Object?>() : null;
  }

  @override
  Future<Map<String, CacheRow>> getMany(
    CacheStore store,
    Set<String> keys,
  ) async {
    final rows = await Future.wait(keys.map((key) => get(store, key)));
    return {
      for (final row in rows.nonNulls) cacheString(row, 'cache_key'): row,
    };
  }

  @override
  Future<void> put(CacheStore store, CacheRow row) async {
    await _request(
      tx
          .objectStore(store.tableName)
          .put((Map.of(row)..remove('_cursor')).jsify()),
    );
  }

  @override
  Future<void> delete(CacheStore store, String key) async {
    if (hasStore(store)) {
      await _request(tx.objectStore(store.tableName).delete(key.toJS));
    }
  }

  @override
  Future<List<CacheRow>> query(
    CacheStore store, {
    String? index,
    List<String>? equals,
    Object? after,
    int limit = 200,
  }) async {
    if (!hasStore(store)) return [];
    final objectStore = tx.objectStore(store.tableName);
    String? indexName;
    List<String>? fallbackFields;
    JSAny? indexKey;
    if (index != null) {
      // Existing v2 indexes had different names. Use them without upgrading.
      final oldName = index == 'event'
          ? 'event_id'
          : index == 'room'
          ? 'room_id'
          : index;
      final name = objectStore.indexNames.contains(index) ? index : oldName;
      if (!objectStore.indexNames.contains(name)) {
        // Pre-v3 safety cleanup may lack a source-binding index. Leave the
        // schema untouched and filter its cursor; v3 always uses an index.
        fallbackFields = cacheIndexes[store]![index]!;
      }
      if (objectStore.indexNames.contains(name)) {
        indexName = name;
        indexKey = equals!.length == 1
            ? equals.single.toJS
            : equals.map((item) => item.toJS).toList().toJS;
      }
    }
    final request = indexName == null
        ? objectStore.openCursor(
            after == null
                ? null
                : web.IDBKeyRange.lowerBound((after as String).toJS, true),
          )
        : objectStore
              .index(indexName)
              .openCursor(web.IDBKeyRange.only(indexKey));
    final completer = Completer<List<CacheRow>>();
    final rows = <CacheRow>[];
    request.onerror = ((web.Event _) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Translation cache cursor failed'));
      }
    }).toJS;
    request.onsuccess = ((web.Event _) {
      try {
        final result = request.result;
        if (result == null || result.isUndefinedOrNull) {
          completer.complete(rows);
          return;
        }
        final cursor = result as web.IDBCursorWithValue;
        final key = cursor.primaryKey.dartify();
        if (indexKey != null &&
            after != null &&
            (key as String).compareTo(after as String) < 0) {
          // Jump directly within duplicate index keys instead of scanning all
          // previous pages again for a widely shared source.
          cursor.continuePrimaryKey(indexKey, after.toJS);
          return;
        }
        final value = cursor.value.dartify();
        final fields = fallbackFields;
        final matches =
            fields == null ||
            (value is Map &&
                List.generate(
                  fields.length,
                  (i) => value[fields[i]] == equals![i],
                ).every((match) => match));
        if (matches &&
            (after == null || (key as String).compareTo(after as String) > 0) &&
            value is Map) {
          rows.add({...value.cast<String, Object?>(), '_cursor': key});
        }
        if (rows.length >= limit) {
          completer.complete(rows);
          return;
        }
        cursor.continue_();
      } catch (error, stack) {
        if (!completer.isCompleted) completer.completeError(error, stack);
      }
    }).toJS;
    return completer.future;
  }

  @override
  Future<int> count(CacheStore store) async => !hasStore(store)
      ? 0
      : ((await _request(tx.objectStore(store.tableName).count()))!.dartify()!
                as num)
            .toInt();
}

Future<JSAny?> _request(web.IDBRequest request) {
  final completer = Completer<JSAny?>();
  request.onsuccess = ((web.Event _) {
    completer.complete(request.result);
  }).toJS;
  request.onerror = ((web.Event _) {
    completer.completeError(StateError('Translation cache request failed'));
  }).toJS;
  return completer.future;
}

Future<void> _completed(web.IDBTransaction transaction) {
  final completer = Completer<void>();
  transaction.oncomplete = ((web.Event _) {
    if (!completer.isCompleted) completer.complete();
  }).toJS;
  final failed = ((web.Event _) {
    if (!completer.isCompleted) {
      completer.completeError(
        StateError('Translation cache transaction failed'),
      );
    }
  }).toJS;
  transaction.onerror = failed;
  transaction.onabort = failed;
  return completer.future;
}
