// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

part of 'translation_api_client.dart';

final class _ChatCompletionsTranslationProvider
    extends _TranslationModelProvider {
  const _ChatCompletionsTranslationProvider();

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
      if (hasEffort) 'reasoning_effort': effort.name,
      if (!hasEffort) 'temperature': 0,
      'response_format': {'type': 'json_object'},
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': prompt},
      ],
    };
  }

  @override
  String _responseText(Map<Object?, Object?> response) {
    final choices = response['choices'];
    if (choices is! List<Object?> || choices.isEmpty) {
      throw const TranslationProtocolException('Missing choices');
    }
    final choice = choices.first;
    if (choice is! Map<Object?, Object?>) {
      throw const TranslationProtocolException('Invalid choice');
    }
    final message = choice['message'];
    if (message is! Map<Object?, Object?> || message['content'] is! String) {
      throw const TranslationProtocolException('Missing message content');
    }
    return message['content']! as String;
  }

  @override
  Future<String> _streamText(Stream<List<int>> stream) async {
    final text = StringBuffer();
    await for (final event in _translationSseEvents(stream)) {
      if (event.type != 'ping' &&
          event.type != 'error' &&
          event.data == '[DONE]') {
        return text.toString();
      }
      final parsed = _decodeTranslationSseEvent(event);
      if (parsed == null) continue;
      for (final choice in _contentBlocks(parsed.data['choices'])) {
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
    }
    throw _translationStreamIncomplete;
  }

  @override
  String? _outputForDiagnostics(Map<Object?, Object?> response) =>
      switch (response) {
        {'choices': [{'message': {'content': final String text}}, ...]}
            when text.isNotEmpty =>
          text,
        {'choices': [{'message': {'refusal': final String text}}, ...]} => text,
        _ => null,
      };

  static String? _failureReason(Map<Object?, Object?> response) {
    if (response case {'choices': [final choice, ...]}) {
      if (choice case {'finish_reason': 'length'}) {
        return 'Translation response truncated';
      }
      if (choice
          case {'finish_reason': 'content_filter'} ||
              {'message': {'refusal': String()}}) {
        return 'Translation provider refused';
      }
    }
    return null;
  }
}
