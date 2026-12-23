// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

part of 'translation_runtime.dart';

/// Warms the local cache for a single loaded timeline, including offscreen rows.
class TranslationTimelinePrefetch {
  static const _batchSize = 20;
  static const _windowSize = 100;
  final TranslationRuntime _runtime;
  final _owned = <String>{};
  List<Event> _events = const [];
  Timeline? _timeline;
  Event Function(Event)? _displayEvent;
  String? _priorityEventId;
  Future<void>? _pending;
  bool _dirty = false;
  bool _disposed = false;

  TranslationTimelinePrefetch(this._runtime) {
    _runtime._prefetches.add(this);
  }

  Future<void> update(Timeline? timeline, {String? priorityEventId}) =>
      _update(timeline: timeline, priorityEventId: priorityEventId);

  @visibleForTesting
  Future<void> updateEvents(
    List<Event> events, {
    Event Function(Event)? displayEvent,
    String? priorityEventId,
  }) => _update(
    events: events,
    displayEvent: displayEvent,
    priorityEventId: priorityEventId,
  );

  Future<void> _update({
    List<Event> events = const [],
    Event Function(Event)? displayEvent,
    Timeline? timeline,
    String? priorityEventId,
  }) {
    if (_disposed) return Future.value();
    if (!identical(_timeline, timeline) ||
        (timeline == null && events.isEmpty)) {
      _timeline = timeline;
      _priorityEventId = null;
      _release(_owned.toSet());
    }
    _events = events;
    _displayEvent = displayEvent;
    if (priorityEventId?.isNotEmpty == true) {
      _priorityEventId = priorityEventId;
    }
    _refresh();
    return _pending!;
  }

  Room? get _room => _timeline?.room ?? _events.firstOrNull?.room;

  void _refresh({String? roomId}) {
    if (_disposed || (roomId != null && _room?.id != roomId)) return;
    _dirty = true;
    _pending ??= Future<void>.microtask(_drain);
  }

  Future<void> _drain() async {
    try {
      while (_dirty && !_disposed && !_runtime._disposed) {
        _dirty = false;
        final revision = _runtime.revision;
        final timeline = _timeline;
        final remaining = <String>{};
        final events = timeline?.events ?? _events;
        final display = _displayEvent;
        final priority = _priorityEventId;
        _priorityEventId = null;
        final window = _runtime.enabled ? _window(events, priority) : <Event>[];
        final batch = <Future<void>>[];
        for (final original in window) {
          if (_disposed ||
              _runtime._disposed ||
              revision != _runtime.revision ||
              !identical(timeline, _timeline) ||
              _priorityEventId != null) {
            break;
          }
          try {
            if (_eligible(original)) {
              final event = timeline != null
                  ? original.getDisplayEvent(timeline)
                  : display?.call(original) ?? original;
              _runtime.observeDisplayEvent(original, event);
              if (_runtime.canTranslateEvent(event)) {
                final id = _runtime._stateKey(event);
                remaining.add(id);
                _enqueue(event, id, batch);
              }
            }
          } catch (error) {
            // One malformed event must not prevent the rest of a page loading.
            logTranslationCacheFailure('prefetch', error);
          }
          if (batch.length == _batchSize) {
            await Future.wait(batch);
            batch.clear();
            // Do not fill the disk queue. Visible requests can go first.
            await Future<void>.delayed(Duration.zero);
          }
        }
        await Future.wait(batch);
        if (!_disposed && !_dirty && revision == _runtime.revision) {
          _release(_owned.difference(remaining));
        }
      }
    } catch (error) {
      if (!_disposed) logTranslationCacheFailure('prefetch', error);
    } finally {
      _pending = null;
    }
  }

  List<Event> _window(List<Event> events, String? priority) {
    final length = events.length < _windowSize ? events.length : _windowSize;
    final index = priority == null
        ? -1
        : events.indexWhere((event) => event.eventId == priority);
    if (index < 0) return events.sublist(0, length);

    final start = (index - length ~/ 2).clamp(0, events.length - length);
    final first = (index - start - _batchSize ~/ 2).clamp(0, length - 1);
    return List.generate(length, (i) => events[start + (first + i) % length]);
  }

  bool _eligible(Event event) =>
      (event.type == EventTypes.Message || event.type == EventTypes.Sticker) &&
      !event.redacted &&
      event.relationshipType != RelationshipTypes.edit &&
      event.relationshipType != RelationshipTypes.reaction &&
      event.room.client.isLogged() &&
      event.room.membership == Membership.join;

  void _enqueue(Event event, String id, List<Future<void>> batch) {
    if (!_runtime._states.containsKey(id)) {
      _runtime._prefetchOwners[id] = {};
    }
    final owners = _runtime._prefetchOwners[id];
    if (owners != null) {
      owners.add(this);
      _owned.add(id);
    }
    final state = _runtime._observe(event, id);
    if (_runtime._cacheReads.containsKey(id) ||
        state.value.status != TranslationStatus.idle) {
      return;
    }
    batch.add(_read(event, id, state));
  }

  Future<void> _read(
    Event event,
    String id,
    ValueNotifier<TranslationResultState> state,
  ) async {
    final key = _runtime._observed[id]!;
    final read = _runtime._readLocal(id, key);
    final TranslationCacheLookup cached;
    try {
      cached = await read;
    } catch (_) {
      // TranslationCache already reported the error. Allow a later retry.
      if (identical(read, _runtime._cacheReads[id])) {
        _runtime._cacheReads.remove(id);
      }
      return;
    }
    if (!identical(read, _runtime._cacheReads[id])) return;
    if (!_runtime._displayTaskValid(event, key) ||
        cached.status == TranslationCacheLookupStatus.unavailable) {
      _runtime._cacheReads.remove(id);
      return;
    }
    if (cached.status == TranslationCacheLookupStatus.hit &&
        state.value.status == TranslationStatus.idle) {
      state.value = TranslationResultState.translated(cached.translation!);
    }
  }

  void _release(Set<String> ids) {
    for (final id in ids) {
      final owners = _runtime._prefetchOwners[id];
      if (owners != null && owners.remove(this) && owners.isEmpty) {
        _runtime._removeState(id);
      }
    }
    _owned.removeAll(ids);
  }

  void _detachClient(Client client, {String? roomId}) {
    final room = _room;
    if (room == null || !identical(room.client, client)) return;
    if (roomId != null && roomId != room.id) return;
    unawaited(update(null));
  }

  void dispose() {
    _disposed = true;
    _events = const [];
    _timeline = null;
    _displayEvent = null;
    _runtime._prefetches.remove(this);
    _release(_owned.toSet());
  }
}
