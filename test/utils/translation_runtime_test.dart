// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:fluffychat/utils/file_description.dart';
import 'package:fluffychat/utils/translation/translation_api_client.dart';
import 'package:fluffychat/utils/translation/translation_cache.dart';
import 'package:fluffychat/utils/translation/translation_cache_backend_interface.dart';
import 'package:fluffychat/utils/translation/translation_languages.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_preferences.dart';
import 'package:fluffychat/utils/translation/translation_roaming.dart';
import 'package:fluffychat/utils/translation/translation_roaming_store_rest.dart';
import 'package:fluffychat/utils/translation/translation_roaming_upload.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'room_with_test_state.dart';
import 'test_client.dart';
import 'translation_test_backend.dart';
import 'translation_test_logs.dart';

final _provider = TranslationProviderConfig(
  id: 'provider',
  name: 'Test provider',
  endpoint: Uri.parse('https://llm.example.invalid/v1/responses'),
  protocol: TranslationProtocol.responses,
  model: 'test-model',
);

TranslationProviderConfig _otherProvider(String id) =>
    TranslationProviderConfig(
      id: id,
      name: id,
      endpoint: _provider.endpoint,
      protocol: _provider.protocol,
      model: '$id-model',
      batchSettings: const TranslationBatchSettings(mergeWindowMs: 0),
    );

const _enabledPreference = 'chat.fluffy.translation.enabled';
const _privacyPreference = 'chat.fluffy.translation.privacy_accepted';
const _providersPreference = 'chat.fluffy.translation.providers';
const _scopePreference = 'chat.fluffy.translation.scope';
const _sourceLanguagePreference = 'chat.fluffy.translation.source_language';
const _targetLanguagePreference = 'chat.fluffy.translation.target_language';
const _bilingualColorPreference = 'chat.fluffy.translation.bilingual_color';
const _bilingualLayoutPreference = 'chat.fluffy.translation.bilingual_layout';
const _legacyBilingualStylePreference =
    'chat.fluffy.translation.bilingual_style';
const _inputModePreference = 'chat.fluffy.translation.input.mode';
const _inputScopePreference = 'chat.fluffy.translation.input.scope';
const _inputSourceLanguagePreference =
    'chat.fluffy.translation.input.source_language';
const _inputTargetLanguagePreference =
    'chat.fluffy.translation.input.target_language';
