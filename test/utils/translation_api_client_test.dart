// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fluffychat/utils/translation/translation_api_client.dart';
import 'package:fluffychat/utils/translation/translation_batcher.dart';
import 'package:fluffychat/utils/translation/translation_diagnostics.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'translation_test_logs.dart';

void main() {
  test('strict response matching ignores array order', () {
    final result = TranslationApiClient.parseTranslations(
      '{"translations":[{"id":"b","text":"B"},{"id":"a","text":"A"}]}',
      {'a', 'b'},
    );
    expect(result, {'a': 'A', 'b': 'B'});
  });

  test(
    'strict response matching rejects missing, duplicate, and extra IDs',
    () {
      expect(
        () => TranslationApiClient.parseTranslations(
          '{"translations":[{"id":"a","text":"A"}]}',
          {'a', 'b'},
        ),
        throwsA(isA<TranslationProtocolException>()),
      );
      expect(
        () => TranslationApiClient.parseTranslations(
          '{"translations":[{"id":"a","text":"A"},{"id":"a","text":"B"}]}',
          {'a'},
        ),
        throwsA(isA<TranslationProtocolException>()),
      );
      expect(
        () => TranslationApiClient.parseTranslations(
          '{"translations":[{"id":"a","text":"A"},{"id":"x","text":"X"}]}',
          {'a'},
        ),
        throwsA(isA<TranslationProtocolException>()),
      );
    },
  );

  test('strict response matching rejects extra top-level fields', () {
    expect(
      () => TranslationApiClient.parseTranslations(
        '{"translations":[{"id":"a","text":"A"}],"note":"extra"}',
        {'a'},
      ),
      throwsA(isA<TranslationProtocolException>()),
    );
  });

  test('strict response matching rejects whitespace-only translations', () {
    expect(
      () => TranslationApiClient.parseTranslations(
        r'{"translations":[{"id":"a","text":" \t "}]}',
        {'a'},
      ),
      throwsA(isA<TranslationProtocolException>()),
    );
  });

  for (final protocol in TranslationProtocol.values) {
    for (final effort in const [
      TranslationReasoningEffort.unspecified,
      TranslationReasoningEffort.high,
    ]) {
      test('${protocol.name} request with ${effort.name} effort', () async {
        final logs = TranslationTestLogs();
        late http.Request request;
        final apiClient = TranslationApiClient(
          MockClient((value) async {
            request = value;
            return _successResponse(
              protocol,
              translations: const {
                'translations': [
                  {'id': 'opaque-id', 'text': 'waves'},
                  {'id': 'plain-id', 'text': 'hello'},
                ],
              },
            );
          }),
        );

        expect(
          await _translate(
            apiClient,
            protocol: protocol,
            effort: effort,
            messages: const {
              'opaque-id': TranslationRequestMessage(
                text: 'waves',
                translationNote: 'Keep the action wording.',
              ),
              'plain-id': TranslationRequestMessage(text: 'hello'),
            },
          ),
          {'opaque-id': 'waves', 'plain-id': 'hello'},
        );
        expect(request.method, 'POST');
        expect(logs.warnings, isEmpty);
        expect(logs.errors, isEmpty);
        expect(request.url.path, switch (protocol) {
          TranslationProtocol.chatCompletions => '/v1/chat/completions',
          TranslationProtocol.responses => '/v1/responses',
          TranslationProtocol.anthropicMessages => '/v1/messages',
        });
        expect(request.headers['content-type'], 'application/json');
        final body = jsonDecode(request.body) as Map<String, Object?>;
        expect(body['model'], 'example-model');
        expect(body['stream'], isTrue);
        expect(request.headers['accept'], 'text/event-stream');
        final hasEffort = effort != TranslationReasoningEffort.unspecified;
        if (!hasEffort) {
          final headers = request.headers;
          expect(headers['authorization'], 'Bearer test-key');
          expect(headers['x-api-key'], 'test-key');
          expect(
            headers,
            protocol == TranslationProtocol.anthropicMessages
                ? containsPair('anthropic-version', '2026-10-21')
                : isNot(contains('anthropic-version')),
          );
          expect(
            headers,
            protocol == TranslationProtocol.anthropicMessages &&
                    const bool.fromEnvironment('dart.library.js_interop')
                ? containsPair(
                    'anthropic-dangerous-direct-browser-access',
                    'true',
                  )
                : isNot(contains('anthropic-dangerous-direct-browser-access')),
          );
        }
        expect(
          body,
          protocol == TranslationProtocol.anthropicMessages || hasEffort
              ? isNot(contains('temperature'))
              : containsPair('temperature', 0),
        );

        late String systemPrompt;
        late String prompt;
        switch (protocol) {
          case TranslationProtocol.chatCompletions:
            {
              expect(
                body,
                hasEffort
                    ? containsPair('reasoning_effort', effort.name)
                    : isNot(contains('reasoning_effort')),
              );
              expect(body, isNot(contains('reasoning')));
              expect(body, isNot(contains('output_config')));
              expect(body['response_format'], {'type': 'json_object'});
              final messages = body['messages']! as List<Object?>;
              expect(messages, hasLength(2));
              expect(messages.first, containsPair('role', 'system'));
              systemPrompt =
                  (messages.first! as Map<String, Object?>)['content']!
                      as String;
              prompt =
                  (messages.last! as Map<String, Object?>)['content']!
                      as String;
            }
          case TranslationProtocol.responses:
            {
              expect(
                body,
                hasEffort
                    ? containsPair('reasoning', {'effort': effort.name})
                    : isNot(contains('reasoning')),
              );
              expect(body, isNot(contains('reasoning_effort')));
              systemPrompt = body['instructions']! as String;
              final format =
                  (body['text']! as Map<String, Object?>)['format']!
                      as Map<String, Object?>;
              expect(format['type'], 'json_schema');
              expect(format['name'], 'translations');
              expect(format['strict'], isTrue);
              _expectTranslationSchema(format['schema']);
              prompt = body['input']! as String;
            }
          case TranslationProtocol.anthropicMessages:
            {
              expect(body['max_tokens'], 4096);
              systemPrompt = body['system']! as String;
              final output = body['output_config']! as Map<String, Object?>;
              expect(
                output,
                hasEffort
                    ? containsPair('effort', effort.name)
                    : isNot(contains('effort')),
              );
              expect(body, isNot(contains('reasoning')));
              expect(body, isNot(contains('reasoning_effort')));
              expect(body, isNot(contains('response_format')));
              final format = output['format']! as Map<String, Object?>;
              expect(format['type'], 'json_schema');
              _expectTranslationSchema(format['schema']);
              final messages = body['messages']! as List<Object?>;
              expect(messages, hasLength(1));
              expect(messages.single, containsPair('role', 'user'));
              prompt =
                  (messages.single! as Map<String, Object?>)['content']!
                      as String;
            }
        }
        expect(systemPrompt, TranslationApiClient.defaultSystemPrompt);
        expect(systemPrompt, isNot(contains('message_type')));
        expect(systemPrompt, contains('optional translation_note'));
        expect(jsonDecode(prompt), {
          'source_language': 'auto',
          'target_language': 'en',
          'messages': [
            {
              'id': 'opaque-id',
              'text': 'waves',
              'translation_note': 'Keep the action wording.',
            },
            {'id': 'plain-id', 'text': 'hello'},
          ],
        });
      });
    }

    test(
      '${protocol.name} reads the current system prompt per request',
      () async {
        var currentPrompt = TranslationApiClient.defaultSystemPrompt;
        const customPrompt = '  Translate idiomatically.\nKeep the tone.  ';
        final sentPrompts = <String>[];
        var response = _successResponse(protocol);
        final api = TranslationApiClient.withSystemPrompt(
          readSystemPrompt: () => currentPrompt,
          client: MockClient((request) async {
            final body = jsonDecode(request.body) as Map<String, Object?>;
            final prompt = switch (protocol) {
              TranslationProtocol.chatCompletions =>
                ((body['messages']! as List<Object?>).first!
                    as Map<String, Object?>)['content'],
              TranslationProtocol.responses => body['instructions'],
              TranslationProtocol.anthropicMessages => body['system'],
            };
            sentPrompts.add(prompt as String);
            return response;
          }),
        );

        await _translate(api, protocol: protocol);
        currentPrompt = customPrompt;
        expect(await _translate(api, protocol: protocol), {
          'opaque-id': 'waves',
        });
        response = _successResponse(
          protocol,
          translations: const {'note': 'extra'},
        );
        await expectLater(
          _translate(api, protocol: protocol),
          throwsA(isA<TranslationProtocolException>()),
        );
        expect(sentPrompts, [
          TranslationApiClient.defaultSystemPrompt,
          customPrompt,
          customPrompt,
        ]);
      },
    );
  }

  test(
    'Anthropic concatenates text blocks and ignores thinking blocks',
    () async {
      final text = jsonEncode(_translations);
      final splitAt = text.length ~/ 2;
      final apiClient = TranslationApiClient(
        MockClient(
          (_) async => http.Response(
            jsonEncode({
              'stop_reason': 'end_turn',
              'content': [
                {'type': 'thinking', 'thinking': 'Not translation JSON'},
                {'type': 'text', 'text': text.substring(0, splitAt)},
                {'type': 'redacted_thinking', 'data': 'opaque'},
                {'type': 'text', 'text': text.substring(splitAt)},
              ],
            }),
            200,
          ),
        ),
      );

      expect(
        await _translate(
          apiClient,
          protocol: TranslationProtocol.anthropicMessages,
        ),
        {'opaque-id': 'waves'},
      );
    },
  );

  final invalidAnthropicResponses = <String, Map<String, Object?>>{
    'missing content': {},
    'invalid content': {'content': 'text'},
    'empty content': {'content': []},
    'thinking only': {
      'content': [
        {'type': 'thinking', 'thinking': jsonEncode(_translations)},
      ],
    },
    'invalid text block': {
      'content': [
        {'type': 'text', 'text': 42},
      ],
    },
    'truncated output': {
      'stop_reason': 'max_tokens',
      'content': [
        {'type': 'text', 'text': jsonEncode(_translations)},
      ],
    },
    'refusal': {
      'stop_reason': 'refusal',
      'content': [
        {'type': 'text', 'text': jsonEncode(_translations)},
      ],
    },
    'context limit': {
      'stop_reason': 'model_context_window_exceeded',
      'content': [
        {'type': 'text', 'text': jsonEncode(_translations)},
      ],
    },
    'unexpected translation ID': {
      'content': [
        {
          'type': 'text',
          'text': '{"translations":[{"id":"other","text":"X"}]}',
        },
      ],
    },
  };
  for (final entry in invalidAnthropicResponses.entries) {
    test('Anthropic rejects ${entry.key}', () async {
      final logs = TranslationTestLogs();
      final apiClient = TranslationApiClient(
        MockClient((_) async => http.Response(jsonEncode(entry.value), 200)),
      );

      await expectLater(
        _translate(apiClient, protocol: TranslationProtocol.anthropicMessages),
        throwsA(isA<TranslationProtocolException>()),
      );
      expect(logs.errors, isEmpty);
      expect(logs.warnings.single, contains('HTTP 200'));
      if (entry.key == 'refusal') {
        expect(logs.warnings.single, contains('provider refused'));
      }
      if (entry.key == 'truncated output') {
        expect(logs.warnings.single, contains('response truncated'));
      }
    });
  }

  test(
    'Anthropic HTTP errors do not expose response bodies or credentials',
    () async {
      final apiClient = TranslationApiClient(
        MockClient((_) async => http.Response('sensitive provider error', 400)),
      );

      await expectLater(
        _translate(apiClient, protocol: TranslationProtocol.anthropicMessages),
        throwsA(
          isA<http.ClientException>().having(
            (error) => error.message,
            'message',
            'Translation provider returned HTTP 400',
          ),
        ),
      );
    },
  );

  test(
    'HTTP diagnostics retain named errors while redacting credentials',
    () async {
      final apiClient = TranslationApiClient(
        MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'message':
                    'Unknown model; key test-key; '
                    'https://user:password@example.test/v1?token=query-secret',
                'code': 'model_not_found',
                'type': 'invalid_request_error',
                'request': 'private request data',
              },
              'private': 'private response data',
            }),
            400,
          ),
        ),
      );
      await expectLater(
        _translate(apiClient, protocol: TranslationProtocol.anthropicMessages),
        throwsA(
          isA<TranslationHttpException>()
              .having(
                (error) => error.toString(),
                'safe default description',
                isNot(contains('Unknown model')),
              )
              .having(
                translationErrorDetails,
                'diagnostic details',
                allOf([
                  contains('HTTP 400'),
                  contains('Unknown model'),
                  contains('model_not_found'),
                  isNot(contains('test-key')),
                  isNot(contains('user:password')),
                  isNot(contains('query-secret')),
                  isNot(contains('private request data')),
                  isNot(contains('private response data')),
                ]),
              ),
        ),
      );
    },
  );

  for (final status in [200, 401, 429, 500]) {
    test('HTTP $status logs a single sanitized provider warning', () async {
      final logs = TranslationTestLogs();
      const customPrompt = 'Confidential instruction\nCustom second line';
      final api = TranslationApiClient.withSystemPrompt(
        readSystemPrompt: () => customPrompt,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'code': 'quota_exceeded',
                'type': 'rate_limit_error',
                'message':
                    'Limit reached for waves with Bearer test-key\n'
                    '$customPrompt',
                'request': 'private request',
              },
              'other': 'private response',
            }),
            status,
          ),
        ),
      );
      await expectLater(
        _translate(api, protocol: TranslationProtocol.responses),
        throwsA(
          status == 200
              ? isA<TranslationProtocolException>()
              : isA<TranslationHttpException>(),
        ),
      );
      expect(logs.errors, isEmpty);
      final log = logs.warnings.single;
      for (final detail in [
        'Provider: Example',
        'Model: example-model',
        'Protocol: responses',
        'Language: auto -> en',
        'Messages: 1',
        'HTTP $status',
        'quota_exceeded',
        'rate_limit_error',
        'Limit reached',
      ]) {
        expect(log, contains(detail));
      }
      for (final value in [
        'test-key',
        'waves',
        'private',
        'opaque-id',
        'Confidential instruction',
        'Custom second line',
      ]) {
        expect(log, isNot(contains(value)));
      }
    });
  }

  for (final status in [200, 429]) {
    test('opt-in preserves the redacted error JSON for HTTP $status', () async {
      final logs = TranslationTestLogs();
      final longDetail = List.filled(5000, 'x').join();
      final api = TranslationApiClient.withSystemPrompt(
        readSystemPrompt: () => TranslationApiClient.defaultSystemPrompt,
        readLogOutputOnError: () => true,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'status': 'failed',
              'output_text': 'partial translation test-key',
              'detail': [
                {
                  'authorization': 'Basic private-credentials',
                  'apiKey': 'private-provider-key',
                  'password': 'private-password',
                  'refresh_token': 'private-refresh-token',
                },
                'recall Bearer private-bearer',
                longDetail,
              ],
              'metadata': {'attempt': 2},
            }),
            status,
          ),
        ),
      );

      await expectLater(
        _translate(api, protocol: TranslationProtocol.responses),
        throwsA(
          status == 200
              ? isA<FormatException>()
              : isA<TranslationHttpException>().having(
                  (error) => error.diagnosticDetails,
                  'diagnosticDetails',
                  'HTTP 429',
                ),
        ),
      );
      expect(logs.errors, isEmpty);
      final warning = logs.warnings.single;
      expect(warning, contains('HTTP $status'));
      final json = warning.split('\nProvider error response JSON:\n').last;
      expect(jsonDecode(json), {
        'status': 'failed',
        'output_text': 'partial translation [redacted]',
        'detail': [
          {
            'authorization': '[redacted]',
            'apiKey': '[redacted]',
            'password': '[redacted]',
            'refresh_token': '[redacted]',
          },
          'recall Bearer [redacted]',
          longDetail,
        ],
        'metadata': {'attempt': 2},
      });
    });
  }

  for (final protocol in TranslationProtocol.values) {
    test('opt-in logs failed ${protocol.name} output only', () async {
      var enabled = false;
      const text =
          'Partial translation\nBearer test-key\n'
          r'{"password":"private\"password","access_token":'
          '\n"private-token"}';
      const redacted =
          'Partial translation\nBearer [redacted]\n'
          '{"password":"[redacted]","access_token":\n"[redacted]"}';
      var response = _responseWithOutput(protocol, text);
      final api = TranslationApiClient.withSystemPrompt(
        readSystemPrompt: () => TranslationApiClient.defaultSystemPrompt,
        readLogOutputOnError: () => enabled,
        client: MockClient((_) async => response),
      );

      final disabledLogs = TranslationTestLogs();
      await expectLater(
        _translate(api, protocol: protocol),
        throwsA(isA<FormatException>()),
      );
      expect(
        disabledLogs.warnings.single,
        isNot(contains('Partial translation')),
      );
      expect(disabledLogs.errors, isEmpty);

      enabled = true;
      for (final truncated in [false, true]) {
        final logs = TranslationTestLogs();
        response = _responseWithOutput(protocol, text, truncated: truncated);
        await expectLater(
          _translate(api, protocol: protocol),
          throwsA(
            truncated && protocol == TranslationProtocol.anthropicMessages
                ? isA<TranslationProtocolException>()
                : isA<FormatException>(),
          ),
        );
        final warning = logs.warnings.single;
        expect(
          warning,
          contains(
            truncated ? 'response truncated' : 'Invalid translation JSON',
          ),
        );
        expect(warning, endsWith('\nModel output:\n$redacted'));
        expect(warning, isNot(contains('private response metadata')));
        expect(warning, isNot(contains('private reasoning')));
        expect(logs.errors, isEmpty);
      }

      final successLogs = TranslationTestLogs();
      response = _successResponse(protocol);
      await _translate(api, protocol: protocol);
      expect(successLogs.warnings, isEmpty);
      expect(successLogs.errors, isEmpty);
    });
  }

  test('opt-in keeps non-JSON HTTP errors to the summary', () async {
    final logs = TranslationTestLogs();
    final api = TranslationApiClient.withSystemPrompt(
      readSystemPrompt: () => TranslationApiClient.defaultSystemPrompt,
      readLogOutputOnError: () => true,
      client: MockClient(
        (_) async => http.Response('<html>Private proxy page</html>', 502),
      ),
    );

    await expectLater(
      _translate(api, protocol: TranslationProtocol.responses),
      throwsA(isA<TranslationHttpException>()),
    );
    expect(logs.warnings.single, endsWith('\nHTTP 502'));
    expect(logs.errors, isEmpty);
  });

  for (final (protocol, body, reason) in [
    (
      TranslationProtocol.chatCompletions,
      {
        'choices': [
          {'finish_reason': 'length'},
        ],
      },
      'response truncated',
    ),
    (
      TranslationProtocol.responses,
      {
        'output': [
          {
            'content': [
              {'type': 'refusal', 'refusal': 'private explanation'},
            ],
          },
        ],
      },
      'provider refused',
    ),
    (
      TranslationProtocol.responses,
      {'code': 429, 'message': 'Quota exhausted', 'data': 'private'},
      'Quota exhausted',
    ),
  ]) {
    test('HTTP 200 reports $reason without exposing output', () async {
      final logs = TranslationTestLogs();
      final api = TranslationApiClient(
        MockClient((_) async => http.Response(jsonEncode(body), 200)),
      );
      await expectLater(
        _translate(api, protocol: protocol),
        throwsA(isA<TranslationProtocolException>()),
      );
      expect(logs.errors, isEmpty);
      expect(logs.warnings.single, contains(reason));
      expect(logs.warnings.single, isNot(contains('private')));
    });
  }

  test('opt-in logs the visible refusal text', () async {
    final logs = TranslationTestLogs();
    final api = TranslationApiClient.withSystemPrompt(
      readSystemPrompt: () => TranslationApiClient.defaultSystemPrompt,
      readLogOutputOnError: () => true,
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'output': [
              {
                'type': 'message',
                'content': [
                  {'type': 'refusal', 'refusal': 'Cannot translate test-key'},
                ],
              },
            ],
          }),
          200,
        ),
      ),
    );

    await expectLater(
      _translate(api, protocol: TranslationProtocol.responses),
      throwsA(isA<TranslationProtocolException>()),
    );
    expect(logs.warnings.single, contains('provider refused'));
    expect(
      logs.warnings.single,
      endsWith('\nModel output:\nCannot translate [redacted]'),
    );
    expect(logs.errors, isEmpty);
  });

  for (final (error, detail) in <(Object, String)>[
    (TimeoutException('private'), 'TimeoutException'),
    (const SocketException('Failed host lookup'), 'Failed host lookup'),
    (const HandshakeException('TLS failed'), 'TLS failed'),
    (http.ClientException('offline test-key waves'), 'offline'),
    (StateError('private'), 'StateError'),
  ]) {
    test('network errors retain $detail without exposing data', () async {
      final logs = TranslationTestLogs();
      final api = TranslationApiClient(MockClient((_) async => throw error));
      await expectLater(
        _translate(api, protocol: TranslationProtocol.responses),
        throwsA(isA<TranslationHttpException>()),
      );
      expect(logs.errors, isEmpty);
      final log = logs.warnings.single;
      expect(log, contains(detail));
      expect(log, isNot(contains('private')));
      expect(log, isNot(contains('test-key')));
      expect(log, isNot(contains('waves')));
    });
  }

  test('a malformed batch logs each attempt once before recovery', () async {
    final logs = TranslationTestLogs();
    var attempts = 0;
    final api = TranslationApiClient(
      MockClient((_) async {
        attempts++;
        if (attempts == 1) return http.Response('private body', 200);
        if (attempts == 2) {
          return http.Response(
            jsonEncode({'output_text': 'private text'}),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'output_text': jsonEncode({
              'translations': [
                for (var i = 0; i < 5; i++) {'id': '$i', 'text': 'ok'},
              ],
            }),
          }),
          200,
        );
      }),
    );
    const key = TranslationBatchKey(
      roomId: '!private:test',
      providerId: 'provider-id',
      protocol: TranslationProtocol.responses,
      model: 'example-model',
      sourceLanguage: 'auto',
      targetLanguage: 'en',
      promptRevision: 1,
      runtimeRevision: 1,
    );
    final batcher = TranslationBatcher(
      settings: (_) => const TranslationBatchSettings(mergeWindowMs: 0),
      sender: (_, messages, _) =>
          _translate(api, protocol: key.protocol, messages: messages),
    );
    addTearDown(batcher.dispose);
    final results = await Future.wait([
      for (var i = 0; i < 5; i++)
        batcher.add(
          key,
          TranslationBatchTask(
            requestId: '$i',
            source: 'private source $i',
            isValid: () => true,
          ),
        ),
    ]);
    expect(results, List.filled(5, 'ok'));
    expect(attempts, 3);
    expect(logs.errors, isEmpty);
    final warnings = logs.warnings;
    expect(warnings, hasLength(2));
    expect(warnings, everyElement(contains('Messages: 5')));
    expect(warnings.join(), contains('Invalid provider response'));
    expect(warnings.join(), contains('Invalid translation JSON'));
    expect(warnings.join(), isNot(contains('private')));
  });

  for (final protocol in TranslationProtocol.values) {
    test('${protocol.name} translates a streamed response', () async {
      final response = _sseSuccess(protocol, text: '你好 🌏');
      final api = TranslationApiClient(
        MockClient.streaming(
          (_, _) async => _streamedResponse(
            Stream.fromIterable(utf8.encode(response).map((byte) => [byte])),
            sse: true,
          ),
        ),
      );

      expect(await _translate(api, protocol: protocol), {'opaque-id': '你好 🌏'});
    });
  }

  test('a non-streaming request can receive SSE', () async {
    final api = TranslationApiClient(
      MockClient.streaming((request, body) async {
        expect(request.headers, isNot(contains('accept')));
        final json =
            jsonDecode(await utf8.decoder.bind(body).join())
                as Map<String, Object?>;
        expect(json, isNot(contains('stream')));
        return _streamedResponse(
          Stream.value(utf8.encode(_sseSuccess(TranslationProtocol.responses))),
          sse: true,
        );
      }),
    );

    expect(
      await _translate(
        api,
        protocol: TranslationProtocol.responses,
        streamResponses: false,
      ),
      {'opaque-id': 'waves'},
    );
  });

  test('provider stream errors do not log raw event data', () async {
    final logs = TranslationTestLogs();
    final api = TranslationApiClient.withSystemPrompt(
      readSystemPrompt: () => TranslationApiClient.defaultSystemPrompt,
      readLogOutputOnError: () => true,
      client: MockClient.streaming(
        (_, _) async => _streamedResponse(
          Stream.value(
            utf8.encode(
              'event: error\r\n'
              'data: {"error":{"message":"private test-key"}}\r\n\r\n',
            ),
          ),
          sse: true,
        ),
      ),
    );

    await expectLater(
      _translate(api, protocol: TranslationProtocol.responses),
      throwsA(isA<TranslationProtocolException>()),
    );
    expect(logs.warnings.single, contains('streaming error'));
    expect(logs.warnings.single, isNot(contains('private')));
    expect(logs.warnings.single, isNot(contains('test-key')));
  });

  test(
    'an interrupted SSE response does not return a partial translation',
    () async {
      final output = jsonEncode(_translations);
      final chunk = _sseData({
        'choices': [
          {
            'index': 0,
            'delta': {'content': output},
          },
        ],
      });
      final api = TranslationApiClient(
        MockClient.streaming(
          (_, _) async =>
              _streamedResponse(Stream.value(utf8.encode(chunk)), sse: true),
        ),
      );

      await expectLater(
        _translate(api, protocol: TranslationProtocol.chatCompletions),
        throwsA(isA<TranslationProtocolException>()),
      );
    },
  );

  test('streaming requests time out before response headers', () async {
    final clock = _ResponseTimeoutClock();
    final headers = Completer<http.StreamedResponse>();
    late Future<void> abortTrigger;
    final api = TranslationApiClient(
      MockClient.streaming((request, _) {
        abortTrigger = (request as http.AbortableRequest).abortTrigger!;
        return headers.future;
      }),
    );
    final result = clock.translate(api);
    final failure = expectLater(
      result.timeout(_streamTestDeadline),
      throwsA(
        isA<TranslationHttpException>().having(
          (error) => error.diagnosticDetails,
          'diagnostic details',
          contains('Operation timed out'),
        ),
      ),
    );

    expect(clock.current?.isActive, isTrue);
    clock.elapse(_streamResponseTimeout);
    await failure;
    await abortTrigger.timeout(_streamTestDeadline);
    headers.complete(_streamedResponse(const Stream.empty()));
  });

  for (final sse in [false, true]) {
    test('${sse ? 'SSE' : 'JSON'} response chunks reset the timeout', () async {
      final clock = _ResponseTimeoutClock();
      final bodyListening = Completer<void>();
      final stream = StreamController<List<int>>(
        onListen: bodyListening.complete,
      );
      final api = TranslationApiClient(
        MockClient.streaming(
          (_, _) async => _streamedResponse(stream.stream, sse: sse),
        ),
      );
      final result = clock.translate(api);
      await bodyListening.future.timeout(_streamTestDeadline);

      expect(clock.current?.isActive, sse);
      if (!sse) clock.elapse(const Duration(seconds: 2));
      final heartbeat = utf8.encode(sse ? ': keep-alive\n\n' : '\n');
      for (var index = 0; index < 2; index++) {
        final previous = clock.current;
        final next = clock.nextTimer;
        stream.add(heartbeat);
        await next.timeout(_streamTestDeadline);
        expect(previous?.isActive ?? false, isFalse);
        expect(clock.current?.isActive, isTrue);
        clock.elapse(const Duration(milliseconds: 750));
        expect(clock.current?.isActive, isTrue);
      }
      stream.add(
        sse
            ? utf8.encode(_sseSuccess(TranslationProtocol.responses))
            : _successResponse(TranslationProtocol.responses).bodyBytes,
      );
      await Future.wait([
        expectLater(
          result.timeout(_streamTestDeadline),
          completion({'opaque-id': 'waves'}),
        ),
        stream.close().timeout(_streamTestDeadline),
      ]);
      expect(clock.current?.isActive, isFalse);
    });
  }

  test('JSON can wait for response headers with SSE disabled', () async {
    final clock = _ResponseTimeoutClock();
    final headers = Completer<http.StreamedResponse>();
    final api = TranslationApiClient(
      MockClient.streaming((_, _) => headers.future),
    );
    final result = clock.translate(api, streamResponses: false);
    final check = expectLater(
      result.timeout(_streamTestDeadline),
      completion({'opaque-id': 'waves'}),
    );

    expect(clock.current, isNull);
    clock.elapse(const Duration(seconds: 2));
    headers.complete(
      _streamedResponse(
        Stream.value(_successResponse(TranslationProtocol.responses).bodyBytes),
      ),
    );
    await check;
    expect(clock.current?.isActive, isFalse);
  });

  test('SSE response headers do not reset the timeout', () async {
    final clock = _ResponseTimeoutClock();
    final headers = Completer<http.StreamedResponse>();
    final bodyListening = Completer<void>();
    final body = StreamController<List<int>>(onListen: bodyListening.complete);
    final api = TranslationApiClient(
      MockClient.streaming((_, _) => headers.future),
    );
    final result = clock.translate(api);
    final check = expectLater(
      result.timeout(_streamTestDeadline),
      throwsA(isA<TranslationHttpException>()),
    );

    final first = clock.current;
    expect(first?.isActive, isTrue);
    clock.elapse(const Duration(milliseconds: 750));
    headers.complete(_streamedResponse(body.stream, sse: true));
    await bodyListening.future.timeout(_streamTestDeadline);
    expect(clock.current, same(first));
    clock.elapse(const Duration(milliseconds: 250));
    await check;
    await body.close().timeout(_streamTestDeadline);
  });

  test('JSON body stalls time out after the first response chunk', () async {
    final clock = _ResponseTimeoutClock();
    final bodyListening = Completer<void>();
    final stream = StreamController<List<int>>(
      onListen: bodyListening.complete,
    );
    final api = TranslationApiClient(
      MockClient.streaming((_, _) async => _streamedResponse(stream.stream)),
    );
    final result = clock.translate(api);
    final check = expectLater(
      result.timeout(_streamTestDeadline),
      throwsA(isA<TranslationHttpException>()),
    );

    await bodyListening.future.timeout(_streamTestDeadline);
    expect(clock.current?.isActive, isFalse);
    final next = clock.nextTimer;
    stream.add(utf8.encode('\n'));
    await next.timeout(_streamTestDeadline);
    clock.elapse(_streamResponseTimeout);
    await check;
    await stream.close().timeout(_streamTestDeadline);
  });

  test('short messages preserve status and credential filtering', () {
    final result = translationHttpResponseDetails(
      http.Response(
        jsonEncode({'error': 'r\nAuthorization: Basic xyz123'}),
        429,
      ),
      secrets: ['4', 'r', 'a', 'e', 'd'],
    );
    expect(result, startsWith('HTTP 429\n[redacted]\n'));
    expect(result, isNot(contains('xyz123')));
    expect(result.length, lessThan(150));
  });

  test('diagnostic formatting bounds text and omits decoder source', () {
    const secret = 'secret/with"quotes';
    final json = jsonEncode(secret);
    final escaped = json.substring(1, json.length - 1);
    final diagnostic = sanitizeTranslationDiagnostic(
      '$secret ${Uri.encodeComponent(secret)} $escaped\n'
      'Authorization: Basic private-basic-credentials\n'
      '${List.filled(5000, 'x').join()}',
      secrets: [secret],
    );
    expect(diagnostic.length, lessThanOrEqualTo(4096));
    for (final value in [secret, Uri.encodeComponent(secret), escaped]) {
      expect(diagnostic, isNot(contains(value)));
    }
    expect(diagnostic, isNot(contains('private-basic-credentials')));
    expect(
      translationErrorDetails(
        const FormatException('bad response', 'private response source'),
      ),
      isNot(contains('private response source')),
    );
  });
}

