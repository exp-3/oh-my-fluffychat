// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:flutter/services.dart';

import 'translation_models.dart';
import 'translation_roaming_models.dart';

class TranslationProviderClipboard {
  static const _format = 'oh-my-fluffychat/translation-provider';
  static const _version = 1;

  final TranslationProviderConfig provider;
  final String authentication;
  final String preSharedKey;

  const TranslationProviderClipboard({
    required this.provider,
    this.authentication = '',
    this.preSharedKey = '',
  });

  String encode() {
    final payload = provider.toJson()
      ..remove('id')
      ..remove('priority');
    final credentials = {
      if (authentication.isNotEmpty)
        _authenticationField(provider): authentication,
      if (provider.isCache && preSharedKey.isNotEmpty)
        'pre_shared_key': preSharedKey,
    };
    return const JsonEncoder.withIndent('  ').convert({
      'format': _format,
      'version': _version,
      'provider': payload,
      if (credentials.isNotEmpty) 'credentials': credentials,
    });
  }

  static TranslationProviderClipboard? tryDecode(String? text) {
    if (text == null || text.isEmpty) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, Object?> || decoded['format'] != _format) {
        return null;
      }
      final version = decoded['version'];
      final payload = decoded['provider'];
      if (version is! int ||
          version != _version ||
          payload is! Map<String, Object?>) {
        return null;
      }
      final provider = TranslationProviderConfig.tryFromJson({
        ...payload,
        'id': 'clipboard',
        'priority': null,
      });
      if (provider == null) return null;
      final credentials = decoded['credentials'];
      if (credentials == null) {
        return TranslationProviderClipboard(provider: provider);
      }
      if (credentials is! Map<String, Object?>) return null;
      return TranslationProviderClipboard(
        provider: provider,
        authentication:
            credentials[_authenticationField(provider)] as String? ?? '',
        preSharedKey: provider.isCache
            ? credentials['pre_shared_key'] as String? ?? ''
            : '',
      );
    } catch (_) {
      return null;
    }
  }

  static Future<TranslationProviderClipboard?> read() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      return tryDecode(data?.text);
    } catch (_) {
      return null;
    }
  }

  static String _authenticationField(TranslationProviderConfig provider) =>
      switch (provider.apiType.cacheType) {
        TranslationRoamingType.redis => 'redis_password',
        TranslationRoamingType.upstash => 'rest_token',
        null => 'api_key',
      };
}
