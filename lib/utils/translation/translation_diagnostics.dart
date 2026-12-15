// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' show Logs;

abstract interface class TranslationDiagnosticException implements Exception {
  String? get diagnosticDetails;
}

void logTranslationCacheFailure(String operation, Object error) {
  const descriptions = {
    'Translation cache key unavailable',
    'Translation cache disappeared',
    'Translation cache reference owner missing',
    'Translation cache archive upgrade required',
    'Main database password unavailable',
  };
  final reason = error is StateError && descriptions.contains(error.message)
      ? error.message
      : error.runtimeType.toString();
  Logs().e('[Translation] Local cache $operation failed: $reason');
}

/// Removes credentials before bounding text so a cut cannot expose a secret.
String sanitizeTranslationDiagnostic(
  String text, {
  Iterable<String> secrets = const [],
}) => boundTranslationDiagnostic(
  sanitizeTranslationOutput(text, secrets: secrets),
);

String sanitizeTranslationResponseJson(
  Object? response, {
  required Iterable<String> secrets,
}) {
  Object? redact(Object? value) => switch (value) {
    Map<String, Object?>() => {
      for (final entry in value.entries)
        sanitizeTranslationOutput(
          entry.key,
          secrets: secrets,
        ): _credentialKey.hasMatch(entry.key.trim())
            ? '[redacted]'
            : redact(entry.value),
    },
    List<Object?>() => value.map(redact).toList(growable: false),
    String() => sanitizeTranslationOutput(value, secrets: secrets),
    num() when secrets.contains(value.toString()) => '[redacted]',
    _ => value,
  };
  return jsonEncode(redact(response));
}

String sanitizeTranslationOutput(
  String text, {
  required Iterable<String> secrets,
}) {
  final printable = text.replaceAll(
    RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]'),
    '',
  );
  // Short messages can otherwise break header names before they are filtered.
  var result = _maskCredentials(printable);
  final sensitive = <String>{};
  for (final value in secrets) {
    if (value.isEmpty) continue;
    for (final secret in {value, value.trim()}) {
      if (secret.isEmpty) continue;
      final json = jsonEncode(secret);
      sensitive.addAll([
        secret,
        if (result != printable && printable.contains(secret))
          _maskCredentials(secret),
        Uri.encodeComponent(secret),
        json.substring(1, json.length - 1),
      ]);
    }
  }
  final ordered = sensitive.toList()
    ..sort((first, second) => second.length.compareTo(first.length));
  // A batch can contain single letters that would match the replacement itself.
  for (final secret in ordered) {
    result = result.replaceAll(secret, '\x00');
  }
  return result.replaceAll('\x00', '[redacted]');
}

const _credentialHeader = r'(?:proxy[-_ ]?)?authorization|(?:set[-_ ]?)?cookie';
const _credentialField =
    r'(?:x[-_ ]?)?api[-_ ]?key|password|passwd|'
    r'(?:(?:access|refresh|id|auth|bearer|session)[-_ ]?)?token|'
    r'(?:client[-_ ]?)?secret|'
    r'pre[-_ ]?shared[-_ ]?key|private[-_ ]?key';
const _quotedCredential =
    r'''"(?:\\[\s\S]|[^"\\])*"?|'(?:\\[\s\S]|[^'\\])*'?''';
final _credentialKey = RegExp(
  '^(?:$_credentialHeader|$_credentialField)\$',
  caseSensitive: false,
);
final _credentialHeaderAssignment = RegExp(
  '(\\b(?:$_credentialHeader)'
  r'''["']?\s*[:=]\s*)('''
  '$_quotedCredential'
  r'|[^\r\n]+)',
  caseSensitive: false,
);
final _credentialAssignment = RegExp(
  '(\\b(?:$_credentialField)'
  r'''["']?\s*[:=]\s*)('''
  '$_quotedCredential'
  r'|(?:(?:bearer|basic)[ \t]+)?[^\s,;}\]]+)',
  caseSensitive: false,
);

String _redactCredentialValue(Match match) {
  final prefix = match[1]!;
  final value = match[2]!;
  final quote = value[0];
  if (quote != '"' && quote != "'") return '$prefix[redacted]';
  final closingQuote = value.length > 1 && value.endsWith(quote) ? quote : '';
  return '$prefix$quote[redacted]$closingQuote';
}

String _maskCredentials(String text) {
  var result = text.replaceAllMapped(
    RegExp(r'''[A-Za-z][A-Za-z0-9+.-]*://[^\s<>"')]+'''),
    (match) {
      final uri = Uri.tryParse(match[0]!);
      if (uri == null || !uri.hasAuthority) return '[redacted URL]';
      if (uri.userInfo.isEmpty && !uri.hasQuery && !uri.hasFragment) {
        return match[0]!;
      }
      return uri.replace(userInfo: '', query: '', fragment: '').toString();
    },
  );
  result = result.replaceAllMapped(
    _credentialHeaderAssignment,
    _redactCredentialValue,
  );
  result = result.replaceAllMapped(
    _credentialAssignment,
    _redactCredentialValue,
  );
  return result.replaceAllMapped(
    RegExp(
      r'''(\bBearer\s+)(?!\[redacted\])[^\s,"';}\]]+''',
      caseSensitive: false,
    ),
    (match) => '${match[1]}[redacted]',
  );
}

String boundTranslationDiagnostic(String text, {int maximumLength = 4096}) =>
    text.length > maximumLength
    ? '${text.substring(0, maximumLength - 1)}…'
    : text;

/// Never falls back to arbitrary exception strings, which may contain a body.
String translationErrorDetails(
  Object error, {
  Iterable<String> secrets = const [],
}) {
  final description = switch (error) {
    TranslationDiagnosticException() =>
      error.diagnosticDetails ?? error.toString(),
    http.ClientException() => '${error.runtimeType}: ${error.message}',
    SocketException() =>
      'SocketException: ${error.message}'
          '${error.osError == null ? '' : '\n${error.osError}'}',
    TlsException() =>
      '${error.runtimeType}: ${error.message}'
          '${error.osError == null ? '' : '\n${error.osError}'}',
    HttpException() => 'HttpException: ${error.message}',
    TimeoutException() => 'TimeoutException: Operation timed out',
    FormatException() => 'FormatException: Invalid response format',
    _ => error.runtimeType.toString(),
  };
  return sanitizeTranslationDiagnostic(description, secrets: secrets);
}

/// Extracts only named error fields; HTML and other response bodies stay private.
String translationHttpResponseDetails(
  http.Response response, {
  Iterable<String> secrets = const [],
}) {
  final lines = <String>[];
  // Large proxy pages are not useful diagnostic objects and need not be parsed.
  if (response.bodyBytes.length <= 65536) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, Object?>) {
        final error = decoded['error'];
        switch (error) {
          case String():
            lines.add(error);
          case Map<String, Object?>():
            for (final field in ['message', 'code', 'type']) {
              final value = error[field];
              if (value is String || value is num) lines.add('$field: $value');
            }
        }
        for (final field in ['message', 'code', 'type']) {
          final value = decoded[field];
          if (value is String || value is num) lines.add('$field: $value');
        }
      }
    } on FormatException {
      // Do not include the decoder exception, which can echo the response body.
    }
  }
  final status = 'HTTP ${response.statusCode}';
  if (lines.isEmpty) return status;
  final details = sanitizeTranslationDiagnostic(
    lines.join('\n'),
    secrets: secrets,
  );
  return boundTranslationDiagnostic('$status\n$details');
}
