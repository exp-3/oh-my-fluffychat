// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:pointycastle/export.dart';

import 'translation_cache_backend.dart';
import 'translation_cache_backend_interface.dart';
import 'translation_diagnostics.dart';
import 'translation_models.dart';
import 'translation_preferences.dart';

class TranslationCacheKey {
  final String userId,
      roomId,
      eventId,
      source,
      sourceLanguage,
      targetLanguage,
      messageType;
  final String? model;
  final String? originalEventId;
  const TranslationCacheKey({
    required this.userId,
    required this.roomId,
    required this.eventId,
    required this.source,
    required this.sourceLanguage,
    required this.targetLanguage,
    required this.messageType,
    this.model,
    this.originalEventId,
  });

  List<String> identity(String source) => [source, targetLanguage];
  String aad(String translationId) =>
      jsonEncode([5, translationId, targetLanguage]);
  String get referenceKey =>
      jsonEncode(['translation', roomId, eventId, targetLanguage]);
}

enum TranslationCacheLookupStatus { hit, miss, unavailable }

class TranslationCacheWriteInvalidated extends StateError {
  TranslationCacheWriteInvalidated()
    : super('Translation cache write invalidated');
}

class TranslationCacheTicket {
  final String referenceKey;
  final int epoch;
  final String generation;
  final String storeId;
  const TranslationCacheTicket(
    this.referenceKey,
    this.epoch,
    this.generation, [
    this.storeId = '',
  ]);
}

class TranslationCacheLookup {
  final TranslationCacheLookupStatus status;
  final String? translation;
  final TranslationCacheTicket? ticket;
  const TranslationCacheLookup(this.status, {this.translation, this.ticket});
  static const unavailable = TranslationCacheLookup(
    TranslationCacheLookupStatus.unavailable,
  );
}

enum TranslationLocalSourceStatus { valid, obsolete, unavailable }

class TranslationLocalSource {
  final TranslationLocalSourceStatus status;
  final String? source;
  final String? originalEventId;
  final DateTime? messageTimestamp;
  final String? userId;
  const TranslationLocalSource.valid(
    String value, {
    this.originalEventId,
    this.messageTimestamp,
    this.userId,
  }) : status = TranslationLocalSourceStatus.valid,
       source = value;
  static const obsolete = TranslationLocalSource._(
    TranslationLocalSourceStatus.obsolete,
  );
  static const unavailable = TranslationLocalSource._(
    TranslationLocalSourceStatus.unavailable,
  );
  const TranslationLocalSource._(this.status)
    : source = null,
      originalEventId = null,
      messageTimestamp = null,
      userId = null;
}

typedef TranslationSourceResolver =
    Future<TranslationLocalSource> Function(
      String userId,
      String roomId,
      String eventId,
    );

typedef MessagePreviewKey = ({String roomId, String eventId, String variant});
typedef MessagePreview = ({String signature, int cutoff, int foldedLines});

class TranslationCacheExportReference {
  final String referenceKey, userId, roomId, eventId;
  final TranslationCacheKey _key;
  final String _contentKey, _generation, _storeId;
  final int _epoch, _safetyEpoch;

  TranslationCacheExportReference._(
    TranslationCacheKey key, {
    required String contentKey,
    required String generation,
    required String storeId,
    required int epoch,
    required int safetyEpoch,
  }) : referenceKey = key.referenceKey,
       userId = key.userId,
       roomId = key.roomId,
       eventId = key.eventId,
       _key = key,
       _contentKey = contentKey,
       _generation = generation,
       _storeId = storeId,
       _epoch = epoch,
       _safetyEpoch = safetyEpoch;
}

class TranslationCacheExportEntry {
  final TranslationCacheExportReference reference;
  final TranslationCacheKey key;
  final String translation;
  final DateTime? writtenAt;
  final DateTime messageTimestamp;

  const TranslationCacheExportEntry({
    required this.reference,
    required this.key,
    required this.translation,
    required this.writtenAt,
    required this.messageTimestamp,
  });
}

class TranslationCacheExportPage {
  final List<TranslationCacheExportEntry> entries;
  final Object? nextCursor;

  const TranslationCacheExportPage({required this.entries, this.nextCursor});
}

class TranslationCacheCleanupResult {
  final int checked, retained, deleted;
  final bool cacheExisted;
  const TranslationCacheCleanupResult({
    required this.checked,
    required this.retained,
    required this.deleted,
    required this.cacheExisted,
  });
  static const notFound = TranslationCacheCleanupResult(
    checked: 0,
    retained: 0,
    deleted: 0,
    cacheExisted: false,
  );
}

class TranslationCache {
  static const _masterKeyName = 'chat.fluffy.translation.cache_master_key';
  final TranslationSecretStore secrets;
  final TranslationCacheBackend backend;
  TranslationPreferences? safetyPreferences;
  Uint8List? _masterKey;
  Uint8List? _idKey;
  String? _databasePassword;
  final Future<String?> Function()? _readDatabasePassword;
  final TranslationCacheBackend? _legacyBackend;
  final TranslationCacheBackend? _previousBackend;
  Future<void> _operationTail = Future.value();
  final _epochs = <String, int>{};
  List<CacheRow> _pending = [];
  bool _pendingLoaded = false;
  bool _formatChecked = false;
  bool _disposed = false;
  int _safetyEpoch = 0;
  final _previews = <MessagePreviewKey, MessagePreview?>{};
  final _previewReads = <MessagePreviewKey>{};
  final _previewWrites = <MessagePreviewKey, MessagePreview>{};
  bool _previewFlushScheduled = false;
  TranslationCache(
    this.secrets, [
    TranslationCacheBackend? backend,
    TranslationCacheBackend? legacyBackend,
    Future<String?> Function()? readDatabasePassword,
    TranslationCacheBackend? previousBackend,
  ]) : backend = backend ?? createTranslationCacheBackend(),
       _legacyBackend =
           legacyBackend ??
           (backend == null
               ? createTranslationCacheBackend(legacy: true)
               : null),
       _previousBackend =
           previousBackend ??
           (backend == null
               ? createTranslationCacheBackend(previous: true)
               : null),
       _readDatabasePassword =
           readDatabasePassword ??
           (backend == null && !kIsWeb ? translationDatabasePassword : null);

  Stream<void> get externalChanges => backend.externalChanges;

  static String _previewKey(MessagePreviewKey key) =>
      jsonEncode(['preview', key.roomId, key.eventId, key.variant]);

  MessagePreview? messagePreview(MessagePreviewKey key) {
    if (_disposed || !backend.supported) return null;
    if (!_previews.containsKey(key)) {
      _previewReads.add(key);
      _schedulePreviews();
      return null;
    }
    final preview = _previews.remove(key);
    _previews[key] = preview;
    return preview;
  }

  void prefetchMessagePreviews(String roomId, Iterable<String> eventIds) {
    if (_disposed || !backend.supported) return;
    for (final id in eventIds) {
      for (final variant in ['original', 'translated']) {
        final key = (roomId: roomId, eventId: id, variant: variant);
        if (!_previews.containsKey(key)) _previewReads.add(key);
      }
    }
    if (_previewReads.isNotEmpty) _schedulePreviews();
  }

  Future<void> warmMessagePreviews() => _serialized(() async {
    if (!backend.supported) return;
    try {
      if (!await _openExisting()) return;
      await _replayPending();
      final rows = await backend.transaction(
        (tx) => tx.query(
          CacheStore.messageMetadata,
          index: 'kind',
          equals: ['preview'],
          limit: 512,
        ),
      );
      for (final row in rows) {
        if (jsonDecode(cacheString(row, 'cache_key')) case [
          'preview',
          final String roomId,
          final String eventId,
          final String variant,
        ]) {
          _loadPreview((
            roomId: roomId,
            eventId: eventId,
            variant: variant,
          ), row);
        }
      }
    } catch (_) {
      // Layout can calculate previews even when persistent storage is unavailable.
    }
  });

