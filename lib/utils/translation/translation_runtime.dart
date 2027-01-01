// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:fluffychat/utils/legacy_migration.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../file_description.dart';
import '../platform_infos.dart';
import 'translation_api_client.dart';
import 'translation_batcher.dart';
import 'translation_cache.dart';
import 'translation_diagnostics.dart';
import 'translation_filter.dart';
import 'translation_languages.dart';
import 'translation_models.dart';
import 'translation_preferences.dart';
import 'translation_roaming.dart';
import 'translation_roaming_upload.dart';

part 'translation_timeline_prefetch.dart';

typedef TranslationRoamingServiceFactory =
    TranslationRoamingService Function(
      TranslationRoamingConfig config,
      TranslationRoamingSecrets secrets,
    );

typedef _RoamingResult = ({
  int revision,
  TranslationCacheKey owner,
  int order,
  TranslationResultState result,
});

typedef _TranslationRequest = ({
  TranslationProviderPurpose purpose,
  String roomId,
  String source,
  String sourceLanguage,
  String targetLanguage,
  int revision,
  bool Function() isValid,
  String? translationNote,
});

typedef _TranslationCompleted = ({
  _TranslationRequest request,
  String translation,
  String? providerId,
  bool fromCache,
});

typedef _TranslationProviderHandler = ({
  Future<String?> Function(_TranslationRequest) request,
  Future<void> Function(_TranslationCompleted)? onCompleted,
});

typedef _ProviderTranslation = ({
  TranslationProviderConfig provider,
  String text,
});

enum RoomTranslationLockReason {
  none,
  globallyDisabled,
  allRooms,
  unencryptedOnly,
  encryptedExcluded,
  manualOnly,
}

class RoomTranslationControl {
  final bool value;
  final bool canChange;
  final RoomTranslationLockReason reason;
  final bool? overrideValue;

  const RoomTranslationControl(
    this.value,
    this.canChange,
    this.reason, {
    this.overrideValue,
  });
}

class TranslationRuntime extends ChangeNotifier with WidgetsBindingObserver {
  static final TranslationRuntime instance = TranslationRuntime._();
  static const promptRevision = 2;

  final bool _mobile;

  TranslationRuntime._() : _mobile = PlatformInfos.isMobile;

  @visibleForTesting
  TranslationRuntime.forTesting({bool? mobile})
    : _mobile = mobile ?? PlatformInfos.isMobile;

  TranslationPreferences? _preferences;
  TranslationCache? _cache;
  TranslationApiClient? _apiClient;
  TranslationBatcher? _batcher;
  TranslationBatcher? _inputBatcher;
  TranslationRoamingServiceFactory? _roamingFactory;
  final _roamingServices = <String, TranslationRoamingService>{};
  final _roamingLoads = <String, Future<TranslationRoamingService?>>{};
  final _providerHandlers = <String, _TranslationProviderHandler>{};
  void Function(VoidCallback)? _afterRoamingFrame;
  late Future<void> _skipUnnecessaryTranslationSaveTail = Future.value();
  Future<void> _inputLanguageSaveTail = Future.value();
  int _roamingGeneration = 0;
  bool _disposed = false;
  final Map<String, ValueNotifier<TranslationResultState>> _states = {};
  final Map<String, _TranslationWaiting> _waiting = {};
  final Map<String, ({int revision, Object token})> _scheduledRestores = {};
  final _inFlight =
      <
        String,
        ({
          int revision,
          bool forced,
          TranslationCacheKey owner,
          Future<String?> future,
        })
      >{};
  final _byContent = <String, Set<String>>{};
  final _bySource = <(String, String), Set<String>>{};
  final _byEvent = <(String, String), Set<String>>{};
  final _blockedEvents = <(String, String), int>{};
  final _prefetches = <TranslationTimelinePrefetch>{};
  final _prefetchOwners = <String, Set<TranslationTimelinePrefetch>>{};
  final _reading = <String, Future<TranslationCacheLookup>>{};
  final Map<String, TranslationCacheKey> _observed = {};
  final Map<String, Future<TranslationCacheLookup>> _cacheReads = {};
  final Map<String, int> _requestOrders = {};
  final Map<String, int> _manualRequests = {};
  final Map<String, _RoamingResult> _roamingResults = {};
  final Map<String, TranslationResultState> _roamingSaveRequests = {};
  final Map<Client, String> _clientUserIds = {};
  StreamSubscription<void>? _cacheSubscription;
  final Map<String, Future<List<Event>>> _localHistories = {};
  final Map<String, Set<String>> _knownEditChains = {};
  final Map<String, String> _originalEventIds = {};
  final Map<Client, List<StreamSubscription<Object?>>> _clientSubscriptions =
      {};
  final Map<Client, Set<String>> _knownClientRoomIds = {};
  final Set<Future<void>> _safetyFutures = {};
  final Set<TranslationRoamingUploadSession> _roamingUploads = {};
  List<Client> _clients = const [];
  List<TranslationProviderConfig> _providers = const [];
  final _unsafeProviderCredentials = <String>{};
  bool _initialized = false;
  bool _enabled = false;
  bool _privacyAccepted = false;
  bool _skipUnnecessaryTranslation = true;
  TranslationScope _scope = TranslationScope.none;
  TranslationDisplayMode _displayMode = TranslationDisplayMode.bilingual;
  TranslationBilingualColor _bilingualColor =
      TranslationBilingualColor.tertiary;
  TranslationBilingualStyle _bilingualStyle = TranslationBilingualStyle.divider;
  String _sourceLanguage = 'auto';
  String _targetLanguage = systemTranslationLanguageCode;
  String _systemTargetLanguage = 'en';
  bool _preferRoomLanguageForSource = false;
  bool _preferRoomLanguageForInputTarget = true;
  InputTranslationMode _inputMode = InputTranslationMode.disabled;
  InputTranslationScope _inputScope = InputTranslationScope.automaticRooms;
  String _inputSourceLanguage = 'auto';
  String _inputTargetLanguage = 'en';
  InputTranslationTrigger _inputTrigger = InputTranslationTrigger.button;
  InputTranslationSendMode _inputSendMode =
      InputTranslationSendMode.shortOriginalLongTranslated;
  int _revision = 0;
  bool _providerMutationInProgress = false;
  int _enabledMutationToken = 0;
  int _safetyOperations = 0;

  bool get initialized => _initialized;
  bool get enabled => _enabled;
  bool get privacyAccepted => _privacyAccepted;
  bool get skipUnnecessaryTranslation => _skipUnnecessaryTranslation;
  TranslationScope get scope => _scope;
  TranslationDisplayMode get displayMode => _displayMode;
  TranslationBilingualColor get bilingualColor => _bilingualColor;
  TranslationBilingualStyle get bilingualStyle => _bilingualStyle;
  String get sourceLanguage => _sourceLanguage;
  String get targetLanguage => _targetLanguage;
  InputTranslationMode get inputMode => _inputMode;
  bool get manualInputTranslationEnabled =>
      _inputMode == InputTranslationMode.manual ||
      _inputMode == InputTranslationMode.manualAndAutomatic;
  bool get automaticInputTranslationEnabled =>
      _inputMode == InputTranslationMode.automatic ||
      _inputMode == InputTranslationMode.manualAndAutomatic;
  InputTranslationScope get inputScope => _inputScope;
  String get inputSourceLanguage => _inputSourceLanguage;
  String get inputTargetLanguage => _inputTargetLanguage;
  bool get preferRoomLanguageForSource => _preferRoomLanguageForSource;
  bool get preferRoomLanguageForInputTarget =>
      _preferRoomLanguageForInputTarget;
  InputTranslationTrigger get inputTrigger => _inputTrigger;
  InputTranslationSendMode get inputSendMode => _inputSendMode;
  int get revision => _revision;
  List<TranslationProviderConfig> get providers =>
      List.unmodifiable(_providers);
  TranslationCache get cache =>
      _cache ?? (throw StateError('Translation runtime is not initialized'));
  TranslationCache? get messageMetadataCache => _cache;
  TranslationPreferences get preferences =>
      _preferences ??
      (throw StateError('Translation runtime is not initialized'));

  Future<void> waitForInputLanguageSaves() => _inputLanguageSaveTail;

  bool canUploadLocalTranslationsTo(String providerId) {
    final config = _findProvider(providerId)?.cacheConfig;
    return _initialized &&
        !_disposed &&
        _enabled &&
        !_providerMutationInProgress &&
        _safetyOperations == 0 &&
        !_unsafeProviderCredentials.contains(providerId) &&
        config != null &&
        config.enabled &&
        !config.readOnly &&
        config.isValid &&
        config.supportedOnPlatform;
  }

  Room? roamingUploadRoom(String userId, String roomId) {
    for (final client in _clients) {
      if (!client.isLogged() || client.userID != userId) continue;
      final room = client.getRoomById(RoomId(roomId));
      if (room?.membership == Membership.join) return room;
    }
    return null;
  }

  Future<TranslationRoamingUploadSession> createRoamingUploadSession({
    required String providerId,
  }) async {
    final config = _findProvider(providerId)?.cacheConfig;
    if (config == null || !canUploadLocalTranslationsTo(providerId)) {
      throw const TranslationRoamingException(
        TranslationRoamingError.configuration,
      );
    }
    final runtimeRevision = _revision;
    bool isCurrent() =>
        canUploadLocalTranslationsTo(providerId) &&
        runtimeRevision == _revision;
    final secrets = await readCacheSecrets(providerId);
    if (!isCurrent() || !secrets.isValidFor(config)) {
      throw const TranslationRoamingException(
        TranslationRoamingError.configuration,
      );
    }
    final clients = List<Client>.of(_clients);
    bool canAccess(TranslationCacheExportReference reference) => clients.any(
      (client) =>
          _clients.contains(client) &&
          client.isLogged() &&
          client.userID == reference.userId &&
          client.getRoomById(RoomId(reference.roomId))?.membership ==
              Membership.join,
    );
    _localHistories.clear();
    late final TranslationRoamingUploadSession session;
    session = TranslationRoamingUploadSession(
      cache: cache,
      resolveSource: (userId, roomId, eventId) async {
        if (!isCurrent() ||
            _blockedEvents.containsKey((roomId, eventId)) ||
            (userId.isNotEmpty && roamingUploadRoom(userId, roomId) == null)) {
          return TranslationLocalSource.unavailable;
        }
        final source = await _localSource(userId, roomId, eventId);
        final root = source.originalEventId;
        if (!isCurrent() ||
            _blockedEvents.containsKey((roomId, eventId)) ||
            (root != null && _blockedEvents.containsKey((roomId, root))) ||
            roamingUploadRoom(source.userId ?? userId, roomId) == null) {
          return TranslationLocalSource.unavailable;
        }
        return source;
      },
      service: _createRoamingService(config, secrets, providerId: providerId),
      lifecycle: this,
      isCurrent: isCurrent,
      canAccess: canAccess,
      onDispose: () => _roamingUploads.remove(session),
    );
    _roamingUploads.add(session);
    return session;
  }