const _inputTriggerPreference = 'chat.fluffy.translation.input.trigger';
const _inputSendModePreference = 'chat.fluffy.translation.input.send_mode';
const _cacheProviderId = 'remote-cache';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'manual roaming imports require both enable switches and valid secrets',
    () async {
      final fixture = await _RuntimeFixture.create(
        withClient: false,
        roamingFactory: _ImmediateRoaming.new,
      );
      final runtime = fixture.runtime;
      addTearDown(runtime.dispose);
      expect(runtime.canUploadLocalTranslationsTo(_cacheProviderId), isFalse);
      await expectLater(
        runtime.createRoamingUploadSession(providerId: _cacheProviderId),
        throwsA(isA<TranslationRoamingException>()),
      );
      await _enableRoaming(runtime);
      expect(runtime.canUploadLocalTranslationsTo(_cacheProviderId), isTrue);
      final session = await runtime.createRoamingUploadSession(
        providerId: _cacheProviderId,
      );
      addTearDown(session.dispose);
      await runtime.setEnabled(false);
      expect(session.phase, TranslationRoamingUploadPhase.stopped);
      expect(runtime.canUploadLocalTranslationsTo(_cacheProviderId), isFalse);
    },
  );

  test(
    'read-only roaming stops existing imports and rejects new sessions',
    () async {
      final fixture = await _RuntimeFixture.create(
        withClient: false,
        roamingFactory: _ImmediateRoaming.new,
      );
      final runtime = fixture.runtime;
      addTearDown(runtime.dispose);
      await _enableRoaming(runtime);
      final session = await runtime.createRoamingUploadSession(
        providerId: _cacheProviderId,
      );
      addTearDown(session.dispose);
      final provider = _testCache(runtime);
      await _setTestCacheReadOnly(runtime);

      expect(session.phase, TranslationRoamingUploadPhase.stopped);
      expect(runtime.canUploadLocalTranslationsTo(_cacheProviderId), isFalse);
      await expectLater(
        runtime.createRoamingUploadSession(providerId: _cacheProviderId),
        throwsA(isA<TranslationRoamingException>()),
      );
      await _setTestCacheEnabled(runtime, false);
      await _setTestCacheEnabled(runtime, true);
      expect(_testCache(runtime).cacheConfig!.readOnly, isTrue);
      expect(runtime.canUploadLocalTranslationsTo(_cacheProviderId), isFalse);

      await runtime.saveProvider(provider);
      expect(runtime.canUploadLocalTranslationsTo(_cacheProviderId), isTrue);
    },
  );

  test(
    'manual import snapshots stop on configuration and cache safety changes',
    () async {
      final fixture = await _RuntimeFixture.create(
        withClient: false,
        roamingFactory: _ImmediateRoaming.new,
      );
      final runtime = fixture.runtime;
      addTearDown(runtime.dispose);
      await _enableRoaming(runtime);
      final first = await runtime.createRoamingUploadSession(
        providerId: _cacheProviderId,
      );
      addTearDown(first.dispose);
      await _setTestCacheEnabled(runtime, false);
      expect(first.phase, TranslationRoamingUploadPhase.stopped);

      await _setTestCacheEnabled(runtime, true);
      final second = await runtime.createRoamingUploadSession(
        providerId: _cacheProviderId,
      );
      addTearDown(second.dispose);
      await runtime.clearCache();
      expect(second.phase, TranslationRoamingUploadPhase.stopped);
      expect(fixture.backend.createCalls, 0);
    },
  );

  test(
    'manual import cannot export a cache reference without a local event',
    () async {
      final fixture = await _RuntimeFixture.create(
        roamingFactory: _ImmediateRoaming.new,
      );
      addTearDown(fixture.runtime.dispose);
      await _enableRoaming(fixture.runtime);
      final event = _event(fixture);
      fixture.client.rooms = [event.room];
      fixture.runtime.attachClient(fixture.client);
      await fixture.runtime.cache.write(_eventCacheKey(event), 'local only');
      final session = await fixture.runtime.createRoamingUploadSession(
        providerId: _cacheProviderId,
      );
      addTearDown(session.dispose);
      await session.scan();
      expect(session.phase, TranslationRoamingUploadPhase.ready);
      expect(session.rooms, isEmpty);
      expect(fixture.backend.records, hasLength(1));
    },
  );

  test(
    'room preferences use nullable overrides and account-scoped languages',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final preferences = TranslationPreferences(store, _MemorySecrets());

      expect(preferences.roomTranslationOverride('@a:test', '!r:test'), isNull);
      await preferences.setRoomTranslationOverride('@a:test', '!r:test', true);
      expect(preferences.roomTranslationOverride('@a:test', '!r:test'), isTrue);
      await preferences.setRoomTranslationOverride('@a:test', '!r:test', false);
      expect(
        preferences.roomTranslationOverride('@a:test', '!r:test'),
        isFalse,
      );
      await preferences.setRoomTranslationOverride('@a:test', '!r:test', null);
      expect(preferences.roomTranslationOverride('@a:test', '!r:test'), isNull);

      await preferences.setRoomLanguage('@a:test', '!r:test', 'de');
      expect(preferences.roomLanguage('@a:test', '!r:test'), 'de');
      expect(preferences.roomLanguage('@b:test', '!r:test'), isNull);
      await preferences.setRoomLanguage('@a:test', '!r:test', null);
      expect(preferences.roomLanguage('@a:test', '!r:test'), isNull);
    },
  );

  test(
    'language defaults use automatic source and the system target',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final secrets = _MemorySecrets();
      final runtime = TranslationRuntime.forTesting();

      await runtime.initialize(
        store,
        defaultTargetLanguage: 'zh-Hant',
        secrets: secrets,
        cache: TranslationCache(secrets, _MemoryBackend()),
      );

      expect(runtime.sourceLanguage, 'auto');
      expect(runtime.targetLanguage, systemTranslationLanguageCode);
    },
  );

  test(
    'valid saved languages win and unknown values use system default',
    () async {
      SharedPreferences.setMockInitialValues({
        _sourceLanguagePreference: 'unknown-source',
        _targetLanguagePreference: 'unknown-target',
      });
      final store = await SharedPreferences.getInstance();
      final secrets = _MemorySecrets();
      final runtime = TranslationRuntime.forTesting();

      await runtime.initialize(
        store,
        defaultTargetLanguage: 'ja',
        secrets: secrets,
        cache: TranslationCache(secrets, _MemoryBackend()),
      );

      expect(runtime.sourceLanguage, 'auto');
      expect(runtime.targetLanguage, systemTranslationLanguageCode);

      await runtime.setLanguages(source: 'de', target: 'fr');
      expect(runtime.sourceLanguage, 'de');
      expect(runtime.targetLanguage, 'fr');
    },
  );

  test('bilingual color and style persist independently', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final secrets = _MemorySecrets();
    final runtime = TranslationRuntime.forTesting();

    await runtime.initialize(
      store,
      secrets: secrets,
      cache: TranslationCache(secrets, _MemoryBackend()),
    );

    expect(runtime.bilingualColor, TranslationBilingualColor.tertiary);
    expect(runtime.bilingualStyle, TranslationBilingualStyle.divider);

    await runtime.setBilingualColor(TranslationBilingualColor.accent);
    await runtime.setBilingualStyle(TranslationBilingualStyle.background);

    expect(store.getString(_bilingualColorPreference), 'accent');
    expect(store.getString(_bilingualLayoutPreference), 'background');
  });

  test('prefetch reads a short timeline in local batches', () async {
    final services = <_ImmediateRoaming>[];
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      roamingFactory: (config, secrets) {
        final service = _ImmediateRoaming(config, secrets);
        services.add(service);
        return service;
      },
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    await _enableRoaming(runtime);
    final prefetch = TranslationTimelinePrefetch(runtime);
    addTearDown(prefetch.dispose);
    final events = [
      for (var i = 0; i < 100; i++)
        _event(fixture, id: 'event-$i', source: 'source-$i'),
    ];
    await runtime.cache.writeAll({
      for (var i = 0; i < 99; i++) _eventCacheKey(events[i]): 'local-$i',
    });
    expect(runtime.shouldAutoTranslate(events.first), isFalse);
    final before = fixture.backend.transactions;
    await prefetch.updateEvents(events, priorityEventId: events[53].eventId);
    expect(fixture.backend.transactions - before, 5);
    expect(
      fixture.backend.bulkReads.where(
        (read) => read.$1 == CacheStore.sharedContents,
      ),
      everyElement((CacheStore.sharedContents, 20)),
    );
    for (var i = 0; i < 99; i++) {
      expect(runtime.stateForEvent(events[i]).value.translation, 'local-$i');
    }
    expect(runtime.stateForEvent(events.last).value.translation, isNull);
    expect(runtime.waitingForEvent(events.last).value, isFalse);
    runtime.scheduleRestoreEvent(events[73]);
    expect(runtime.waitingForEvent(events[73]).value, isFalse);
    await prefetch.updateEvents(events);
    expect(fixture.backend.transactions - before, 5);
    await runtime.setScope(TranslationScope.allRooms);
    await prefetch.updateEvents([
      _event(fixture, id: 'newer', source: 'not cached'),
      ...events,
      _event(fixture, id: 'older', source: 'also missing'),
    ]);
    expect(services, isEmpty);
    expect(api.calls, 0);
  });

  test('prefetch limits work and releases the previous window', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(apiClient: api);
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final prefetch = TranslationTimelinePrefetch(runtime);
    addTearDown(prefetch.dispose);
    final events = [
      for (var i = 0; i < 300; i++)
        _event(fixture, id: 'event-$i', source: 'source-$i'),
    ];
    await runtime.cache.writeAll({
      for (final index in [0, 1, 99, 100, 149, 150, 200, 249, 250, 280])
        _eventCacheKey(events[index]): 'local-$index',
    });

    final before = fixture.backend.transactions;
    await prefetch.updateEvents(events);
    expect(fixture.backend.transactions - before, 5);
    final visible = runtime.stateForEvent(events.first);
    expect(visible.value.translation, 'local-0');
    expect(runtime.stateForEvent(events[99]).value.translation, 'local-99');
    expect(runtime.stateForEvent(events[100]).value.translation, isNull);

    await prefetch.updateEvents(events, priorityEventId: events[200].eventId);
    expect(fixture.backend.transactions - before, 10);
    expect(runtime.stateForEvent(events[200]).value.translation, 'local-200');
    expect(runtime.stateForEvent(events[150]).value.translation, 'local-150');
    expect(runtime.stateForEvent(events[249]).value.translation, 'local-249');
    expect(runtime.stateForEvent(events[149]).value.translation, isNull);
    expect(runtime.stateForEvent(events[250]).value.translation, isNull);
    expect(runtime.stateForEvent(events[1]).value.translation, isNull);
    expect(runtime.stateForEvent(events.first), same(visible));
    expect(visible.value.translation, 'local-0');

    expect(await runtime.restoreEvent(events[280]), 'local-280');
    expect(api.calls, 0);
  });

  test('prefetch and visible restoration join one delayed local hit', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(apiClient: api);
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    await runtime.setScope(TranslationScope.allRooms);
    final event = _event(fixture);
    final prefetch = TranslationTimelinePrefetch(runtime);
    addTearDown(prefetch.dispose);
    await runtime.cache.write(_eventCacheKey(event), 'local');
    final before = fixture.backend.transactions;
    final started = Completer<void>();
    final release = Completer<void>();
    fixture.backend.beforeExists = () async {
      if (!started.isCompleted) started.complete();
      await release.future;
    };
    final reading = prefetch.updateEvents([event]);
    await started.future.timeout(const Duration(seconds: 3));
    expect(runtime.waitingForEvent(event).value, isFalse);
    final visible = runtime.restoreEvent(event);
    release.complete();
    await reading;
    expect(await visible, 'local');
    expect(runtime.stateForEvent(event).value.translation, 'local');
    expect(fixture.backend.transactions - before, 1);
    expect(api.calls, 0);
  });

  test('prefetched misses still allow normal automatic translation', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final event = _event(fixture);
    final prefetch = TranslationTimelinePrefetch(runtime);
    addTearDown(prefetch.dispose);
    await runtime.setScope(TranslationScope.allRooms);
    await prefetch.updateEvents([event]);
    expect(api.calls, 0);
    expect(fixture.backend.createCalls, 0);
    expect(await runtime.restoreEvent(event), 'translated');
    expect(api.calls, 1);
    await runtime.setEnabled(false);
    final reads = fixture.backend.transactions;
    await prefetch.updateEvents([event]);
    expect(fixture.backend.transactions, reads);
    expect(runtime.stateForEvent(event).value.translation, isNull);
  });

  test('prefetch releases only unclaimed rows after the last owner', () async {
    final fixture = await _RuntimeFixture.create();
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final first = TranslationTimelinePrefetch(runtime);
    final second = TranslationTimelinePrefetch(runtime);
    final offscreen = _event(fixture);
    final visible = _event(fixture, id: 'visible', source: 'visible');
    await runtime.cache.writeAll({
      _eventCacheKey(offscreen): 'offscreen text',
      _eventCacheKey(visible): 'visible text',
    });
    await first.updateEvents([offscreen, visible]);
    await second.updateEvents([offscreen]);
    final retained = runtime.stateForEvent(visible);
    final reads = fixture.backend.transactions;
    first.dispose();
    await second.updateEvents([offscreen]);
    expect(fixture.backend.transactions, reads);
    second.dispose();
    expect(runtime.stateForEvent(offscreen).value.translation, isNull);
    expect(runtime.stateForEvent(visible), same(retained));
    expect(retained.value.translation, 'visible text');
  });

  test('a replacement timeline drops unfinished prefetch work', () async {
    final fixture = await _RuntimeFixture.create();
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final prefetch = TranslationTimelinePrefetch(runtime);
    addTearDown(prefetch.dispose);
    final old = [
      for (var i = 0; i < 50; i++)
        _event(fixture, id: 'old-$i', source: 'old-$i'),
    ];
    final current = _event(fixture, id: 'new', source: 'new');
    await runtime.cache.writeAll({
      _eventCacheKey(old.first): 'old',
      _eventCacheKey(current): 'current',
    });
    final started = Completer<void>();
    final release = Completer<void>();
    fixture.backend.beforeExists = () async {
      if (!started.isCompleted) started.complete();
      await release.future;
    };
    final reads = fixture.backend.transactions;
    final first = prefetch.updateEvents(old);
    await started.future.timeout(const Duration(seconds: 3));
    final second = prefetch.updateEvents([
      current,
    ], priorityEventId: current.eventId);
    release.complete();
    await Future.wait([first, second]);
    expect(fixture.backend.transactions - reads, 2);
    expect(runtime.stateForEvent(old.first).value.translation, isNull);
    expect(runtime.stateForEvent(current).value.translation, 'current');
  });

  test('prefetch tracks displayed edits and caption text', () async {
    final fixture = await _RuntimeFixture.create();
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final prefetch = TranslationTimelinePrefetch(runtime);
    addTearDown(prefetch.dispose);
    final original = _event(fixture);
    final edit = _event(fixture, id: 'edit', source: 'edited');
    final caption = _mediaEvent(fixture);
    await runtime.cache.writeAll({
      _eventCacheKey(edit): 'new version',
      _eventCacheKey(caption): 'translated caption',
    });
    await prefetch.updateEvents([
      original,
      caption,
    ], displayEvent: (event) => identical(event, original) ? edit : event);
    expect(runtime.stateForEvent(edit).value.translation, 'new version');
    expect(
      runtime.stateForEvent(caption).value.translation,
      'translated caption',
    );
    final references = fixture.backend.rows[CacheStore.messageMetadata]!;
    expect(
      references[_eventCacheKey(edit).referenceKey]!['original_event_id'],
      original.eventId,
    );
  });

  test('mobile resume preserves completed and pending work', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
      mobile: true,
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final first = _event(fixture);
    final second = _event(fixture, id: 'second', source: 'second');
    await runtime.cache.write(_eventCacheKey(first), 'cached');
    expect(await runtime.restoreEvent(first), 'cached');
    final state = runtime.stateForEvent(first);
    final pending = runtime.translateEvent(second, manual: true);
    final request = await api.waitForCall(0);
    final revision = runtime.revision;
    final reads = fixture.backend.transactions;
    for (var i = 0; i < 3; i++) {
      runtime.didChangeAppLifecycleState(AppLifecycleState.paused);
      runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
      runtime.scheduleRestoreEvent(first);
      expect(runtime.stateForEvent(first), same(state));
      expect(state.value.translation, 'cached');
      expect(runtime.waitingForEvent(second).value, isTrue);
    }
    expect(runtime.revision, revision);
    expect(await runtime.restoreEvent(first), 'cached');
    expect(fixture.backend.transactions, reads);
    request.complete('new');
    expect(await pending, 'new');
    expect(api.pending, hasLength(1));
    await runtime.setLanguages(source: 'auto', target: 'de');
    expect(state.value.translation, isNull);
  });

  test('non-mobile resumes still recheck external cache changes', () async {
    final fixture = await _RuntimeFixture.create(mobile: false);
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final event = _event(fixture);
    await runtime.cache.write(_eventCacheKey(event), 'cached');
    await runtime.restoreEvent(event);
    final state = runtime.stateForEvent(event);
    runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(state.value.translation, isNull);
    expect(await runtime.restoreEvent(event), 'cached');
    expect(runtime.stateForEvent(event), isNot(same(state)));
  });

  test('queued restore defers notifications and stops at a miss', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(apiClient: api);
    addTearDown(fixture.runtime.dispose);
    final event = _event(fixture);
    final waiting = fixture.runtime.waitingForEvent(event);
    final transitions = <bool>[];
    waiting.addListener(() => transitions.add(waiting.value));
    final readStarted = Completer<void>();
    final releaseRead = Completer<void>();
    var reads = 0;
    fixture.backend.beforeExists = () async {
      reads++;
      if (!readStarted.isCompleted) readStarted.complete();
      await releaseRead.future;
    };

    fixture.runtime.scheduleRestoreEvent(event);
    fixture.runtime.scheduleRestoreEvent(event);
    expect(waiting.value, isTrue);
    expect(transitions, isEmpty);
    await readStarted.future;
    expect(transitions, [true]);
    expect(
      fixture.runtime.stateForEvent(event).value.status,
      TranslationStatus.idle,
    );

    releaseRead.complete();
    while (waiting.value) {
      await Future<void>.delayed(Duration.zero);
    }
    await Future<void>.delayed(Duration.zero);
    expect(transitions, [true, false]);
    expect(api.calls, 0);
    expect(reads, 1);

    fixture.runtime.scheduleRestoreEvent(event);
    expect(waiting.value, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(reads, 1);
  });

  test('waiting covers concurrent calls and shared messages', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    addTearDown(fixture.runtime.dispose);
    final event = _event(fixture);
    final waiting = fixture.runtime.waitingForEvent(event);
    final alias = _event(fixture, id: r'$alias', room: '!alias:test');
    final aliasWaiting = fixture.runtime.waitingForEvent(alias);
    expect(aliasWaiting, same(waiting));
    final first = fixture.runtime.translateEvent(event, manual: true);
    expect(waiting.value, isTrue);
    expect(aliasWaiting.value, isTrue);
    final call = await api.waitForCall(0);
    final second = fixture.runtime.translateEvent(event, manual: true);
    expect(waiting.value, isTrue);

    call.complete('translated');
    expect(await Future.wait([first, second]), ['translated', 'translated']);
    expect(waiting.value, isFalse);
    expect(api.pending, hasLength(1));
  });

  test('obsolete completions preserve newer waiting operations', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    addTearDown(fixture.runtime.dispose);
    final event = _event(fixture);
    final waiting = fixture.runtime.waitingForEvent(event);
    final old = fixture.runtime.translateEvent(event, manual: true);
    final oldFailure = expectLater(old, throwsStateError);
    final oldCall = await api.waitForCall(0);

    await fixture.runtime.setScope(TranslationScope.allRooms);
    expect(waiting.value, isFalse);
    final currentWaiting = fixture.runtime.waitingForEvent(event);
    expect(currentWaiting, isNot(same(waiting)));
    final current = fixture.runtime.translateEvent(event, manual: true);
    final currentCall = await api.waitForCall(1);
    expect(currentWaiting.value, isTrue);

    oldCall.complete('obsolete');
    await oldFailure;
    expect(waiting.value, isFalse);
    expect(currentWaiting.value, isTrue);
    currentCall.complete('current');
    expect(await current, 'current');
    expect(currentWaiting.value, isFalse);
  });

  test('cache clearing detaches the previous waiting state', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    addTearDown(fixture.runtime.dispose);
    final event = _event(fixture);
    final previousWaiting = fixture.runtime.waitingForEvent(event);
    final previous = fixture.runtime.translateEvent(event, manual: true);
    final expired = expectLater(previous, throwsStateError);
    final previousCall = await api.waitForCall(0);

    await fixture.runtime.clearCache();
    expect(previousWaiting.value, isFalse);
    final waiting = fixture.runtime.waitingForEvent(event);
    expect(waiting, isNot(same(previousWaiting)));
    expect(waiting.value, isFalse);
    final current = fixture.runtime.translateEvent(event, manual: true);
    final currentCall = await api.waitForCall(1);

    previousCall.complete('obsolete');
    await expired;
    expect(previousWaiting.value, isFalse);
    expect(waiting.value, isTrue);
    currentCall.complete('current');
    expect(await current, 'current');
    expect(waiting.value, isFalse);
  });

  test('disabling translation cancels a queued restore', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(apiClient: api);
    addTearDown(fixture.runtime.dispose);
    final event = _event(fixture);
    final waiting = fixture.runtime.waitingForEvent(event);

    fixture.runtime.scheduleRestoreEvent(event);
    expect(waiting.value, isTrue);
    await fixture.runtime.setEnabled(false);
    expect(waiting.value, isFalse);
    fixture.runtime.scheduleRestoreEvent(event);
    expect(fixture.runtime.waitingForEvent(event).value, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(api.calls, 0);
  });

  test(
    'legacy background selection migrates without losing its layout',
    () async {
      SharedPreferences.setMockInitialValues({
        _legacyBilingualStylePreference: 'background',
      });
      final store = await SharedPreferences.getInstance();
      final secrets = _MemorySecrets();
      final runtime = TranslationRuntime.forTesting();

      await runtime.initialize(
        store,
        secrets: secrets,
        cache: TranslationCache(secrets, _MemoryBackend()),
      );

      expect(runtime.bilingualColor, TranslationBilingualColor.tertiary);
      expect(runtime.bilingualStyle, TranslationBilingualStyle.background);
    },
  );

  test(
    'does not restore enabled before the privacy notice is accepted',
    () async {
      SharedPreferences.setMockInitialValues({
        _enabledPreference: true,
        _privacyPreference: false,
        _providersPreference: TranslationProviderConfig.encodeList([_provider]),
      });
      final store = await SharedPreferences.getInstance();
      final secrets = _MemorySecrets()
        ..values['chat.fluffy.translation.provider_api_key.${_provider.id}'] =
            'secret';
      final runtime = TranslationRuntime.forTesting();

      await runtime.initialize(
        store,
        secrets: secrets,
        cache: TranslationCache(secrets, _MemoryBackend()),
      );

      expect(runtime.privacyAccepted, isFalse);
      expect(runtime.enabled, isFalse);
      expect(store.getBool(_enabledPreference), isFalse);
    },
  );

  test(
    'room controls combine global defaults with nullable overrides',
    () async {
      final fixture = await _RuntimeFixture.create();
      final unencrypted = Room(
        id: RoomId('!plain:example.invalid'),
        client: fixture.client,
      );
      final encrypted =
          RoomWithTestState(
            id: RoomId('!encrypted:example.invalid'),
            client: fixture.client,
          )..putTestState(
            StrippedStateEvent(
              type: EventTypes.Encryption,
              content: {'algorithm': 'm.megolm.v1.aes-sha2'},
              senderId: fixture.client.userID!,
              stateKey: '',
            ),
          );

      await fixture.runtime.setScope(TranslationScope.allRooms);
      _expectControl(
        fixture.runtime.roomControl(unencrypted),
        value: true,
        canChange: true,
        reason: RoomTranslationLockReason.none,
      );
      _expectControl(
        fixture.runtime.roomControl(encrypted),
        value: true,
        canChange: true,
        reason: RoomTranslationLockReason.none,
      );

      await fixture.runtime.setScope(TranslationScope.unencryptedRooms);
      _expectControl(
        fixture.runtime.roomControl(unencrypted),
        value: true,
        canChange: true,
        reason: RoomTranslationLockReason.none,
      );
      _expectControl(
        fixture.runtime.roomControl(encrypted),
        value: false,
        canChange: true,
        reason: RoomTranslationLockReason.none,
      );

      await fixture.runtime.setScope(TranslationScope.none);
      _expectControl(
        fixture.runtime.roomControl(unencrypted),
        value: false,
        canChange: true,
        reason: RoomTranslationLockReason.none,
      );
      await fixture.runtime.setRoomTranslationOverride(unencrypted, true);
      _expectControl(
        fixture.runtime.roomControl(unencrypted),
        value: true,
        canChange: true,
        reason: RoomTranslationLockReason.none,
      );

      await fixture.runtime.setRoomTranslationOverride(unencrypted, false);
      _expectControl(
        fixture.runtime.roomControl(unencrypted),
        value: false,
        canChange: true,
        reason: RoomTranslationLockReason.none,
      );
      await fixture.runtime.setRoomTranslationOverride(unencrypted, null);
      expect(fixture.runtime.roomControl(unencrypted).value, isFalse);

      final otherClient = await prepareTestClient(loggedIn: true, id: 'other');
      otherClient.userID = UserId('@bob:example.invalid');
      final sameRoomForOtherUser = Room(
        id: unencrypted.id,
        client: otherClient,
      );
      _expectControl(
        fixture.runtime.roomControl(sameRoomForOtherUser),
        value: false,
        canChange: true,
        reason: RoomTranslationLockReason.none,
      );

      await fixture.runtime.setEnabled(false);
      _expectControl(
        fixture.runtime.roomControl(unencrypted),
        value: false,
        canChange: false,
        reason: RoomTranslationLockReason.globallyDisabled,
      );
    },
  );

  test('input translation settings persist independently', () async {
    final fixture = await _RuntimeFixture.create(withClient: false);
    expect(fixture.runtime.preferRoomLanguageForSource, isFalse);
    expect(fixture.runtime.preferRoomLanguageForInputTarget, isTrue);
    expect(fixture.runtime.inputMode, InputTranslationMode.disabled);
    expect(fixture.runtime.inputScope, InputTranslationScope.automaticRooms);
    expect(fixture.runtime.inputSourceLanguage, 'auto');
    expect(fixture.runtime.inputTargetLanguage, 'en');
    expect(
      fixture.runtime.inputSendMode,
      InputTranslationSendMode.shortOriginalLongTranslated,
    );

    await fixture.runtime.setInputMode(InputTranslationMode.manual);
    await fixture.runtime.setInputScope(InputTranslationScope.allRooms);
    await fixture.runtime.setInputLanguages(source: 'de', target: 'fr');
    await fixture.runtime.setInputTrigger(InputTranslationTrigger.doubleTap);
    await fixture.runtime.setInputSendMode(
      InputTranslationSendMode.shortTranslatedLongOriginal,
    );

    expect(
      fixture.runtime.preferences.store.getString(_inputModePreference),
      'manual',
    );
    expect(
      fixture.runtime.preferences.store.getString(_inputScopePreference),
      'allRooms',
    );
    expect(
      fixture.runtime.preferences.store.getString(
        _inputSourceLanguagePreference,
      ),
      'de',
    );
    expect(
      fixture.runtime.preferences.store.getString(
        _inputTargetLanguagePreference,
      ),
      'fr',
    );
    expect(
      fixture.runtime.preferences.store.getString(_inputTriggerPreference),
      'doubleTap',
    );
    expect(
      fixture.runtime.preferences.store.getString(_inputSendModePreference),
      'shortTranslatedLongOriginal',
    );
  });

  test(
    'input translation eligibility follows mode, scope, and global state',
    () async {
      final fixture = await _RuntimeFixture.create();
      final room = Room(
        id: RoomId('!input:example.invalid'),
        client: fixture.client,
      );
      final encrypted =
          RoomWithTestState(
            id: RoomId('!input-encrypted:example.invalid'),
            client: fixture.client,
          )..putTestState(
            StrippedStateEvent(
              type: EventTypes.Encryption,
              content: {'algorithm': 'm.megolm.v1.aes-sha2'},
              senderId: fixture.client.userID!,
              stateKey: '',
            ),
          );

      expect(fixture.runtime.canTranslateInput(room), isFalse);
      await fixture.runtime.setInputMode(InputTranslationMode.automatic);
      expect(fixture.runtime.canTranslateInput(room), isFalse);

      await fixture.runtime.setInputScope(InputTranslationScope.allRooms);
      expect(fixture.runtime.canTranslateInput(room), isTrue);
      expect(fixture.runtime.canTranslateInput(encrypted), isTrue);
      expect(fixture.runtime.shouldAutoTranslateInput(room), isTrue);
      expect(fixture.runtime.canManuallyTranslateInput(room), isFalse);

      await fixture.runtime.setInputSendMode(
        InputTranslationSendMode.shortTranslatedLongOriginal,
      );

      await fixture.runtime.setInputMode(InputTranslationMode.manual);
      expect(fixture.runtime.canManuallyTranslateInput(room), isTrue);
      expect(fixture.runtime.shouldAutoTranslateInput(room), isFalse);
      expect(
        fixture.runtime.inputSendMode,
        InputTranslationSendMode.shortTranslatedLongOriginal,
      );

      await fixture.runtime.setEnabled(false);
      expect(fixture.runtime.canTranslateInput(room), isFalse);
      expect(
        fixture.runtime.inputSendMode,
        InputTranslationSendMode.shortTranslatedLongOriginal,
      );
    },
  );

  test(
    'manual and automatic input translation can be enabled together',
    () async {
      final fixture = await _RuntimeFixture.create();
      final room = Room(
        id: RoomId('!input-both:example.invalid'),
        client: fixture.client,
      );
      await fixture.runtime.setInputScope(InputTranslationScope.allRooms);
      await fixture.runtime.setManualInputTranslationEnabled(true);
      await fixture.runtime.setAutomaticInputTranslationEnabled(true);
      await fixture.runtime.setInputSendMode(
        InputTranslationSendMode.shortTranslatedLongOriginal,
      );

      expect(fixture.runtime.canManuallyTranslateInput(room), isTrue);
      expect(fixture.runtime.shouldTranslateInputOnSend(room), isTrue);
      expect(
        fixture.runtime.shouldTranslateInputOnSend(room, requested: false),
        isFalse,
      );
      expect(
        fixture.runtime.preferences.inputMode,
        InputTranslationMode.manualAndAutomatic,
      );

      await fixture.runtime.setManualInputTranslationEnabled(false);
      expect(fixture.runtime.canManuallyTranslateInput(room), isFalse);
      expect(fixture.runtime.shouldTranslateInputOnSend(room), isTrue);

      await fixture.runtime.setManualInputTranslationEnabled(true);
      await fixture.runtime.setAutomaticInputTranslationEnabled(false);
      expect(fixture.runtime.canManuallyTranslateInput(room), isTrue);
      expect(fixture.runtime.shouldTranslateInputOnSend(room), isFalse);

      await fixture.runtime.setManualInputTranslationEnabled(false);
      expect(fixture.runtime.canTranslateInput(room), isFalse);
      expect(
        fixture.runtime.preferences.inputMode,
        InputTranslationMode.disabled,
      );
    },
  );

  for (final mode in InputTranslationMode.values) {
    test('restores saved input translation mode ${mode.name}', () async {
      final fixture = await _RuntimeFixture.create(
        withClient: false,
        inputMode: mode,
      );
      expect(
        fixture.runtime.manualInputTranslationEnabled,
        mode == InputTranslationMode.manual ||
            mode == InputTranslationMode.manualAndAutomatic,
      );
      expect(
        fixture.runtime.automaticInputTranslationEnabled,
        mode == InputTranslationMode.automatic ||
            mode == InputTranslationMode.manualAndAutomatic,
      );
    });
  }

  test('disabled global translation bypasses every input send mode', () async {
    final fixture = await _RuntimeFixture.create();
    final room = Room(
      id: RoomId('!input-send:example.invalid'),
      client: fixture.client,
    );
    await fixture.runtime.setInputMode(InputTranslationMode.automatic);
    await fixture.runtime.setInputScope(InputTranslationScope.allRooms);
    await fixture.runtime.setInputSendMode(
      InputTranslationSendMode.shortTranslatedLongOriginal,
    );

    expect(fixture.runtime.shouldTranslateInputOnSend(room), isTrue);
    expect(
      fixture.runtime.shouldTranslateInputOnSend(room, requested: false),
      isFalse,
    );

    await fixture.runtime.setEnabled(false);

    expect(fixture.runtime.shouldTranslateInputOnSend(room), isFalse);
    expect(
      fixture.runtime.shouldTranslateInputOnSend(room, requested: true),
      isFalse,
    );
  });

  test('input translation uses no event translation cache', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final room = Room(
      id: RoomId('!input-cache:example.invalid'),
      client: fixture.client,
    );
    await fixture.runtime.setInputMode(InputTranslationMode.manual);
    await fixture.runtime.setInputScope(InputTranslationScope.allRooms);

    expect(
      await fixture.runtime.translateInputText(room, 'hello'),
      'translated',
    );
    expect(api.calls, 1);
    expect(fixture.backend.present, isFalse);
    expect(
      fixture.secrets.values,
      isNot(contains('chat.fluffy.translation.cache_master_key')),
    );
  });

  test('input filtering follows the switch without creating a cache', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final room = _event(fixture).room;
    const source = 'https://example.com';
    await runtime.setInputMode(InputTranslationMode.manualAndAutomatic);
    await runtime.setInputScope(InputTranslationScope.allRooms);

    expect(runtime.skipUnnecessaryTranslation, isTrue);
    expect(await runtime.translateInputText(room, source), source);
    expect(api.calls, 0);
    await runtime.setSkipUnnecessaryTranslation(false);
    expect(await runtime.translateInputText(room, source), 'translated');
    expect(api.calls, 1);
    expect(fixture.backend.present, isFalse);

    final store = await SharedPreferences.getInstance();
    await store.reload();
    final reopened = TranslationRuntime.forTesting();
    addTearDown(reopened.dispose);
    await reopened.initialize(
      store,
      secrets: fixture.secrets,
      cache: TranslationCache(fixture.secrets, _MemoryBackend()),
    );
    expect(reopened.skipUnnecessaryTranslation, isFalse);
  });

  test('cache hits precede filtering and refresh uses the switch', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final event = _event(fixture, source: '１２３、👍');
    final key = _eventCacheKey(event);
    await runtime.cache.write(key, 'previous translation');

    expect(
      await runtime.translateEvent(event, manual: true),
      'previous translation',
    );
    expect(await runtime.translateEvent(event, manual: true), key.source);
    expect(fixture.backend.records.single['ciphertext'], '=');
    expect(api.calls, 0);

    await runtime.setSkipUnnecessaryTranslation(false);
    expect(await runtime.restoreEvent(event), key.source);
    expect(api.calls, 0);
    expect(await runtime.translateEvent(event, manual: true), 'translated');
    expect(api.calls, 1);
    expect(fixture.backend.records.single['ciphertext'], isNot('='));
  });

  test('automatic filtering handles rich text and captions', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    await runtime.setScope(TranslationScope.allRooms);
    final richText = _event(fixture, source: '１２３');
    richText.content.addAll({
      'format': 'org.matrix.custom.html',
      'formatted_body': '<strong>１２３</strong>',
    });
    final caption = _mediaEvent(fixture, source: '👍');

    expect(await runtime.restoreEvent(richText), '<strong>１２３</strong>');
    expect(await runtime.restoreEvent(caption), '👍');
    expect(api.calls, 0);
    expect(fixture.backend.records.map((row) => row['ciphertext']), ['=', '=']);
  });

  test('model output must exactly match to use the marker', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    await runtime.setSkipUnnecessaryTranslation(false);
    final event = _event(fixture);

    final first = runtime.translateEvent(event, manual: true);
    (await api.waitForCall(0)).complete(event.body);
    expect(await first, event.body);
    expect(fixture.backend.records.single['ciphertext'], '=');

    final second = runtime.translateEvent(event, manual: true);
    final modelCall = await api.waitForCall(1);
    expect(fixture.backend.records, isEmpty);
    final spaced = '${event.body} ';
    modelCall.complete(spaced);
    expect(await second, spaced);
    expect(fixture.backend.records.single['ciphertext'], isNot('='));
    expect(await runtime.cache.read(_eventCacheKey(event)), spaced);
  });

  test('missing credentials are logged before calling the provider', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    addTearDown(fixture.runtime.dispose);
    fixture.secrets.values.clear();
    final logs = TranslationTestLogs();
    await expectLater(
      fixture.runtime.translateEvent(_event(fixture), manual: true),
      throwsStateError,
    );
    expect(logs.warnings.single, contains('API key missing'));
    expect(logs.errors, isEmpty);
    expect(api.calls, 0);
  });

  test('provider tests log key read errors without storage details', () async {
    final fixture = await _RuntimeFixture.create(withClient: false);
    addTearDown(fixture.runtime.dispose);
    fixture.secrets.readError = StateError('private storage details');
    final logs = TranslationTestLogs();
    await expectLater(
      fixture.runtime.testProvider(_provider, ''),
      throwsStateError,
    );
    expect(logs.warnings, isEmpty);
    expect(logs.errors.single, contains('API key read failed'));
    expect(logs.errors.single, isNot(contains('private')));
  });

  test(
    'input retries then repartitions failed tasks for the next provider',
    () async {
      final api = _ControlledApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
        inputMode: InputTranslationMode.manual,
      );
      final runtime = fixture.runtime;
      addTearDown(runtime.dispose);
      final primary = runtime.providers.single.copyWith(maxRetries: 1);
      await runtime.saveProvider(primary);
      final disabled = _otherProvider('disabled').copyWith(enabled: false);
      final messages = _otherProvider(
        'messages',
      ).copyWith(purpose: TranslationProviderPurpose.message);
      final backup = _otherProvider('backup').copyWith(
        purpose: TranslationProviderPurpose.input,
        batchSettings: const TranslationBatchSettings(
          mergeWindowMs: 0,
          maxMessages: 1,
        ),
      );
      for (final provider in [disabled, messages, backup]) {
        await runtime.saveProvider(provider, apiKey: 'test-key');
      }
      await runtime.reorderProviders([
        disabled.id,
        messages.id,
        primary.id,
        backup.id,
      ]);
      await runtime.setInputScope(InputTranslationScope.allRooms);
      final room = Room(id: RoomId('!private:test'), client: fixture.client);
      final translations = Future.wait([
        runtime.translateInputText(room, 'first draft'),
        runtime.translateInputText(room, 'second draft'),
      ]);

      final first = await api.waitForCall(0);
      expect(first.provider.id, primary.id);
      expect(first.messages.values.map((message) => message.text), [
        'first draft',
        'second draft',
      ]);
      first.result.completeError(TimeoutException('response timed out'));
      final second = await api.waitForCall(1);
      expect(second.provider.id, primary.id);
      expect(second.messages.keys, first.messages.keys);
      second.complete('   ');

      final expected = ['first translated', 'second translated'];
      for (final (index, value) in expected.indexed) {
        final call = await api.waitForCall(index + 2);
        expect(call.provider.id, backup.id);
        expect(call.messages, hasLength(1));
        call.complete(value);
      }
      expect(await translations, expected);
      expect(api.pending, hasLength(4));

      final messageResult = runtime.translateEvent(
        _event(fixture),
        manual: true,
      );
      final messageCall = await api.waitForCall(4);
      expect(messageCall.provider.id, messages.id);
      messageCall.complete('translated message');
      expect(await messageResult, 'translated message');
    },
  );

  test('a missing API key advances to the next eligible provider', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    await runtime.preferences.deleteAuthentication(_provider.id);
    final backup = _otherProvider('backup');
    await runtime.saveProvider(backup, apiKey: 'test-key');
    final result = runtime.translateEvent(_event(fixture), manual: true);
    final call = await api.waitForCall(0);
    expect(call.provider.id, backup.id);
    call.complete('from backup');
    expect(await result, 'from backup');
    expect(api.pending, hasLength(1));
  });

  test('an expired translation never reaches a fallback provider', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    await runtime.saveProvider(_otherProvider('backup'), apiKey: 'test-key');
    final result = runtime.translateEvent(_event(fixture), manual: true);
    final expired = expectLater(result, throwsStateError);
    final call = await api.waitForCall(0);
    await runtime.setEnabled(false);
    call.result.completeError(TimeoutException('response timed out'));
    await expired;
    expect(api.pending, hasLength(1));
  });

  test('input translation response expires after a runtime change', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final room = Room(
      id: RoomId('!input-race:example.invalid'),
      client: fixture.client,
    );
    await fixture.runtime.setInputMode(InputTranslationMode.manual);
    await fixture.runtime.setInputScope(InputTranslationScope.allRooms);

    final logs = TranslationTestLogs();
    final translation = fixture.runtime.translateInputText(room, 'hello');
    final call = await api.waitForCall(0);
    await fixture.runtime.setInputLanguages(source: 'de', target: 'fr');
    call.complete('late');
    await expectLater(translation, throwsA(isA<StateError>()));
    expect(logs.warnings, isEmpty);
    expect(logs.errors, isEmpty);
    expect(fixture.backend.present, isFalse);
  });

  test('leaving a shared room preserves the common metadata', () async {
    final fixture = await _RuntimeFixture.create();
    final secondClient = await prepareTestClient(loggedIn: true);
    secondClient.userID = UserId('@bob:example.invalid');
    const roomId = '!shared:example.invalid';
    fixture.client.rooms = [Room(id: RoomId(roomId), client: fixture.client)];
    secondClient.rooms = [Room(id: RoomId(roomId), client: secondClient)];
    fixture.runtime.attachClients([fixture.client, secondClient]);
    final first = TranslationCacheKey(
      userId: fixture.client.userID!,
      roomId: roomId,
      eventId: r'$event',
      source: 'source',
      sourceLanguage: 'auto',
      targetLanguage: 'en',
      messageType: MessageTypes.Text,
    );
    final second = TranslationCacheKey(
      userId: secondClient.userID!,
      roomId: roomId,
      eventId: r'$event',
      source: 'source',
      sourceLanguage: 'auto',
      targetLanguage: 'en',
      messageType: MessageTypes.Text,
    );
    await fixture.runtime.cache.write(first, 'shared');
    expect(await fixture.runtime.cache.read(second), 'shared');

    fixture.client.rooms = [];
    await fixture.runtime.invalidateRoomUnlessLocallyReferenced(
      roomId,
      excludingClient: fixture.client,
    );
    final references = fixture.backend.rows[CacheStore.messageMetadata]!.values;
    expect(references, hasLength(1));
    expect(references.single.containsKey('user_id'), isFalse);
    expect(await fixture.runtime.cache.read(second), 'shared');
    expect(fixture.backend.records, hasLength(1));
    fixture.runtime.dispose();
  });

  test(
    'logout uses recorded rooms and a reattached client preserves local references',
    () async {
      final fixture = await _RuntimeFixture.create();
      final secondClient = await prepareTestClient(
        loggedIn: true,
        id: 'second',
      );
      secondClient.userID = UserId('@bob:example.invalid');
      const roomId = '!shared:example.invalid';
      final firstRoom = Room(id: RoomId(roomId), client: fixture.client);
      final secondRoom = Room(id: RoomId(roomId), client: secondClient);
      fixture.client.rooms = [firstRoom];
      secondClient.rooms = [secondRoom];
      fixture.runtime.attachClient(fixture.client);
      fixture.runtime.attachClient(secondClient);

      final event = Event(
        content: {'msgtype': MessageTypes.Text, 'body': 'source'},
        type: EventTypes.Message,
        eventId: EventId(r'$event'),
        senderId: fixture.client.userID!,
        originServerTs: DateTime.utc(2026),
        room: firstRoom,
      );
      final stateBeforeLogout = fixture.runtime.stateForEvent(event);
      expect(stateBeforeLogout.value.status, TranslationStatus.idle);

      final key = TranslationCacheKey(
        userId: fixture.client.userID!,
        roomId: roomId,
        eventId: r'$event',
        source: 'source',
        sourceLanguage: 'auto',
        targetLanguage: 'en',
        messageType: MessageTypes.Text,
      );
      await fixture.runtime.cache.write(key, 'translation');

      // Matrix clears Client.rooms during logout. The runtime must retain the
      // snapshot captured by attachClient, while respecting another client
      // that still has a readable local room.
      fixture.client.rooms = [];
      await fixture.runtime.detachLoggedOutClient(fixture.client);
      expect(await fixture.runtime.cache.read(key), 'translation');
      final stateAfterLogout = fixture.runtime.stateForEvent(event);
      expect(identical(stateAfterLogout, stateBeforeLogout), isFalse);
      expect(stateAfterLogout.value.status, TranslationStatus.idle);

      // The newly attached client must itself have a recorded snapshot, so its
      // later logout invalidates the room even after its room list is cleared.
      secondClient.rooms = [];
      await fixture.runtime.detachLoggedOutClient(secondClient);
      expect(await fixture.runtime.cache.read(key), isNull);
      expect(fixture.backend.deletedRoomIds, contains(roomId));
    },
  );

  test('emote translations receive a per-message action note', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    addTearDown(fixture.runtime.dispose);
    final emote = _event(
      fixture,
      source: 'waves',
      messageType: MessageTypes.Emote,
    );

    final translation = fixture.runtime.translateEvent(emote, manual: true);
    final request = await api.waitForCall(0);
    final message = request.messages.values.single;
    expect(message.text, 'waves');
    expect(message.translationNote, 'Preserve the action semantics.');
    request.complete('挥手');
    expect(await translation, '挥手');
  });

  for (final (messageType, eventType) in const [
    (MessageTypes.Image, EventTypes.Message),
    (MessageTypes.File, EventTypes.Message),
    (MessageTypes.Video, EventTypes.Message),
    (MessageTypes.Audio, EventTypes.Message),
    (MessageTypes.Sticker, EventTypes.Message),
    (MessageTypes.Sticker, EventTypes.Sticker),
  ]) {
    test('$eventType/$messageType translates only its caption', () async {
      final api = _ControlledApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      final event = _mediaEvent(
        fixture,
        messageType: messageType,
        eventType: eventType,
        source: 'A caption to translate',
      );

      expect(fixture.runtime.canTranslateEvent(event), isTrue);
      expect(fixture.runtime.shouldAutoTranslate(event), isFalse);
      final translation = fixture.runtime.translateEvent(event, manual: true);
      final request = await api.waitForCall(0);
      expect(request.messages.values.single.text, 'A caption to translate');
      request.complete('Translated caption');
      expect(await translation, 'Translated caption');
      expect(
        fixture.runtime.stateForEvent(event).value.translation,
        'Translated caption',
      );
    });

    test('$eventType/$messageType skips noncaptions', () async {
      final api = _RecordingApiClient();
      final fixture = await _RuntimeFixture.create(apiClient: api);
      for (final (source, filename) in const [
        ('attachment.bin', 'attachment.bin'),
        ('Unidentified attachment', null),
        ('', 'attachment.bin'),
        ('   ', 'attachment.bin'),
      ]) {
        final event = _mediaEvent(
          fixture,
          messageType: messageType,
          eventType: eventType,
          source: source,
          filename: filename,
        );
        expect(fixture.runtime.canTranslateEvent(event), isFalse);
        expect(
          await fixture.runtime.translateEvent(event, manual: true),
          isNull,
        );
      }
      expect(api.calls, 0);
      expect(fixture.backend.present, isFalse);
    });
  }

  test('real stickers need no msgtype to expose an explicit caption', () async {
    final fixture = await _RuntimeFixture.create();
    final event = _mediaEvent(
      fixture,
      eventType: EventTypes.Sticker,
      source: 'Sticker caption',
    )..content.remove('msgtype');

    expect(fixture.runtime.canTranslateEvent(event), isTrue);
    expect(fixture.runtime.sourceForEvent(event), 'Sticker caption');
    await fixture.runtime.setEnabled(false);
    expect(fixture.runtime.canTranslateEvent(event), isFalse);
  });

  test('media captions stay plain and text messages stay rich', () async {
    final fixture = await _RuntimeFixture.create();
    for (final caption in const [
      'Look at this picture',
      '**literal** <caption> &amp; &\nsecond line',
    ]) {
      final event = _mediaEvent(
        fixture,
        source: caption,
        extraContent: {
          'format': 'org.matrix.custom.html',
          'formatted_body': '<strong>Look at this picture</strong>',
        },
      );

      expect(event.fileDescription, caption);
      expect(fixture.runtime.sourceForEvent(event), caption);
    }
    final text = _event(fixture, source: 'Look at this picture');
    text.content.addAll({
      'format': 'org.matrix.custom.html',
      'formatted_body': '<strong>Look at this picture</strong>',
    });
    expect(
      fixture.runtime.sourceForEvent(text),
      '<strong>Look at this picture</strong>',
    );
  });

  test('caption sources omit reply fallback text', () async {
    final fixture = await _RuntimeFixture.create();
    for (final richCaption in const [false, true]) {
      final event = _mediaEvent(
        fixture,
        source: '> <@sender:test> Quoted message\n\nReply caption',
        extraContent: {
          'm.relates_to': {
            'm.in_reply_to': {'event_id': r'$replied-to'},
          },
          if (richCaption) ...{
            'format': 'org.matrix.custom.html',
            'formatted_body':
                '<mx-reply>Quoted message</mx-reply>'
                '<strong>Reply caption</strong>',
          },
        },
      );

      expect(fixture.runtime.sourceForEvent(event), 'Reply caption');
    }
  });

  test('plain replies translate and cache only the reply text', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    const body = 'Reply text';
    const fallback = '> <@sender:test> Quoted message\n> Second line\n\n';
    final reply = _event(fixture, source: '$fallback$body');
    reply.content['m.relates_to'] = {
      'm.in_reply_to': {'event_id': r'$replied-to'},
    };

    final translation = fixture.runtime.translateEvent(reply, manual: true);
    final request = await api.waitForCall(0);
    expect(request.messages.values.single.text, body);
    request.complete('Translated reply');
    expect(await translation, 'Translated reply');

    final alias = _event(fixture, id: r'$reply-text', source: body);
    expect(await fixture.runtime.restoreEvent(alias), 'Translated reply');
    expect(api.pending, hasLength(1));

    reply.content['body'] = fallback;
    expect(fixture.runtime.canTranslateEvent(reply), isFalse);
  });

  test('raw edits and displayed replies use the same source', () async {
    final fixture = await _RuntimeFixture.create();
    final displayed = _event(
      fixture,
      source: '> <@sender:test> Quoted message\n\nEdited reply',
    );
    final edit = _event(fixture, source: '* Edited reply');
    edit.content.addAll({
      'm.relates_to': {
        'rel_type': RelationshipTypes.edit,
        'event_id': r'$original',
      },
      'm.new_content': displayed.content,
    });
    expect(fixture.runtime.sourceForEvent(edit), 'Edited reply');
    expect(fixture.runtime.sourceForEvent(displayed), 'Edited reply');

    const formatted = '<strong>Edited reply</strong>';
    displayed.content.addAll({
      'format': 'org.matrix.custom.html',
      'formatted_body': formatted,
    });
    expect(fixture.runtime.sourceForEvent(edit), formatted);
    expect(fixture.runtime.sourceForEvent(displayed), formatted);
  });

  test('automatic captions share cache independently of filenames', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final event = _mediaEvent(fixture, source: 'A shared caption');
    await fixture.runtime.setScope(TranslationScope.allRooms);
    expect(fixture.runtime.shouldAutoTranslate(event), isTrue);
    expect(await fixture.runtime.restoreEvent(event), 'translated');
    await fixture.runtime.setScope(TranslationScope.none);
    final alias = _mediaEvent(
      fixture,
      id: r'$caption-alias',
      room: '!other-room:test',
      source: 'A shared caption',
      filename: 'different-name.png',
    );
    expect(fixture.runtime.shouldAutoTranslate(alias), isFalse);
    expect(await fixture.runtime.restoreEvent(alias), 'translated');
    expect(
      await fixture.runtime.restoreEvent(
        _event(fixture, source: 'A shared caption'),
      ),
      'translated',
    );
    expect(api.calls, 1);

    await fixture.runtime.deleteProvider(_provider.id);
    final restarted = TranslationRuntime.forTesting();
    await restarted.initialize(
      fixture.runtime.preferences.store,
      secrets: fixture.secrets,
      apiClient: api,
      cache: TranslationCache(fixture.secrets, fixture.backend),
    );
    expect(await restarted.restoreEvent(alias), 'translated');
    expect(api.calls, 1);
    restarted.dispose();

    await fixture.runtime.setEnabled(false);
    final reads = fixture.backend.openExistingCalls;
    expect(await fixture.runtime.restoreEvent(alias), isNull);
    expect(fixture.backend.openExistingCalls, reads);
  });

  test('raw media edits select captions and reject removed ones', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final newContent = <String, Object?>{
      'msgtype': MessageTypes.Image,
      'filename': 'attachment.bin',
      'body': 'Replacement caption',
      'format': 'org.matrix.custom.html',
      'formatted_body': '<b>Replacement caption</b>',
    };
    final event = _mediaEvent(
      fixture,
      source: '* Replacement caption',
      extraContent: {
        'm.relates_to': {
          'rel_type': RelationshipTypes.edit,
          'event_id': r'$original',
        },
        'm.new_content': newContent,
      },
    );

    expect(fixture.runtime.sourceForEvent(event), 'Replacement caption');
    expect(event.fileDescription, 'Replacement caption');
    final translation = fixture.runtime.translateEvent(event, manual: true);
    final expired = expectLater(translation, throwsStateError);
    final request = await api.waitForCall(0);
    expect(request.messages.values.single.text, 'Replacement caption');

    newContent['body'] = 'attachment.bin';
    newContent.remove('formatted_body');
    expect(fixture.runtime.sourceForEvent(event), isEmpty);
    expect(event.fileDescription, isNull);
    expect(fixture.runtime.canTranslateEvent(event), isFalse);
    request.complete('Obsolete caption');
    await expired;
    expect(fixture.backend.present, isFalse);
    expect(await fixture.runtime.translateEvent(event, manual: true), isNull);
    expect(api.pending, hasLength(1));
  });

  test('a historical redaction only invalidates the edited chain', () async {
    final fixture = await _RuntimeFixture.create();
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final original = _event(fixture);
    final edit = _event(fixture, id: 'edit', source: 'edited');
    final sibling = _event(fixture, id: 'sibling', source: 'another edit');
    final unrelated = _event(fixture, id: 'unrelated', source: 'unrelated');
    final alias = _event(fixture, id: 'alias', room: '!another:test');
    fixture.client.rooms = [original.room, alias.room];
    runtime.attachClient(fixture.client);
    runtime.observeDisplayEvent(original, edit);
    runtime.observeDisplayEvent(original, sibling);
    for (final event in [original, edit, sibling, unrelated, alias]) {
      await runtime.cache.write(_eventCacheKey(event), 'local ${event.body}');
      await runtime.restoreEvent(event);
    }
    final before = runtime.revision;
    final otherState = runtime.stateForEvent(unrelated);
    final sharedState = runtime.stateForEvent(alias);
    final notifications = <String?>[];
    otherState.addListener(
      () => notifications.add(otherState.value.translation),
    );
    final done = Completer<void>();
    var blocked = false;
    runtime.addListener(() {
      if (!runtime.canTranslateEvent(original)) blocked = true;
      if (blocked && runtime.canTranslateEvent(original) && !done.isCompleted) {
        done.complete();
      }
    });
    fixture.client.onHistoryEvent.add(
      Event(
        room: original.room,
        eventId: EventId('redaction'),
        senderId: original.senderId,
        type: EventTypes.Redaction,
        originServerTs: DateTime.utc(2026, 2),
        redacts: edit.eventId,
        content: {},
      ),
    );
    await done.future.timeout(const Duration(seconds: 3));
    for (final event in [original, edit, sibling]) {
      expect(runtime.stateForEvent(event).value.translation, isNull);
    }
    expect(runtime.revision, before);
    expect(notifications, isEmpty);
    expect(runtime.stateForEvent(unrelated), same(otherState));
    expect(otherState.value.translation, 'local unrelated');
    expect(runtime.stateForEvent(alias), same(sharedState));
    expect(sharedState.value.translation, 'local hello');
    expect(fixture.backend.records, hasLength(2));
  });

  test('a revoked message leaves batch peers running', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(apiClient: api);
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final first = _event(fixture);
    final second = _event(fixture, id: 'peer', source: 'peer');
    final old = runtime.translateEvent(first, manual: true);
    final expired = expectLater(old, throwsStateError);
    final other = runtime.translateEvent(second, manual: true);
    final call = await api.waitForCall(0);
    expect(call.messages, hasLength(2));
    await runtime.invalidateEventIfExists(first.room.id, first.eventId);
    final replacement = runtime.stateForEvent(first);
    expect(runtime.waitingForEvent(second).value, isTrue);
    call.complete('survived');
    await expired;
    expect(await other, 'survived');
    expect(replacement.value.translation, isNull);
    expect(await runtime.cache.read(_eventCacheKey(first)), isNull);
    expect(await runtime.cache.read(_eventCacheKey(second)), 'survived');
    expect(api.pending, hasLength(1));
  });

  test('a stale prefetch cannot replace a new target language', () async {
    final fixture = await _RuntimeFixture.create();
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final prefetch = TranslationTimelinePrefetch(runtime);
    addTearDown(prefetch.dispose);
    final event = _event(fixture);
    await runtime.cache.write(_eventCacheKey(event), 'old language');
    final started = Completer<void>();
    final release = Completer<void>();
    fixture.backend.beforeExists = () async {
      if (!started.isCompleted) started.complete();
      await release.future;
    };
    final pending = prefetch.updateEvents([event]);
    await started.future.timeout(const Duration(seconds: 3));
    final original = runtime.stateForEvent(event);
    await runtime.setLanguages(source: 'auto', target: 'de');
    release.complete();
    await pending;
    expect(original.value.translation, isNull);
    expect(runtime.stateForEvent(event).value.translation, isNull);
  });

  test('a late decrypted edit invalidates the original translation', () async {
    final fixture = await _RuntimeFixture.create(
      apiClient: _RecordingApiClient(),
      mergeWindowMs: 0,
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    final original = _event(fixture);
    fixture.client.rooms = [original.room];
    runtime.attachClient(fixture.client);
    expect(await runtime.translateEvent(original, manual: true), 'translated');
    expect(fixture.backend.records, hasLength(1));

    final invalidated = Completer<void>();
    runtime.addListener(() {
      if (!invalidated.isCompleted &&
          runtime.canTranslateEvent(original) &&
          fixture.backend.records.isEmpty) {
        invalidated.complete();
      }
    });
    fixture.client.onDecryptedTimelineEvent.add(
      Event(
        type: EventTypes.Message,
        eventId: EventId(r'$decrypted-edit'),
        senderId: original.senderId,
        originServerTs: original.originServerTs.add(const Duration(seconds: 1)),
        room: original.room,
        content: {
          'msgtype': MessageTypes.Text,
          'body': '* edited',
          'm.new_content': {'msgtype': MessageTypes.Text, 'body': 'edited'},
          'm.relates_to': {
            'rel_type': RelationshipTypes.edit,
            'event_id': original.eventId,
          },
        },
      ),
    );
    await invalidated.future.timeout(const Duration(seconds: 3));
    expect(runtime.stateForEvent(original).value.translation, isNull);
  });

  test('caption edits expire requests and invalidate caches', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final event = _mediaEvent(fixture, source: 'Before editing');
    final previous = fixture.runtime.translateEvent(event, manual: true);
    final expired = expectLater(previous, throwsStateError);
    final first = await api.waitForCall(0);
    event.content['body'] = 'After editing';
    first.complete('Outdated caption');
    await expired;
    expect(fixture.backend.present, isFalse);

    final current = fixture.runtime.translateEvent(event, manual: true);
    final second = await api.waitForCall(1);
    expect(second.messages.values.single.text, 'After editing');
    second.complete('Current caption');
    expect(await current, 'Current caption');
    expect(fixture.backend.records, hasLength(1));
    await fixture.runtime.invalidateEventIfExists(event.room.id, event.eventId);
    expect(fixture.runtime.stateForEvent(event).value.translation, isNull);
    expect(fixture.backend.records, isEmpty);
  });

  test('disabling while the API key is loading prevents the request', () async {
    final keyReadStarted = Completer<void>();
    final releaseKeyRead = Completer<void>();
    final secrets =
        _MemorySecrets(
            delayedReadNumber: 1,
            readStarted: keyReadStarted,
            releaseRead: releaseKeyRead,
          )
          ..values['chat.fluffy.translation.provider_api_key.${_provider.id}'] =
              'secret';
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      secrets: secrets,
      apiClient: api,
      mergeWindowMs: 0,
    );
    final room = Room(
      id: RoomId('!race:example.invalid'),
      client: fixture.client,
    );
    final event = Event(
      content: {'msgtype': MessageTypes.Text, 'body': 'hello'},
      type: EventTypes.Message,
      eventId: EventId(r'$race'),
      senderId: fixture.client.userID!,
      originServerTs: DateTime.utc(2026),
      room: room,
    );

    final translation = fixture.runtime.translateEvent(event, manual: true);
    final failedTranslation = expectLater(
      translation,
      throwsA(isA<StateError>()),
    );
    await keyReadStarted.future;
    await fixture.runtime.setEnabled(false);
    releaseKeyRead.complete();

    await failedTranslation;
    expect(api.calls, 0);
    expect(fixture.backend.present, isFalse);
    expect(
      secrets.values,
      isNot(contains('chat.fluffy.translation.cache_master_key')),
    );
  });

  test(
    'an in-place Event edit expires the old request and uses the new source',
    () async {
      final api = _ControlledApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      final room = Room(
        id: RoomId('!edit:example.invalid'),
        client: fixture.client,
      );
      final event = Event(
        content: {'msgtype': MessageTypes.Text, 'body': 'before'},
        type: EventTypes.Message,
        eventId: EventId(r'$edit'),
        senderId: fixture.client.userID!,
        originServerTs: DateTime.utc(2026),
        room: room,
      );

      final oldTranslation = fixture.runtime.translateEvent(
        event,
        manual: true,
      );
      final firstCall = await api.waitForCall(0);
      expect(firstCall.messages.values.single.text, 'before');

      // Matrix may update the existing Event instance rather than replacing
      // it. The request must compare its captured source with this new value.
      event.content['body'] = 'after';
      firstCall.complete('old translation');
      await expectLater(oldTranslation, throwsA(isA<StateError>()));
      expect(fixture.backend.present, isFalse);

      final newTranslation = fixture.runtime.translateEvent(
        event,
        manual: true,
      );
      final secondCall = await api.waitForCall(1);
      expect(secondCall.messages.values.single.text, 'after');
      secondCall.complete('new translation');
      expect(await newTranslation, 'new translation');
      expect(fixture.backend.records, hasLength(1));
    },
  );

  test(
    'room auto off restores shared cache after restart without a provider',
    () async {
      final api = _RecordingApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      final first = _event(fixture, id: r'$first', room: '!first:test');
      expect(
        await fixture.runtime.translateEvent(first, manual: true),
        'translated',
      );
      await fixture.runtime.deleteProvider(_provider.id);
      expect(fixture.runtime.enabled, isTrue);
      final restarted = TranslationRuntime.forTesting();
      await restarted.initialize(
        fixture.runtime.preferences.store,
        secrets: fixture.secrets,
        apiClient: api,
        cache: TranslationCache(fixture.secrets, fixture.backend),
      );
      final alias = _event(fixture, id: r'$alias', room: '!other:test');
      expect(restarted.shouldAutoTranslate(alias), isFalse);
      expect(await restarted.restoreEvent(alias), 'translated');
      expect(restarted.stateForEvent(alias).value.translation, 'translated');
      expect(
        await restarted.restoreEvent(_event(fixture, source: 'uncached')),
        isNull,
      );
      expect(api.calls, 1);
      restarted.dispose();
    },
  );

  test(
    'a shared write clears another account cached miss without a second request',
    () async {
      final api = _RecordingApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      final secondClient = await prepareTestClient(loggedIn: true);
      secondClient.userID = UserId('@bob:example.invalid');
      final first = _event(fixture);
      final second = Event(
        content: {'msgtype': MessageTypes.Text, 'body': 'hello'},
        type: EventTypes.Message,
        eventId: EventId(r'$other-account'),
        senderId: secondClient.userID!,
        originServerTs: DateTime.utc(2026),
        room: Room(id: RoomId('!other-account:test'), client: secondClient),
      );

      expect(fixture.runtime.shouldAutoTranslate(second), isFalse);
      expect(await fixture.runtime.restoreEvent(second), isNull);
      expect(api.calls, 0);
      expect(
        await fixture.runtime.translateEvent(first, manual: true),
        'translated',
      );
      expect(await fixture.runtime.restoreEvent(second), 'translated');
      expect(
        fixture.runtime.stateForEvent(second).value.translation,
        'translated',
      );
      expect(api.calls, 1);
      expect(fixture.backend.records, hasLength(1));
      fixture.runtime.dispose();
    },
  );

  test(
    'first manual click loads shared cache; next click forces one fresh request',
    () async {
      final api = _ControlledApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      final event = _event(fixture);
      final initial = fixture.runtime.translateEvent(event, manual: true);
      (await api.waitForCall(0)).complete('old');
      expect(await initial, 'old');
      final alias = _event(fixture, id: r'$alias', room: '!alias:test');
      expect(await fixture.runtime.translateEvent(alias, manual: true), 'old');
      expect(api.pending, hasLength(1));
      final refresh = fixture.runtime.translateEvent(
        alias,
        manual: true,
        forceRefresh: true,
      );
      final request = await api.waitForCall(1);
      final duplicate = fixture.runtime.translateEvent(
        event,
        manual: true,
        forceRefresh: true,
      );
      expect(fixture.runtime.stateForEvent(alias).value.translation, 'old');
      expect(
        fixture.runtime.stateForEvent(alias).value.status,
        TranslationStatus.loading,
      );
      request.complete('new');
      expect(await refresh, 'new');
      expect(await duplicate, 'new');
      expect(fixture.runtime.stateForEvent(event).value.translation, 'new');
      expect(api.pending, hasLength(2));
    },
  );

  test(
    'failed refresh retains previous translation; deletion overrides fallback',
    () async {
      final api = _ControlledApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      final event = _event(fixture);
      final initial = fixture.runtime.translateEvent(event, manual: true);
      (await api.waitForCall(0)).complete('old');
      await initial;
      final refresh = fixture.runtime.translateEvent(
        event,
        manual: true,
        forceRefresh: true,
      );
      expect(fixture.runtime.waitingForEvent(event).value, isTrue);
      final failed = expectLater(refresh, throwsStateError);
      (await api.waitForCall(
        1,
      )).result.completeError(StateError('network failed'));
      await failed;
      expect(fixture.runtime.waitingForEvent(event).value, isFalse);
      expect(fixture.runtime.stateForEvent(event).value.translation, 'old');
      expect(
        fixture.runtime.stateForEvent(event).value.status,
        TranslationStatus.failed,
      );
      final retry = fixture.runtime.translateEvent(
        event,
        manual: true,
        forceRefresh: true,
      );
      final expired = expectLater(retry, throwsStateError);
      final call = await api.waitForCall(2);
      await fixture.runtime.invalidateEventIfExists(
        event.room.id,
        event.eventId,
      );
      call.complete('obsolete');
      await expired;
      expect(fixture.runtime.stateForEvent(event).value.translation, isNull);
      expect(fixture.backend.records, isEmpty);
    },
  );

  test('local write errors do not implicate the provider', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    addTearDown(fixture.runtime.dispose);
    fixture.backend.beforePutAll = () async => throw StateError('private');
    final logs = TranslationTestLogs();
    await expectLater(
      fixture.runtime.translateEvent(_event(fixture), manual: true),
      throwsStateError,
    );
    expect(api.calls, 1);
    expect(logs.warnings, isEmpty);
    expect(logs.errors.single, contains('Local cache write failed'));
    expect(logs.errors.single, isNot(contains('private')));
  });

  test('a runtime change rolls back an in-flight cache write', () async {
    final logs = TranslationTestLogs();
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    addTearDown(fixture.runtime.dispose);
    final event = _event(fixture);
    final writeStarted = Completer<void>();
    final releaseWrite = Completer<void>();
    addTearDown(() {
      if (!releaseWrite.isCompleted) releaseWrite.complete();
    });
    fixture.backend.beforePutAll = () async {
      writeStarted.complete();
      await releaseWrite.future;
    };

    final result = fixture.runtime.translateEvent(event, manual: true);
    final expectation = expectLater(result, throwsStateError);
    (await api.waitForCall(0)).complete('obsolete');
    await writeStarted.future;
    await fixture.runtime.setLanguages(source: 'de', target: 'fr');
    releaseWrite.complete();

    await expectation;
    expect(logs.warnings, isEmpty);
    expect(logs.errors, isEmpty);
    expect(fixture.backend.records, isEmpty);
    expect(fixture.runtime.stateForEvent(event).value.translation, isNull);
  });

  test('forced refresh supersedes an older ordinary request', () async {
    final api = _ControlledApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      mergeWindowMs: 0,
    );
    final event = _event(fixture);
    final ordinary = fixture.runtime.translateEvent(event, manual: true);
    final expired = expectLater(ordinary, throwsStateError);
    final old = await api.waitForCall(0);
    final fresh = fixture.runtime.translateEvent(
      event,
      manual: true,
      forceRefresh: true,
    );
    (await api.waitForCall(1)).complete('fresh');
    expect(await fresh, 'fresh');
    old.complete('stale');
    await expired;
    expect(fixture.runtime.stateForEvent(event).value.translation, 'fresh');
  });

  test(
    'provider/model changes retain completed states and new clicks use current model',
    () async {
      final api = _ControlledApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      final event = _event(fixture);
      final initial = fixture.runtime.translateEvent(event, manual: true);
      (await api.waitForCall(0)).complete('old');
      await initial;
      final replacement = TranslationProviderConfig(
        id: _provider.id,
        name: 'Replacement',
        endpoint: _provider.endpoint,
        protocol: _provider.protocol,
        model: 'new-model',
        batchSettings: const TranslationBatchSettings(mergeWindowMs: 0),
      );
      await fixture.runtime.saveProvider(replacement);
      expect(fixture.runtime.stateForEvent(event).value.translation, 'old');
      expect(await fixture.runtime.restoreEvent(event), 'old');
      final refresh = fixture.runtime.translateEvent(
        event,
        manual: true,
        forceRefresh: true,
      );
      (await api.waitForCall(1)).complete('improved');
      await refresh;
      expect(fixture.backend.records, hasLength(1));
    },
  );

  final replacement = TranslationProviderConfig(
    id: _provider.id,
    name: _provider.name,
    endpoint: _provider.endpoint,
    protocol: _provider.protocol,
    model: _provider.model,
    reasoningEffort: TranslationReasoningEffort.high,
    batchSettings: const TranslationBatchSettings(mergeWindowMs: 0),
  );

  test(
    'reasoning effort changes retain cache and expire old message requests',
    () async {
      final api = _ControlledApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      addTearDown(fixture.runtime.dispose);
      final event = _event(fixture);
      final initial = fixture.runtime.translateEvent(event, manual: true);
      (await api.waitForCall(0)).complete('cached');
      await initial;

      final stale = fixture.runtime.translateEvent(
        event,
        manual: true,
        forceRefresh: true,
      );
      final expired = expectLater(stale, throwsStateError);
      final oldRequest = await api.waitForCall(1);
      await fixture.runtime.saveProvider(replacement);

      expect(fixture.runtime.stateForEvent(event).value.translation, 'cached');
      expect(await fixture.runtime.restoreEvent(event), 'cached');
      expect(api.pending, hasLength(2));
      final refresh = fixture.runtime.translateEvent(
        event,
        manual: true,
        forceRefresh: true,
      );
      final currentRequest = await api.waitForCall(2);
      expect(
        currentRequest.provider.reasoningEffort,
        replacement.reasoningEffort,
      );
      currentRequest.complete('current');
      expect(await refresh, 'current');
      oldRequest.complete('obsolete');
      await expired;

      expect(await fixture.runtime.restoreEvent(event), 'current');
      expect(fixture.runtime.stateForEvent(event).value.translation, 'current');
      expect(fixture.backend.records, hasLength(1));
    },
  );

  test(
    'reasoning effort changes prevent sending a request waiting for credentials',
    () async {
      final keyReadStarted = Completer<void>();
      final releaseKeyRead = Completer<void>();
      final secrets = _MemorySecrets(
        delayedReadNumber: 1,
        readStarted: keyReadStarted,
        releaseRead: releaseKeyRead,
      );
      final api = _ControlledApiClient();
      final fixture = await _RuntimeFixture.create(
        secrets: secrets,
        apiClient: api,
        mergeWindowMs: 0,
      );
      addTearDown(fixture.runtime.dispose);
      final event = _event(fixture);
      final stale = fixture.runtime.translateEvent(event, manual: true);
      final expired = expectLater(stale, throwsStateError);
      await keyReadStarted.future;

      await fixture.runtime.saveProvider(replacement);
      releaseKeyRead.complete();
      await expired;
      expect(api.pending, isEmpty);
      expect(fixture.backend.present, isFalse);

      final current = fixture.runtime.translateEvent(event, manual: true);
      final request = await api.waitForCall(0);
      expect(request.provider.reasoningEffort, replacement.reasoningEffort);
      request.complete('current');
      expect(await current, 'current');
    },
  );

  test(
    'reasoning effort changes cancel queued and in-flight input translations',
    () async {
      final api = _ControlledApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      addTearDown(fixture.runtime.dispose);
      await fixture.runtime.setInputMode(InputTranslationMode.manual);
      await fixture.runtime.setInputScope(InputTranslationScope.allRooms);
      final room = Room(
        id: RoomId('!input-settings:test'),
        client: fixture.client,
      );

      final queued = fixture.runtime.translateInputText(room, 'queued');
      final cancelled = expectLater(queued, throwsStateError);
      await fixture.runtime.saveProvider(replacement);
      await cancelled;
      expect(api.pending, isEmpty);

      final stale = fixture.runtime.translateInputText(room, 'in-flight');
      final expired = expectLater(stale, throwsStateError);
      final request = await api.waitForCall(0);
      expect(request.provider.reasoningEffort, replacement.reasoningEffort);
      await fixture.runtime.saveProvider(
        _provider.copyWith(
          batchSettings: const TranslationBatchSettings(mergeWindowMs: 0),
        ),
      );
      request.complete('obsolete');
      await expired;

      final current = fixture.runtime.translateInputText(room, 'current');
      final currentRequest = await api.waitForCall(1);
      expect(
        currentRequest.provider.reasoningEffort,
        _provider.reasoningEffort,
      );
      currentRequest.complete('current');
      expect(await current, 'current');
      expect(fixture.backend.present, isFalse);
    },
  );

  test(
    'unavailable storage never causes automatic regeneration and global off bypasses lookups',
    () async {
      final api = _RecordingApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      final event = _event(fixture);
      await fixture.runtime.setScope(TranslationScope.allRooms);
      final logs = TranslationTestLogs();
      fixture.backend.unavailable = true;
      expect(await fixture.runtime.restoreEvent(event), isNull);
      expect(logs.warnings, isEmpty);
      expect(logs.errors.single, contains('Local cache read failed'));
      expect(api.calls, 0);
      fixture.backend.unavailable = false;
      await fixture.runtime.setEnabled(false);
      final opens = fixture.backend.openExistingCalls;
      expect(await fixture.runtime.restoreEvent(event), isNull);
      expect(await fixture.runtime.translateEvent(event, manual: true), isNull);
      expect(fixture.backend.openExistingCalls, opens);
      expect(fixture.backend.present, isFalse);
    },
  );

  test(
    'turning room auto off cancels generation and preserves displayed cache',
    () async {
      final api = _ControlledApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
      );
      final event = _event(fixture);
      await fixture.runtime.setRoomTranslationOverride(event.room, true);
      final initial = fixture.runtime.restoreEvent(event);
      (await api.waitForCall(0)).complete('cached');
      await initial;
      await fixture.runtime.setRoomTranslationOverride(event.room, false);
      expect(fixture.runtime.stateForEvent(event).value.translation, 'cached');
      expect(await fixture.runtime.restoreEvent(event), 'cached');
      expect(api.pending, hasLength(1));
    },
  );

  test('roaming displays before the frame and delayed local save', () async {
    final api = _RecordingApiClient();
    final saves = <void Function()>[];
    late _ControlledRoaming roaming;
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      roamingFactory: (config, secrets) =>
          roaming = _ControlledRoaming(config, secrets),
      afterRoamingFrame: saves.add,
    );
    addTearDown(fixture.runtime.dispose);
    await _enableRoaming(fixture.runtime);
    final event = _event(fixture);
    final restored = fixture.runtime.restoreEvent(event);
    await Future<void>.delayed(Duration.zero);
    roaming.result.complete(
      const TranslationRoamingLookup(
        TranslationRoamingLookupStatus.hit,
        translation: 'cloud translation',
      ),
    );
    expect(await restored, 'cloud translation');
    expect(
      fixture.runtime.stateForEvent(event).value.translation,
      'cloud translation',
    );
    expect(fixture.backend.present, isFalse);
    expect(api.calls, 0);
    expect(saves, hasLength(1));
    expect(await fixture.runtime.restoreEvent(event), 'cloud translation');
    expect(roaming.reads, 1);

    final alias = _event(fixture, id: r'$cloud-alias');
    expect(await fixture.runtime.restoreEvent(alias), 'cloud translation');
    expect(roaming.reads, 1);
    expect(saves, hasLength(2));

    final writeStarted = Completer<void>();
    final releaseWrite = Completer<void>();
    fixture.backend.beforePutAll = () async {
      writeStarted.complete();
      await releaseWrite.future;
    };
    saves.first();
    await writeStarted.future;
    expect(
      fixture.runtime.stateForEvent(event).value.translation,
      'cloud translation',
    );
    releaseWrite.complete();
    expect(
      await fixture.runtime.cache.read(_eventCacheKey(event)),
      'cloud translation',
    );
    fixture.backend.beforePutAll = null;
    saves.last();
    expect(
      await fixture.runtime.cache.read(_eventCacheKey(alias)),
      'cloud translation',
    );
    expect(roaming.uploads, isEmpty);
  });

  test('ordinary roaming save failure keeps the visible translation', () async {
    final saves = <void Function()>[];
    final fixture = await _RuntimeFixture.create(
      roamingFactory: _ImmediateRoaming.new,
      afterRoamingFrame: saves.add,
    );
    addTearDown(fixture.runtime.dispose);
    await _enableRoaming(fixture.runtime);
    final event = _event(fixture);
    expect(await fixture.runtime.restoreEvent(event), 'cloud translation');
    fixture.backend.failOpenAfterCreate = true;
    saves.single();
    // Reading joins the cache serialization queue behind the failed write.
    await fixture.runtime.cache.read(_eventCacheKey(event));
    expect(
      fixture.runtime.stateForEvent(event).value.translation,
      'cloud translation',
    );
  });

  test(
    'an obsolete save preserves completed text after auto mode changes',
    () async {
      final saves = <void Function()>[];
      final fixture = await _RuntimeFixture.create(
        roamingFactory: _ImmediateRoaming.new,
        afterRoamingFrame: saves.add,
      );
      addTearDown(fixture.runtime.dispose);
      await _enableRoaming(fixture.runtime);
      final event = _event(fixture);
      expect(await fixture.runtime.restoreEvent(event), 'cloud translation');
      final writeStarted = Completer<void>();
      final releaseWrite = Completer<void>();
      fixture.backend.beforePutAll = () async {
        writeStarted.complete();
        await releaseWrite.future;
      };
      saves.single();
      await writeStarted.future;
      await fixture.runtime.setRoomTranslationOverride(event.room, false);
      releaseWrite.complete();
      await fixture.runtime.cache.read(_eventCacheKey(event));
      expect(
        fixture.runtime.stateForEvent(event).value.translation,
        'cloud translation',
      );
    },
  );

  test('clearing after display cancels the deferred roaming save', () async {
    final saves = <void Function()>[];
    final services = <_RecordingCacheProvider>[];
    final fixture = await _RuntimeFixture.create(
      roamingFactory: (config, secrets) {
        final service = _RecordingCacheProvider(config, secrets);
        services.add(service);
        return service;
      },
      afterRoamingFrame: saves.add,
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);
    await _enableRoaming(runtime);
    await _saveTestCache(runtime, _cacheProvider('other-cache'));
    final event = _event(fixture);
    expect(await runtime.restoreEvent(event), 'remote translation');
    await runtime.clearCache();
    saves.single();
    await Future<void>.delayed(Duration.zero);
    expect(runtime.stateForEvent(event).value.translation, isNull);
    expect(fixture.backend.present, isFalse);
    expect(fixture.backend.createCalls, 0);
    expect(services.single.config.keyPrefix, _cacheProviderId);
    expect(services.single.writes, isEmpty);
  });

  test('read-only roaming still restores remote translations', () async {
    final services = <_ImmediateRoaming>[];
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      roamingFactory: (config, secrets) {
        final service = _ImmediateRoaming(config, secrets);
        services.add(service);
        return service;
      },
    );
    addTearDown(fixture.runtime.dispose);
    await _enableRoaming(fixture.runtime);
    await _setTestCacheReadOnly(fixture.runtime);

    expect(
      await fixture.runtime.restoreEvent(_event(fixture)),
      'cloud translation',
    );
    expect(services.single.reads, 1);
    expect(services.single.uploads, isEmpty);
    expect(api.calls, 0);
  });

  test(
    'read-only translations remain local until uploading is allowed',
    () async {
      final services = <_ImmediateRoaming>[];
      final api = _RecordingApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        roamingFactory: (config, secrets) {
          final service = _ImmediateRoaming(config, secrets);
          services.add(service);
          return service;
        },
        mergeWindowMs: 0,
      );
      addTearDown(fixture.runtime.dispose);
      await _enableRoaming(fixture.runtime);
      final provider = _testCache(fixture.runtime);
      await _setTestCacheReadOnly(fixture.runtime);
      final event = _event(fixture);
      expect(
        await fixture.runtime.translateEvent(
          event,
          manual: true,
          forceRefresh: true,
        ),
        'translated',
      );
      await Future<void>.delayed(Duration.zero);
      expect(api.calls, 1);
      expect(services, isEmpty);
      expect(
        await fixture.runtime.cache.read(_eventCacheKey(event)),
        'translated',
      );

      await fixture.runtime.saveProvider(provider);
      expect(
        await fixture.runtime.translateEvent(
          event,
          manual: true,
          forceRefresh: true,
        ),
        'translated',
      );
      await Future<void>.delayed(Duration.zero);
      expect(api.calls, 2);
      expect(services.single.uploads, ['translated']);
    },
  );

  test('local hit stays offline and forced refresh replaces roaming', () async {
    final api = _RecordingApiClient();
    final services = <_ImmediateRoaming>[];
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      roamingFactory: (config, secrets) {
        final service = _ImmediateRoaming(config, secrets);
        services.add(service);
        return service;
      },
      mergeWindowMs: 0,
    );
    addTearDown(fixture.runtime.dispose);
    await _enableRoaming(fixture.runtime);
    final event = _event(fixture);
    await fixture.runtime.cache.write(_eventCacheKey(event), 'local');
    expect(await fixture.runtime.restoreEvent(event), 'local');
    expect(services, isEmpty);
    expect(
      await fixture.runtime.translateEvent(
        event,
        manual: true,
        forceRefresh: true,
      ),
      'translated',
    );
    await Future<void>.delayed(Duration.zero);
    expect(services.single.reads, 0);
    expect(services.single.uploads, ['translated']);
    expect(api.calls, 1);
  });

  test('a roaming hit wins over the exclusion filter', () async {
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      roamingFactory: _ImmediateRoaming.new,
      mergeWindowMs: 0,
    );
    addTearDown(fixture.runtime.dispose);
    await _enableRoaming(fixture.runtime);
    final event = _event(fixture, source: '👍');

    expect(await fixture.runtime.restoreEvent(event), 'cloud translation');
    expect(api.calls, 0);
  });

  test('a migrated cache provider can read an existing remote entry', () async {
    const config = TranslationRoamingConfig(
      enabled: true,
      type: TranslationRoamingType.upstash,
      endpoint: 'https://legacy-cache.example.invalid',
      keyPrefix: 'legacy-cache',
    );
    const secret = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
    final secrets = _MemorySecrets();
    secrets.values[TranslationRoamingPreferences.secretsKey] = jsonEncode({
      'preSharedKey': secret,
      'restToken': 'legacy-token',
    });
    final oldCache = TranslationRoamingCrypto(secret);
    addTearDown(oldCache.dispose);
    final key = oldCache.storageKey(
      source: 'hello',
      targetLanguage: 'en',
      keyPrefix: config.keyPrefix,
    );
    final stored = oldCache.encrypt(
      source: 'hello',
      targetLanguage: 'en',
      key: key,
      translation: 'legacy translation',
    );
    final commands = <Object?>[];
    final api = _RecordingApiClient();
    final fixture = await _RuntimeFixture.create(
      apiClient: api,
      secrets: secrets,
      legacyRoamingConfig: config,
      roamingFactory: (connection, credentials) => TranslationRoamingService(
        config: connection,
        secrets: credentials,
        store: RestTranslationRoamingStore(
          endpoint: Uri.parse(connection.endpoint),
          token: credentials.restToken,
          clientFactory: () => MockClient((request) async {
            expect(request.url, Uri.parse(config.endpoint));
            expect(request.headers['authorization'], 'Bearer legacy-token');
            commands.add(jsonDecode(request.body));
            return http.Response(jsonEncode({'result': stored}), 200);
          }),
        ),
      ),
    );
    final runtime = fixture.runtime;
    addTearDown(runtime.dispose);

    expect(
      runtime.providers.first.id,
      TranslationPreferences.legacyRoamingProviderId,
    );
    expect(
      await runtime.translateEvent(_event(fixture), manual: true),
      'legacy translation',
    );
    expect(commands, [
      ['GETEX', key, 'EX', config.ttlSeconds.toString()],
    ]);
    expect(api.calls, 0);
  });

  test(
    'a late remote hit cannot undo clearing or unavailable storage',
    () async {
      late _ControlledRoaming roaming;
      final fixture = await _RuntimeFixture.create(
        roamingFactory: (config, secrets) =>
            roaming = _ControlledRoaming(config, secrets),
        afterRoamingFrame: (_) => fail('Invalidated result must not be saved'),
      );
      addTearDown(fixture.runtime.dispose);
      await _enableRoaming(fixture.runtime);
      final event = _event(fixture);
      final restored = fixture.runtime.restoreEvent(event);
      await Future<void>.delayed(Duration.zero);
      await fixture.runtime.clearCache();
      roaming.result.complete(
        const TranslationRoamingLookup(
          TranslationRoamingLookupStatus.hit,
          translation: 'obsolete',
        ),
      );
      expect(await restored, isNull);
      expect(fixture.runtime.stateForEvent(event).value.translation, isNull);
      fixture.backend.unavailable = true;
      expect(await fixture.runtime.restoreEvent(event), isNull);
      expect(roaming.reads, 1);
    },
  );

  test(
    'a manual click upgrades a pending roaming miss in an auto-off room',
    () async {
      late _ControlledRoaming roaming;
      final api = _RecordingApiClient();
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        roamingFactory: (config, secrets) =>
            roaming = _ControlledRoaming(config, secrets),
        mergeWindowMs: 0,
      );
      addTearDown(fixture.runtime.dispose);
      await _enableRoaming(fixture.runtime);
      final event = _event(fixture);
      final restoration = fixture.runtime.restoreEvent(event);
      await Future<void>.delayed(Duration.zero);
      final manual = fixture.runtime.translateEvent(event, manual: true);
      await Future<void>.delayed(Duration.zero);
      roaming.result.complete(TranslationRoamingLookup.miss);
      expect(await manual, 'translated');
      expect(await restoration, 'translated');
      expect(api.calls, 1);
      expect(roaming.reads, 1);
    },
  );

  test(
    'model retries before reaching the next cache in priority order',
    () async {
      final api = _ControlledApiClient();
      final services = <_RecordingCacheProvider>[];
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        mergeWindowMs: 0,
        roamingFactory: (config, secrets) {
          final service = _RecordingCacheProvider(config, secrets);
          services.add(service);
          return service;
        },
      );
      final runtime = fixture.runtime;
      addTearDown(runtime.dispose);
      await runtime.saveProvider(
        runtime.providers.single.copyWith(maxRetries: 1),
      );
      await _saveTestCache(runtime, _cacheProvider('fallback-cache'));

      final result = runtime.translateEvent(_event(fixture), manual: true);
      final first = await api.waitForCall(0);
      expect(services, isEmpty);
      first.result.completeError(TimeoutException('response timed out'));
      final second = await api.waitForCall(1);
      expect(second.provider.id, first.provider.id);
      expect(services, isEmpty);
      second.result.completeError(TimeoutException('response timed out again'));

      expect(await result, 'remote translation');
      expect(services.single.reads, 1);
      expect(services.single.writes, isEmpty);
    },
  );

  test(
    'a remote hit fills other writable caches once despite a listener error',
    () async {
      final api = _RecordingApiClient();
      final services = <String, _RecordingCacheProvider>{};
      final saves = <void Function()>[];
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        afterRoamingFrame: saves.add,
        roamingFactory: (config, secrets) => services.putIfAbsent(
          config.keyPrefix,
          () => _RecordingCacheProvider(
            config,
            secrets,
            failWrite: config.keyPrefix == 'failed-cache',
          ),
        ),
      );
      final runtime = fixture.runtime;
      addTearDown(runtime.dispose);
      for (final provider in [
        _cacheProvider('source-cache'),
        _cacheProvider('failed-cache'),
        _cacheProvider(
          'destination-cache',
          type: TranslationRoamingType.upstash,
          retentionDays: 7,
        ),
        _cacheProvider('read-only-cache', readOnly: true),
        _cacheProvider('disabled-cache', enabled: false),
      ]) {
        await _saveTestCache(runtime, provider);
      }
      final event = _event(fixture);
      final alias = _event(fixture, id: r'$alias');
      expect(await runtime.restoreEvent(event), 'remote translation');
      expect(await runtime.restoreEvent(alias), 'remote translation');
      expect(saves, hasLength(2));
      for (final save in saves) {
        save();
      }
      await runtime.cache.read(_eventCacheKey(event));
      await Future<void>.delayed(Duration.zero);

      expect(api.calls, 0);
      expect(
        services.keys,
        unorderedEquals(['source-cache', 'failed-cache', 'destination-cache']),
      );
      expect(services['source-cache']!.reads, 1);
      expect(services['source-cache']!.writes, isEmpty);
      expect(services['failed-cache']!.writes, hasLength(1));
      expect(services['destination-cache']!.writes, [
        (
          source: 'hello',
          targetLanguage: 'en',
          translation: 'remote translation',
          onlyIfAbsent: true,
        ),
      ]);
      expect(services['destination-cache']!.reads, 0);
    },
  );

  test(
    'model messages fill caches while input drafts keep caches offline',
    () async {
      final api = _RecordingApiClient();
      final services = <_RecordingCacheProvider>[];
      final fixture = await _RuntimeFixture.create(
        apiClient: api,
        inputMode: InputTranslationMode.manual,
        mergeWindowMs: 0,
        roamingFactory: (config, secrets) {
          final service = _RecordingCacheProvider(config, secrets);
          services.add(service);
          return service;
        },
      );
      final runtime = fixture.runtime;
      addTearDown(runtime.dispose);
      await _saveTestCache(runtime, _cacheProvider('cache-first'));
      await runtime.reorderProviders(['cache-first', _provider.id]);
      await runtime.setInputScope(InputTranslationScope.allRooms);

      final event = _event(fixture);
      expect(
        await runtime.translateInputText(event.room, 'unsent draft'),
        'translated',
      );
      await Future<void>.delayed(Duration.zero);
      expect(services, isEmpty);

      expect(
        await runtime.translateEvent(event, manual: true, forceRefresh: true),
        'translated',
      );
      await Future<void>.delayed(Duration.zero);
      expect(services.single.reads, 0);
      expect(services.single.writes, [
        (
          source: 'hello',
          targetLanguage: 'en',
          translation: 'translated',
          onlyIfAbsent: false,
        ),
      ]);
      expect(api.calls, 2);
    },
  );
}