  void rememberMessagePreview(MessagePreviewKey key, MessagePreview preview) {
    if (_disposed || !backend.supported || _previews[key] == preview) return;
    _previewReads.remove(key);
    _rememberPreview(key, preview);
    _previewWrites[key] = preview;
    _schedulePreviews();
  }

  void _rememberPreview(MessagePreviewKey key, MessagePreview? preview) {
    _previews.remove(key);
    _previews[key] = preview;
    if (_previews.length > 512) _previews.remove(_previews.keys.first);
  }

  void _loadPreview(MessagePreviewKey key, CacheRow? row) {
    if (_previews.containsKey(key)) return;
    final cutoff = int.tryParse(cacheString(row ?? {}, 'cutoff'));
    final lines = int.tryParse(cacheString(row ?? {}, 'folded_lines'));
    _rememberPreview(
      key,
      cutoff != null && cutoff > 0 && lines != null && lines > 0
          ? (
              signature: cacheString(row!, 'layout_signature'),
              cutoff: cutoff,
              foldedLines: lines,
            )
          : null,
    );
  }

  void _schedulePreviews() {
    if (_previewFlushScheduled) return;
    _previewFlushScheduled = true;
    scheduleMicrotask(_flushPreviews);
  }

  Future<void> _flushPreviews() async {
    try {
      await _serialized(() async {
        while (!_disposed &&
            (_previewReads.isNotEmpty || _previewWrites.isNotEmpty)) {
          final reads = _previewReads.take(100).toList();
          final writes = {
            for (final key in _previewWrites.keys.take(100))
              key: _previewWrites[key]!,
          };
          _previewReads.removeAll(reads);
          for (final key in writes.keys) {
            _previewWrites.remove(key);
          }
          if (!await _openExisting()) {
            if (writes.isEmpty) {
              for (final key in reads) {
                if (!_previews.containsKey(key)) _rememberPreview(key, null);
              }
              continue;
            }
            final master =
                await _loadExistingMasterKey() ?? await _createMasterKey();
            await backend.openOrCreate(_databaseKey(master));
            _formatChecked = true;
          }
          await _replayPending();
          await backend.transaction((tx) async {
            final rows = await tx.getMany(
              CacheStore.messageMetadata,
              reads.map(_previewKey).toSet(),
            );
            for (final key in reads) {
              _loadPreview(key, rows[_previewKey(key)]);
            }
            for (final entry in writes.entries) {
              final key = entry.key;
              final value = entry.value;
              if (_previews[key] != value) continue;
              await tx.put(CacheStore.messageMetadata, {
                'cache_key': _previewKey(key),
                'kind': 'preview',
                'room_id': key.roomId,
                'event_id': key.eventId,
                'original_event_id': key.eventId,
                'content_key': '',
                'source_language': '',
                'target_language': '',
                'message_type': '',
                'layout_signature': value.signature,
                'cutoff': value.cutoff.toString(),
                'folded_lines': value.foldedLines.toString(),
              });
            }
          }, write: writes.isNotEmpty);
        }
      });
    } catch (_) {
      _previewReads.clear();
      _previewWrites.clear();
    } finally {
      _previewFlushScheduled = false;
      if (!_disposed &&
          (_previewReads.isNotEmpty || _previewWrites.isNotEmpty)) {
        _schedulePreviews();
      }
    }
  }

  void _forgetPreviews(String roomId, [String? eventId]) {
    bool matches(MessagePreviewKey key) =>
        key.roomId == roomId && (eventId == null || key.eventId == eventId);
    _previews.removeWhere((key, _) => matches(key));
    _previewReads.removeWhere(matches);
    _previewWrites.removeWhere((key, _) => matches(key));
  }

  Future<void> refreshSafetyState() => _serialized(() async {
    _masterKey = null;
    _idKey = null;
    _databasePassword = null;
    _formatChecked = false;
    await backend.close();
    await _loadPending(refresh: true);
  });

  Future<bool> needsUpgrade() => _serialized(() async {
    if (!backend.supported) return false;
    final legacy = _legacyBackend;
    if (legacy != null && await legacy.exists()) return true;
    if (await _previousBackend?.exists() ?? false) return true;
    if (!await _openExisting(checkFormat: false)) return false;
    final needed = await backend.needsUpgrade();
    _formatChecked = !needed;
    return needed;
  });

  Future<String?> read(TranslationCacheKey key) async =>
      (await lookup(key)).translation;

  final _lookups =
      <(TranslationCacheKey, int, int, Completer<TranslationCacheLookup>)>[];
  bool _lookupScheduled = false;

  Future<TranslationCacheLookup> lookup(TranslationCacheKey key) {
    if (_disposed) return Future.value(TranslationCacheLookup.unavailable);
    final completion = Completer<TranslationCacheLookup>();
    _lookups.add((key, _epoch(key), _safetyEpoch, completion));
    if (!_lookupScheduled) {
      _lookupScheduled = true;
      scheduleMicrotask(_flushLookups);
    }
    return completion.future;
  }

  Future<void> _flushLookups() async {
    while (_lookups.isNotEmpty) {
      final queued = _lookups.take(100).toList();
      _lookups.removeRange(0, queued.length);
      final batch = queued
          .where(
            (item) => item.$2 == _epoch(item.$1) && item.$3 == _safetyEpoch,
          )
          .toList();
      for (final item in queued.where((item) => !batch.contains(item))) {
        item.$4.complete(TranslationCacheLookup.unavailable);
      }
      try {
        final results = await lookupAll(batch.map((item) => item.$1));
        for (var i = 0; i < batch.length; i++) {
          batch[i].$4.complete(results[i]);
        }
      } catch (error, stack) {
        if (error is! TranslationCacheWriteInvalidated && !_disposed) {
          logTranslationCacheFailure('read', error);
        }
        for (final item in batch) {
          item.$4.completeError(error, stack);
        }
      }
    }
    _lookupScheduled = false;
  }

  Future<List<TranslationCacheLookup>> lookupAll(
    Iterable<TranslationCacheKey> keys,
  ) {
    final items = keys.toList();
    if (_disposed) {
      return Future.value([
        for (final _ in items) TranslationCacheLookup.unavailable,
      ]);
    }
    if (items.isEmpty) return Future.value([]);
    if (items.length > 100) {
      throw ArgumentError('A cache lookup batch cannot exceed 100 entries');
    }
    final epochs = [for (final key in items) _epoch(key)];
    final safetyEpoch = _safetyEpoch;
    return _serialized(() async {
      final results = List.filled(
        items.length,
        TranslationCacheLookup.unavailable,
      );
      bool current(int i) =>
          !_disposed &&
          safetyEpoch == _safetyEpoch &&
          _epoch(items[i]) == epochs[i];
      try {
        if (!await _openExisting()) {
          for (var i = 0; i < items.length; i++) {
            if (!current(i)) continue;
            results[i] = TranslationCacheLookup(
              TranslationCacheLookupStatus.miss,
              ticket: TranslationCacheTicket(
                items[i].referenceKey,
                epochs[i],
                '',
              ),
            );
          }
          return results;
        }
        await _replayPending();
        final active = [
          for (var i = 0; i < items.length; i++)
            if (current(i)) i,
        ];
        while (active.isNotEmpty) {
          try {
            final batch = await backend.transaction((tx) async {
              final values = await _readBatch(tx, [
                for (final i in active) items[i],
              ]);
              // Roll back obsolete references and retry surviving rows.
              if (!active.every(current)) {
                throw TranslationCacheWriteInvalidated();
              }
              return values;
            }, write: true);
            for (var j = 0; j < active.length; j++) {
              final i = active[j];
              if (current(i)) results[i] = batch[j];
            }
            break;
          } on TranslationCacheWriteInvalidated {
            if (active.every(current)) rethrow;
            active.removeWhere((i) => !current(i));
          }
        }
      } catch (error) {
        if (error is! TranslationCacheWriteInvalidated && !_disposed) {
          logTranslationCacheFailure('read', error);
        }
      }
      return results;
    });
  }

