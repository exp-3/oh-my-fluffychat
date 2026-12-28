// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

part of 'translation_api_client.dart';

class _TranslationResponseTimeout {
  final Duration duration;
  final _abort = Completer<void>();
  final _timedOut = Completer<Never>();
  Timer? _timer;

  _TranslationResponseTimeout(this.duration);

  Future<void> get abortTrigger => _abort.future;

  Future<T> waitFor<T>(Future<T> operation) =>
      Future.any<T>([operation, _timedOut.future]);

  Stream<List<int>> track(Stream<List<int>> stream) async* {
    final chunks = StreamIterator(stream);
    abortTrigger.then((_) => chunks.cancel()).ignore();
    try {
      while (await chunks.moveNext()) {
        final chunk = chunks.current;
        if (chunk.isNotEmpty) reset();
        yield chunk;
      }
    } finally {
      await chunks.cancel();
    }
  }

  void reset() {
    if (_abort.isCompleted) return;
    pause();
    _timer = Timer(duration, () {
      _timedOut.completeError(
        TimeoutException('Translation provider response timed out', duration),
      );
      close();
    });
  }

  void pause() => _timer?.cancel();

  void close() {
    pause();
    if (!_abort.isCompleted) _abort.complete();
  }
}

Stream<({String type, String data})> _translationSseEvents(
  Stream<List<int>> stream,
) async* {
  var type = '';
  final data = <String>[];
  final lines = stream.transform(utf8.decoder).transform(const LineSplitter());
  await for (final line in lines) {
    if (line.isEmpty) {
      if (data.isNotEmpty) yield (type: type, data: data.join('\n'));
      type = '';
      data.clear();
      continue;
    }
    if (line.startsWith(':')) continue;
    final separator = line.indexOf(':');
    final field = separator == -1 ? line : line.substring(0, separator);
    var value = separator == -1 ? '' : line.substring(separator + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'event':
        type = value;
      case 'data':
        data.add(value);
    }
  }
}

Future<String> _readTranslationSse(
  Stream<List<int>> stream,
  TranslationProtocol protocol,
) async {
  final text = StringBuffer();
  final blocks = <int, StringBuffer>{};
  var messageFinished = false;
  await for (final event in _translationSseEvents(stream)) {
    if (event.type == 'ping') continue;
    if (event.type == 'error') throw _translationStreamError;
    if (protocol == TranslationProtocol.chatCompletions &&
        event.data == '[DONE]') {
      return text.toString();
    }
    final decoded = jsonDecode(event.data);
    if (decoded is! Map<Object?, Object?>) {
      throw const TranslationProtocolException('Invalid translation event');
    }
    final type = decoded['type'] ?? event.type;
    if (type == 'error' || decoded['error'] != null) {
      throw _translationStreamError;
    }
    switch (protocol) {
      case TranslationProtocol.chatCompletions:
        for (final choice in TranslationApiClient._contentBlocks(
          decoded['choices'],
        )) {
          if (choice['index'] != null && choice['index'] != 0) continue;
          final delta = choice['delta'];
          if (delta case {
            'refusal': final String refusal,
          } when refusal.isNotEmpty) {
            throw _translationStreamRefused;
          }
          if (delta case {'content': final String content}) {
            text.write(content);
          }
          switch (choice['finish_reason']) {
            case 'stop':
              return text.toString();
            case 'length':
              throw _translationStreamTruncated;
            case 'content_filter':
              throw _translationStreamRefused;
            case 'tool_calls' || 'function_call':
              throw _translationStreamError;
          }
        }
      case TranslationProtocol.responses:
        switch (type) {
          case 'response.completed':
            final response = decoded['response'];
            if (response is! Map<Object?, Object?>) {
              throw const TranslationProtocolException(
                'Missing completed translation response',
              );
            }
            if (response['status'] case final String status
                when status != 'completed') {
              throw _translationStreamError;
            }
            for (final item in TranslationApiClient._contentBlocks(
              response['output'],
            )) {
              if (TranslationApiClient._contentBlocks(
                item['content'],
              ).any((part) => part['type'] == 'refusal')) {
                throw _translationStreamRefused;
              }
            }
            return TranslationApiClient._responsesOutput(response);
          case 'response.incomplete':
            if (decoded['response'] case {
              'incomplete_details': {'reason': 'content_filter'},
            }) {
              throw _translationStreamRefused;
            }
            throw _translationStreamTruncated;
          case 'response.refusal.delta' || 'response.refusal.done':
            throw _translationStreamRefused;
          case 'response.failed':
            throw _translationStreamError;
        }
      case TranslationProtocol.anthropicMessages:
        switch (type) {
          case 'content_block_start':
            if (decoded case {
              'index': final int index,
              'content_block': {'type': 'text', 'text': final String content},
            }) {
              blocks[index] = StringBuffer(content);
            }
          case 'content_block_delta':
            if (decoded case {
              'index': final int index,
              'delta': {'type': 'text_delta', 'text': final String content},
            }) {
              final block = blocks[index];
              if (block == null) {
                throw const TranslationProtocolException(
                  'Missing translation text block',
                );
              }
              block.write(content);
            }
          case 'message_delta':
            if (decoded['delta'] case {'stop_reason': final String reason}) {
              switch (reason) {
                case 'refusal':
                  throw _translationStreamRefused;
                case 'max_tokens' || 'model_context_window_exceeded':
                  throw _translationStreamTruncated;
                case 'end_turn' || 'stop_sequence':
                  messageFinished = true;
                default:
                  throw _translationStreamError;
              }
            }
          case 'message_stop':
            if (!messageFinished) {
              throw const TranslationProtocolException(
                'Missing translation stop reason',
              );
            }
            final indices = blocks.keys.toList()..sort();
            return indices.map((index) => blocks[index]!).join();
        }
    }
  }
  throw const TranslationProtocolException(
    'Translation stream ended before completion',
  );
}

const _translationStreamError = TranslationProtocolException(
  'Translation provider reported a streaming error',
);
const _translationStreamRefused = TranslationProtocolException(
  'Translation provider refused',
);
const _translationStreamTruncated = TranslationProtocolException(
  'Translation response truncated',
);
