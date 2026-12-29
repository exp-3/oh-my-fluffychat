// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'translation_roaming_models.dart';

const translationMatchesSourceMarker = '=';

enum TranslationProtocol { chatCompletions, responses, anthropicMessages }

enum TranslationProviderApiType {
  chatCompletions,
  responses,
  anthropicMessages,
  redisCache,
  upstashCache;

  TranslationProtocol? get protocol => switch (this) {
    chatCompletions => TranslationProtocol.chatCompletions,
    responses => TranslationProtocol.responses,
    anthropicMessages => TranslationProtocol.anthropicMessages,
    redisCache || upstashCache => null,
  };

  TranslationRoamingType? get cacheType => switch (this) {
    redisCache => TranslationRoamingType.redis,
    upstashCache => TranslationRoamingType.upstash,
    chatCompletions || responses || anthropicMessages => null,
  };

  Set<TranslationProviderPurpose> get supportedPurposes => switch (this) {
    redisCache || upstashCache => const {TranslationProviderPurpose.message},
    chatCompletions || responses || anthropicMessages => const {
      TranslationProviderPurpose.message,
      TranslationProviderPurpose.input,
    },
  };
}

enum TranslationProviderPurpose { all, message, input }

enum TranslationReasoningEffort { unspecified, max, xhigh, high, medium, low }

enum TranslationScope { none, allRooms, unencryptedRooms }

enum InputTranslationMode { disabled, manual, automatic, manualAndAutomatic }

enum InputTranslationScope { automaticRooms, allRooms }

enum InputTranslationTrigger { button, longPress, doubleTap }

enum InputTranslationSendMode {
  shortOriginalLongTranslated,
  shortTranslatedLongOriginal,
}

enum TranslationDisplayMode { translatedOnly, bilingual }

enum TranslationBilingualColor { body, accent, secondary, tertiary, muted }

enum TranslationBilingualStyle {
  divider,
  background,
  glow,
  plain,
  duotone,
  outside,
  flip,
}

class TranslationRequestMessage {
  final String text;
  final String? translationNote;

  const TranslationRequestMessage({required this.text, this.translationNote});
}

class TranslationProviderConfig {
  static const defaultMaxRetries = 2;
  static const maxAllowedRetries = 3;
  static const defaultStreamResponses = true;
  static const defaultResponseTimeoutSeconds = 60;
  static const minResponseTimeoutSeconds = 1;
  static const maxResponseTimeoutSeconds = 600;

  final String id;
  final String name;
  final Uri? _endpoint;
  final bool useFullEndpoint;
  final TranslationProtocol? _protocol;
  final String model;
  final TranslationReasoningEffort reasoningEffort;
  final TranslationBatchSettings batchSettings;
  final int maxRetries;
  final int? priority;
  final TranslationProviderPurpose purpose;
  final bool enabled;
  final bool streamResponses;
  final int responseTimeoutSeconds;
  final TranslationRoamingConfig? _cacheConfig;

  const TranslationProviderConfig({
    required this.id,
    required this.name,
    required Uri endpoint,
    this.useFullEndpoint = true,
    required TranslationProtocol protocol,
    required this.model,
    this.reasoningEffort = TranslationReasoningEffort.unspecified,
    this.batchSettings = TranslationBatchSettings.defaults,
    this.maxRetries = defaultMaxRetries,
    int? priority,
    this.purpose = TranslationProviderPurpose.all,
    this.enabled = true,
    this.streamResponses = defaultStreamResponses,
    this.responseTimeoutSeconds = defaultResponseTimeoutSeconds,
  }) : priority = enabled ? (priority ?? 0) : null,
       _endpoint = endpoint,
       _protocol = protocol,
       _cacheConfig = null;