  Future<List<TranslationCacheLookup>> _readBatch(
    TranslationCacheTransaction tx,
    List<TranslationCacheKey> items,
  ) async {
    final storeId = await _storeId(tx);
    final ids = items.map(_translationId).toList(growable: false);
    final scopes = [
      for (var i = 0; i < items.length; i++) _revisionScopes(items[i], ids[i]),
    ];
    final rows = await Future.wait([
      tx.getMany(CacheStore.sharedContents, ids.toSet()),
      tx.getMany(CacheStore.revisions, {for (final group in scopes) ...group}),
      tx.getMany(CacheStore.messageMetadata, {
        for (final key in items) key.referenceKey,
      }),
    ]);
    final contents = rows.first;
    final revisions = rows[1];
    final references = rows[2];
    final texts = <String, String?>{};
    final results = <TranslationCacheLookup>[];
    for (var i = 0; i < items.length; i++) {
      final key = items[i];
      final id = ids[i];
      final text = texts.putIfAbsent(id, () {
        final content = contents[id];
        if (content == null) return null;
        try {
          return _readContent(_masterKey!, key, content);
        } catch (_) {
          // Corrupt content is never returned as a cache hit.
          return null;
        }
      });
      final ticket = TranslationCacheTicket(
        key.referenceKey,
        _epoch(key),
        _encodeGeneration([
          for (final scope in scopes[i])
            cacheString(revisions[scope] ?? {}, 'value'),
        ]),
        storeId,
      );
      final detached = await _attachReference(
        tx,
        key,
        id,
        references: references,
      );
      if (detached != null) {
        contents.remove(detached);
        texts.remove(detached);
      }
      results.add(
        TranslationCacheLookup(
          text == null
              ? TranslationCacheLookupStatus.miss
              : TranslationCacheLookupStatus.hit,
          translation: text,
          ticket: ticket,
        ),
      );
    }
    return results;
  }

  Future<TranslationCacheTicket> clearForRefresh(
    TranslationCacheKey key,
    TranslationCacheTicket ticket, {
    required bool Function() isValid,
  }) {
    final safetyEpoch = _safetyEpoch;
    bool current() =>
        !_disposed &&
        isValid() &&
        safetyEpoch == _safetyEpoch &&
        ticket.referenceKey == key.referenceKey &&
        ticket.epoch == _epoch(key);

    return _serialized(() async {
      if (!current()) throw TranslationCacheWriteInvalidated();
      if (!await _openExisting()) {
        if (!current() || ticket.storeId.isNotEmpty) {
          throw TranslationCacheWriteInvalidated();
        }
        return ticket;
      }
      await _replayPending();
      final id = _translationId(key);
      final contentScope = _scope('content', [id]);
      final updatedTicket = await backend.transaction((tx) async {
        final storeId = await _storeId(tx);
        if (!current() || !await _ticketMatches(tx, key, id, storeId, ticket)) {
          throw TranslationCacheWriteInvalidated();
        }
        await tx.delete(CacheStore.sharedContents, id);
        await _revise(tx, contentScope);
        final generation = await _generation(tx, key, id);
        if (!current()) throw TranslationCacheWriteInvalidated();
        return TranslationCacheTicket(
          ticket.referenceKey,
          ticket.epoch,
          generation,
          storeId,
        );
      }, write: true);
      _bumpEpoch(contentScope);
      return updatedTicket;
    });
  }

  Future<void> write(
    TranslationCacheKey key,
    String translation, {
    bool Function()? isValid,
    TranslationCacheTicket? ticket,
  }) => writeAll(
    {key: translation},
    isValid: isValid,
    tickets: ticket == null ? null : {key: ticket},
  );

  final _writes = <_CacheWrite>[];
  bool _writeScheduled = false;

  Future<void> writeAll(
    Map<TranslationCacheKey, String> translations, {
    bool Function()? isValid,
    Map<TranslationCacheKey, TranslationCacheTicket>? tickets,
    Map<TranslationCacheKey, bool Function()>? validators,
  }) {
    final futures = <Future<void>>[];
    for (final entry in translations.entries) {
      final item = _CacheWrite(
        entry.key,
        entry.value,
        tickets?[entry.key],
        _epoch(entry.key),
        _safetyEpoch,
        () =>
            isValid?.call() != false && validators?[entry.key]?.call() != false,
      );
      _writes.add(item);
      futures.add(item.completion.future);
    }
    if (_writes.isNotEmpty && !_writeScheduled) {
      _writeScheduled = true;
      scheduleMicrotask(_flushWrites);
    }
    return Future.wait(futures).then((_) {});
  }

  bool _writeCurrent(_CacheWrite item) =>
      !_disposed &&
      item.isValid() &&
      item.epoch == _epoch(item.key) &&
      item.safetyEpoch == _safetyEpoch &&
      (item.ticket == null ||
          (item.ticket!.referenceKey == item.key.referenceKey &&
              item.ticket!.epoch == item.epoch));

  Future<void> _flushWrites() async {
    while (_writes.isNotEmpty) {
      final batch = _writes.take(100).toList();
      _writes.removeRange(0, batch.length);
      try {
        final rejected = await _serialized(() async {
          while (true) {
            try {
              return await _commitWrites(batch);
            } on TranslationCacheWriteInvalidated {
              if (batch.every(_writeCurrent)) rethrow;
            }
          }
        });
        for (final item in batch) {
          if (rejected.contains(item)) {
            item.completion.completeError(TranslationCacheWriteInvalidated());
            continue;
          }
          item.completion.complete();
        }
      } catch (error, stack) {
        for (final item in batch) {
          item.completion.completeError(error, stack);
        }
      }
    }
    _writeScheduled = false;
  }

  /// An empty page can still have a cursor when all rows in it were invalid.
  Future<TranslationCacheExportPage> exportPage(
    TranslationSourceResolver resolver, {
    Object? after,
    int pageSize = 200,
    bool Function()? isValid,
  }) => _serialized(() async {
    if (isValid?.call() == false || !await _openExisting()) {
      return const TranslationCacheExportPage(entries: []);
    }
    await _replayPending();
    final limit = pageSize.clamp(1, 200);
    final snapshot = await backend.transaction((tx) async {
      final rows = await tx.query(
        CacheStore.messageMetadata,
        index: 'kind',
        equals: ['translation'],
        after: after,
        limit: limit,
      );
      final storeId = cacheString(
        await tx.get(CacheStore.metadata, 'store_id') ?? {},
        'value',
      );
      final references = <TranslationCacheExportReference>[];
      for (final row in rows) {
        final key = _keyFromReference(
          row,
          TranslationLocalSource.valid(
            '',
            originalEventId: cacheString(row, 'original_event_id'),
          ),
        );
        if (key.roomId.isEmpty || key.eventId.isEmpty) {
          continue;
        }
        final contentKey = cacheString(row, 'content_key');
        references.add(
          TranslationCacheExportReference._(
            key,
            contentKey: contentKey,
            generation: await _generation(tx, key, contentKey),
            storeId: storeId,
            epoch: _exportEpoch(key, contentKey),
            safetyEpoch: _safetyEpoch,
          ),
        );
      }
      return (
        references: references,
        nextCursor: rows.length == limit ? rows.last['_cursor'] : null,
      );
    });
    final entries = <TranslationCacheExportEntry>[];
    for (final reference in snapshot.references) {
      if (isValid?.call() == false) break;
      final entry = await _readExportEntry(reference, resolver, isValid);
      if (entry != null) entries.add(entry);
    }
    return TranslationCacheExportPage(
      entries: List.unmodifiable(entries),
      nextCursor: snapshot.nextCursor,
    );
  });