TranslationProviderConfig _cacheProvider(
  String id, {
  bool enabled = true,
  bool readOnly = false,
  TranslationRoamingType type = TranslationRoamingType.redis,
  int retentionDays = 30,
}) => TranslationProviderConfig.cache(
  id: id,
  name: id,
  enabled: enabled,
  cacheConfig: TranslationRoamingConfig(
    type: type,
    host: '$id.example.invalid',
    endpoint: 'https://$id.example.invalid',
    keyPrefix: id,
    readOnly: readOnly,
    retentionDays: retentionDays,
  ),
);

Future<void> _saveTestCache(
  TranslationRuntime runtime,
  TranslationProviderConfig provider,
) => runtime.saveProvider(
  provider,
  cacheSecrets: TranslationRoamingSecrets(
    restToken: 'cache-test-token',
    preSharedKey: TranslationRoamingCrypto.generatePreSharedKey(),
  ),
);

Future<void> _enableRoaming(TranslationRuntime runtime) async {
  await _saveTestCache(runtime, _cacheProvider(_cacheProviderId));
  await runtime.reorderProviders([
    _cacheProviderId,
    for (final provider in runtime.providers)
      if (provider.id != _cacheProviderId) provider.id,
  ]);
}

TranslationProviderConfig _testCache(TranslationRuntime runtime) => runtime
    .providers
    .singleWhere((provider) => provider.id == _cacheProviderId);