  const TranslationProviderConfig.cache({
    required this.id,
    required this.name,
    required TranslationRoamingConfig cacheConfig,
    int? priority,
    this.enabled = true,
  }) : priority = enabled ? (priority ?? 0) : null,
       _cacheConfig = cacheConfig,
       _endpoint = null,
       _protocol = null,
       useFullEndpoint = false,
       model = '',
       reasoningEffort = TranslationReasoningEffort.unspecified,
       batchSettings = TranslationBatchSettings.defaults,
       maxRetries = 0,
       purpose = TranslationProviderPurpose.message,
       streamResponses = false,
       responseTimeoutSeconds = defaultResponseTimeoutSeconds;

  bool get isCache => _cacheConfig != null;
  TranslationRoamingConfig? get cacheConfig =>
      _cacheConfig?.copyWith(enabled: enabled);
  Uri get endpoint => _endpoint!;
  TranslationProtocol get protocol => _protocol!;

  TranslationProviderApiType get apiType => switch (_cacheConfig?.type) {
    TranslationRoamingType.redis => TranslationProviderApiType.redisCache,
    TranslationRoamingType.upstash => TranslationProviderApiType.upstashCache,
    null => switch (protocol) {
      TranslationProtocol.chatCompletions =>
        TranslationProviderApiType.chatCompletions,
      TranslationProtocol.responses => TranslationProviderApiType.responses,
      TranslationProtocol.anthropicMessages =>
        TranslationProviderApiType.anthropicMessages,
    },
  };

  Set<TranslationProviderPurpose> get supportedPurposes =>
      apiType.supportedPurposes;

  bool supportsPurpose(TranslationProviderPurpose requested) =>
      supportedPurposes.contains(requested) &&
      (purpose == TranslationProviderPurpose.all || purpose == requested);

  Uri get requestEndpoint {
    if (useFullEndpoint) return endpoint;
    final pathSegments = endpoint.pathSegments.toList();
    while (pathSegments.isNotEmpty && pathSegments.last.isEmpty) {
      pathSegments.removeLast();
    }
    pathSegments.addAll(switch (protocol) {
      TranslationProtocol.chatCompletions => const ['chat', 'completions'],
      TranslationProtocol.responses => const ['responses'],
      TranslationProtocol.anthropicMessages => const ['messages'],
    });
    return endpoint.replace(pathSegments: pathSegments);
  }

  bool get isValid =>
      id.trim().isNotEmpty &&
      name.trim().isNotEmpty &&
      (priority ?? 0) >= 0 &&
      (_cacheConfig?.hasSafeEndpoint ?? _modelIsValid);

  bool get _modelIsValid =>
      model.trim().isNotEmpty &&
      endpoint.host.isNotEmpty &&
      !endpoint.hasQuery &&
      endpoint.userInfo.isEmpty &&
      !endpoint.hasFragment &&
      (endpoint.scheme == 'https' || endpoint.scheme == 'http') &&
      batchSettings.isValid &&
      maxRetries >= 0 &&
      maxRetries <= maxAllowedRetries &&
      responseTimeoutSeconds >= minResponseTimeoutSeconds &&
      responseTimeoutSeconds <= maxResponseTimeoutSeconds;

  TranslationProviderConfig withoutUnusedFields() {
    final cache = _cacheConfig;
    if (cache == null) return this;
    const defaults = TranslationRoamingConfig();
    final activeConfig = switch (cache.type) {
      TranslationRoamingType.redis => cache.copyWith(
        endpoint: defaults.endpoint,
      ),
      TranslationRoamingType.upstash => cache.copyWith(
        host: defaults.host,
        port: defaults.port,
        tls: defaults.tls,
        username: defaults.username,
        database: defaults.database,
      ),
    };
    return TranslationProviderConfig.cache(
      id: id,
      name: name,
      cacheConfig: activeConfig,
      priority: priority,
      enabled: enabled,
    );
  }