  Future<TranslationRoamingSecrets> readCacheSecrets(String providerId) =>
      preferences.readCacheSecrets(providerId);

  Future<({String authentication, String preSharedKey})>
  readProviderExportCredentials(TranslationProviderConfig provider) async {
    final revision = _revision;
    bool canRead() =>
        !_disposed &&
        !_providerMutationInProgress &&
        !_unsafeProviderCredentials.contains(provider.id) &&
        identical(_findProvider(provider.id), provider) &&
        _revision == revision;

    if (!canRead()) throw TranslationProviderUnavailable();
    final authentication = await preferences.readAuthentication(provider.id);
    final preSharedKey = provider.isCache
        ? await preferences.readCachePreSharedKey(provider.id)
        : null;
    if (!canRead()) throw TranslationProviderUnavailable();
    return (
      authentication: authentication ?? '',
      preSharedKey: preSharedKey ?? '',
    );
  }

  Future<void> testRoaming(
    TranslationRoamingConfig config,
    TranslationRoamingSecrets secrets,
  ) async {
    if (!config.isValid ||
        !config.supportedOnPlatform ||
        !secrets.isValidFor(config)) {
      throw ArgumentError('Invalid translation roaming configuration');
    }
    final service = _createRoamingService(config, secrets);
    try {
      await service.testConnection();
    } finally {
      service.dispose();
    }
  }

  TranslationRoamingService _createRoamingService(
    TranslationRoamingConfig config,
    TranslationRoamingSecrets secrets, {
    String? providerId,
  }) {
    final factory = _roamingFactory;
    if (factory != null) return factory(config, secrets);
    final readState = providerId == null
        ? null
        : preferences.cacheReadState(providerId);
    return switch (config.type) {
      TranslationRoamingType.redis => RedisCacheTranslationProvider(
        config: config,
        secrets: secrets,
        readState: readState,
      ),
      TranslationRoamingType.upstash => UpstashCacheTranslationProvider(
        config: config,
        secrets: secrets,
        readState: readState,
      ),
    };
  }

  void _resetRoaming() {
    _roamingGeneration++;
    _roamingLoads.clear();
    for (final service in _roamingServices.values) {
      service.dispose();
    }
    _roamingServices.clear();
  }

  Future<TranslationRoamingService?> _getRoaming(
    TranslationProviderConfig provider,
  ) {
    final config = provider.cacheConfig;
    if (_disposed ||
        !_enabled ||
        _providerMutationInProgress ||
        !provider.enabled ||
        !_providerHandlers.containsKey(provider.id) ||
        config == null ||
        !config.isValid ||
        !config.supportedOnPlatform) {
      return Future.value();
    }
    final existing = _roamingServices[provider.id];
    if (existing != null) return Future.value(existing);
    return _roamingLoads.putIfAbsent(
      provider.id,
      () => _loadRoaming(provider.id, config, _roamingGeneration),
    );
  }

  Future<TranslationRoamingService?> _loadRoaming(
    String providerId,
    TranslationRoamingConfig config,
    int generation,
  ) async {
    try {
      final secrets = await readCacheSecrets(providerId);
      if (_disposed ||
          !_enabled ||
          _providerMutationInProgress ||
          generation != _roamingGeneration ||
          !secrets.isValidFor(config)) {
        return null;
      }
      return _roamingServices[providerId] = _createRoamingService(
        config,
        secrets,
        providerId: providerId,
      );
    } catch (_) {
      return null;
    } finally {
      if (generation == _roamingGeneration) _roamingLoads.remove(providerId);
    }
  }

  Future<void> initialize(
    SharedPreferences store, {
    String defaultTargetLanguage = 'en',
    TranslationSecretStore secrets = const SecureTranslationSecretStore(),
    TranslationApiClient? apiClient,
    TranslationCache? cache,
    TranslationRoamingServiceFactory? roamingFactory,
    void Function(VoidCallback)? afterRoamingFrame,
  }) async {
    if (_initialized) return;
    final preferences = _preferences = TranslationPreferences(store, secrets);
    _roamingFactory = roamingFactory;
    _afterRoamingFrame = afterRoamingFrame;
    _cache = cache ?? TranslationCache(secrets);
    _apiClient = apiClient ?? TranslationApiClient();
    await preferences.migrateProviders();
    _providers = preferences.providers;
    _scope = preferences.scope;
    _skipUnnecessaryTranslation = preferences.skipUnnecessaryTranslation;
    _preferRoomLanguageForSource = preferences.preferRoomLanguageForSource;
    _preferRoomLanguageForInputTarget =
        preferences.preferRoomLanguageForInputTarget;
    _displayMode = preferences.displayMode;
    _bilingualColor = preferences.bilingualColor;
    _bilingualStyle = preferences.bilingualStyle;
    final savedSourceLanguage = preferences.sourceLanguage;
    _sourceLanguage =
        savedSourceLanguage == 'auto' ||
            isTranslationLanguage(savedSourceLanguage)
        ? savedSourceLanguage
        : 'auto';
    final savedTargetLanguage = preferences.targetLanguage;
    _systemTargetLanguage = isTranslationLanguage(defaultTargetLanguage)
        ? defaultTargetLanguage
        : 'en';
    _targetLanguage =
        savedTargetLanguage != null &&
            isTranslationTargetLanguage(savedTargetLanguage)
        ? savedTargetLanguage
        : systemTranslationLanguageCode;
    _inputMode = preferences.inputMode;
    _inputScope = preferences.inputScope;
    final savedInputSourceLanguage = preferences.inputSourceLanguage;
    _inputSourceLanguage =
        savedInputSourceLanguage == 'auto' ||
            isTranslationLanguage(savedInputSourceLanguage)
        ? savedInputSourceLanguage
        : 'auto';
    final savedInputTargetLanguage = preferences.inputTargetLanguage;
    _inputTargetLanguage =
        savedInputTargetLanguage != null &&
            isTranslationLanguage(savedInputTargetLanguage)
        ? savedInputTargetLanguage
        : isTranslationLanguage(defaultTargetLanguage)
        ? defaultTargetLanguage
        : 'en';
    _inputTrigger = preferences.inputTrigger;
    _inputSendMode = preferences.inputSendMode;
    _privacyAccepted = preferences.privacyAccepted;
    _enabled = _privacyAccepted && preferences.enabled;
    if (preferences.enabled && !_privacyAccepted) {
      await preferences.setEnabled(false);
    }
    _cache!.safetyPreferences = preferences;
    _cacheSubscription = _cache!.externalChanges.listen(
      (_) => _recheckExternalCache(),
    );
    WidgetsBinding.instance.addObserver(this);
    _batcher = _createBatcher(TranslationProviderPurpose.message);
    _inputBatcher = _createBatcher(TranslationProviderPurpose.input);
    _refreshProviderHandlers();
    _initialized = true;
  }

  Future<void> prepareCacheForStartup(
    List<Client> clients, {
    required Future<void> Function() onUpgrade,
  }) async {
    if (!_initialized) throw StateError('Translation runtime not initialized');
    _clients = List<Client>.from(clients);
    final startupUserIds = <Client, String>{};
    for (final client in clients) {
      final userId = _clientUserIds[client] ?? client.userID;
      if (userId == null) continue;
      startupUserIds[client] = userId;
      _clientUserIds[client] = userId;
      _knownClientRoomIds
          .putIfAbsent(client, () => {})
          .addAll(client.rooms.map((room) => room.id));
    }
    _safetyOperations++;
    _bumpRevision(clearPending: true, clearStates: true);
    try {
      for (final client in clients.where((client) => client.isLogged())) {
        await client.roomsLoading;
        await client.accountDataLoading;
      }
      // SDK clients can keep syncing while the router is gated. Subscribe
      // before reading the archive so edits and redactions queue cleanup.
      attachClients(clients);
      await LegacyMigration.migrateTranslationCache(
        needsUpgrade: cache.needsUpgrade,
        onUpgrade: onUpgrade,
        upgrade: () => cache.upgrade(
          (userId, roomId, eventId) =>
              _localSource(userId, roomId, eventId, strict: true),
          userIds: startupUserIds.values.toSet(),
        ),
      );
      await cache.warmMessagePreviews();
    } finally {
      try {
        // Do not drain inside upgrade: its serial cache operation must finish
        // before the event-driven cleanup queued behind it can run.
        while (true) {
          final loggedOut = startupUserIds.entries
              .where(
                (entry) =>
                    !entry.key.isLogged() || entry.key.userID != entry.value,
              )
              .toList();
          for (final entry in loggedOut) {
            startupUserIds.remove(entry.key);
            _clientUserIds[entry.key] = entry.value;
            await detachLoggedOutClient(entry.key);
          }
          await _drainSafetyFutures();
          if (!startupUserIds.entries.any(
            (entry) => !entry.key.isLogged() || entry.key.userID != entry.value,
          )) {
            break;
          }
        }
      } finally {
        _localHistories.clear();
        _safetyOperations--;
        _bumpRevision(clearPending: true, clearStates: true);
      }
    }
  }

  void _trackSafetyFuture(Future<void> operation) {
    late final Future<void> tracked;
    tracked = operation.catchError((Object _) {}).whenComplete(() {
      _safetyFutures.remove(tracked);
    });
    _safetyFutures.add(tracked);
    unawaited(tracked);
  }

  Future<void> _drainSafetyFutures() async {
    while (_safetyFutures.isNotEmpty) {
      await Future.wait(_safetyFutures.toList(growable: false));
    }
  }

  void attachClients(List<Client> clients) {
    _clients = List<Client>.from(clients);
    for (final client in clients) {
      attachClient(client);
    }
  }