const _translations = {
  'translations': [
    {'id': 'opaque-id', 'text': 'waves'},
  ],
};

const _streamResponseTimeout = Duration(seconds: 1);
const _streamTestDeadline = Duration(seconds: 3);

// Advance the request timer while the response stream uses real microtasks.
class _ResponseTimeoutClock {
  Duration _now = Duration.zero;
  _ResponseTimer? current;
  Completer<void>? _next;

  Future<void> get nextTimer => (_next ??= Completer<void>()).future;

  Future<Map<String, String>> translate(
    TranslationApiClient api, {
    bool streamResponses = true,
  }) => runZoned(
    () => _translate(
      api,
      protocol: TranslationProtocol.responses,
      streamResponses: streamResponses,
      responseTimeoutSeconds: _streamResponseTimeout.inSeconds,
    ),
    zoneSpecification: ZoneSpecification(
      createTimer: (_, parent, zone, duration, callback) {
        if (duration != _streamResponseTimeout) {
          return parent.createTimer(zone, duration, callback);
        }
        final timer = current = _ResponseTimer(_now + duration, callback);
        _next?.complete();
        _next = null;
        return timer;
      },
    ),
  );

  void elapse(Duration duration) {
    _now += duration;
    final timer = current;
    if (timer != null && timer.isActive && timer.deadline <= _now) {
      timer.fire();
    }
  }
}

