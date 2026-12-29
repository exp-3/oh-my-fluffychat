// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

part of 'translation_roaming.dart';

final class RedisCacheTranslationProvider extends TranslationRoamingService {
  RedisCacheTranslationProvider({
    required super.config,
    required super.secrets,
    super.readState,
  }) : assert(config.type == TranslationRoamingType.redis),
       super._(createStore: _openStore);

  static TranslationRoamingStore _openStore(
    TranslationRoamingConfig config,
    TranslationRoamingSecrets secrets,
  ) => NativeTranslationRoamingStore(config, secrets.redisPassword);
}
