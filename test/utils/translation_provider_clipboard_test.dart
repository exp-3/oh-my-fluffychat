// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_provider_clipboard.dart';
import 'package:fluffychat/utils/translation/translation_roaming_models.dart';
import 'package:flutter_test/flutter_test.dart';

final _model = TranslationProviderConfig(
  id: 'original-provider-id',
  name: 'Example model',
  endpoint: Uri.parse('https://provider.example.test/v1'),
  useFullEndpoint: false,
  protocol: TranslationProtocol.responses,
  model: 'example-model',
  purpose: TranslationProviderPurpose.input,
  priority: 3,
);

const _redis = TranslationProviderConfig.cache(
  id: 'original-redis-id',
  name: 'Example Redis',
  cacheConfig: TranslationRoamingConfig(host: 'redis.example.test'),
  enabled: false,
);

const _upstash = TranslationProviderConfig.cache(
  id: 'original-upstash-id',
  name: 'Example Upstash',
  cacheConfig: TranslationRoamingConfig(
    type: TranslationRoamingType.upstash,
    endpoint: 'https://upstash.example.test',
    readOnly: true,
  ),
);

void main() {
  test('metadata exports omit local identity, order, and credentials', () {
    for (final provider in [_model, _redis, _upstash]) {
      final clipboard = TranslationProviderClipboard(provider: provider);
      final text = clipboard.encode();
      final json = jsonDecode(text) as Map<String, Object?>;
      final metadata = provider.toJson()
        ..remove('id')
        ..remove('priority');

      expect(json.containsKey('credentials'), isFalse);
      expect(json['provider'], metadata);
      final imported = TranslationProviderClipboard.tryDecode(text)!;
      expect(imported.encode(), text);
      expect(imported.authentication, isEmpty);
      expect(imported.preSharedKey, isEmpty);
    }
  });

  test('credential exports only contain fields for the provider type', () {
    for (final (provider, field) in [
      (_model, 'api_key'),
      (_redis, 'redis_password'),
      (_upstash, 'rest_token'),
    ]) {
      const authentication = ' example authentication ';
      const preSharedKey = 'example-psk';
      final text = TranslationProviderClipboard(
        provider: provider,
        authentication: authentication,
        preSharedKey: preSharedKey,
      ).encode();

      final json = jsonDecode(text) as Map<String, Object?>;
      expect(json['credentials'], {
        field: authentication,
        if (provider.isCache) 'pre_shared_key': preSharedKey,
      });
      final imported = TranslationProviderClipboard.tryDecode(text)!;
      expect(imported.authentication, authentication);
      expect(imported.preSharedKey, provider.isCache ? preSharedKey : '');
    }
  });

  test('unrecognized, invalid, or unsupported exports are ignored', () {
    final valid = TranslationProviderClipboard(provider: _model).encode();
    final json = jsonDecode(valid) as Map<String, Object?>;
    for (final invalid in [
      null,
      '',
      'not JSON',
      jsonEncode(_model.toJson()),
      jsonEncode({...json, 'format': 'another-app'}),
      jsonEncode({...json, 'version': 2}),
      jsonEncode({
        ...json,
        'provider': {'name': 'Missing endpoint'},
      }),
      jsonEncode({
        ...json,
        'credentials': {'api_key': 123},
      }),
    ]) {
      expect(TranslationProviderClipboard.tryDecode(invalid), isNull);
    }
  });
}