  void attachClient(Client client) {
    if (!_clients.contains(client)) {
      _clients = [..._clients, client];
    }
    if (client.userID != null) _clientUserIds[client] = client.userID!;
    _knownClientRoomIds
        .putIfAbsent(client, () => client.rooms.map((room) => room.id).toSet())
        .addAll(client.rooms.map((room) => room.id));
    if (_clientSubscriptions.containsKey(client)) return;
    // ignore: cancel_subscriptions
    final timeline = client.onTimelineEvent.stream.listen((event) {
      _knownClientRoomIds[client]?.add(event.room.id);
      _trackSafetyFuture(_handleTimelineEvent(event));
    });
    // ignore: cancel_subscriptions
    final history = client.onHistoryEvent.stream.listen((event) {
      _trackSafetyFuture(_handleTimelineEvent(event));
    });
    // ignore: cancel_subscriptions
    final decrypted = client.onDecryptedTimelineEvent.stream.listen((event) {
      if (client.getRoomById(event.room.id) == null) return;
      _trackSafetyFuture(_handleTimelineEvent(event));
      for (final prefetch in _prefetches) {
        prefetch._refresh(roomId: event.room.id);
      }
    });
    // ignore: cancel_subscriptions
    final sync = client.onSync.stream.listen((update) {
      final knownRoomIds = _knownClientRoomIds.putIfAbsent(client, () => {});
      knownRoomIds.addAll(update.rooms?.join?.keys ?? const <String>[]);
      knownRoomIds.addAll(update.rooms?.invite?.keys ?? const <String>[]);
      final leftRoomIds = update.rooms?.leave?.keys;
      if (leftRoomIds == null) return;
      for (final roomId in leftRoomIds) {
        knownRoomIds.remove(roomId);
        _trackSafetyFuture(
          Future<void>.microtask(
            () => invalidateRoomUnlessLocallyReferenced(
              roomId,
              excludingClient: client,
            ),
          ),
        );
      }
    });
    // ignore: cancel_subscriptions
    final roomState = client.onRoomState.stream.listen((update) {
      _knownClientRoomIds[client]?.add(update.roomId);
      if (update.state.type != EventTypes.Encryption) return;
      _clearRoomStates(update.roomId);
      _bumpRevision(clearPending: true, clearStates: false);
    });
    _clientSubscriptions[client] = [
      timeline,
      history,
      decrypted,
      sync,
      roomState,
    ];
  }

  Future<void> detachLoggedOutClient(Client client) async {
    for (final prefetch in _prefetches) {
      prefetch._detachClient(client);
    }
    _clientUserIds.remove(client);
    final roomIds = {
      ...?_knownClientRoomIds.remove(client),
      ...client.rooms.map((room) => room.id),
    };
    // Drop per-room presentation/edit-chain state immediately. The shared
    // cache may remain valid for another logged-in client, but no state tied
    // to the logged-out account should survive in memory while that cleanup
    // decision is awaited.
    for (final roomId in roomIds) {
      _clearRoomStates(roomId);
    }
    _bumpRevision(clearPending: true, clearStates: false);
    for (final subscription
        in _clientSubscriptions.remove(client) ?? const []) {
      await subscription.cancel();
    }
    _clients = _clients.where((item) => item != client).toList(growable: false);
    for (final roomId in roomIds) {
      await invalidateRoomUnlessLocallyReferenced(
        roomId,
        excludingClient: client,
        invalidateRuntime: false,
      );
    }
  }

  Future<bool> setEnabled(bool value) async {
    final mutationToken = ++_enabledMutationToken;
    if (value == _enabled) return true;
    if (value && !_privacyAccepted) return false;
    if (value) {
      // A disabled context deliberately ignores cache activity. Refresh its
      // connection/key before making restored translations visible again.
      try {
        await cache.refreshSafetyState();
      } catch (_) {
        // Storage availability does not change the user's global preference.
      }
    }
    if (mutationToken != _enabledMutationToken) return false;
    _enabled = value;
    if (!value) _resetRoaming();
    _bumpRevision(clearPending: true, clearStates: true);
    try {
      await preferences.setEnabled(value);
    } catch (_) {
      if (value) {
        _enabled = false;
        _bumpRevision(clearPending: true, clearStates: true);
      }
      rethrow;
    }
    return true;
  }

  Future<void> setScope(TranslationScope value) async {
    if (value == _scope) return;
    _scope = value;
    _bumpRevision(clearPending: true, clearStates: false);
    await preferences.setScope(value);
  }