Future<void> _setTestCacheEnabled(TranslationRuntime runtime, bool enabled) =>
    runtime.saveProvider(_testCache(runtime).copyWith(enabled: enabled));

Future<void> _setTestCacheReadOnly(TranslationRuntime runtime) {
  final provider = _testCache(runtime);
  return runtime.saveProvider(
    TranslationProviderConfig.cache(
      id: provider.id,
      name: provider.name,
      enabled: provider.enabled,
      priority: provider.priority,
      cacheConfig: provider.cacheConfig!.copyWith(readOnly: true),
    ),
  );
}

TranslationCacheKey _eventCacheKey(Event event) => TranslationCacheKey(
  userId: event.room.client.userID!,
  roomId: event.room.id,
  eventId: event.eventId,
  source: event.body,
  sourceLanguage: 'auto',
  targetLanguage: 'en',
  messageType: event.messageType,
);

Event _event(
  _RuntimeFixture fixture, {
  String id = r'$event',
  String room = '!room:test',
  String source = 'hello',
  String messageType = MessageTypes.Text,
}) => Event(
  content: {'msgtype': messageType, 'body': source},
  type: EventTypes.Message,
  eventId: EventId(id),
  senderId: fixture.client.userID!,
  originServerTs: DateTime.utc(2026),
  room: Room(id: RoomId(room), client: fixture.client),
);