  TranslationProviderConfig copyWith({
    TranslationBatchSettings? batchSettings,
    int? maxRetries,
    int? priority,
    TranslationProviderPurpose? purpose,
    bool? enabled,
    bool? streamResponses,
    int? responseTimeoutSeconds,
  }) {
    final cache = _cacheConfig;
    if (cache != null) {
      return TranslationProviderConfig.cache(
        id: id,
        name: name,
        cacheConfig: cache,
        priority: priority ?? this.priority,
        enabled: enabled ?? this.enabled,
      );
    }
    return TranslationProviderConfig(
      id: id,
      name: name,
      endpoint: endpoint,
      useFullEndpoint: useFullEndpoint,
      protocol: protocol,
      model: model,
      reasoningEffort: reasoningEffort,
      batchSettings: batchSettings ?? this.batchSettings,
      maxRetries: maxRetries ?? this.maxRetries,
      priority: priority ?? this.priority,
      purpose: purpose ?? this.purpose,
      enabled: enabled ?? this.enabled,
      streamResponses: streamResponses ?? this.streamResponses,
      responseTimeoutSeconds:
          responseTimeoutSeconds ?? this.responseTimeoutSeconds,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'priority': priority,
    'enabled': enabled,
    if (_cacheConfig case final TranslationRoamingConfig cache) ...{
      'api_type': apiType.name,
      'cache_config': cache.toJson(includeInactiveConnection: false)
        ..remove('type')
        ..remove('enabled'),
    } else ...{
      'endpoint': endpoint.toString(),
      'use_full_endpoint': useFullEndpoint,
      'protocol': protocol.name,
      'model': model,
      'reasoning_effort': reasoningEffort.name,
      'batch_settings': batchSettings.toJson(),
      'max_retries': maxRetries,
      'purpose': purpose.name,
      'stream_responses': streamResponses,
      'response_timeout_seconds': responseTimeoutSeconds,
    },
  };

  factory TranslationProviderConfig.fromJson(Map<String, Object?> json) {
    final id = json['id']! as String;
    final name = json['name']! as String;
    final enabled = json['enabled'] != false;
    final priority = switch (json['priority']) {
      final int value when value >= 0 => value,
      _ => 0,
    };
    final apiType = TranslationProviderApiType.values
        .where((value) => value.name == json['api_type'])
        .firstOrNull;
    final cacheType = apiType?.cacheType;
    if (cacheType != null) {
      final config = json['cache_config']! as Map<String, Object?>;
      return TranslationProviderConfig.cache(
        id: id,
        name: name,
        cacheConfig: TranslationRoamingConfig.fromJson({
          ...config,
          'type': cacheType.name,
          'enabled': enabled,
        }),
        priority: priority,
        enabled: enabled,
      );
    }
    return TranslationProviderConfig(
      id: id,
      name: name,
      endpoint: Uri.parse(json['endpoint']! as String),
      // Configurations saved before base URL support always contained a full
      // request endpoint, so preserve that behavior during migration.
      useFullEndpoint: json['use_full_endpoint'] as bool? ?? true,
      protocol: TranslationProtocol.values.byName(json['protocol']! as String),
      model: json['model']! as String,
      reasoningEffort:
          TranslationReasoningEffort.values
              .where((value) => value.name == json['reasoning_effort'])
              .firstOrNull ??
          TranslationReasoningEffort.unspecified,
      batchSettings: switch (json['batch_settings']) {
        final Map<String, Object?> batch => TranslationBatchSettings.fromJson(
          batch,
        ),
        _ => TranslationBatchSettings.defaults,
      },
      maxRetries: _boundedInt(
        json['max_retries'],
        0,
        maxAllowedRetries,
        defaultMaxRetries,
      ),
      priority: priority,
      purpose:
          TranslationProviderPurpose.values
              .where((value) => value.name == json['purpose'])
              .firstOrNull ??
          TranslationProviderPurpose.all,
      enabled: enabled,
      streamResponses: switch (json['stream_responses']) {
        final bool value => value,
        _ => defaultStreamResponses,
      },
      responseTimeoutSeconds: _boundedInt(
        json['response_timeout_seconds'],
        minResponseTimeoutSeconds,
        maxResponseTimeoutSeconds,
        defaultResponseTimeoutSeconds,
      ),
    );
  }

  static TranslationProviderConfig? tryFromJson(Object? value) {
    if (value is! Map<String, Object?>) return null;
    try {
      final provider = TranslationProviderConfig.fromJson(value);
      return provider.isValid ? provider : null;
    } catch (_) {
      return null;
    }
  }

  static List<TranslationProviderConfig> decodeList(String? value) {
    if (value == null || value.isEmpty) return const [];
    try {
      final decoded = jsonDecode(value) as List<Object?>;
      return decoded.map(tryFromJson).nonNulls.toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  static String encodeList(Iterable<TranslationProviderConfig> providers) =>
      jsonEncode(providers.map((provider) => provider.toJson()).toList());
}

class TranslationBatchSettings {
  static const defaults = TranslationBatchSettings();
  static const minMergeWindowMs = 0;
  static const maxMergeWindowMs = 2000;
  static const minMessages = 1;
  static const maxMessagesPerBatch = 50;
  static const minCharacters = 100;
  static const maxCharactersPerBatch = 20000;

  final int mergeWindowMs;
  final int maxMessages;
  final int maxCharacters;

  const TranslationBatchSettings({
    this.mergeWindowMs = 1000,
    this.maxMessages = 5,
    this.maxCharacters = 3000,
  });

  bool get isValid =>
      mergeWindowMs >= minMergeWindowMs &&
      mergeWindowMs <= maxMergeWindowMs &&
      maxMessages >= minMessages &&
      maxMessages <= maxMessagesPerBatch &&
      maxCharacters >= minCharacters &&
      maxCharacters <= maxCharactersPerBatch;

  Map<String, Object?> toJson() => {
    'merge_ms': mergeWindowMs,
    'max_messages': maxMessages,
    'max_characters': maxCharacters,
  };

  factory TranslationBatchSettings.fromJson(Map<String, Object?> json) =>
      TranslationBatchSettings(
        mergeWindowMs: _boundedInt(
          json['merge_ms'],
          minMergeWindowMs,
          maxMergeWindowMs,
          defaults.mergeWindowMs,
        ),
        maxMessages: _boundedInt(
          json['max_messages'],
          minMessages,
          maxMessagesPerBatch,
          defaults.maxMessages,
        ),
        maxCharacters: _boundedInt(
          json['max_characters'],
          minCharacters,
          maxCharactersPerBatch,
          defaults.maxCharacters,
        ),
      );

  @override
  bool operator ==(Object other) =>
      other is TranslationBatchSettings &&
      mergeWindowMs == other.mergeWindowMs &&
      maxMessages == other.maxMessages &&
      maxCharacters == other.maxCharacters;

  @override
  int get hashCode => Object.hash(mergeWindowMs, maxMessages, maxCharacters);
}

int _boundedInt(Object? value, int minimum, int maximum, int fallback) =>
    value is int && value >= minimum && value <= maximum ? value : fallback;

enum TranslationStatus { idle, loading, translated, failed }

class TranslationResultState {
  final TranslationStatus status;
  final String? translation;
  final Object? error;

  const TranslationResultState._(this.status, this.translation, this.error);

  static const idle = TranslationResultState._(
    TranslationStatus.idle,
    null,
    null,
  );
  static const loading = TranslationResultState._(
    TranslationStatus.loading,
    null,
    null,
  );
  const TranslationResultState.refreshing(String previous)
    : this._(TranslationStatus.loading, previous, null);
  const TranslationResultState.translated(String value)
    : this._(TranslationStatus.translated, value, null);
  const TranslationResultState.failed(Object error, {String? previous})
    : this._(TranslationStatus.failed, previous, error);
}

int unicodeCodePointLength(String value) => value.runes.length;