  Future<void> setSkipUnnecessaryTranslation(bool value) {
    final operation = _skipUnnecessaryTranslationSaveTail.then((_) async {
      if (_disposed || value == _skipUnnecessaryTranslation) return;
      await preferences.setSkipUnnecessaryTranslation(value);
      if (_disposed) return;
      _skipUnnecessaryTranslation = value;
      _bumpRevision(clearPending: true, clearStates: false);
    });
    _skipUnnecessaryTranslationSaveTail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> setDisplayMode(TranslationDisplayMode value) async {
    if (value == _displayMode) return;
    _displayMode = value;
    await preferences.setDisplayMode(value);
    notifyListeners();
  }

  Future<void> setBilingualStyle(TranslationBilingualStyle value) async {
    if (value == _bilingualStyle) return;
    _bilingualStyle = value;
    await preferences.setBilingualStyle(value);
    notifyListeners();
  }

  Future<void> setBilingualColor(TranslationBilingualColor value) async {
    if (value == _bilingualColor) return;
    _bilingualColor = value;
    await preferences.setBilingualColor(value);
    notifyListeners();
  }

  Future<void> setLanguages({
    required String source,
    required String target,
  }) async {
    final cleanSource = source.trim().isEmpty ? 'auto' : source.trim();
    final cleanTarget = target.trim();
    if (cleanTarget.isEmpty) throw ArgumentError.value(target, 'target');
    if (cleanSource == _sourceLanguage && cleanTarget == _targetLanguage) {
      return;
    }
    _sourceLanguage = cleanSource;
    _targetLanguage = cleanTarget;
    _bumpRevision(clearPending: true, clearStates: true);
    try {
      await preferences.setSourceLanguage(cleanSource);
      await preferences.setTargetLanguage(cleanTarget);
    } catch (_) {
      _enabled = false;
      await preferences.setEnabled(false);
      _bumpRevision(clearPending: true, clearStates: true);
      rethrow;
    }
  }

  Future<void> setInputMode(InputTranslationMode value) async {
    if (value == _inputMode) return;
    _inputMode = value;
    _bumpRevision(clearPending: true, clearStates: false);
    await preferences.setInputMode(value);
  }

  Future<void> setManualInputTranslationEnabled(bool value) =>
      _setInputTranslationEnabled(value, automaticInputTranslationEnabled);

  Future<void> setAutomaticInputTranslationEnabled(bool value) =>
      _setInputTranslationEnabled(manualInputTranslationEnabled, value);

  Future<void> _setInputTranslationEnabled(bool manual, bool automatic) =>
      setInputMode(switch ((manual, automatic)) {
        (true, true) => InputTranslationMode.manualAndAutomatic,
        (true, false) => InputTranslationMode.manual,
        (false, true) => InputTranslationMode.automatic,
        (false, false) => InputTranslationMode.disabled,
      });

  Future<void> setInputScope(InputTranslationScope value) async {
    if (value == _inputScope) return;
    _inputScope = value;
    _bumpRevision(clearPending: true, clearStates: false);
    await preferences.setInputScope(value);
  }

  Future<void> setPreferRoomLanguageForSource(bool value) async {
    if (value == _preferRoomLanguageForSource) return;
    _preferRoomLanguageForSource = value;
    _bumpRevision(clearPending: true, clearStates: true);
    await preferences.setPreferRoomLanguageForSource(value);
  }

  Future<void> setPreferRoomLanguageForInputTarget(bool value) async {
    if (value == _preferRoomLanguageForInputTarget) return;
    _preferRoomLanguageForInputTarget = value;
    _bumpRevision(clearPending: true, clearStates: false);
    await preferences.setPreferRoomLanguageForInputTarget(value);
  }

  Future<void> setInputLanguages({
    required String source,
    required String target,
  }) {
    final cleanSource = source.trim().isEmpty ? 'auto' : source.trim();
    final cleanTarget = target.trim();
    if (cleanTarget.isEmpty) {
      return Future.error(ArgumentError.value(target, 'target'));
    }
    if (cleanSource == _inputSourceLanguage &&
        cleanTarget == _inputTargetLanguage) {
      return Future.value();
    }
    _inputSourceLanguage = cleanSource;
    _inputTargetLanguage = cleanTarget;
    final operation = _inputLanguageSaveTail.then((_) async {
      await preferences.setInputSourceLanguage(cleanSource);
      await preferences.setInputTargetLanguage(cleanTarget);
    });
    _inputLanguageSaveTail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    // Publish the save before listeners can open another settings page.
    _bumpRevision(clearPending: true, clearStates: true);
    return operation;
  }

  Future<void> setInputTrigger(InputTranslationTrigger value) async {
    if (value == _inputTrigger) return;
    _inputTrigger = value;
    _bumpRevision(clearPending: true, clearStates: false);
    await preferences.setInputTrigger(value);
  }

  Future<void> setInputSendMode(InputTranslationSendMode value) async {
    if (value == _inputSendMode) return;
    _inputSendMode = value;
    _bumpRevision(clearPending: true, clearStates: false);
    await preferences.setInputSendMode(value);
  }

  Future<void> acceptPrivacyNotice() async {
    _privacyAccepted = true;
    await preferences.acceptPrivacyNotice();
    notifyListeners();
  }

  Future<void> saveProvider(
    TranslationProviderConfig draft, {
    String? apiKey,
    TranslationRoamingSecrets? cacheSecrets,
    bool applyBatchSettingsToOthers = false,
  }) async {
    final provider = draft.withoutUnusedFields();
    if (!provider.isValid ||
        (provider.isCache ? apiKey != null : cacheSecrets != null)) {
      throw ArgumentError('Invalid translation provider configuration');
    }
    final previous = _findProvider(provider.id);
    final config = provider.cacheConfig;
    final key = apiKey != null && apiKey.trim().isNotEmpty ? apiKey : null;
    final batchSettings = applyBatchSettingsToOthers && !provider.isCache
        ? provider.batchSettings
        : null;
    final appendProvider = previous?.enabled != provider.enabled;
    final updated = [
      for (final existing in _providers)
        if (!appendProvider || existing.id != provider.id)
          existing.id == provider.id
              ? provider
              : batchSettings == null || existing.isCache
              ? existing
              : existing.copyWith(batchSettings: batchSettings),
      if (appendProvider) provider,
    ];
    await _saveProviders(
      updated,
      legacyBatchSettings: batchSettings,
      changeCredentials: (rollback) async {
        if (config != null) {
          if (config.enabled && config.supportedOnPlatform) {
            final credentials =
                cacheSecrets ??
                await preferences.readCacheSecrets(
                  provider.id,
                  type: config.type,
                );
            if (!config.isValid || !credentials.isValidFor(config)) {
              throw ArgumentError('Invalid translation cache configuration');
            }
          }
          if (cacheSecrets == null) return;
          final auth = config.type == TranslationRoamingType.redis
              ? cacheSecrets.redisPassword
              : cacheSecrets.restToken;
          await _changeProviderAuthentication(
            provider.id,
            auth.isEmpty ? null : auth,
            rollback,
          );
          final preSharedKey = cacheSecrets.preSharedKey.trim();
          await _changeCachePreSharedKey(
            provider.id,
            preSharedKey.isEmpty ? null : preSharedKey,
            rollback,
          );
          return;
        }
        if (key != null) {
          await _changeProviderAuthentication(provider.id, key, rollback);
        }
        if (previous?.isCache == true) {
          await _changeCachePreSharedKey(provider.id, null, rollback);
        }
      },
      changedCacheId: provider.isCache || previous?.isCache == true
          ? provider.id
          : null,
      credentialChange: (
        id: provider.id,
        replacesCredentials: key != null || cacheSecrets != null,
      ),
    );
  }

  Future<void> deleteProvider(String providerId) async {
    final provider = _findProvider(providerId);
    if (provider == null) return;
    await _saveProviders(
      _providers.where((provider) => provider.id != providerId).toList(),
      changeCredentials: (rollback) async {
        await _changeProviderAuthentication(providerId, null, rollback);
        await _changeCachePreSharedKey(providerId, null, rollback);
      },
      changedCacheId: provider.isCache ? provider.id : null,
      credentialChange: (id: providerId, replacesCredentials: true),
    );
  }

  Future<void> reorderProviders(List<String> enabledProviderIds) async {
    final enabledById = {
      for (final provider in _providers)
        if (provider.enabled) provider.id: provider,
    };
    if (enabledProviderIds.length != enabledById.length ||
        enabledProviderIds.toSet().length != enabledById.length ||
        !enabledProviderIds.every(enabledById.containsKey)) {
      throw ArgumentError('Provider order does not match enabled providers');
    }
    await _saveProviders([
      for (final id in enabledProviderIds) enabledById[id]!,
      for (final provider in _providers)
        if (!provider.enabled) provider,
    ]);
  }

  Future<void> _saveProviders(
    List<TranslationProviderConfig> updated, {
    TranslationBatchSettings? legacyBatchSettings,
    Future<void> Function(List<Future<void> Function()>)? changeCredentials,
    String? changedCacheId,
    ({String id, bool replacesCredentials})? credentialChange,
  }) async {
    final enabled = updated.where((provider) => provider.enabled);
    final ordered = [
      for (final (index, provider) in enabled.indexed)
        provider.copyWith(priority: index),
      for (final provider in updated)
        if (!provider.enabled) provider,
    ];
    _beginProviderMutation();
    final rollback = <Future<void> Function()>[];
    try {
      if (changedCacheId != null) {
        await preferences.cacheReadState(changedCacheId).reset();
      }
      await changeCredentials?.call(rollback);
      await preferences.saveProviders(
        ordered,
        legacyBatchSettings: legacyBatchSettings,
      );
      _providers = ordered;
      if (credentialChange != null && credentialChange.replacesCredentials) {
        _unsafeProviderCredentials.remove(credentialChange.id);
      }
    } catch (_) {
      for (final restore in rollback.reversed) {
        try {
          await restore();
        } catch (error) {
          if (credentialChange != null) {
            _unsafeProviderCredentials.add(credentialChange.id);
          }
          Logs().e(
            '[Translation] Provider credentials restore failed: ${error.runtimeType}',
          );
        }
      }
      rethrow;
    } finally {
      if (!_disposed) _refreshProviderHandlers();
      _endProviderMutation();
    }
  }

  Future<void> _setProviderAuthentication(String providerId, String? value) =>
      value == null
      ? preferences.deleteAuthentication(providerId)
      : preferences.writeAuthentication(providerId, value);

  Future<void> _changeProviderAuthentication(
    String id,
    String? value,
    List<Future<void> Function()> rollback,
  ) async {
    final previous = await preferences.readAuthentication(id);
    if (previous == value) return;
    rollback.add(() => _setProviderAuthentication(id, previous));
    await _setProviderAuthentication(id, value);
  }

  Future<void> _changeCachePreSharedKey(
    String id,
    String? value,
    List<Future<void> Function()> rollback,
  ) async {
    final previous = await preferences.readCachePreSharedKey(id);
    if (previous == value) return;
    rollback.add(() => preferences.setCachePreSharedKey(id, previous));
    await preferences.setCachePreSharedKey(id, value);
  }

  Future<String?> _readProviderApiKey(
    String providerId, {
    bool Function()? isStillValid,
  }) async {
    try {
      return await preferences.readAuthentication(providerId);
    } catch (error) {
      if (isStillValid?.call() != false) {
        Logs().e('[Translation] API key read failed: ${error.runtimeType}');
      }
      rethrow;
    }
  }

  Future<void> testProvider(
    TranslationProviderConfig provider,
    String apiKey,
  ) async {
    if (provider.isCache) {
      throw ArgumentError('A model provider is required');
    }
    final enteredApiKey = apiKey.trim();
    if (enteredApiKey.isEmpty &&
        _unsafeProviderCredentials.contains(provider.id)) {
      throw TranslationProviderUnavailable();
    }
    final resolvedApiKey = enteredApiKey.isNotEmpty
        ? enteredApiKey
        : await _readProviderApiKey(provider.id);
    if (!provider.isValid ||
        resolvedApiKey == null ||
        resolvedApiKey.trim().isEmpty) {
      Logs().w(
        provider.isValid
            ? '[Translation] Provider API key missing'
            : '[Translation] Invalid provider configuration',
      );
      throw ArgumentError('Provider and API key are required');
    }
    await _apiClient!.translate(
      provider: provider,
      apiKey: resolvedApiKey,
      messages: const {'test': TranslationRequestMessage(text: 'Hello')},
      sourceLanguage: 'en',
      targetLanguage: 'fr',
    );
  }

  RoomTranslationControl roomControl(Room room) {
    final overrideValue = preferences.roomTranslationOverride(
      room.client.userID ?? '',
      room.id,
    );
    if (!_enabled) {
      return RoomTranslationControl(
        false,
        false,
        RoomTranslationLockReason.globallyDisabled,
        overrideValue: overrideValue,
      );
    }
    final defaultValue = switch (_scope) {
      TranslationScope.allRooms => true,
      TranslationScope.unencryptedRooms => !room.encrypted,
      TranslationScope.none => false,
    };
    return RoomTranslationControl(
      overrideValue ?? defaultValue,
      true,
      RoomTranslationLockReason.none,
      overrideValue: overrideValue,
    );
  }

  Future<void> setRoomSelected(Room room, bool value) async {
    await setRoomTranslationOverride(room, value);
  }

  Future<void> setRoomTranslationOverride(Room room, bool? value) async {
    if (!_enabled) return;
    final write = preferences.setRoomTranslationOverride(
      room.client.userID ?? '',
      room.id,
      value,
    );
    _bumpRevision(clearPending: true, clearStates: false);
    await write;
  }

  String? roomLanguage(Room room) =>
      switch (preferences.roomLanguage(room.client.userID ?? '', room.id)) {
        final value when value != null && isTranslationLanguage(value) => value,
        _ => null,
      };

  Future<void> setRoomLanguage(Room room, String? value) async {
    final clean = value?.trim();
    if (clean != null && clean.isNotEmpty && !isTranslationLanguage(clean)) {
      throw ArgumentError.value(value, 'value');
    }
    if (roomLanguage(room) == clean) return;
    await preferences.setRoomLanguage(room.client.userID ?? '', room.id, clean);
    _clearRoomStates(room.id);
    _bumpRevision(clearPending: true, clearStates: false);
  }

  bool canTranslateInput(Room room) {
    if (_disposed ||
        !_enabled ||
        _providerMutationInProgress ||
        !_providers.any(
          (provider) =>
              _canUseProvider(provider, TranslationProviderPurpose.input),
        ) ||
        _inputMode == InputTranslationMode.disabled) {
      return false;
    }
    return switch (_inputScope) {
      InputTranslationScope.automaticRooms => roomControl(room).value,
      InputTranslationScope.allRooms => true,
    };
  }

  bool canTranslateInputInRoom(Room room) => canTranslateInput(room);

  bool canManuallyTranslateInput(Room room) =>
      manualInputTranslationEnabled && canTranslateInput(room);

  bool shouldAutoTranslateInput(Room room) =>
      automaticInputTranslationEnabled && canTranslateInput(room);

  bool shouldTranslateInputOnSend(Room room, {bool? requested}) {
    if (!shouldAutoTranslateInput(room)) return false;
    return requested ??
        _inputSendMode == InputTranslationSendMode.shortTranslatedLongOriginal;
  }

  Future<String> translateInputText(Room room, String text) async {
    if (text.trim().isEmpty) throw ArgumentError.value(text, 'text');
    if (!canTranslateInput(room)) {
      throw StateError('Input translation is not available in this room');
    }
    if (_skipUnnecessaryTranslation && shouldSkipTranslation(text)) {
      return text;
    }
    final taskRevision = _revision;
    final sourceLanguage = _inputSourceLanguage;
    final targetLanguage = _inputTargetLanguageForRoom(room);
    bool isValid() =>
        taskRevision == _revision &&
        _inputSourceLanguage == sourceLanguage &&
        _inputTargetLanguageForRoom(room) == targetLanguage &&
        canTranslateInput(room);
    final _TranslationRequest request = (
      purpose: TranslationProviderPurpose.input,
      roomId: room.id,
      source: text,
      sourceLanguage: sourceLanguage,
      targetLanguage: targetLanguage,
      revision: taskRevision,
      isValid: isValid,
      translationNote: null,
    );
    final result = await _requestTranslation(
      request,
      mayGenerate: isValid,
      readCaches: false,
    );
    if (!isValid() || result == null) throw TranslationBatchExpired();
    _translationCompleted(request, result.text, providerId: result.provider.id);
    return result.text;
  }

  /// Cache display is independent of provider configuration and room auto mode.
  bool canTranslateEvent(Event event) {
    if (_disposed ||
        !_enabled ||
        _safetyOperations != 0 ||
        (event.type != EventTypes.Message &&
            event.type != EventTypes.Sticker) ||
        event.redacted ||
        event.eventId.isEmpty ||
        event.room.client.userID == null) {
      return false;
    }
    if (_blockedEvents.isNotEmpty) {
      final roomId = event.room.id;
      if (_blockedEvents.containsKey((roomId, event.eventId))) return false;
      final root = _originalId(event);
      if (root != null && _blockedEvents.containsKey((roomId, root))) {
        return false;
      }
    }
    final replacement = _replacementEvent(event);
    if (_isMediaEvent(replacement)) {
      return replacement.fileDescription?.trim().isNotEmpty == true;
    }
    final body = replacement.isRichMessage
        ? replacement.body
        : replacement.calcUnlocalizedBody(hideReply: true);
    return const {
          MessageTypes.Text,
          MessageTypes.Notice,
          MessageTypes.Emote,
        }.contains(event.messageType) &&
        body.trim().isNotEmpty;
  }

  String sourceForEvent(Event event) {
    final replacement = _replacementEvent(event);
    if (_isMediaEvent(replacement)) return replacement.fileDescription ?? '';
    return replacement.isRichMessage
        ? replacement.formattedText
        : replacement.calcUnlocalizedBody(hideReply: true);
  }

  bool _shouldSkipEventTranslation(Event event, String source) {
    if (!_skipUnnecessaryTranslation) return false;
    final replacement = _replacementEvent(event);
    final text = !_isMediaEvent(replacement) && replacement.isRichMessage
        ? replacement.calcUnlocalizedBody(hideReply: true)
        : source;
    return shouldSkipTranslation(text);
  }

  bool _isMediaEvent(Event event) =>
      event.type == EventTypes.Sticker ||
      const {
        MessageTypes.Image,
        MessageTypes.File,
        MessageTypes.Video,
        MessageTypes.Audio,
        MessageTypes.Sticker,
      }.contains(event.messageType);

  Event _replacementEvent(Event event) {
    if (event.relationshipType != RelationshipTypes.edit) return event;
    final content = event.content.tryGetMap<String, Object?>('m.new_content');
    if (content == null) return event;
    return Event(
      content: content,
      type: event.type,
      eventId: event.eventId,
      senderId: event.senderId,
      originServerTs: event.originServerTs,
      room: event.room,
    );
  }

  bool shouldAutoTranslate(Event event) =>
      canTranslateEvent(event) && roomControl(event.room).value;

  /// Matrix display events omit the edit relationship. Keep the original ID
  /// supplied by the timeline so cache references survive a later redaction.
  void observeDisplayEvent(Event original, Event displayed) {
    if (!_enabled || original.eventId == displayed.eventId) return;
    _originalEventIds[jsonEncode([
          displayed.room.client.userID,
          displayed.room.id,
          displayed.eventId,
        ])] =
        original.eventId;
    _knownEditChains
        .putIfAbsent('${original.room.id}\u0000${original.eventId}', () => {})
        .add(displayed.eventId);
  }

  ValueListenable<TranslationResultState> stateForEvent(Event event) {
    if (!canTranslateEvent(event)) return _disabledState;
    final key = _stateKey(event);
    // A visible or explicitly requested message now owns its own state.
    final owners = _prefetchOwners.remove(key);
    if (owners != null) {
      for (final owner in owners) {
        owner._owned.remove(key);
      }
    }
    return _observe(event, key);
  }

  ValueNotifier<TranslationResultState> _observe(Event event, String key) {
    final existing = _states[key];
    if (existing != null) return existing;
    final observed = _cacheKey(event, sourceForEvent(event));
    _observed[key] = observed;
    final contentKey = _contentKey(observed);
    _byContent.putIfAbsent(contentKey, () => {}).add(key);
    _bySource
        .putIfAbsent((observed.source, observed.targetLanguage), () => {})
        .add(key);
    for (final eventId in {observed.eventId, ?observed.originalEventId}) {
      _byEvent.putIfAbsent((observed.roomId, eventId), () => {}).add(key);
    }
    final restored = _roamingResults[contentKey];
    final current =
        restored != null &&
            restored.revision == _revision &&
            restored.order == _requestOrders[contentKey]
        ? restored.result
        : TranslationResultState.idle;
    return _states[key] = ValueNotifier(current);
  }

  Future<TranslationCacheLookup> _readLocal(
    String id,
    TranslationCacheKey key,
  ) {
    return _cacheReads.putIfAbsent(id, () {
      final read = cache.lookup(key);
      _reading[id] = read;
      return read.whenComplete(() {
        if (identical(_reading[id], read)) _reading.remove(id);
      });
    });
  }

  ValueListenable<bool> waitingForEvent(Event event) {
    if (!canTranslateEvent(event)) return _notWaiting;
    stateForEvent(event);
    return _waiting.putIfAbsent(
      _contentKey(_observed[_stateKey(event)]!),
      _TranslationWaiting.new,
    );
  }

  void scheduleRestoreEvent(Event event) {
    if (!canTranslateEvent(event)) return;
    final state = stateForEvent(event);
    final key = _stateKey(event);
    final revision = _revision;
    if (_scheduledRestores[key]?.revision == revision) return;
    if (state.value.status == TranslationStatus.translated &&
        _cacheReads.containsKey(key) &&
        !_roamingResults.containsKey(_contentKey(_observed[key]!))) {
      return;
    }
    final waiting = _waiting.putIfAbsent(
      _contentKey(_observed[key]!),
      _TranslationWaiting.new,
    );
    final token = waiting.begin();
    _scheduledRestores[key] = (revision: revision, token: token);
    scheduleMicrotask(() async {
      try {
        if (_disposed ||
            revision != _revision ||
            !identical(_scheduledRestores[key]?.token, token) ||
            !canTranslateEvent(event) ||
            _stateKey(event) != key) {
          return;
        }
        await restoreEvent(event);
      } catch (_) {
        // The per-message state presents the failure and permits manual retry.
      } finally {
        waiting.end(token);
      }
    });
  }

  String _contentKey(TranslationCacheKey key) => jsonEncode([
    key.userId,
    ...key.identity(key.source),
    key.sourceLanguage,
    key.messageType,
  ]);

  bool _isObserved(TranslationCacheKey key) =>
      _byEvent[(key.roomId, key.eventId)]?.any(
        (id) => identical(_observed[id], key),
      ) ==
      true;

  bool _displayTaskValid(Event event, TranslationCacheKey key) =>
      canTranslateEvent(event) &&
      event.room.client.isLogged() &&
      event.room.membership == Membership.join &&
      _isObserved(key) &&
      event.room.client.userID == key.userId &&
      event.eventId == key.eventId &&
      _originalId(event) == key.originalEventId &&
      sourceForEvent(event) == key.source &&
      event.messageType == key.messageType &&
      _sourceLanguageForRoom(event.room) == key.sourceLanguage &&
      _effectiveTargetLanguage == key.targetLanguage;

  /// Unavailable storage is deliberately distinct from a genuine cache miss.
  Future<String?> restoreEvent(Event event) =>
      translateEvent(event, manual: false);

  Future<String?> translateEvent(
    Event event, {
    required bool manual,
    bool? forceRefresh,
  }) async {
    if (!canTranslateEvent(event)) return null;
    stateForEvent(event);
    final waiting = _waiting.putIfAbsent(
      _contentKey(_observed[_stateKey(event)]!),
      _TranslationWaiting.new,
    );
    final token = waiting.begin();
    try {
      return await _translateEvent(
        event,
        manual: manual,
        forceRefresh: forceRefresh,
      );
    } finally {
      waiting.end(token);
    }
  }

  Future<String?> _translateEvent(
    Event event, {
    required bool manual,
    bool? forceRefresh,
  }) async {
    if (!canTranslateEvent(event)) return null;
    final state = stateForEvent(event) as ValueNotifier<TranslationResultState>;
    final id = _stateKey(event);
    final key = _observed[id]!;
    final contentKey = _contentKey(key);
    final taskRevision = _revision;
    final previous = state.value.translation;
    final force = manual && (forceRefresh ?? previous != null);
    final joining = _inFlight[contentKey];
    if (manual && joining == null && !_reading.containsKey(id)) {
      // Let a deliberate retry recover from temporarily unavailable storage.
      _cacheReads.remove(id);
    }
    // Read once per loaded message/revision. Every alias records a reference,
    // including misses that might be translated by an in-flight request.
    final cached = await _readLocal(id, key);
    if (!_displayTaskValid(event, key) || taskRevision != _revision) {
      return null;
    }
    // Even aliases joining a running request must first register their own
    // reference. Otherwise a deletion after restart could miss shared content.
    // Preserve a join even if the request completed while this alias was
    // recording its reference; one click must not become a second refresh.
    final pending = _inFlight[contentKey] ?? joining;
    if (pending != null &&
        pending.revision == taskRevision &&
        (!force || pending.forced)) {
      if (manual) {
        // A user click upgrades an automatic cloud lookup while it is pending.
        // Otherwise a miss in an auto-off room could silently consume the click.
        _manualRequests[contentKey] = _requestOrders[contentKey] ?? 0;
      }
      if (state.value.translation == null && cached.translation != null) {
        state.value = TranslationResultState.refreshing(cached.translation!);
      }
      String? result;
      try {
        result = await pending.future;
      } catch (_) {
        // The source request can be revoked while this alias remains valid.
        if (taskRevision != _revision ||
            !_displayTaskValid(event, key) ||
            _isObserved(pending.owner)) {
          rethrow;
        }
        return translateEvent(event, manual: manual, forceRefresh: force);
      }
      if (taskRevision != _revision || !_displayTaskValid(event, key)) {
        return null;
      }
      if (result == null && !_isObserved(pending.owner)) {
        return translateEvent(event, manual: manual, forceRefresh: force);
      }
      if (result == null && manual) {
        // The automatic miss may have completed while this alias registered
        // its local reference, before the manual intent could be upgraded.
        return translateEvent(event, manual: true, forceRefresh: true);
      }
      _saveObservedRoaming(event, key, cached, contentKey, state.value);
      return result;
    }
    if (!force) {
      final current = state.value.translation;
      if (current != null) {
        _saveObservedRoaming(event, key, cached, contentKey, state.value);
        return current;
      }
      if (cached.status == TranslationCacheLookupStatus.hit) {
        _publish(
          contentKey,
          TranslationResultState.translated(cached.translation!),
        );
        return cached.translation;
      }
    }
    if (cached.status == TranslationCacheLookupStatus.unavailable ||
        cached.ticket == null) {
      if (!manual) return null;
      state.value = TranslationResultState.failed(
        StateError('Translation cache unavailable'),
        previous: previous,
      );
      return null;
    }
    final order = (_requestOrders[contentKey] ?? 0) + 1;
    _requestOrders[contentKey] = order;
    if (manual) _manualRequests[contentKey] = order;
    final operation = Future<String?>.microtask(
      () => _restoreOrTranslate(
        event,
        key,
        cached.ticket!,
        contentKey,
        order,
        manual,
        force,
      ),
    );
    _inFlight[contentKey] = (
      revision: taskRevision,
      forced: force,
      owner: key,
      future: operation,
    );
    try {
      return await operation;
    } finally {
      if (identical(_inFlight[contentKey]?.future, operation)) {
        _inFlight.remove(contentKey);
      }
    }
  }

  void _publish(String contentKey, TranslationResultState result) {
    for (final id in _byContent[contentKey]?.toList() ?? const <String>[]) {
      _states[id]?.value = result;
    }
  }

  Future<String?> _restoreOrTranslate(
    Event event,
    TranslationCacheKey key,
    TranslationCacheTicket ticket,
    String contentKey,
    int order,
    bool manual,
    bool force,
  ) async {
    final taskRevision = _revision;
    final previous = _states[_stateKey(event)]?.value.translation;
    bool valid() =>
        taskRevision == _revision &&
        _requestOrders[contentKey] == order &&
        _displayTaskValid(event, key) &&
        !_providerMutationInProgress;
    bool mayGenerate() =>
        manual ||
        _manualRequests[contentKey] == order ||
        shouldAutoTranslate(event);
    var beganGeneration = false;
    void startGeneration() {
      beganGeneration = true;
      _publish(
        contentKey,
        previous == null
            ? TranslationResultState.loading
            : TranslationResultState.refreshing(previous),
      );
    }

    final request = (
      purpose: TranslationProviderPurpose.message,
      roomId: key.roomId,
      source: key.source,
      sourceLanguage: key.sourceLanguage,
      targetLanguage: key.targetLanguage,
      revision: taskRevision,
      isValid: valid,
      translationNote: key.messageType == MessageTypes.Emote
          ? 'Preserve the action semantics.'
          : null,
    );
    try {
      if (!valid()) return null;
      final skip = _shouldSkipEventTranslation(event, key.source);
      var writeTicket = ticket;
      if (force) {
        startGeneration();
        writeTicket = await cache.clearForRefresh(key, ticket, isValid: valid);
        if (!valid()) throw TranslationBatchExpired();
        _forgetCacheReads(key);
      }
      final translated = await _requestTranslation(
        request,
        mayGenerate: mayGenerate,
        readCaches: !force,
        skipGeneration: skip,
        onGeneration: force ? null : startGeneration,
      );
      if (!valid()) {
        if (beganGeneration) throw TranslationBatchExpired();
        return null;
      }
      if (translated != null && translated.provider.isCache) {
        final result = TranslationResultState.translated(translated.text);
        _roamingResults[contentKey] = (
          revision: taskRevision,
          owner: key,
          order: order,
          result: result,
        );
        _publish(contentKey, result);
        _saveRoamingAfterFrame(
          key,
          writeTicket,
          contentKey,
          _stateKey(event),
          result,
          valid,
          onSaved: () => _translationCompleted(
            request,
            translated.text,
            providerId: translated.provider.id,
            fromCache: true,
          ),
        );
        return translated.text;
      }
      if (translated == null) {
        if (!skip || !mayGenerate()) return null;
        if (!beganGeneration) startGeneration();
      }
      final text = translated?.text ?? key.source;
      final writeKey = translated == null
          ? key
          : _cacheKey(event, key.source, model: translated.provider.model);
      try {
        await cache.write(writeKey, text, ticket: writeTicket, isValid: valid);
      } catch (error) {
        if (valid() && error is! TranslationCacheWriteInvalidated) {
          logTranslationCacheFailure('write', error);
        }
        rethrow;
      }
      if (!valid()) throw TranslationBatchExpired();
      _forgetCacheReads(writeKey);
      _publish(contentKey, TranslationResultState.translated(text));
      _translationCompleted(request, text, providerId: translated?.provider.id);
      return text;
    } catch (error) {
      if (!valid()) {
        if (beganGeneration) rethrow;
        return null;
      }
      _publish(
        contentKey,
        TranslationResultState.failed(error, previous: previous),
      );
      rethrow;
    }
  }

  void _saveRoamingAfterFrame(
    TranslationCacheKey key,
    TranslationCacheTicket ticket,
    String contentKey,
    String stateKey,
    TranslationResultState result,
    bool Function() isValid, {
    VoidCallback? onSaved,
  }) {
    if (identical(_roamingSaveRequests[stateKey], result)) return;
    _roamingSaveRequests[stateKey] = result;
    void save() {
      if (!isValid()) return;
      unawaited(
        _persistRoaming(
          key,
          ticket,
          contentKey,
          result,
          isValid,
          onSaved: onSaved,
        ),
      );
    }

    final scheduler = _afterRoamingFrame;
    if (scheduler != null) {
      scheduler(save);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => save());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _saveObservedRoaming(
    Event event,
    TranslationCacheKey key,
    TranslationCacheLookup cached,
    String contentKey,
    TranslationResultState current,
  ) {
    final restored = _roamingResults[contentKey];
    if (restored == null ||
        !identical(current, restored.result) ||
        cached.status != TranslationCacheLookupStatus.miss ||
        cached.ticket == null) {
      return;
    }
    // An alias may appear before the first disk save. Reuse memory and save
    // its own reference without another GETEX or a duplicate per-event write.
    _saveRoamingAfterFrame(
      key,
      cached.ticket!,
      contentKey,
      _stateKey(event),
      restored.result,
      () =>
          restored.revision == _revision &&
          restored.order == _requestOrders[contentKey] &&
          _displayTaskValid(event, key),
    );
  }

  Future<void> _persistRoaming(
    TranslationCacheKey key,
    TranslationCacheTicket ticket,
    String contentKey,
    TranslationResultState result,
    bool Function() isValid, {
    VoidCallback? onSaved,
  }) async {
    try {
      await cache.write(
        key,
        result.translation!,
        ticket: ticket,
        isValid: isValid,
      );
      if (isValid()) {
        _forgetCacheReads(key);
        onSaved?.call();
      }
    } on TranslationCacheWriteInvalidated {
      // Runtime changes already decide whether visible results should remain.
      // A superseded save must not undo that decision (e.g. auto mode off).
      if (!isValid()) return;
      if (identical(_roamingResults[contentKey]?.result, result)) {
        _roamingResults.remove(contentKey);
      }
      // Never let a late save erase a newer result from a deliberate refresh.
      for (final id in _byContent[contentKey]?.toList() ?? const <String>[]) {
        final state = _states[id];
        if (state != null && identical(state.value, result)) {
          state.value = TranslationResultState.idle;
          _cacheReads.remove(id);
        }
      }
    } catch (_) {
      // An ordinary disk failure does not undo a valid, visible translation.
    }
  }

  void _forgetCacheReads(TranslationCacheKey key) {
    final ids = _bySource[(key.source, key.targetLanguage)];
    if (ids == null) return;
    final contentKey = _contentKey(key);
    for (final id in ids.toList()) {
      _cacheReads.remove(id);
      final state = _states[id];
      if (_byContent[contentKey]?.contains(id) != true &&
          state != null &&
          state.value.status != TranslationStatus.loading) {
        state.value = TranslationResultState.idle;
      }
    }
  }

  void _refreshProviderHandlers() {
    _providerHandlers.clear();
    for (final provider in _providers) {
      if (!provider.enabled ||
          _unsafeProviderCredentials.contains(provider.id)) {
        continue;
      }
      _providerHandlers[provider.id] = (
        request: provider.isCache
            ? (request) => _requestRoaming(provider, request)
            : (request) => _requestModel(provider, request),
        onCompleted: provider.isCache
            ? (event) => _cacheTranslationCompleted(provider, event)
            : null,
      );
    }
  }

  Future<String?> _requestRoaming(
    TranslationProviderConfig provider,
    _TranslationRequest request,
  ) async {
    final roaming = await _getRoaming(provider);
    if (roaming == null || !request.isValid()) return null;
    final result = await roaming.lookup(
      source: request.source,
      targetLanguage: request.targetLanguage,
    );
    final text = result.translation;
    return result.status == TranslationRoamingLookupStatus.hit &&
            text != null &&
            text.trim().isNotEmpty
        ? text
        : null;
  }

  Future<String> _requestModel(
    TranslationProviderConfig provider,
    _TranslationRequest request,
  ) {
    final batcher = request.purpose == TranslationProviderPurpose.input
        ? _inputBatcher!
        : _batcher!;
    return batcher.add(
      TranslationBatchKey(
        roomId: request.roomId,
        providerId: provider.id,
        protocol: provider.protocol,
        model: provider.model,
        reasoningEffort: provider.reasoningEffort,
        sourceLanguage: request.sourceLanguage,
        targetLanguage: request.targetLanguage,
        promptRevision: promptRevision,
        runtimeRevision: request.revision,
      ),
      TranslationBatchTask(
        source: request.source,
        isValid: request.isValid,
        translationNote: request.translationNote,
      ),
    );
  }

  Future<_ProviderTranslation?> _requestTranslation(
    _TranslationRequest request, {
    required bool Function() mayGenerate,
    required bool readCaches,
    bool skipGeneration = false,
    VoidCallback? onGeneration,
  }) async {
    Object? lastError;
    StackTrace? lastStack;
    final providers = _providers;
    final attempted = <String>{};
    var beganGeneration = false;
    while (request.isValid()) {
      final provider = providers.where((candidate) {
        if (attempted.contains(candidate.id) ||
            !_canUseProvider(candidate, request.purpose)) {
          return false;
        }
        return candidate.isCache
            ? readCaches
            : !skipGeneration && mayGenerate();
      }).firstOrNull;
      if (provider == null) break;
      attempted.add(provider.id);
      if (!provider.isCache && !beganGeneration) {
        beganGeneration = true;
        onGeneration?.call();
      }
      if (!request.isValid()) throw TranslationBatchExpired();
      try {
        final result = await _providerHandlers[provider.id]!.request(request);
        if (!request.isValid()) throw TranslationBatchExpired();
        if (result != null) return (provider: provider, text: result);
      } catch (error, stackTrace) {
        if (!request.isValid()) throw TranslationBatchExpired();
        if (provider.isCache) {
          Logs().w('[Translation] Cache lookup failed: ${error.runtimeType}');
          continue;
        }
        if (error is! TranslationProviderUnavailable &&
            !isTranslationProviderRequestFailure(error)) {
          rethrow;
        }
        if (lastError == null || error is! TranslationProviderUnavailable) {
          lastError = error;
          lastStack = stackTrace;
        }
      }
    }
    if (!request.isValid()) throw TranslationBatchExpired();
    if (skipGeneration || !mayGenerate()) return null;
    if (lastError != null) Error.throwWithStackTrace(lastError, lastStack!);
    Logs().w(
      '[Translation] No enabled model provider for ${request.purpose.name} translation',
    );
    throw StateError('Translation provider unavailable');
  }

  void _translationCompleted(
    _TranslationRequest request,
    String translation, {
    required String? providerId,
    bool fromCache = false,
  }) {
    if (!request.isValid()) return;
    final event = (
      request: request,
      translation: translation,
      providerId: providerId,
      fromCache: fromCache,
    );
    for (final handler in _providerHandlers.values) {
      final callback = handler.onCompleted;
      if (callback == null) continue;
      unawaited(
        Future<void>.microtask(() async {
          if (!request.isValid()) return;
          await callback(event);
        }).catchError((Object error) {
          if (request.isValid()) {
            Logs().w(
              '[Translation] Completion callback failed: ${error.runtimeType}',
            );
          }
        }),
      );
    }
  }

  Future<void> _cacheTranslationCompleted(
    TranslationProviderConfig provider,
    _TranslationCompleted event,
  ) async {
    final request = event.request;
    final config = provider.cacheConfig!;
    if (!provider.supportsPurpose(request.purpose) ||
        provider.id == event.providerId ||
        config.readOnly ||
        !request.isValid()) {
      return;
    }
    final roaming = await _getRoaming(provider);
    if (roaming == null || !request.isValid()) return;
    if (event.fromCache) {
      await roaming.uploadIfAbsent(
        source: request.source,
        targetLanguage: request.targetLanguage,
        translation: event.translation,
        ttlSeconds: () => config.ttlSeconds,
        isValid: request.isValid,
      );
      return;
    }
    await roaming.upload(
      source: request.source,
      targetLanguage: request.targetLanguage,
      translation: event.translation,
      isValid: request.isValid,
    );
  }

  TranslationBatcher _createBatcher(TranslationProviderPurpose purpose) =>
      TranslationBatcher(
        sender: (key, messages, isStillValid) =>
            _sendBatch(purpose, key, messages, isStillValid),
        settings: (key) =>
            _findProvider(key.providerId)?.batchSettings ??
            TranslationBatchSettings.defaults,
        maxRetries: (key) =>
            _findProvider(key.providerId)?.maxRetries ??
            TranslationProviderConfig.defaultMaxRetries,
      );

  Future<Map<String, String>> _sendBatch(
    TranslationProviderPurpose purpose,
    TranslationBatchKey key,
    Map<String, TranslationRequestMessage> messages,
    bool Function() isStillValid,
  ) async {
    _ensureBatchValid(key, isStillValid);
    final provider = _findProvider(key.providerId);
    if (provider == null ||
        provider.isCache ||
        !_canUseProvider(provider, purpose)) {
      throw TranslationBatchExpired();
    }
    final String? apiKey;
    try {
      apiKey = await _readProviderApiKey(
        provider.id,
        isStillValid: isStillValid,
      );
    } catch (_) {
      _ensureBatchValid(key, isStillValid);
      throw TranslationProviderUnavailable();
    }
    _ensureBatchValid(key, isStillValid);
    if (apiKey == null || apiKey.trim().isEmpty) {
      Logs().w('[Translation] Provider API key missing');
      throw TranslationProviderUnavailable();
    }
    return _apiClient!.translate(
      provider: provider,
      apiKey: apiKey.trim(),
      messages: messages,
      sourceLanguage: key.sourceLanguage,
      targetLanguage: key.targetLanguage,
    );
  }

  void _removeState(String id) {
    // Each observation is also a generation token. A replacement for the same
    // event ID must never accept late work belonging to the old observation.
    final key = _observed.remove(id);
    if (key == null) return;
    final state = _states.remove(id);
    _cacheReads.remove(id);
    _reading.remove(id);
    _scheduledRestores.remove(id);
    _roamingSaveRequests.remove(id);
    final owners = _prefetchOwners.remove(id);
    if (owners != null) {
      for (final owner in owners) {
        owner._owned.remove(id);
      }
    }
    for (final eventId in {key.eventId, ?key.originalEventId}) {
      final event = (key.roomId, eventId);
      final ids = _byEvent[event]!;
      ids.remove(id);
      if (ids.isEmpty) _byEvent.remove(event);
    }
    final source = (key.source, key.targetLanguage);
    final sources = _bySource[source]!;
    sources.remove(id);
    if (sources.isEmpty) _bySource.remove(source);
    final content = _contentKey(key);
    final aliases = _byContent[content]!;
    aliases.remove(id);
    if (identical(_roamingResults[content]?.owner, key)) {
      _roamingResults.remove(content);
    }
    if (aliases.isEmpty) _byContent.remove(content);
    if (aliases.isEmpty || identical(_inFlight[content]?.owner, key)) {
      _inFlight.remove(content);
      _requestOrders.remove(content);
      _manualRequests.remove(content);
      _waiting.remove(content)?.clear();
      for (final alias in aliases.toList()) {
        final other = _states[alias];
        if (other == null || other.value.status != TranslationStatus.loading) {
          continue;
        }
        final previous = other.value.translation;
        other.value = previous == null
            ? TranslationResultState.idle
            : TranslationResultState.translated(previous);
        _scheduledRestores.remove(alias);
      }
    }
    state?.value = TranslationResultState.idle;
  }

  Future<void> invalidateEventIfExists(String roomId, String eventId) =>
      _invalidateChain(roomId, eventId);

  Future<void> _invalidateChain(
    String roomId,
    String targetId, {
    Room? room,
    String? editId,
  }) async {
    final blocked = <String>{};
    void block(Iterable<String> ids) {
      final added = ids.where(blocked.add).toSet();
      if (added.isEmpty) return;
      for (final id in added) {
        final key = (roomId, id);
        _blockedEvents[key] = (_blockedEvents[key] ?? 0) + 1;
      }
      final affected = <String>{
        for (final id in added) ...?_byEvent[(roomId, id)],
      };
      for (final id in affected) {
        _removeState(id);
      }
    }

    var root = targetId;
    if (room != null && editId == null) {
      final lookup = jsonEncode([room.client.userID, roomId, targetId]);
      root = _originalEventIds[lookup] ?? targetId;
    }
    for (final id in _byEvent[(roomId, targetId)] ?? const <String>{}) {
      final key = _observed[id]!;
      if (key.eventId != targetId || key.originalEventId == null) continue;
      root = key.originalEventId!;
      break;
    }
    block({
      targetId,
      root,
      ?editId,
      ...?_knownEditChains['$roomId\u0000$root'],
    });
    try {
      notifyListeners();
      await cache.invalidateEventIfExists(roomId, targetId);
      if (room != null && editId == null && root == targetId) {
        try {
          final target = await room.client.database.getEventById(
            EventId(targetId),
            room,
          );
          if (target?.relationshipType == RelationshipTypes.edit) {
            root = target!.relationshipEventId ?? targetId;
            block({root, ...?_knownEditChains['$roomId\u0000$root']});
          }
        } catch (_) {
          // Persisted references still invalidate the direct target.
        }
      }
      if (room != null) {
        final chainKey = '$roomId\u0000$root';
        final edits = _knownEditChains.putIfAbsent(chainKey, () => {});
        edits.addAll(await _locallyKnownEditIds(room, root));
        if (editId != null) edits.add(editId);
        block(edits);
        if (editId == null) edits.remove(targetId);
      }
      for (final id in blocked) {
        if (id != targetId) await cache.invalidateEventIfExists(roomId, id);
      }
    } finally {
      for (final id in blocked) {
        final key = (roomId, id);
        final count = _blockedEvents[key]! - 1;
        if (count == 0) {
          _blockedEvents.remove(key);
          continue;
        }
        _blockedEvents[key] = count;
      }
      if (!_disposed) {
        for (final prefetch in _prefetches) {
          prefetch._refresh(roomId: roomId);
        }
        notifyListeners();
      }
    }
  }

  Future<void> invalidateRoomUnlessLocallyReferenced(
    String roomId, {
    Client? excludingClient,
    bool invalidateRuntime = true,
  }) async {
    if (invalidateRuntime) {
      if (excludingClient != null) {
        for (final prefetch in _prefetches) {
          prefetch._detachClient(excludingClient, roomId: roomId);
        }
      }
      _clearRoomStates(roomId);
      _bumpRevision(clearPending: true, clearStates: false);
    }
    final referenced = _clients.any((client) {
      if (identical(client, excludingClient)) return false;
      if (!client.isLogged()) return false;
      final room = client.getRoomById(RoomId(roomId));
      return room != null && room.membership == Membership.join;
    });
    if (referenced) return;
    await cache.invalidateRoomIfExists(roomId);
  }

  void _clearRoomStates(String roomId) {
    final keys = _observed.entries
        .where((entry) => entry.value.roomId == roomId)
        .map((entry) => entry.key)
        .toSet();
    for (final key in keys) {
      _removeState(key);
    }
    _knownEditChains.removeWhere((key, _) => key.startsWith('$roomId\u0000'));
    _originalEventIds.removeWhere(
      (key, _) => (jsonDecode(key) as List)[1] == roomId,
    );
    _localHistories.removeWhere(
      (key, _) => (jsonDecode(key) as List)[1] == roomId,
    );
  }

  Future<TranslationLocalSource> _localSource(
    String userId,
    String roomId,
    String eventId, {
    bool strict = false,
  }) async {
    for (final client in _clients) {
      if (!client.isLogged() ||
          (userId.isNotEmpty && client.userID != userId)) {
        continue;
      }
      final room = client.getRoomById(RoomId(roomId));
      if (room == null || room.membership != Membership.join) continue;
      try {
        final event = await client.database.getEventById(
          EventId(eventId),
          room,
        );
        if (event == null) continue;
        if (event.redacted) return TranslationLocalSource.obsolete;
        if ((event.type != EventTypes.Message &&
                event.type != EventTypes.Sticker) ||
            (!_isMediaEvent(_replacementEvent(event)) &&
                event.body.trim().isEmpty)) {
          continue;
        }
        final rootId = event.relationshipType == RelationshipTypes.edit
            ? event.relationshipEventId
            : event.eventId;
        if (rootId == null) continue;
        final history = await _localHistory(room);
        final edits =
            history
                .where(
                  (item) =>
                      item.relationshipType == RelationshipTypes.edit &&
                      item.relationshipEventId == rootId &&
                      !item.redacted &&
                      item.senderId == event.senderId,
                )
                .toList()
              ..sort((a, b) => a.originServerTs.compareTo(b.originServerTs));
        if (event.relationshipType == RelationshipTypes.edit) {
          final original = await client.database.getEventById(rootId, room);
          if (original == null) continue;
          if (original.type != EventTypes.Message &&
              original.type != EventTypes.Sticker &&
              !original.redacted) {
            continue;
          }
          if (original.redacted ||
              (edits.isNotEmpty && edits.last.eventId != event.eventId)) {
            return TranslationLocalSource.obsolete;
          }
          return _localSourceForEvent(
            event,
            originalEventId: rootId,
            userId: client.userID,
            messageTimestamp: original.originServerTs,
          );
        }
        return _localSourceForEvent(
          edits.isEmpty ? event : edits.last,
          originalEventId: rootId,
          userId: client.userID,
          messageTimestamp: event.originServerTs,
        );
      } catch (_) {
        if (strict) rethrow;
        continue;
      }
    }
    return TranslationLocalSource.unavailable;
  }

  Future<TranslationCacheCleanupResult> cleanInvalidCache() async {
    _localHistories.clear();
    _bumpRevision(clearPending: true, clearStates: true);
    final result = await cache.cleanInvalid(_localSource);
    if (result.deleted > 0) {
      _bumpRevision(clearPending: true, clearStates: true);
    }
    return result;
  }

  Future<void> clearCache() async {
    _bumpRevision(clearPending: true, clearStates: true);
    await cache.clearTranslations();
  }

  void _recheckExternalCache() {
    if (!_enabled) return;
    unawaited(cache.refreshSafetyState().catchError((_) {}));
    _bumpRevision(clearPending: true, clearStates: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_mobile && state == AppLifecycleState.resumed) {
      _recheckExternalCache();
    }
  }

  Future<void> _handleTimelineEvent(Event event) async {
    _localHistories.remove(
      jsonEncode([event.room.client.userID, event.room.id]),
    );
    if (event.type != EventTypes.Redaction &&
        event.relationshipType != RelationshipTypes.edit) {
      return;
    }
    // Another tab can have a request in flight before the first database is
    // created. Invalidate its runtime even when this context has no store.
    cache.backend.signalInvalidation();
    final target = event.type == EventTypes.Redaction
        ? event.redacts
        : event.relationshipEventId ?? event.eventId;
    if (target == null) return;
    final roomId = event.room.id;
    final hasMemory =
        _byEvent.containsKey((roomId, target)) ||
        _byEvent.containsKey((roomId, event.eventId)) ||
        (_enabled && _prefetches.any((item) => item._room?.id == roomId));
    if (!hasMemory) {
      try {
        if (!await cache.backend.exists()) return;
      } catch (_) {
        /* Queue safety cleanup below. */
      }
    }
    if (_disposed) return;
    await _invalidateChain(
      roomId,
      target,
      room: event.room,
      editId: event.type == EventTypes.Redaction ? null : event.eventId,
    );
  }

  TranslationLocalSource _localSourceForEvent(
    Event event, {
    String? originalEventId,
    String? userId,
    DateTime? messageTimestamp,
  }) {
    final source = sourceForEvent(event);
    if (source.trim().isEmpty) {
      return TranslationLocalSource.obsolete;
    }
    return TranslationLocalSource.valid(
      source,
      originalEventId: originalEventId,
      userId: userId,
      messageTimestamp: messageTimestamp,
    );
  }

  String? _originalId(Event event) =>
      event.relationshipType == RelationshipTypes.edit
      ? event.relationshipEventId
      : _originalEventIds[jsonEncode([
          event.room.client.userID,
          event.room.id,
          event.eventId,
        ])];

  TranslationCacheKey _cacheKey(Event event, String source, {String? model}) =>
      TranslationCacheKey(
        userId: event.room.client.userID ?? '',
        originalEventId: _originalId(event),
        roomId: event.room.id,
        eventId: event.eventId,
        source: source,
        sourceLanguage: _sourceLanguageForRoom(event.room),
        targetLanguage: _effectiveTargetLanguage,
        messageType: event.messageType,
        model: model,
      );

  String _stateKey(Event event) => jsonEncode([
    event.room.client.userID,
    event.room.id,
    event.eventId,
    _originalId(event),
    sourceForEvent(event),
    event.messageType,
    _sourceLanguageForRoom(event.room),
    _effectiveTargetLanguage,
  ]);

  String get _effectiveTargetLanguage =>
      _targetLanguage == systemTranslationLanguageCode
      ? _systemTargetLanguage
      : _targetLanguage;

  String _sourceLanguageForRoom(Room room) {
    final language = roomLanguage(room);
    return _preferRoomLanguageForSource && language != null
        ? language
        : _sourceLanguage;
  }

  String _inputTargetLanguageForRoom(Room room) {
    final language = roomLanguage(room);
    return _preferRoomLanguageForInputTarget && language != null
        ? language
        : _inputTargetLanguage;
  }

  TranslationProviderConfig? _findProvider(String id) =>
      _providers.where((provider) => provider.id == id).firstOrNull;

  bool _canUseProvider(
    TranslationProviderConfig provider,
    TranslationProviderPurpose purpose,
  ) =>
      _providerHandlers.containsKey(provider.id) &&
      provider.supportsPurpose(purpose);

  void _beginProviderMutation() {
    if (_disposed) throw StateError('Translation runtime has been disposed');
    if (_providerMutationInProgress) {
      throw StateError('Another translation provider update is in progress');
    }
    _providerMutationInProgress = true;
    _resetRoaming();
    _bumpRevision(clearPending: true, clearStates: false);
  }

  void _endProviderMutation() {
    _providerMutationInProgress = false;
    if (_disposed) return;
    _bumpRevision(clearPending: true, clearStates: false);
  }

  void _ensureBatchValid(
    TranslationBatchKey key,
    bool Function() isStillValid,
  ) {
    if (_disposed ||
        !_enabled ||
        _providerMutationInProgress ||
        key.runtimeRevision != _revision ||
        !isStillValid()) {
      throw TranslationBatchExpired();
    }
  }

  Future<List<Event>> _localHistory(Room room) => _localHistories.putIfAbsent(
    jsonEncode([room.client.userID, room.id]),
    () async {
      final result = <Event>[];
      final seen = <String>{};
      const pageSize = 200;
      var start = 0;
      while (true) {
        final events = await room.client.database.getEventList(
          room,
          start: start,
          limit: pageSize,
        );
        result.addAll(events.where((event) => seen.add(event.eventId)));
        if (events.length < pageSize) return result;
        // SDK sending events are prepended only to page zero and must not
        // advance the stored timeline offset.
        start += pageSize;
      }
    },
  );

  Future<Set<String>> _locallyKnownEditIds(Room room, String originalId) async {
    try {
      return {
        for (final event in await _localHistory(room))
          if (event.relationshipType == RelationshipTypes.edit &&
              event.relationshipEventId == originalId)
            event.eventId,
      };
    } catch (_) {
      // Translation safety must never break ordinary timeline processing.
      return {};
    }
  }

  void _clearAllStates() {
    _clearWaiting();
    for (final notifier in _states.values) {
      notifier.value = TranslationResultState.idle;
    }
    _states.clear();
    _observed.clear();
    _bySource.clear();
    _byEvent.clear();
    _byContent.clear();
    _prefetchOwners.clear();
    for (final prefetch in _prefetches) {
      prefetch._owned.clear();
    }
    _cacheReads.clear();
  }

  void _clearWaiting() {
    _scheduledRestores.clear();
    for (final waiting in _waiting.values) {
      waiting.clear();
    }
    _waiting.clear();
  }

  void _bumpRevision({required bool clearPending, required bool clearStates}) {
    _revision++;
    _clearWaiting();
    _roamingResults.clear();
    _roamingSaveRequests.clear();
    _reading.clear();
    _cacheReads.clear();
    if (clearPending) {
      _batcher?.cancelPending();
      _inputBatcher?.cancelPending();
      _inFlight.clear();
      _requestOrders.clear();
      _manualRequests.clear();
      for (final notifier in _states.values) {
        if (notifier.value.status == TranslationStatus.loading) {
          final previous = notifier.value.translation;
          notifier.value = previous == null
              ? TranslationResultState.idle
              : TranslationResultState.translated(previous);
        }
      }
    }
    if (clearStates) _clearAllStates();
    for (final prefetch in _prefetches) {
      prefetch._refresh();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _revision++;
    for (final prefetch in _prefetches.toList()) {
      prefetch.dispose();
    }
    _scheduledRestores.clear();
    for (final waiting in _waiting.values) {
      waiting.dispose();
    }
    _waiting.clear();
    _resetRoaming();
    for (final session in _roamingUploads.toList()) {
      session.cancel();
    }
    _roamingUploads.clear();
    _providerHandlers.clear();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_cacheSubscription?.cancel());
    _batcher?.dispose();
    _inputBatcher?.dispose();
    for (final subscriptions in _clientSubscriptions.values) {
      for (final subscription in subscriptions) {
        unawaited(subscription.cancel());
      }
    }
    for (final notifier in _states.values) {
      notifier.dispose();
    }
    _states.clear();
    _observed.clear();
    _prefetchOwners.clear();
    _byContent.clear();
    _bySource.clear();
    _byEvent.clear();
    _reading.clear();
    _cacheReads.clear();
    _roamingResults.clear();
    _roamingSaveRequests.clear();
    _originalEventIds.clear();
    _localHistories.clear();
    _knownEditChains.clear();
    unawaited(_cache?.dispose());
    super.dispose();
  }

  static final ValueNotifier<TranslationResultState> _disabledState =
      ValueNotifier(TranslationResultState.idle);
  static final ValueNotifier<bool> _notWaiting = ValueNotifier(false);
}

class _TranslationWaiting extends ChangeNotifier
    implements ValueListenable<bool> {
  final Set<Object> _tokens = {};
  bool _notificationScheduled = false;
  bool _lastNotifiedValue = false;
  bool _disposed = false;

  @override
  bool get value => _tokens.isNotEmpty;

  Object begin() {
    final token = Object();
    if (_disposed) return token;
    _tokens.add(token);
    _notifyLater();
    return token;
  }

  void end(Object token) {
    if (!_tokens.remove(token)) return;
    _notifyLater();
  }

  void clear() {
    if (_tokens.isEmpty) return;
    _tokens.clear();
    _notifyLater();
  }

  void _notifyLater() {
    if (_disposed || _notificationScheduled) return;
    _notificationScheduled = true;
    // Builds can read queued work immediately without notifying their parents.
    scheduleMicrotask(() {
      _notificationScheduled = false;
      if (_disposed || value == _lastNotifiedValue) return;
      _lastNotifiedValue = value;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _tokens.clear();
    super.dispose();
  }
}

extension<T> on List<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
