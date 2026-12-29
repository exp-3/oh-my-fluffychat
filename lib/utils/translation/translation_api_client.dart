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
part 'translation_provider_anthropic_messages.dart';
part 'translation_provider_chat_completions.dart';
part 'translation_provider_responses.dart';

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

sealed class _TranslationModelProvider {
  const _TranslationModelProvider();

  Map<String, Object?> _requestBody(
    TranslationProviderConfig provider,
    String systemPrompt,
    String prompt,
  );

  Map<String, String> get _additionalHeaders => const {};

  String _responseText(Map<Object?, Object?> response);

  Future<String> _streamText(Stream<List<int>> stream);

  String? _outputForDiagnostics(Map<Object?, Object?> response);
}

class TranslationApiClient {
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
    final implementation = switch (provider.protocol) {
      TranslationProtocol.chatCompletions =>
        const _ChatCompletionsTranslationProvider(),
      TranslationProtocol.responses => const _ResponsesTranslationProvider(),
      TranslationProtocol.anthropicMessages =>
        const _AnthropicMessagesTranslationProvider(),
    };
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
    final body = implementation._requestBody(provider, systemPrompt, prompt);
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
              ...implementation._additionalHeaders,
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
        final text = await timeout.waitFor(implementation._streamText(stream));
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
      final responseText = implementation._responseText(decoded);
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
          final output = implementation._outputForDiagnostics(responseObject);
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

  static String _responseFailureReason(Object? decoded, Object error) {
    if (decoded is Map<Object?, Object?>) {
      final reason =
          _ChatCompletionsTranslationProvider._failureReason(decoded) ??
          _ResponsesTranslationProvider._failureReason(decoded);
      if (reason != null) return reason;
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
}

Iterable<Map<Object?, Object?>> _contentBlocks(Object? value) =>
    value is List<Object?>
    ? value.whereType<Map<Object?, Object?>>()
    : const [];

const Map<String, Object?> _responseSchema = {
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