  /// Never use the earlier scan's plaintext directly for a later upload.
  Future<TranslationCacheExportEntry?> refreshExportEntry(
    TranslationCacheExportReference reference,
    TranslationSourceResolver resolver, {
    bool Function()? isValid,
  }) => _serialized(() async {
    if (isValid?.call() == false || !await _openExisting()) return null;
    await _replayPending();
    return _readExportEntry(reference, resolver, isValid);
  });

  /// Persisted changes from other contexts require [refreshExportEntry].
  bool isExportReferenceCurrent(TranslationCacheExportReference reference) =>
      reference._safetyEpoch == _safetyEpoch &&
      reference._epoch == _exportEpoch(reference._key, reference._contentKey);

  Future<TranslationCacheExportEntry?> _readExportEntry(
    TranslationCacheExportReference reference,
    TranslationSourceResolver resolver,
    bool Function()? isValid,
  ) async {
    bool current() =>
        isValid?.call() != false && isExportReferenceCurrent(reference);
    if (!current()) return null;
    final TranslationLocalSource source;
    try {
      source = await resolver(
        reference.userId,
        reference.roomId,
        reference.eventId,
      );
    } catch (_) {
      return null;
    }
    if (!current() ||
        source.status != TranslationLocalSourceStatus.valid ||
        source.source == null ||
        source.source!.isEmpty ||
        source.messageTimestamp == null) {
      return null;
    }
    return backend.transaction((tx) async {
      final row = await tx.get(
        CacheStore.messageMetadata,
        reference.referenceKey,
      );
      if (row == null ||
          cacheString(row, 'content_key') != reference._contentKey ||
          cacheString(row, 'original_event_id') !=
              reference._key.originalEventId ||
          cacheString(
                await tx.get(CacheStore.metadata, 'store_id') ?? {},
                'value',
              ) !=
              reference._storeId ||
          await _generation(tx, reference._key, reference._contentKey) !=
              reference._generation) {
        return null;
      }
      final originalId = source.originalEventId;
      if (originalId != null && originalId != reference._key.originalEventId) {
        return null;
      }
      final key = _keyFromReference(
        row,
        TranslationLocalSource.valid(
          source.source!,
          originalEventId: originalId ?? reference._key.originalEventId,
          userId: source.userId ?? reference.userId,
        ),
      );
      if (key.referenceKey != reference.referenceKey) return null;
      final content = await tx.get(
        CacheStore.sharedContents,
        reference._contentKey,
      );
      if (content == null) return null;
      final ({String text, DateTime? writtenAt}) decoded;
      try {
        decoded = _readContentPayload(_masterKey!, key, content);
      } catch (_) {
        // Corrupt and obsolete rows remain local for the normal cleanup flow.
        return null;
      }
      if (!current() || decoded.text.trim().isEmpty) return null;
      return TranslationCacheExportEntry(
        reference: TranslationCacheExportReference._(
          key,
          contentKey: reference._contentKey,
          generation: reference._generation,
          storeId: reference._storeId,
          epoch: reference._epoch,
          safetyEpoch: reference._safetyEpoch,
        ),
        key: key,
        translation: decoded.text,
        writtenAt: decoded.writtenAt,
        messageTimestamp: source.messageTimestamp!,
      );
    });
  }

  Future<Set<_CacheWrite>> _commitWrites(List<_CacheWrite> batch) async {
    final rejected = {
      for (final item in batch)
        if (!_writeCurrent(item)) item,
    };
    if (rejected.length == batch.length) return rejected;
    var createdKey = false;
    var createdDatabase = false;
    try {
      final existed = await backend.exists();
      if (!existed) {
        _masterKey = null;
        _idKey = null;
        _formatChecked = false;
      }
      final existingMaster = await _loadExistingMasterKey();
      if (existed && existingMaster == null) {
        throw StateError('Translation cache key unavailable');
      }
      final master =
          existingMaster ??
          await (() {
            createdKey = true;
            return _createMasterKey();
          })();
      if (existed && !await _openExisting()) {
        throw StateError('Translation cache disappeared');
      }
      if (!existed) {
        createdDatabase = true;
        await backend.openOrCreate(_databaseKey(master));
        _formatChecked = true;
      }
      await _replayPending();
      final prepared = {
        for (final item in batch)
          if (!rejected.contains(item) && _writeCurrent(item))
            item: _encodeContent(master, item.key, item.text),
      };
      if (prepared.isEmpty) throw TranslationCacheWriteInvalidated();
      await backend.transaction(
        (tx) async {
          final storeId = await _storeId(tx);
          final accepted = <_CacheWrite>[];
          for (final item in batch) {
            final key = item.key;
            final ticket = item.ticket;
            final row = prepared[item];
            if (row == null ||
                !_writeCurrent(item) ||
                (ticket != null &&
                    !await _ticketMatches(
                      tx,
                      key,
                      cacheString(row, 'cache_key'),
                      storeId,
                      ticket,
                    ))) {
              rejected.add(item);
              continue;
            }
            await tx.put(CacheStore.sharedContents, row);
            await _attachReference(tx, key, cacheString(row, 'cache_key'));
            if (_legacyBackend != null &&
                await tx.get(CacheStore.metadata, 'migration_pending') !=
                    null) {
              await tx.put(CacheStore.metadata, {
                'cache_key': jsonEncode(['upgrade_rank', row['cache_key']]),
                'value': '~',
              });
            }
            accepted.add(item);
          }
          if (accepted.any((item) => !_writeCurrent(item))) {
            throw TranslationCacheWriteInvalidated();
          }
        },
        write: true,
        notify: true,
      );
      return rejected;
    } catch (_) {
      if (createdDatabase) {
        try {
          final empty = await backend.transaction(
            (tx) async =>
                await tx.count(CacheStore.sharedContents) == 0 &&
                await tx.count(CacheStore.messageMetadata) == 0 &&
                await tx.count(CacheStore.revisions) == 0,
          );
          if (empty) {
            await backend.deleteIfExists();
            _formatChecked = false;
          }
        } catch (_) {}
      }
      if (createdKey &&
          _readDatabasePassword == null &&
          !await backend.exists()) {
        await secrets.delete(_masterKeyName);
        _masterKey = null;
        _idKey = null;
      }
      rethrow;
    }
  }

  Future<void> invalidateEventIfExists(String roomId, String eventId) {
    _bumpEpoch(_scope('event', [roomId, eventId]));
    _forgetPreviews(roomId, eventId);
    return _serialized(
      () => _safeCleanup({'room_id': roomId, 'event_id': eventId}),
    );
  }

  Future<void> invalidateRoomIfExists(String roomId) {
    _bumpEpoch(_scope('room', [roomId]));
    _forgetPreviews(roomId);
    return _serialized(() => _safeCleanup({'room_id': roomId}));
  }

  Future<void> _loadPending({bool refresh = false}) async {
    if (_pendingLoaded && !refresh) return;
    if (refresh) await safetyPreferences?.store.reload();
    final merged = {
      for (final row in [
        ..._pending,
        ...?safetyPreferences?.pendingCacheCleanup,
      ])
        jsonEncode(row): row,
    };
    _pending = merged.values.toList();
    _pendingLoaded = true;
  }