Event _mediaEvent(
  _RuntimeFixture fixture, {
  String id = r'$media',
  String room = '!room:test',
  String messageType = MessageTypes.Image,
  String eventType = EventTypes.Message,
  String source = 'A caption',
  String? filename = 'attachment.bin',
  Map<String, Object?> extraContent = const {},
}) => Event(
  content: {
    'msgtype': messageType,
    'body': source,
    'filename': ?filename,
    ...extraContent,
  },
  type: eventType,
  eventId: EventId(id),
  senderId: fixture.client.userID!,
  originServerTs: DateTime.utc(2026),
  room: Room(id: RoomId(room), client: fixture.client),
);

void _expectControl(
  RoomTranslationControl control, {
  required bool value,
  required bool canChange,
  required RoomTranslationLockReason reason,
}) {
  expect(control.value, value);
  expect(control.canChange, canChange);
  expect(control.reason, reason);
}

class _RuntimeFixture {
  final TranslationRuntime runtime;
  final Client? _client;
  final _MemoryBackend backend;
  final _MemorySecrets secrets;

  const _RuntimeFixture(this.runtime, this._client, this.backend, this.secrets);

  Client get client => _client!;

  static Future<_RuntimeFixture> create({
    bool withClient = true,
    bool? mobile,
    _MemorySecrets? secrets,
    TranslationApiClient? apiClient,
    TranslationRoamingServiceFactory? roamingFactory,
    void Function(void Function())? afterRoamingFrame,
    TranslationRoamingConfig? legacyRoamingConfig,
    int mergeWindowMs = 100,
    InputTranslationMode inputMode = InputTranslationMode.disabled,
  }) async {
    SharedPreferences.setMockInitialValues({
      _enabledPreference: true,
      _privacyPreference: true,
      _providersPreference: TranslationProviderConfig.encodeList([
        _provider.copyWith(
          batchSettings: TranslationBatchSettings(mergeWindowMs: mergeWindowMs),
        ),
      ]),
      _scopePreference: TranslationScope.none.name,
      _inputModePreference: inputMode.name,
      if (legacyRoamingConfig != null)
        TranslationRoamingPreferences.configKey: jsonEncode(
          legacyRoamingConfig.toJson(),
        ),
    });
    final store = await SharedPreferences.getInstance();
    final memorySecrets = secrets ?? _MemorySecrets();
    memorySecrets.values.putIfAbsent(
      'chat.fluffy.translation.provider_api_key.${_provider.id}',
      () => 'secret',
    );
    final backend = _MemoryBackend();
    final runtime = TranslationRuntime.forTesting(mobile: mobile);
    await runtime.initialize(
      store,
      secrets: memorySecrets,
      apiClient: apiClient,
      cache: TranslationCache(memorySecrets, backend),
      roamingFactory: roamingFactory,
      afterRoamingFrame: afterRoamingFrame,
    );
    final client = withClient ? await prepareTestClient(loggedIn: true) : null;
    return _RuntimeFixture(runtime, client, backend, memorySecrets);
  }
}

