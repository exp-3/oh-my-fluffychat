// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

part of 'translation_roaming.dart';

final class UpstashCacheTranslationProvider extends TranslationRoamingService {
  UpstashCacheTranslationProvider({
    required super.config,
    required super.secrets,
    super.readState,
  }) : assert(config.type == TranslationRoamingType.upstash),
       super._(createStore: _openStore);

  static TranslationRoamingStore _openStore(
    TranslationRoamingConfig config,
    TranslationRoamingSecrets secrets,
  ) => RestTranslationRoamingStore(
    endpoint: Uri.parse(config.endpoint.trim()),
    token: secrets.restToken,
  );
}