  Future<void> _savePending() =>
      safetyPreferences?.setPendingCacheCleanup(_pending) ??
      Future<void>.value();

  Future<void> _safeCleanup(CacheRow identifier) async {
    identifier = {...identifier, 'id': base64UrlEncode(_randomBytes(12))};
    try {
      if (!await backend.exists() &&
          !(await _previousBackend?.exists() ?? false) &&
          !(await _legacyBackend?.exists() ?? false)) {
        return;
      }
    } catch (_) {
      _pending.add(identifier);
      try {
        await _loadPending(refresh: true);
        await _savePending();
        backend.signalInvalidation();
      } catch (_) {}
      return;
    }
    _pending.add(identifier);
    try {
      await _loadPending(refresh: true);
      await _savePending();
      backend.signalInvalidation();
      if (!await _openExisting()) return;
      await _replayPending();
    } catch (_) {
      // Retry persistent cleanup before serving another cache hit.
    }
  }

  Future<void> _replayPending() async {
    await _loadPending(refresh: true);
    for (final item in List<CacheRow>.of(_pending)) {
      await backend.transaction(
        (tx) => _cleanup(tx, item),
        write: true,
        notify: true,
      );
      _pending.remove(item);
      await _savePending();
    }
  }

  Future<void> _cleanup(TranslationCacheTransaction tx, CacheRow item) async {
    final room = cacheString(item, 'room_id');
    final event = cacheString(item, 'event_id');
    if (item['suspended'] == true ||
        (room.isEmpty && cacheString(item, 'user_id').isEmpty)) {
      throw StateError('Translation cleanup identifiers unavailable');
    }
    if (event.isNotEmpty) {
      final roots = <String>{event};
      Object? cursor;
      while (true) {
        final direct = await tx.query(
          CacheStore.messageMetadata,
          index: 'event',
          equals: [room, event],
          after: cursor,
        );
        if (direct.isEmpty) break;
        for (final reference in direct) {
          final root = cacheString(reference, 'original_event_id');
          if (root.isNotEmpty) roots.add(root);
        }
        cursor = direct.last['_cursor'];
      }
      for (final root in roots) {
        await _revise(tx, _scope('event', [room, root]));
        await _detachMatching(tx, 'event', [room, root], reviseEvents: true);
        await _detachMatching(tx, 'root', [room, root], reviseEvents: true);
      }
      return;
    }
    if (cacheString(item, 'user_id').isNotEmpty) return;
    await _revise(tx, _scope('room', [room]));
    await _detachMatching(tx, 'room', [room]);
  }

  static Future<void> _revise(TranslationCacheTransaction tx, String scope) =>
      tx.put(CacheStore.revisions, {
        'cache_key': scope,
        'value': base64UrlEncode(_randomBytes(18)),
      });

  static Future<void> _detachMatching(
    TranslationCacheTransaction tx,
    String index,
    List<String> equals, {
    bool reviseEvents = false,
  }) async {
    Object? cursor;
    while (true) {
      final rows = await tx.query(
        CacheStore.messageMetadata,
        index: index,
        equals: equals,
        after: cursor,
      );
      if (rows.isEmpty) return;
      for (final row in rows) {
        if (reviseEvents) {
          await _revise(
            tx,
            _scope('event', [
              cacheString(row, 'room_id'),
              cacheString(row, 'event_id'),
            ]),
          );
        }
        await _detachReference(tx, row);
      }
      cursor = rows.last['_cursor'];
    }
  }

  static Future<String?> _detachReference(
    TranslationCacheTransaction tx,
    CacheRow reference,
  ) async {
    await tx.delete(
      CacheStore.messageMetadata,
      cacheString(reference, 'cache_key'),
    );
    final contentKey = cacheString(reference, 'content_key');
    if (contentKey.isEmpty) return null;
    if ((await tx.query(
      CacheStore.messageMetadata,
      index: 'content',
      equals: [contentKey],
      limit: 1,
    )).isEmpty) {
      await tx.delete(CacheStore.sharedContents, contentKey);
      return contentKey;
    }
    return null;
  }

  static Future<String?> _attachReference(
    TranslationCacheTransaction tx,
    TranslationCacheKey key,
    String contentKey, {
    Map<String, CacheRow>? references,
  }) async {
    final existing = references == null
        ? await tx.get(CacheStore.messageMetadata, key.referenceKey)
        : references[key.referenceKey];
    String? detached;
    if (existing != null && existing['content_key'] != contentKey) {
      detached = await _detachReference(tx, existing);
    }
    final original = cacheString(existing ?? {}, 'original_event_id');
    final originalId =
        key.originalEventId ?? (original.isEmpty ? key.eventId : original);
    if (existing != null &&
        existing['content_key'] == contentKey &&
        existing['original_event_id'] == originalId &&
        existing['source_language'] == key.sourceLanguage &&
        existing['message_type'] == key.messageType) {
      return null;
    }
    final row = {
      'cache_key': key.referenceKey,
      'kind': 'translation',
      'room_id': key.roomId,
      'event_id': key.eventId,
      'source_language': key.sourceLanguage,
      'target_language': key.targetLanguage,
      'message_type': key.messageType,
      'content_key': contentKey,
      'original_event_id': originalId,
      'layout_signature': '',
      'cutoff': '',
      'folded_lines': '',
    };
    await tx.put(CacheStore.messageMetadata, row);
    references?[key.referenceKey] = row;
    return detached;
  }

  Future<TranslationCacheCleanupResult> cleanInvalid(
    TranslationSourceResolver localSource, {
    int pageSize = 200,
  }) => _serialized(() async {
    if (!await _openExisting()) return TranslationCacheCleanupResult.notFound;
    await _replayPending();
    var checked = 0, retained = 0, deleted = 0;
    Object? cursor;
    while (true) {
      final rows = await backend.transaction(
        (tx) => tx.query(
          CacheStore.messageMetadata,
          index: 'kind',
          equals: ['translation'],
          after: cursor,
          limit: pageSize.clamp(1, 200),
        ),
      );
      if (rows.isEmpty) break;
      for (final row in rows) {
        checked++;
        TranslationLocalSource source;
        try {
          source = await localSource(
            '',
            cacheString(row, 'room_id'),
            cacheString(row, 'event_id'),
          );
        } catch (_) {
          source = TranslationLocalSource.unavailable;
        }
        if (source.status == TranslationLocalSourceStatus.unavailable) {
          retained++;
          continue;
        }
        var valid = source.status == TranslationLocalSourceStatus.valid;
        if (valid) {
          final content = await backend.transaction(
            (tx) => tx.get(
              CacheStore.sharedContents,
              cacheString(row, 'content_key'),
            ),
          );
          try {
            if (content == null) throw const FormatException();
            _readContent(_masterKey!, _keyFromReference(row, source), content);
          } catch (_) {
            valid = false;
          }
        }
        if (valid) {
          retained++;
          continue;
        }
        await backend.transaction(
          (tx) async {
            await _revise(
              tx,
              _scope('event', [
                cacheString(row, 'room_id'),
                cacheString(row, 'event_id'),
              ]),
            );
            await _detachReference(tx, row);
          },
          write: true,
          notify: true,
        );
        deleted++;
      }
      cursor = rows.last['_cursor'];
    }
    return TranslationCacheCleanupResult(
      checked: checked,
      retained: retained,
      deleted: deleted,
      cacheExisted: true,
    );
  });