class _RecordingApiClient extends TranslationApiClient {
  int calls = 0;

  @override
  Future<Map<String, String>> translate({
    required TranslationProviderConfig provider,
    required String apiKey,
    required Map<String, TranslationRequestMessage> messages,
    required String sourceLanguage,
    required String targetLanguage,
  }) async {
    calls++;
    return {for (final id in messages.keys) id: 'translated'};
  }
}

class _PendingTranslation {
  final TranslationProviderConfig provider;
  final Map<String, TranslationRequestMessage> messages;
  final result = Completer<Map<String, String>>();

  _PendingTranslation(this.provider, this.messages);

  void complete(String value) {
    result.complete({for (final id in messages.keys) id: value});
  }
}

class _ControlledApiClient extends TranslationApiClient {
  final firstStarted = Completer<void>();
  final pending = <_PendingTranslation>[];

  Future<_PendingTranslation> waitForCall(int index) async {
    while (pending.length <= index) {
      await Future<void>.delayed(Duration.zero);
    }
    return pending[index];
  }

  @override
  Future<Map<String, String>> translate({
    required TranslationProviderConfig provider,
    required String apiKey,
    required Map<String, TranslationRequestMessage> messages,
    required String sourceLanguage,
    required String targetLanguage,
  }) {
    final call = _PendingTranslation(provider, messages);
    pending.add(call);
    if (!firstStarted.isCompleted) firstStarted.complete();
    return call.result.future;
  }
}