class _ResponseTimer implements Timer {
  final Duration deadline;
  final void Function() _callback;

  @override
  bool isActive = true;

  @override
  int tick = 0;

  _ResponseTimer(this.deadline, this._callback);

  void fire() {
    isActive = false;
    tick = 1;
    _callback();
  }

  @override
  void cancel() => isActive = false;
}

http.StreamedResponse _streamedResponse(
  Stream<List<int>> stream, {
  bool sse = false,
}) => http.StreamedResponse(
  stream,
  200,
  headers: {
    'content-type': sse
        ? 'Text/Event-Stream; charset=utf-8'
        : 'application/json',
  },
);

String _sseData(Map<String, Object?> event) =>
    'data: ${jsonEncode(event)}\r\n\r\n';

String _sseSuccess(TranslationProtocol protocol, {String text = 'waves'}) {
  final output = jsonEncode({
    'translations': [
      {'id': 'opaque-id', 'text': text},
    ],
  });
  final middle = output.indexOf('"text"');
  return switch (protocol) {
    TranslationProtocol.chatCompletions =>
      _sseData({
            'choices': [
              {
                'index': 0,
                'delta': {'content': output.substring(0, middle)},
              },
            ],
          }) +
          _sseData({
            'choices': [
              {
                'index': 0,
                'delta': {'content': output.substring(middle)},
                'finish_reason': 'stop',
              },
            ],
          }),
    TranslationProtocol.responses =>
      'event: response.completed\r\n'
          'data: {"type":"response.completed",\r\n'
          'data: "response":{"output_text":${jsonEncode(output)}}}\r\n\r\n',
    TranslationProtocol.anthropicMessages =>
      _sseData({
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'thinking', 'thinking': 'ignored'},
          }) +
          _sseData({
            'type': 'content_block_start',
            'index': 1,
            'content_block': {
              'type': 'text',
              'text': output.substring(0, middle),
            },
          }) +
          _sseData({
            'type': 'content_block_delta',
            'index': 1,
            'delta': {'type': 'text_delta', 'text': output.substring(middle)},
          }) +
          _sseData({
            'type': 'message_delta',
            'delta': {'stop_reason': 'end_turn'},
          }) +
          _sseData({'type': 'message_stop'}),
  };
}