  Future<void> upgrade(
    TranslationSourceResolver localSource, {
    Iterable<String> userIds = const [],
    int pageSize = 200,
  }) => _serialized(() async {
    final legacy = _legacyBackend;
    if (legacy != null && await legacy.exists()) {
      Future<void> migrate() =>
          _upgradeLegacy(legacy, localSource, userIds, pageSize);
      if (kIsWeb) {
        await migrate();
      } else {
        await legacy.coordinated(migrate);
      }
    }
    final previous = _previousBackend;
    if (previous != null && await previous.exists()) {
      Future<void> migrate() => _upgradeV5(previous, localSource, pageSize);
      if (kIsWeb) {
        await migrate();
      } else {
        await previous.coordinated(migrate);
      }
    }
  });

  Future<void> _upgradeV5(
    TranslationCacheBackend previous,
    TranslationSourceResolver localSource,
    int pageSize,
  ) async {
    final master = await _loadExistingMasterKey();
    if (master == null) throw StateError('Translation cache key unavailable');
    final databaseKey = _databaseKey(master);
    if (!await previous.openExisting(databaseKey)) return;
    try {
      final marker = await previous.transaction(
        (tx) => tx.get(CacheStore.metadata, 'format'),
      );
      if (marker?['value'] != '5') {
        throw StateError('Invalid v5 translation cache format');
      }
      await backend.openOrCreate(databaseKey);
      if (await backend.needsUpgrade()) {
        throw StateError('Invalid extension cache schema');
      }
      _formatChecked = true;
      const progressKey = 'migration_v5';
      final progress = await backend.transaction(
        (tx) => tx.get(CacheStore.metadata, progressKey),
      );
      var cursor = progress == null ? null : progress['value'];
      while (cursor != '') {
        final page = await previous.transaction((tx) async {
          final refs = await tx.query(
            CacheStore.messageRefs,
            after: cursor,
            limit: pageSize.clamp(1, 200),
          );
          final contents = await tx.getMany(CacheStore.sharedContents, {
            for (final row in refs) cacheString(row, 'content_key'),
          });
          return (refs: refs, contents: contents);
        });
        final validated = <String, (TranslationCacheKey, CacheRow)>{};
        for (final row in page.refs) {
          final content = page.contents[cacheString(row, 'content_key')];
          if (content == null) continue;
          final source = await localSource(
            '',
            cacheString(row, 'room_id'),
            cacheString(row, 'event_id'),
          );
          if (source.status != TranslationLocalSourceStatus.valid ||
              source.source == null) {
            continue;
          }
          final key = _keyFromReference(row, source);
          try {
            _readContent(master, key, content);
          } catch (_) {
            continue;
          }
          validated[key.referenceKey] = (key, content);
        }
        cursor = page.refs.isEmpty ? '' : page.refs.last['_cursor']! as String;
        await backend.transaction((tx) async {
          for (final (key, content) in validated.values) {
            final id = cacheString(content, 'cache_key');
            await tx.put(CacheStore.sharedContents, content);
            await _attachReference(tx, key, id);
          }
          await tx.put(CacheStore.metadata, {
            'cache_key': progressKey,
            'value': cursor,
          });
        }, write: true);
      }
      await _replayPending();
      await previous.deleteIfExists();
    } finally {
      await previous.close();
    }
  }

  Future<void> _upgradeLegacy(
    TranslationCacheBackend legacy,
    TranslationSourceResolver localSource,
    Iterable<String> userIds,
    int pageSize,
  ) async {
    final encoded = await secrets.read(_masterKeyName);
    if (encoded == null) throw StateError('Legacy translation key unavailable');
    final oldMaster = Uint8List.fromList(base64Url.decode(encoded));
    if (oldMaster.length != 32) {
      throw StateError('Invalid legacy translation key');
    }
    _safetyEpoch++;
    final master = await _loadExistingMasterKey() ?? await _createMasterKey();
    if (!await legacy.openExisting(_legacyDatabaseKey(oldMaster))) return;
    await backend.openOrCreate(_databaseKey(master));
    _formatChecked = true;
    await backend.transaction(
      (tx) => tx.put(CacheStore.metadata, {
        'cache_key': 'migration_pending',
        'value': 'true',
      }),
      write: true,
    );
    await _replayPending();
    for (final store in [
      CacheStore.messageRefs,
      CacheStore.refs,
      CacheStore.translations,
    ]) {
      final progressKey = jsonEncode(['upgrade_cursor', store.name]);
      var cursor = await backend.transaction((tx) async {
        final row = await tx.get(CacheStore.metadata, progressKey);
        return row == null ? null : jsonDecode(cacheString(row, 'value'));
      });
      while (true) {
        final rows = await legacy.transaction(
          (tx) => tx.query(store, after: cursor, limit: pageSize.clamp(1, 200)),
        );
        if (rows.isEmpty) break;
        for (final reference in rows) {
          final owners = store == CacheStore.translations
              ? userIds.toSet()
              : {cacheString(reference, 'user_id')};
          for (final owner in owners) {
            if (owner.isEmpty) continue;
            final source = await localSource(
              owner,
              cacheString(reference, 'room_id'),
              cacheString(reference, 'event_id'),
            );
            if (source.status != TranslationLocalSourceStatus.valid ||
                source.source == null) {
              continue;
            }
            final old = store == CacheStore.translations
                ? reference
                : await legacy.transaction(
                    (tx) => tx.get(
                      store == CacheStore.messageRefs
                          ? CacheStore.sharedContents
                          : CacheStore.contents,
                      cacheString(reference, 'content_key'),
                    ),
                  );
            if (old == null) continue;
            final converted = _decodeOld(
              oldMaster,
              owner,
              reference,
              source,
              old,
            );
            if (converted == null) continue;
            if (store == CacheStore.refs) {
              final binding = _sourceBinding(oldMaster, source.source!);
              final generation = await legacy.transaction(
                (tx) async => cacheString(
                  await tx.get(CacheStore.generations, binding) ?? {},
                  'value',
                ),
              );
              if (cacheString(old, 'generation') != generation) continue;
            }
            final key = converted.key;
            final id = _translationId(key);
            final encoded = _encodeContent(
              master,
              key,
              converted.text,
              writtenAt: converted.writtenAt ?? '',
            );
            if (_readContent(master, key, encoded) != converted.text) {
              throw StateError('Translation migration verification failed');
            }
            await _replayPending();
            await backend.transaction((tx) async {
              if (await _generation(tx, key, id) != '') return;
              final rankKey = jsonEncode(['upgrade_rank', id]);
              final previous = cacheString(
                await tx.get(CacheStore.metadata, rankKey) ?? {},
                'value',
              );
              if (previous.isEmpty || converted.rank.compareTo(previous) > 0) {
                await tx.put(CacheStore.sharedContents, encoded);
                await tx.put(CacheStore.metadata, {
                  'cache_key': rankKey,
                  'value': converted.rank,
                });
              }
              await _attachReference(tx, key, id);
            }, write: true);
          }
        }
        cursor = rows.last['_cursor'];
        await backend.transaction((tx) async {
          await tx.put(CacheStore.metadata, {
            'cache_key': progressKey,
            'value': jsonEncode(cursor),
          });
        }, write: true);
        await Future<void>.delayed(Duration.zero);
      }
    }
    await _replayPending();
    await backend.transaction(
      (tx) async {
        for (final store in [
          CacheStore.messageRefs,
          CacheStore.refs,
          CacheStore.translations,
        ]) {
          await tx.delete(
            CacheStore.metadata,
            jsonEncode(['upgrade_cursor', store.name]),
          );
        }
        await tx.delete(CacheStore.metadata, 'migration_deferred');
        await _storeId(tx);
        await tx.put(CacheStore.metadata, {
          'cache_key': 'migration_active',
          'value': '$cacheFormatVersion',
        });
      },
      write: true,
      notify: true,
    );
    await legacy.deleteIfExists();
    if (_readDatabasePassword != null) await secrets.delete(_masterKeyName);
    await backend.transaction(
      (tx) => tx.delete(CacheStore.metadata, 'migration_pending'),
      write: true,
    );
    await _clearUpgradeRanks();
  }

