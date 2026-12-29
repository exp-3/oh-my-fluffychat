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

typedef _TranslationSseEvent = ({String type, String data});

Stream<_TranslationSseEvent> _translationSseEvents(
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

({Object type, Map<Object?, Object?> data})? _decodeTranslationSseEvent(
  _TranslationSseEvent event,
) {
  if (event.type == 'ping') return null;
  if (event.type == 'error') throw _translationStreamError;
  final decoded = jsonDecode(event.data);
  if (decoded is! Map<Object?, Object?>) {
    throw const TranslationProtocolException('Invalid translation event');
  }
  final type = decoded['type'] ?? event.type;
  if (type == 'error' || decoded['error'] != null) {
    throw _translationStreamError;
  }
  return (type: type, data: decoded);
}

const _translationStreamIncomplete = TranslationProtocolException(
  'Translation stream ended before completion',
);
const _translationStreamError = TranslationProtocolException(
  'Translation provider reported a streaming error',
);
const _translationStreamRefused = TranslationProtocolException(
  'Translation provider refused',
);
const _translationStreamTruncated = TranslationProtocolException(
  'Translation response truncated',
);