class _MemorySecrets implements TranslationSecretStore {
  final values = <String, String>{};
  final int? delayedReadNumber;
  final Completer<void>? readStarted;
  final Completer<void>? releaseRead;
  int readCalls = 0;
  StateError? readError;

  _MemorySecrets({this.delayedReadNumber, this.readStarted, this.releaseRead});

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async {
    readCalls++;
    if (readError case final error?) throw error;
    if (readCalls == delayedReadNumber) {
      readStarted?.complete();
      await releaseRead?.future;
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _MemoryBackend extends MemoryTranslationBackend {
  Future<void> Function()? beforeExists;

  @override
  Future<bool> exists() async {
    await beforeExists?.call();
    return super.exists();
  }
}

class _ImmediateRoaming extends TranslationRoamingService {
  int reads = 0;
  final uploads = <String>[];

  _ImmediateRoaming(
    TranslationRoamingConfig config,
    TranslationRoamingSecrets secrets,
  ) : super(config: config, secrets: secrets);

  @override
  Future<TranslationRoamingLookup> lookup({
    required String source,
    required String targetLanguage,
  }) async {
    reads++;
    return const TranslationRoamingLookup(
      TranslationRoamingLookupStatus.hit,
      translation: 'cloud translation',
    );
  }

  @override
  Future<void> upload({
    required String source,
    required String targetLanguage,
    required String translation,
    required bool Function() isValid,
  }) async {
    if (isValid()) uploads.add(translation);
  }
}

class _ControlledRoaming extends _ImmediateRoaming {
  final result = Completer<TranslationRoamingLookup>();

  _ControlledRoaming(super.config, super.secrets);

  @override
  Future<TranslationRoamingLookup> lookup({
    required String source,
    required String targetLanguage,
  }) {
    reads++;
    return result.future;
  }
}

class _RecordingCacheProvider extends TranslationRoamingService {
  final bool failWrite;
  int reads = 0;
  final writes =
      <
        ({
          String source,
          String targetLanguage,
          String translation,
          bool onlyIfAbsent,
        })
      >[];

  _RecordingCacheProvider(
    TranslationRoamingConfig config,
    TranslationRoamingSecrets secrets, {
    this.failWrite = false,
  }) : super(config: config, secrets: secrets);

  @override
  Future<TranslationRoamingLookup> lookup({
    required String source,
    required String targetLanguage,
  }) async {
    reads++;
    return const TranslationRoamingLookup(
      TranslationRoamingLookupStatus.hit,
      translation: 'remote translation',
    );
  }

  @override
  Future<void> upload({
    required String source,
    required String targetLanguage,
    required String translation,
    required bool Function() isValid,
  }) async {
    if (!isValid()) return;
    writes.add((
      source: source,
      targetLanguage: targetLanguage,
      translation: translation,
      onlyIfAbsent: false,
    ));
  }

  @override
  Future<TranslationRoamingUploadResult> uploadIfAbsent({
    required String source,
    required String targetLanguage,
    required String translation,
    required int Function() ttlSeconds,
    required bool Function() isValid,
  }) async {
    expect(isValid(), isTrue);
    expect(ttlSeconds(), config.ttlSeconds);
    writes.add((
      source: source,
      targetLanguage: targetLanguage,
      translation: translation,
      onlyIfAbsent: true,
    ));
    if (failWrite) throw StateError('cache write failed');
    return const TranslationRoamingUploadResult(
      TranslationRoamingUploadStatus.existing,
    );
  }
}