  static _ConvertedTranslation? _decodeOld(
    Uint8List master,
    String owner,
    CacheRow reference,
    TranslationLocalSource source,
    CacheRow row,
  ) {
    try {
      final binding = _sourceBinding(master, source.source!);
      final aad = jsonDecode(cacheString(row, 'aad')) as List<Object?>;
      final String sourceLanguage, targetLanguage, messageType;
      Map<String, Object?> payload;
      switch ((aad.first, aad.length)) {
        case (3, 5):
          if (row['source_binding'] != binding ||
              aad[1] != binding ||
              row['cache_key'] != _legacyStorageKey(master, aad.sublist(1))) {
            return null;
          }
          sourceLanguage = aad[2]! as String;
          targetLanguage = aad[3]! as String;
          messageType = aad[4]! as String;
          if (reference['source_language'] != sourceLanguage ||
              reference['target_language'] != targetLanguage ||
              reference['message_type'] != messageType) {
            return null;
          }
          payload =
              jsonDecode(_decryptLegacy(master, source.source!, row))
                  as Map<String, Object?>;
          if (payload['v'] != 3 || payload['text'] is! String) return null;
        case (2, 6):
          if (aad[1] != owner ||
              row['user_id'] != owner ||
              row['source_binding'] != binding ||
              aad[2] != binding ||
              row['cache_key'] != _legacyStorageKey(master, aad.sublist(1))) {
            return null;
          }
          sourceLanguage = aad[3]! as String;
          targetLanguage = aad[4]! as String;
          messageType = aad[5]! as String;
          payload =
              jsonDecode(_decryptLegacy(master, source.source!, row))
                  as Map<String, Object?>;
          if (payload['v'] != 2 || payload['text'] is! String) return null;
        case (1, 7):
          if ((cacheString(row, 'source_binding').isNotEmpty &&
                  row['source_binding'] != binding) ||
              aad[1] != reference['room_id'] ||
              aad[2] != reference['event_id']) {
            return null;
          }
          sourceLanguage = aad[3]! as String;
          targetLanguage = aad[4]! as String;
          messageType = aad[6]! as String;
          payload = {'text': _decryptLegacy(master, source.source!, row)};
        default:
          return null;
      }
      final writtenAt = payload['written_at'] is String
          ? DateTime.tryParse(payload['written_at']! as String)?.toUtc()
          : null;
      final timestamp = (writtenAt?.microsecondsSinceEpoch ?? 0)
          .toString()
          .padLeft(20, '0');
      return _ConvertedTranslation(
        key: TranslationCacheKey(
          userId: owner,
          roomId: cacheString(reference, 'room_id'),
          eventId: cacheString(reference, 'event_id'),
          originalEventId:
              source.originalEventId ??
              (cacheString(reference, 'original_event_id').isEmpty
                  ? null
                  : cacheString(reference, 'original_event_id')),
          source: source.source!,
          sourceLanguage: sourceLanguage,
          targetLanguage: targetLanguage,
          messageType: messageType,
          model: payload['model'] is String
              ? payload['model']! as String
              : null,
        ),
        text: payload['text']! as String,
        writtenAt: writtenAt?.toIso8601String(),
        rank: '$timestamp:${cacheString(row, 'cache_key')}',
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _clearUpgradeRanks() async {
    Object? cursor;
    while (true) {
      final rows = await backend.transaction((tx) async {
        final rows = await tx.query(CacheStore.metadata, after: cursor);
        for (final row in rows) {
          if (cacheString(row, 'cache_key').startsWith('["upgrade_rank",')) {
            await tx.delete(CacheStore.metadata, cacheString(row, 'cache_key'));
          }
        }
        return rows;
      }, write: true);
      if (rows.isEmpty) return;
      cursor = rows.last['_cursor'];
    }
  }

  Future<void> clearTranslations() {
    _safetyEpoch++;
    backend.signalInvalidation();
    return _serialized(() async {
      if (!await _openExisting()) return;
      await _replayPending();
      await backend.transaction(
        (tx) async {
          for (final store in [
            CacheStore.messageMetadata,
            CacheStore.sharedContents,
            CacheStore.revisions,
          ]) {
            final references = store == CacheStore.messageMetadata;
            while (true) {
              final rows = await tx.query(
                store,
                index: references ? 'kind' : null,
                equals: references ? ['translation'] : null,
              );
              if (rows.isEmpty) break;
              for (final row in rows) {
                await tx.delete(store, cacheString(row, 'cache_key'));
              }
            }
          }
          await tx.delete(CacheStore.metadata, 'store_id');
          await _storeId(tx);
        },
        write: true,
        notify: true,
      );
    });
  }

  Future<void> dispose() {
    _disposed = true;
    return _serialized(() async {
      await backend.dispose();
      await _legacyBackend?.dispose();
      await _previousBackend?.dispose();
      _masterKey = null;
      _idKey = null;
      _databasePassword = null;
    });
  }

  Future<bool> _openExisting({bool checkFormat = true}) async {
    if (!await backend.exists()) return false;
    final master = await _loadExistingMasterKey();
    if (master == null) throw StateError('Translation cache key unavailable');
    if (!await backend.openExisting(_databaseKey(master))) return false;
    if (checkFormat && !_formatChecked) {
      if (await backend.needsUpgrade()) {
        throw StateError('Translation cache archive upgrade required');
      }
      _formatChecked = true;
    }
    return true;
  }

  Future<Uint8List?> _loadExistingMasterKey() async {
    if (_masterKey != null) return _masterKey;
    final readPassword = _readDatabasePassword;
    if (readPassword != null) {
      final password = await readPassword();
      if (password == null || password.isEmpty) {
        throw StateError('Main database password unavailable');
      }
      _databasePassword = password;
      return _masterKey = Uint8List.fromList(utf8.encode(password));
    }
    final encoded = await secrets.read(_masterKeyName);
    if (encoded == null) return null;
    try {
      final decoded = base64Url.decode(encoded);
      if (decoded.length == 32) return _masterKey = Uint8List.fromList(decoded);
    } catch (_) {}
    return null;
  }

  Future<Uint8List> _createMasterKey() async {
    if (_readDatabasePassword != null) {
      throw StateError('Main database password unavailable');
    }
    final generated = _randomBytes(32);
    await secrets.write(_masterKeyName, base64UrlEncode(generated));
    return _masterKey = generated;
  }

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final previous = _operationTail;
    final release = Completer<void>();
    _operationTail = release.future;
    return (() async {
      await previous;
      try {
        return await backend.coordinated(operation);
      } finally {
        release.complete();
      }
    })();
  }

  static String _scope(String kind, List<String> values) =>
      jsonEncode([kind, ...values]);

  static List<String> _scopes(TranslationCacheKey key) => [
    _scope('room', [key.roomId]),
    _scope('event', [key.roomId, key.eventId]),
    if (key.originalEventId != null && key.originalEventId != key.eventId)
      _scope('event', [key.roomId, key.originalEventId!]),
  ];

  static List<String> _revisionScopes(TranslationCacheKey key, String id) => [
    ..._scopes(key),
    _scope('content', [id]),
  ];

  int _epoch(TranslationCacheKey key) =>
      _scopes(key).fold(0, (value, scope) => value + (_epochs[scope] ?? 0));

  int _exportEpoch(TranslationCacheKey key, String id) =>
      _epoch(key) + (_epochs[_scope('content', [id])] ?? 0);

  void _bumpEpoch(String scope) {
    _epochs[scope] = (_epochs[scope] ?? 0) + 1;
    backend.signalInvalidation();
  }

  static Future<String> _generation(
    TranslationCacheTransaction tx,
    TranslationCacheKey key,
    String id,
  ) async {
    final revisions = <String>[];
    for (final scope in _revisionScopes(key, id)) {
      revisions.add(
        cacheString(await tx.get(CacheStore.revisions, scope) ?? {}, 'value'),
      );
    }
    return _encodeGeneration(revisions);
  }

  static String _encodeGeneration(List<String> revisions) =>
      revisions.every((value) => value.isEmpty) ? '' : jsonEncode(revisions);

  static Future<bool> _ticketMatches(
    TranslationCacheTransaction tx,
    TranslationCacheKey key,
    String id,
    String storeId,
    TranslationCacheTicket ticket,
  ) async =>
      (ticket.storeId.isEmpty || ticket.storeId == storeId) &&
      ticket.generation == await _generation(tx, key, id);

  static Future<String> _storeId(TranslationCacheTransaction tx) async {
    var id = cacheString(
      await tx.get(CacheStore.metadata, 'store_id') ?? {},
      'value',
    );
    if (id.isEmpty) {
      id = base64UrlEncode(_randomBytes(18));
      await tx.put(CacheStore.metadata, {'cache_key': 'store_id', 'value': id});
    }
    return id;
  }

  static TranslationCacheKey _keyFromReference(
    CacheRow reference,
    TranslationLocalSource source,
  ) => TranslationCacheKey(
    userId: source.userId ?? '',
    roomId: cacheString(reference, 'room_id'),
    eventId: cacheString(reference, 'event_id'),
    originalEventId: source.originalEventId,
    source: source.source!,
    sourceLanguage: cacheString(reference, 'source_language'),
    targetLanguage: cacheString(reference, 'target_language'),
    messageType: cacheString(reference, 'message_type'),
  );

  String _readContent(
    Uint8List master,
    TranslationCacheKey key,
    CacheRow row,
  ) => _readContentPayload(master, key, row).text;

  ({String text, DateTime? writtenAt}) _readContentPayload(
    Uint8List master,
    TranslationCacheKey key,
    CacheRow row,
  ) {
    final id = _translationId(key);
    if (row['target_language'] != key.targetLanguage ||
        row['cache_key'] != id) {
      throw const FormatException('Translation identity mismatch');
    }
    if (row['ciphertext'] == translationMatchesSourceMarker &&
        row['nonce'] == '') {
      return (text: key.source, writtenAt: null);
    }
    final payload =
        jsonDecode(_decrypt(master, key, row)) as Map<String, Object?>;
    if (payload['v'] != 5 || payload['text'] is! String) {
      throw const FormatException('Translation envelope is invalid');
    }
    return (
      text: payload['text']! as String,
      writtenAt: DateTime.tryParse(cacheString(payload, 'written_at')),
    );
  }

  CacheRow _encodeContent(
    Uint8List master,
    TranslationCacheKey key,
    String text, {
    String? writtenAt,
  }) {
    final id = _translationId(key);
    if (text == key.source) {
      return {
        'cache_key': id,
        'target_language': key.targetLanguage,
        'nonce': '',
        'ciphertext': translationMatchesSourceMarker,
      };
    }
    final aad = key.aad(id);
    final nonce = _randomBytes(12);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
        true,
        AEADParameters(
          KeyParameter(_derivedKeyForSource(master, key.source)),
          128,
          nonce,
          Uint8List.fromList(utf8.encode(aad)),
        ),
      );
    final payload = jsonEncode({
      'v': 5,
      'text': text,
      'model': ?key.model,
      'written_at': writtenAt ?? DateTime.now().toUtc().toIso8601String(),
    });
    return {
      'cache_key': id,
      'target_language': key.targetLanguage,
      'nonce': base64UrlEncode(nonce),
      'ciphertext': base64UrlEncode(
        cipher.process(Uint8List.fromList(utf8.encode(payload))),
      ),
    };
  }

  static String _decrypt(
    Uint8List master,
    TranslationCacheKey key,
    CacheRow row,
  ) {
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
        false,
        AEADParameters(
          KeyParameter(_derivedKeyForSource(master, key.source)),
          128,
          Uint8List.fromList(base64Url.decode(cacheString(row, 'nonce'))),
          Uint8List.fromList(
            utf8.encode(key.aad(cacheString(row, 'cache_key'))),
          ),
        ),
      );
    return utf8.decode(
      cipher.process(
        Uint8List.fromList(base64Url.decode(cacheString(row, 'ciphertext'))),
      ),
    );
  }

