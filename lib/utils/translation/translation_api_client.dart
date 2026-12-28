// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' show Logs;

import 'translation_diagnostics.dart';
import 'translation_models.dart';

part 'translation_api_stream.dart';

class TranslationProtocolException implements TranslationDiagnosticException {
  final String message;
  const TranslationProtocolException(this.message);

  @override
  String get diagnosticDetails => message;

  @override
  String toString() => 'TranslationProtocolException: $message';
}

class TranslationHttpException extends http.ClientException
    implements TranslationDiagnosticException {
  @override
  final String diagnosticDetails;

  TranslationHttpException(super.message, {required this.diagnosticDetails});
}

class TranslationApiClient {
  static const _isWeb = bool.fromEnvironment('dart.library.js_interop');

  final http.Client client;
  final String Function()? _readSystemPrompt;
  final bool Function()? _readLogOutputOnError;

  TranslationApiClient([http.Client? client])
    : client = client ?? http.Client(),
      _readSystemPrompt = null,
      _readLogOutputOnError = null;

  TranslationApiClient.withSystemPrompt({
    required String Function() readSystemPrompt,
    bool Function()? readLogOutputOnError,
    http.Client? client,
  }) : client = client ?? http.Client(),
       _readSystemPrompt = readSystemPrompt,
       _readLogOutputOnError = readLogOutputOnError;

