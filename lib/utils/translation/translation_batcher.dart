// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:uuid/uuid.dart';

import 'translation_api_client.dart';
import 'translation_models.dart';

class TranslationBatchKey {
  final String roomId;
  final String providerId;
  final TranslationProtocol protocol;
  final String model;
  final TranslationReasoningEffort reasoningEffort;
  final String sourceLanguage;
  final String targetLanguage;
  final int promptRevision;
  final int runtimeRevision;

  const TranslationBatchKey({
    required this.roomId,
    required this.providerId,
    required this.protocol,
    required this.model,
    this.reasoningEffort = TranslationReasoningEffort.unspecified,
    required this.sourceLanguage,
    required this.targetLanguage,
    required this.promptRevision,
    required this.runtimeRevision,
  });

  @override
  bool operator ==(Object other) =>
      other is TranslationBatchKey &&
      roomId == other.roomId &&
      providerId == other.providerId &&
      protocol == other.protocol &&
      model == other.model &&
      reasoningEffort == other.reasoningEffort &&
      sourceLanguage == other.sourceLanguage &&
      targetLanguage == other.targetLanguage &&
      promptRevision == other.promptRevision &&
      runtimeRevision == other.runtimeRevision;

  @override
  int get hashCode => Object.hash(
    roomId,
    providerId,
    protocol,
    model,
    reasoningEffort,
    sourceLanguage,
    targetLanguage,
    promptRevision,
    runtimeRevision,
  );
}

class TranslationBatchTask {
  final String requestId;
  final String source;
  final String? translationNote;
  final bool Function() isValid;
  final Completer<String> completer = Completer<String>();

  TranslationBatchTask({
    required this.source,
    required this.isValid,
    this.translationNote,
    String? requestId,
  }) : requestId = requestId ?? const Uuid().v4();
}

typedef TranslationBatchSender =
    Future<Map<String, String>> Function(
      TranslationBatchKey key,
      Map<String, TranslationRequestMessage> messages,
      bool Function() isStillValid,
    );

/// Raised before transport if a member expired while loading credentials.
class TranslationBatchExpired extends StateError {
  TranslationBatchExpired() : super('Translation runtime changed');
}

class TranslationProviderUnavailable extends StateError {
  TranslationProviderUnavailable()
    : super('Translation provider has no usable API key');
}

bool isTranslationProviderRequestFailure(Object error) =>
    error is TranslationProtocolException ||
    error is FormatException ||
    error is TranslationHttpException ||
    error is TimeoutException;

class TranslationBatcher {
  final TranslationBatchSender sender;
  final TranslationBatchSettings Function(TranslationBatchKey) settings;
  final int Function(TranslationBatchKey) maxRetries;
  final Map<TranslationBatchKey, List<TranslationBatchTask>> _pending = {};
  final Map<TranslationBatchKey, Timer> _timers = {};
  bool _disposed = false;

  TranslationBatcher({
    required this.sender,
    required this.settings,
    this.maxRetries = _defaultMaxRetries,
  });

  static int _defaultMaxRetries(TranslationBatchKey _) =>
      TranslationProviderConfig.defaultMaxRetries;

  Future<String> add(TranslationBatchKey key, TranslationBatchTask task) {
    if (_disposed) {
      return Future.error(StateError('Translation batcher is disposed'));
    }
    _pending.putIfAbsent(key, () => []).add(task);
    _schedule(key);
    return task.completer.future;
  }

  void cancelPending() {
    final reason = TranslationBatchExpired();
    for (final task in _pending.values.expand((tasks) => tasks)) {
      if (!task.completer.isCompleted) task.completer.completeError(reason);
    }
    _pending.clear();
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
  }

  void dispose() {
    _disposed = true;
    cancelPending();
  }

  void _schedule(TranslationBatchKey key) {
    if (_timers.containsKey(key)) return;
    final delay = settings(key).mergeWindowMs;
    if (delay == 0) {
      scheduleMicrotask(() => _flush(key));
      return;
    }
    _timers[key] = Timer(Duration(milliseconds: delay), () => _flush(key));
  }

  Future<void> _flush(TranslationBatchKey key) async {
    _timers.remove(key)?.cancel();
    final tasks = _pending.remove(key);
    if (tasks == null || tasks.isEmpty) return;
    final valid = _removeExpired(tasks);
    if (valid.isEmpty) return;
    final batches = _partition(valid, settings(key));
    final retries = maxRetries(key);
    for (final batch in batches) {
      await _sendWithRetries(key, batch, retries);
    }
  }

  List<List<TranslationBatchTask>> _partition(
    List<TranslationBatchTask> tasks,
    TranslationBatchSettings limits,
  ) {
    final result = <List<TranslationBatchTask>>[];
    var current = <TranslationBatchTask>[];
    var characters = 0;
    for (final task in tasks) {
      final length = unicodeCodePointLength(task.source);
      if (current.isNotEmpty &&
          (current.length >= limits.maxMessages ||
              characters + length > limits.maxCharacters)) {
        result.add(current);
        current = [];
        characters = 0;
      }
      current.add(task);
      characters += length;
      if (length > limits.maxCharacters) {
        result.add(current);
        current = [];
        characters = 0;
      }
    }
    if (current.isNotEmpty) result.add(current);
    return result;
  }

  Future<void> _sendWithRetries(
    TranslationBatchKey key,
    List<TranslationBatchTask> tasks,
    int retries,
  ) async {
    var remaining = _removeExpired(tasks);
    while (remaining.isNotEmpty) {
      final messages = {
        for (final task in remaining)
          task.requestId: TranslationRequestMessage(
            text: task.source,
            translationNote: task.translationNote,
          ),
      };
      if (messages.length != remaining.length) {
        _completeError(
          remaining,
          StateError('Duplicate translation request ID'),
        );
        return;
      }
      try {
        final result = await sender(
          key,
          messages,
          () => remaining.every((task) => task.isValid()),
        );
        if (result.length != messages.length ||
            !result.keys.toSet().containsAll(messages.keys)) {
          throw const TranslationProtocolException(
            'Translation IDs are incomplete or contain extra items',
          );
        }
        if (result.values.any((value) => value.trim().isEmpty)) {
          throw const TranslationProtocolException('Empty translation text');
        }
        for (final task in _removeExpired(remaining)) {
          task.completer.complete(result[task.requestId]!);
        }
        return;
      } catch (error, stackTrace) {
        final count = remaining.length;
        remaining = _removeExpired(remaining);
        if (error is TranslationBatchExpired && remaining.length < count) {
          continue;
        }
        if (isTranslationProviderRequestFailure(error) && retries > 0) {
          retries--;
          continue;
        }
        _completeError(remaining, error, stackTrace);
        return;
      }
    }
  }

  static List<TranslationBatchTask> _removeExpired(
    List<TranslationBatchTask> tasks,
  ) {
    final valid = <TranslationBatchTask>[];
    for (final task in tasks) {
      if (task.completer.isCompleted) continue;
      if (task.isValid()) {
        valid.add(task);
        continue;
      }
      task.completer.completeError(TranslationBatchExpired());
    }
    return valid;
  }

  static void _completeError(
    List<TranslationBatchTask> tasks,
    Object error, [
    StackTrace? stackTrace,
  ]) {
    for (final task in tasks) {
      task.completer.completeError(error, stackTrace);
    }
  }
}
