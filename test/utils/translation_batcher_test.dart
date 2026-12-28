// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:fluffychat/utils/translation/translation_api_client.dart';
import 'package:fluffychat/utils/translation/translation_batcher.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:flutter_test/flutter_test.dart';

const key = TranslationBatchKey(
  roomId: '!room:example.test',
  providerId: 'provider',
  protocol: TranslationProtocol.responses,
  model: 'model',
  sourceLanguage: 'auto',
  targetLanguage: 'en',
  promptRevision: 1,
  runtimeRevision: 1,
);

void main() {
  test('reasoning settings separate request batches', () async {
    TranslationBatchKey configuredKey({
      TranslationReasoningEffort reasoningEffort =
          TranslationReasoningEffort.high,
    }) => TranslationBatchKey(
      roomId: key.roomId,
      providerId: key.providerId,
      protocol: key.protocol,
      model: key.model,
      reasoningEffort: reasoningEffort,
      sourceLanguage: key.sourceLanguage,
      targetLanguage: key.targetLanguage,
      promptRevision: key.promptRevision,
      runtimeRevision: key.runtimeRevision,
    );
    final batches = <TranslationBatchKey, List<String>>{};
    final batcher = TranslationBatcher(
      settings: (_) => const TranslationBatchSettings(mergeWindowMs: 0),
      sender: (batchKey, messages, _) async {
        batches[batchKey] = messages.values
            .map((message) => message.text)
            .toList();
        return messages.map((id, message) => MapEntry(id, message.text));
      },
    );
    addTearDown(batcher.dispose);
    Future<String> add(TranslationBatchKey batchKey, String source) =>
        batcher.add(
          batchKey,
          TranslationBatchTask(source: source, isValid: () => true),
        );

    expect(
      await Future.wait([
        add(configuredKey(), 'first'),
        add(configuredKey(), 'second'),
        add(
          configuredKey(reasoningEffort: TranslationReasoningEffort.low),
          'low',
        ),
      ]),
      ['first', 'second', 'low'],
    );

    expect(batches, hasLength(2));
    expect(batches[configuredKey()], ['first', 'second']);
    expect(
      batches[configuredKey(reasoningEffort: TranslationReasoningEffort.low)],
      ['low'],
    );
  });

  test(
    'splits by message and Unicode character limits without truncation',
    () async {
      final batches = <Map<String, TranslationRequestMessage>>[];
      final batcher = TranslationBatcher(
        settings: (_) => const TranslationBatchSettings(
          mergeWindowMs: 0,
          maxMessages: 2,
          maxCharacters: 100,
        ),
        sender: (_, messages, isStillValid) async {
          expect(isStillValid(), isTrue);
          batches.add(messages);
          return messages.map((id, message) => MapEntry(id, message.text));
        },
      );
      final values = ['a' * 60, '😀' * 60, 'x' * 101];
      await Future.wait(
        values.map(
          (source) => batcher.add(
            key,
            TranslationBatchTask(source: source, isValid: () => true),
          ),
        ),
      );
      expect(batches.map((batch) => batch.length), [1, 1, 1]);
      expect(batches.last.values.single.text, values.last);
    },
  );

  test('a malformed batch exhausts retries without extra requests', () async {
    var attempts = 0;
    final batcher = TranslationBatcher(
      settings: (_) => const TranslationBatchSettings(mergeWindowMs: 0),
      maxRetries: (_) => 1,
      sender: (_, messages, isStillValid) async {
        expect(isStillValid(), isTrue);
        expect(messages, hasLength(2));
        attempts++;
        return {
          ...messages.map((id, message) => MapEntry(id, message.text)),
          'unexpected-id': 'unexpected',
        };
      },
    );
    addTearDown(batcher.dispose);

    await Future.wait([
      for (final text in ['one', 'two'])
        expectLater(
          batcher.add(
            key,
            TranslationBatchTask(source: text, isValid: () => true),
          ),
          throwsA(isA<TranslationProtocolException>()),
        ),
    ]);
    expect(attempts, 2);
  });

  test('duplicate task IDs fail before reaching a provider', () async {
    var attempts = 0;
    final batcher = TranslationBatcher(
      settings: (_) => const TranslationBatchSettings(mergeWindowMs: 0),
      sender: (_, messages, _) async {
        attempts++;
        return {messages.keys.single: 'ok'};
      },
    );
    addTearDown(batcher.dispose);
    await Future.wait([
      for (final text in ['one', 'two'])
        expectLater(
          batcher.add(
            key,
            TranslationBatchTask(
              source: text,
              requestId: 'same-id',
              isValid: () => true,
            ),
          ),
          throwsStateError,
        ),
    ]);
    expect(attempts, 0);
  });

  test('an expired peer does not reset the remaining retry budget', () async {
    var expires = false;
    final batchSizes = <int>[];
    final batcher = TranslationBatcher(
      settings: (_) => const TranslationBatchSettings(mergeWindowMs: 0),
      maxRetries: (_) => 1,
      sender: (_, messages, _) async {
        batchSizes.add(messages.length);
        expires = true;
        throw TimeoutException('response timed out');
      },
    );
    addTearDown(batcher.dispose);
    await Future.wait([
      expectLater(
        batcher.add(
          key,
          TranslationBatchTask(source: 'expired', isValid: () => !expires),
        ),
        throwsA(isA<TranslationBatchExpired>()),
      ),
      expectLater(
        batcher.add(
          key,
          TranslationBatchTask(source: 'peer', isValid: () => true),
        ),
        throwsA(isA<TimeoutException>()),
      ),
    ]);
    expect(batchSizes, [2, 1]);
  });

  test('an expired member before transport leaves its peers queued', () async {
    var valid = true;
    final sent = <String>[];
    final batcher = TranslationBatcher(
      settings: (_) => const TranslationBatchSettings(mergeWindowMs: 0),
      sender: (_, messages, isStillValid) async {
        valid = false;
        if (!isStillValid()) throw TranslationBatchExpired();
        sent.addAll(messages.values.map((message) => message.text));
        return {messages.keys.single: 'ok'};
      },
    );
    addTearDown(batcher.dispose);
    final expired = expectLater(
      batcher.add(
        key,
        TranslationBatchTask(source: 'deleted', isValid: () => valid),
      ),
      throwsStateError,
    );
    final peer = batcher.add(
      key,
      TranslationBatchTask(source: 'peer', isValid: () => true),
    );
    await expired;
    expect(await peer, 'ok');
    expect(sent, ['peer']);
  });

  test('sender validity callback rejects an expired response', () async {
    var valid = true;
    late bool Function() isStillValid;
    final senderEntered = Completer<void>();
    final releaseSender = Completer<void>();
    final batcher = TranslationBatcher(
      settings: (_) => const TranslationBatchSettings(mergeWindowMs: 0),
      sender: (_, messages, validity) async {
        isStillValid = validity;
        senderEntered.complete();
        await releaseSender.future;
        return {messages.keys.single: 'translated'};
      },
    );
    final result = batcher.add(
      key,
      TranslationBatchTask(source: 'one', isValid: () => valid),
    );
    final expectation = expectLater(result, throwsA(isA<StateError>()));

    await senderEntered.future;
    expect(isStillValid(), isTrue);
    valid = false;
    expect(isStillValid(), isFalse);
    releaseSender.complete();

    await expectation;
  });

  test(
    'a revised task still sends after pending tasks are cancelled',
    () async {
      final sentRevisions = <int>[];
      final batcher = TranslationBatcher(
        settings: (_) => const TranslationBatchSettings(mergeWindowMs: 0),
        sender: (batchKey, messages, isStillValid) async {
          expect(isStillValid(), isTrue);
          sentRevisions.add(batchKey.runtimeRevision);
          return {messages.keys.single: 'translated'};
        },
      );
      final cancelled = batcher.add(
        key,
        TranslationBatchTask(source: 'old', isValid: () => true),
      );
      final cancelledExpectation = expectLater(
        cancelled,
        throwsA(isA<StateError>()),
      );
      batcher.cancelPending();

      const revisedKey = TranslationBatchKey(
        roomId: '!room:example.test',
        providerId: 'provider',
        protocol: TranslationProtocol.responses,
        model: 'model',
        sourceLanguage: 'auto',
        targetLanguage: 'en',
        promptRevision: 1,
        runtimeRevision: 2,
      );
      final revised = batcher.add(
        revisedKey,
        TranslationBatchTask(source: 'new', isValid: () => true),
      );

      await cancelledExpectation;
      expect(await revised, 'translated');
      expect(sentRevisions, [2]);
    },
  );
}