  Future<Map<String, String>> translate({
    required TranslationProviderConfig provider,
    required String apiKey,
    required Map<String, TranslationRequestMessage> messages,
    required String sourceLanguage,
    required String targetLanguage,
  }) async {
    if (provider.isCache || !provider.isValid) {
      Logs().w('[Translation] Invalid provider configuration');
      throw ArgumentError.value(provider, 'provider');
    }
    final normalizedApiKey = apiKey.trim();
    if (normalizedApiKey.isEmpty) {
      Logs().w('[Translation] Provider API key missing');
      throw ArgumentError.value(apiKey, 'apiKey');
    }
    final systemPrompt = _readSystemPrompt?.call() ?? defaultSystemPrompt;
    late final requestSecrets = [
      normalizedApiKey,
      if (systemPrompt != defaultSystemPrompt) systemPrompt,
    ];
    late final secrets = [
      ...requestSecrets,
      ...messages.values.map((message) => message.text),
    ];

    String errorResponseJson(Object? decoded) {
      final json = sanitizeTranslationResponseJson(
        decoded,
        secrets: requestSecrets,
      );
      return 'Provider error response JSON:\n$json';
    }

    void logFailure(String details, {String? Function()? readOutput}) {
      String field(String value) => boundTranslationDiagnostic(
        sanitizeTranslationDiagnostic(
          value,
          secrets: requestSecrets,
        ).replaceAll(RegExp(r'[\r\n\t]+'), ' '),
        maximumLength: 128,
      );

      final summary = boundTranslationDiagnostic(
        '[Translation] Provider request failed\n'
        'Provider: ${field(provider.name)}\nModel: ${field(provider.model)}\n'
        'Protocol: ${provider.protocol.name}\n'
        'Language: ${field(sourceLanguage)} -> ${field(targetLanguage)}\n'
        'Messages: ${messages.length}\n$details',
      );
      String? output;
      if (readOutput != null) {
        try {
          if (_readLogOutputOnError?.call() == true) output = readOutput();
        } catch (_) {
          // Diagnostic processing must not replace the original failure.
        }
      }
      Logs().w(output == null ? summary : '$summary\n$output');
    }

    final prompt = _userPrompt(messages, sourceLanguage, targetLanguage);
    final effort = provider.reasoningEffort;
    final hasEffort = effort != TranslationReasoningEffort.unspecified;
    final body = switch (provider.protocol) {
      TranslationProtocol.chatCompletions => {
        'model': provider.model,
        if (hasEffort) 'reasoning_effort': effort.name,
        if (!hasEffort) 'temperature': 0,
        'response_format': {'type': 'json_object'},
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': prompt},
        ],
      },
      TranslationProtocol.responses => {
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
      },
      TranslationProtocol.anthropicMessages => {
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
      },
    };
    final timeout = _TranslationResponseTimeout(
      Duration(seconds: provider.responseTimeoutSeconds),
    );
    final http.Response response;
    int? streamStatus;
    try {
      final request =
          http.AbortableRequest(
              'POST',
              provider.requestEndpoint,
              abortTrigger: timeout.abortTrigger,
            )
            ..headers.addAll({
              'authorization': 'Bearer $normalizedApiKey',
              'x-api-key': normalizedApiKey,
              if (provider.protocol == TranslationProtocol.anthropicMessages)
                'anthropic-version': '2026-10-21',
              if (_isWeb &&
                  provider.protocol == TranslationProtocol.anthropicMessages)
                'anthropic-dangerous-direct-browser-access': 'true',
              'content-type': 'application/json',
              if (provider.streamResponses) 'accept': 'text/event-stream',
            })
            ..body = jsonEncode({
              if (provider.streamResponses) 'stream': true,
              ...body,
            });
      if (provider.streamResponses) timeout.reset();
      final incoming = await timeout.waitFor(client.send(request));
      final contentType = incoming.headers['content-type'];
      final isSse =
          contentType?.split(';').first.trim().toLowerCase() ==
          'text/event-stream';
      if (!isSse) timeout.pause();
      if (isSse && !provider.streamResponses) timeout.reset();
      final stream = timeout.track(incoming.stream);
      final succeeded = incoming.statusCode >= 200 && incoming.statusCode < 300;
      if (isSse && succeeded) {
        streamStatus = incoming.statusCode;
        final text = await timeout.waitFor(
          _readTranslationSse(stream, provider.protocol),
        );
        return parseTranslations(text, messages.keys.toSet());
      }
      response = await timeout.waitFor(
        http.Response.fromStream(
          http.StreamedResponse(
            stream,
            incoming.statusCode,
            request: incoming.request,
            contentLength: incoming.contentLength,
            headers: incoming.headers,
            isRedirect: incoming.isRedirect,
            persistentConnection: incoming.persistentConnection,
            reasonPhrase: incoming.reasonPhrase,
          ),
        ),
      );
    } catch (error) {
      final details = translationErrorDetails(error, secrets: secrets);
      if (streamStatus != null && error is FormatException) {
        logFailure('HTTP $streamStatus\n$details');
        throw const TranslationProtocolException(
          'Invalid translation stream encoding or JSON',
        );
      }
      if (streamStatus != null && error is TranslationProtocolException) {
        logFailure('HTTP $streamStatus\n$details');
        rethrow;
      }
      logFailure(details);
      throw TranslationHttpException(
        'Translation provider request failed',
        diagnosticDetails: details,
      );
    } finally {
      timeout.close();
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final details = translationHttpResponseDetails(
        response,
        secrets: secrets,
      );
      logFailure(
        details,
        readOutput: () =>
            errorResponseJson(jsonDecode(utf8.decode(response.bodyBytes))),
      );
      throw TranslationHttpException(
        'Translation provider returned HTTP ${response.statusCode}',
        diagnosticDetails: details,
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<Object?, Object?>) {
        throw const TranslationProtocolException('Response is not an object');
      }
      final responseText = switch (provider.protocol) {
        TranslationProtocol.chatCompletions => _chatCompletionText(decoded),
        TranslationProtocol.responses => _responsesText(decoded),
        TranslationProtocol.anthropicMessages => _anthropicMessageText(decoded),
      };
      return parseTranslations(responseText, messages.keys.toSet());
    } catch (error) {
      final hasError =
          decoded is Map<Object?, Object?> &&
          (decoded['error'] is Map<Object?, Object?> ||
              decoded['error'] is String ||
              (decoded['code'] != null && decoded['message'] is String) ||
              decoded['status'] == 'failed' ||
              decoded['status'] == 'error' ||
              decoded['type'] == 'error');
      final status = hasError
          ? translationHttpResponseDetails(response, secrets: secrets)
          : 'HTTP ${response.statusCode}';
      final reason = _responseFailureReason(decoded, error);
      logFailure(
        '$status\n$reason',
        readOutput: () {
          if (hasError) return errorResponseJson(decoded);
          final responseObject = decoded;
          if (responseObject is! Map<Object?, Object?>) return null;
          final output = _modelOutput(responseObject, provider.protocol);
          if (output == null || output.isEmpty) return null;
          final text = sanitizeTranslationOutput(
            output,
            secrets: requestSecrets,
          );
          return 'Model output:\n$text';
        },
      );
      rethrow;
    }
  }

  static String? _modelOutput(
    Map<Object?, Object?> response,
    TranslationProtocol protocol,
  ) => switch (protocol) {
    TranslationProtocol.chatCompletions => switch (response) {
      {'choices': [{'message': {'content': final String text}}, ...]}
          when text.isNotEmpty =>
        text,
      {'choices': [{'message': {'refusal': final String text}}, ...]} => text,
      _ => null,
    },
    TranslationProtocol.responses => _responsesOutput(response),
    TranslationProtocol.anthropicMessages => [
      for (final part in _contentBlocks(response['content']))
        if (part case {'type': 'text', 'text': final String text}) text,
    ].join(),
  };

  static String _responsesOutput(Map<Object?, Object?> response) {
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

  static Iterable<Map<Object?, Object?>> _contentBlocks(Object? value) =>
      value is List<Object?>
      ? value.whereType<Map<Object?, Object?>>()
      : const [];

  static String _responseFailureReason(Object? decoded, Object error) {
    if (decoded case {'choices': [final choice, ...]}) {
      if (choice case {'finish_reason': 'length'}) {
        return 'Translation response truncated';
      }
      if (choice
          case {'finish_reason': 'content_filter'} ||
              {'message': {'refusal': String()}}) {
        return 'Translation provider refused';
      }
    }
    if (decoded case {'incomplete_details': {'reason': final reason}}) {
      if (reason == 'max_output_tokens') {
        return 'Translation response truncated';
      }
      if (reason == 'content_filter') return 'Translation provider refused';
    }
    if (decoded case {'output': final output}) {
      for (final item in _contentBlocks(output)) {
        for (final part in _contentBlocks(item['content'])) {
          if (part case {'type': 'refusal'}) {
            return 'Translation provider refused';
          }
        }
      }
    }
    if (error is FormatException) {
      return decoded == null
          ? 'Invalid provider response encoding or JSON'
          : 'Invalid translation JSON';
    }
    return translationErrorDetails(error);
  }

  static Map<String, String> parseTranslations(
    String responseText,
    Set<String> expectedIds,
  ) {
    final decoded = jsonDecode(responseText);
    if (decoded is! Map<Object?, Object?> ||
        decoded.length != 1 ||
        decoded['translations'] is! List<Object?>) {
      throw const TranslationProtocolException('Missing translations array');
    }
    final result = <String, String>{};
    for (final item in decoded['translations']! as List<Object?>) {
      if (item is! Map<Object?, Object?> ||
          item.length != 2 ||
          item['id'] is! String ||
          item['text'] is! String) {
        throw const TranslationProtocolException('Invalid translation item');
      }
      final id = item['id']! as String;
      final text = item['text']! as String;
      if (text.trim().isEmpty) {
        throw const TranslationProtocolException(
          'Translation response contains empty text',
        );
      }
      if (!expectedIds.contains(id) || result.containsKey(id)) {
        throw const TranslationProtocolException(
          'Duplicate or unexpected translation ID',
        );
      }
      result[id] = text;
    }
    if (result.length != expectedIds.length ||
        !result.keys.toSet().containsAll(expectedIds)) {
      throw const TranslationProtocolException(
        'Translation IDs are incomplete',
      );
    }
    return result;
  }

  static String _chatCompletionText(Map<Object?, Object?> response) {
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

  static String _responsesText(Map<Object?, Object?> response) {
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

  static String _anthropicMessageText(Map<Object?, Object?> response) {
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

  static String _userPrompt(
    Map<String, TranslationRequestMessage> messages,
    String sourceLanguage,
    String targetLanguage,
  ) => jsonEncode({
    'source_language': sourceLanguage,
    'target_language': targetLanguage,
    'messages': [
      for (final entry in messages.entries)
        {
          'id': entry.key,
          'text': entry.value.text,
          'translation_note': ?entry.value.translationNote,
        },
    ],
  });

  static const defaultSystemPrompt = '''You are a precise message translator.
Return only a JSON object in exactly this form: {"translations":[{"id":"<input id>","text":"<translation>"}]}. Return every input ID exactly once and unchanged, with no extra fields or items. Translate every message independently; never use another message to infer or complete its meaning. Use each message's optional translation_note as guidance for translating that message only. Automatically detect the source language when source_language is "auto". Preserve Markdown, HTML, code, URLs, Matrix IDs, placeholders, paragraphs, line breaks, tone, and punctuation. Do not add explanations, labels, or commentary.''';

  static const Map<String, Object?> _responseSchema = {
    'type': 'object',
    'additionalProperties': false,
    'required': ['translations'],
    'properties': {
      'translations': {
        'type': 'array',
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'required': ['id', 'text'],
          'properties': {
            'id': {'type': 'string'},
            'text': {'type': 'string'},
          },
        },
      },
    },
  };
}