http.Response _successResponse(
  TranslationProtocol protocol, {
  Map<String, Object?> translations = _translations,
}) => _responseWithOutput(protocol, jsonEncode(translations));

http.Response _responseWithOutput(
  TranslationProtocol protocol,
  String text, {
  bool truncated = false,
}) {
  final splitAt = text.length ~/ 2;
  final textBlocks = truncated
      ? [text.substring(0, splitAt), text.substring(splitAt)]
      : [text];
  return http.Response(
    jsonEncode({
      'id': 'private response metadata',
      ...switch (protocol) {
        TranslationProtocol.chatCompletions => {
          'choices': [
            {
              if (truncated) 'finish_reason': 'length',
              'message': {'content': text},
            },
          ],
        },
        TranslationProtocol.responses => {
          if (truncated) 'status': 'incomplete',
          if (truncated) 'incomplete_details': {'reason': 'max_output_tokens'},
          'output': [
            {
              'type': 'message',
              'content': [
                for (final block in textBlocks)
                  {'type': 'output_text', 'text': block},
              ],
            },
            {
              'type': 'reasoning',
              'content': [
                {'type': 'reasoning_text', 'text': 'private reasoning'},
              ],
            },
          ],
        },
        TranslationProtocol.anthropicMessages => {
          'stop_reason': truncated ? 'max_tokens' : 'end_turn',
          'content': [
            {'type': 'thinking', 'thinking': 'private reasoning'},
            for (final block in textBlocks) {'type': 'text', 'text': block},
          ],
        },
      },
    }),
    200,
  );
}

