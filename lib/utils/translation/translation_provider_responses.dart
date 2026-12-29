// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

part of 'translation_api_client.dart';

final class _ResponsesTranslationProvider extends _TranslationModelProvider {
  const _ResponsesTranslationProvider();

  @override
  Map<String, Object?> _requestBody(
    TranslationProviderConfig provider,
    String systemPrompt,
    String prompt,
  ) {
    final effort = provider.reasoningEffort;
    final hasEffort = effort != TranslationReasoningEffort.unspecified;
    return {
      'model': provider.model,
      if (hasEffort) 'reasoning': {'effort': effort.name},
      if (!hasEffort) 'temperature': 0,
      'instructions': systemPrompt,
      'input': prompt,
      'text': {
        'format': {
          'type': 'json_schema',
          'name': 'translations',
          'strict': true,
          'schema': _responseSchema,
        },
      },
    };
  }

  @override
  String _responseText(Map<Object?, Object?> response) {
    if (response['output_text'] is String) {
      return response['output_text']! as String;
    }
    for (final item in _contentBlocks(response['output'])) {
      for (final part in _contentBlocks(item['content'])) {
        if (part['text'] case final String text) return text;
      }
    }
    throw const TranslationProtocolException('Missing response output text');
  }

  @override
  Future<String> _streamText(Stream<List<int>> stream) async {
    await for (final event in _translationSseEvents(stream)) {
      final parsed = _decodeTranslationSseEvent(event);
      if (parsed == null) continue;
      switch (parsed.type) {
        case 'response.completed':
          final response = parsed.data['response'];
          if (response is! Map<Object?, Object?>) {
            throw const TranslationProtocolException(
              'Missing completed translation response',
            );
          }
          if (response['status'] case final String status
              when status != 'completed') {
            throw _translationStreamError;
          }
          if (_hasRefusal(response)) throw _translationStreamRefused;
          return _outputForDiagnostics(response);
        case 'response.incomplete':
          if (parsed.data['response'] case {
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
    }
    throw _translationStreamIncomplete;
  }

  @override
  String _outputForDiagnostics(Map<Object?, Object?> response) {
    final output = response['output_text'];
    if (output is String && output.isNotEmpty) return output;
    return [
      for (final item in _contentBlocks(response['output']))
        if (item['type'] == null || item['type'] == 'message')
          for (final part in _contentBlocks(item['content']))
            switch (part) {
              {'type': 'refusal', 'refusal': final String text} => text,
              {'text': final String text}
                  when part['type'] == null || part['type'] == 'output_text' =>
                text,
              _ => '',
            },
    ].join();
  }

  static String? _failureReason(Map<Object?, Object?> response) {
    if (response case {'incomplete_details': {'reason': final reason}}) {
      if (reason == 'max_output_tokens') {
        return 'Translation response truncated';
      }
      if (reason == 'content_filter') return 'Translation provider refused';
    }
    return _hasRefusal(response) ? 'Translation provider refused' : null;
  }

  static bool _hasRefusal(Map<Object?, Object?> response) =>
      _contentBlocks(response['output']).any(
        (item) => _contentBlocks(
          item['content'],
        ).any((part) => part['type'] == 'refusal'),
      );
}
