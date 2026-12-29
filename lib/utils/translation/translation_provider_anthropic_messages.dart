// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

part of 'translation_api_client.dart';

final class _AnthropicMessagesTranslationProvider
    extends _TranslationModelProvider {
  static const _isWeb = bool.fromEnvironment('dart.library.js_interop');

  const _AnthropicMessagesTranslationProvider();

  @override
  Map<String, String> get _additionalHeaders => const {
    'anthropic-version': '2026-10-21',
    if (_isWeb) 'anthropic-dangerous-direct-browser-access': 'true',
  };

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
      'max_tokens': 4096,
      'system': systemPrompt,
      'messages': [
        {'role': 'user', 'content': prompt},
      ],
      'output_config': {
        'format': {'type': 'json_schema', 'schema': _responseSchema},
        if (hasEffort) 'effort': effort.name,
      },
    };
  }

  @override
  String _responseText(Map<Object?, Object?> response) {
    if (response['stop_reason'] == 'refusal') {
      throw const TranslationProtocolException('Translation provider refused');
    }
    if (response['stop_reason'] == 'max_tokens' ||
        response['stop_reason'] == 'model_context_window_exceeded') {
      throw const TranslationProtocolException(
        'Translation response truncated',
      );
    }
    final content = response['content'];
    if (content is! List<Object?>) {
      throw const TranslationProtocolException('Missing message content');
    }
    final text = StringBuffer();
    for (final part in content) {
      if (part is! Map<Object?, Object?> || part['type'] != 'text') continue;
      final value = part['text'];
      if (value is! String) {
        throw const TranslationProtocolException('Invalid message text');
      }
      text.write(value);
    }
    if (text.isEmpty) {
      throw const TranslationProtocolException('Missing message text');
    }
    return text.toString();
  }

  @override
  Future<String> _streamText(Stream<List<int>> stream) async {
    final blocks = <int, StringBuffer>{};
    var messageFinished = false;
    await for (final event in _translationSseEvents(stream)) {
      final parsed = _decodeTranslationSseEvent(event);
      if (parsed == null) continue;
      final data = parsed.data;
      switch (parsed.type) {
        case 'content_block_start':
          if (data case {
            'index': final int index,
            'content_block': {'type': 'text', 'text': final String content},
          }) {
            blocks[index] = StringBuffer(content);
          }
        case 'content_block_delta':
          if (data case {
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
          if (data['delta'] case {'stop_reason': final String reason}) {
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
    throw _translationStreamIncomplete;
  }

  @override
  String _outputForDiagnostics(Map<Object?, Object?> response) => [
    for (final part in _contentBlocks(response['content']))
      if (part case {'type': 'text', 'text': final String text}) text,
  ].join();
}