  static Uint8List _derivedKeyForSource(Uint8List master, String source) =>
      Uint8List.fromList(
        Hmac(sha256, master)
            .convert(
              utf8.encode(
                jsonEncode(['fluffychat-translation-v5-text', source]),
              ),
            )
            .bytes,
      );

  String _translationId(TranslationCacheKey key) {
    final idKey = _idKey ??= Uint8List.fromList(
      Hmac(
        sha256,
        _masterKey!,
      ).convert(utf8.encode('fluffychat-translation-v5-id')).bytes,
    );
    return base64UrlEncode(
      Hmac(sha1, idKey)
          .convert(utf8.encode(jsonEncode([key.targetLanguage, key.source])))
          .bytes,
    ).replaceAll('=', '');
  }

  static String _decryptLegacy(Uint8List master, String source, CacheRow row) {
    final derivator = HKDFKeyDerivator(SHA256Digest())
      ..init(
        HkdfParameters(
          master,
          32,
          Uint8List.fromList(sha256.convert(utf8.encode(source)).bytes),
          Uint8List.fromList(utf8.encode('fluffychat-translation-v1')),
        ),
      );
    final key = Uint8List(32);
    derivator.deriveKey(null, 0, key, 0);
    try {
      final cipher = GCMBlockCipher(AESEngine())
        ..init(
          false,
          AEADParameters(
            KeyParameter(key),
            128,
            Uint8List.fromList(base64Url.decode(cacheString(row, 'nonce'))),
            Uint8List.fromList(utf8.encode(cacheString(row, 'aad'))),
          ),
        );
      return utf8.decode(
        cipher.process(
          Uint8List.fromList(base64Url.decode(cacheString(row, 'ciphertext'))),
        ),
      );
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  static String _sourceBinding(Uint8List master, String source) =>
      base64UrlEncode(
        Hmac(
          sha256,
          master,
        ).convert(utf8.encode('source-binding:$source')).bytes,
      );

  static String _legacyStorageKey(Uint8List master, List<Object?> identity) =>
      base64UrlEncode(
        Hmac(sha256, master).convert(utf8.encode(jsonEncode(identity))).bytes,
      );

  String _databaseKey(Uint8List master) =>
      _databasePassword ?? _legacyDatabaseKey(master);

  static String _legacyDatabaseKey(Uint8List master) =>
      sha256.convert(master + utf8.encode('database')).toString();

  static Uint8List _randomBytes(int length) {
    final random = Random.secure();
    return Uint8List.fromList(
      List.generate(length, (_) => random.nextInt(256)),
    );
  }
}

class _ConvertedTranslation {
  final TranslationCacheKey key;
  final String text;
  final String? writtenAt;
  final String rank;
  const _ConvertedTranslation({
    required this.key,
    required this.text,
    required this.writtenAt,
    required this.rank,
  });
}

class _CacheWrite {
  final TranslationCacheKey key;
  final String text;
  final TranslationCacheTicket? ticket;
  final int epoch, safetyEpoch;
  final bool Function() isValid;
  final completion = Completer<void>();

  _CacheWrite(
    this.key,
    this.text,
    this.ticket,
    this.epoch,
    this.safetyEpoch,
    this.isValid,
  );
}