Future<Map<String, String>> _translate(
  TranslationApiClient apiClient, {
  required TranslationProtocol protocol,
  TranslationReasoningEffort effort = TranslationReasoningEffort.unspecified,
  bool streamResponses = true,
  int responseTimeoutSeconds =
      TranslationProviderConfig.defaultResponseTimeoutSeconds,
  Map<String, TranslationRequestMessage> messages = const {
    'opaque-id': TranslationRequestMessage(text: 'waves'),
  },
}) => apiClient.translate(
  provider: TranslationProviderConfig(
    id: 'provider-id',
    name: 'Example',
    endpoint: Uri.parse('https://example.test/v1'),
    useFullEndpoint: false,
    protocol: protocol,
    model: 'example-model',
    reasoningEffort: effort,
    streamResponses: streamResponses,
    responseTimeoutSeconds: responseTimeoutSeconds,
  ),
  apiKey: ' test-key ',
  messages: messages,
  sourceLanguage: 'auto',
  targetLanguage: 'en',
);

void _expectTranslationSchema(Object? value) {
  expect(value, isA<Map<String, Object?>>());
  final schema = value! as Map<String, Object?>;
  expect(schema['type'], 'object');
  expect(schema['additionalProperties'], isFalse);
  expect(schema['required'], ['translations']);
  final translations =
      (schema['properties']! as Map<String, Object?>)['translations']!
          as Map<String, Object?>;
  expect(translations['type'], 'array');
  final item = translations['items']! as Map<String, Object?>;
  expect(item['additionalProperties'], isFalse);
  expect(item['required'], ['id', 'text']);
}
