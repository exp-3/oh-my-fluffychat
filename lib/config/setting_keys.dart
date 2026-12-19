// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:async/async.dart';
import 'package:fluffychat/utils/legacy_migration.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/translation/translation_api_client.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:managed_configurations/managed_configurations.dart';
import 'package:matrix/matrix_api_lite/utils/logs.dart';
import 'package:shared_preferences/shared_preferences.dart';

final ValueNotifier<bool> messageBubbleGradientNotifier = ValueNotifier(true);
final ValueNotifier<String> applicationNameNotifier = ValueNotifier(
  LegacyMigration.applicationDefault,
);

enum AppSettings<T> {
  textMessageMaxLength<int>('textMessageMaxLength', 16384),

  /// Max lines for unselected HTML/text bubbles; 0 = unlimited (no fade).
  messagePreviewMaxLines<int>('chat.fluffy.message_preview_max_lines', 50),
  audioRecordingNumChannels<int>('audioRecordingNumChannels', 1),
  audioRecordingAutoGain<bool>('audioRecordingAutoGain', true),
  audioRecordingEchoCancel<bool>('audioRecordingEchoCancel', false),
  audioRecordingNoiseSuppress<bool>('audioRecordingNoiseSuppress', true),
  audioRecordingBitRate<int>('audioRecordingBitRate', 64000),
  audioRecordingSamplingRate<int>('audioRecordingSamplingRate', 48000),
  showNoGoogle<bool>('chat.fluffy.show_no_google', false),
  unifiedPushRegistered<bool>('chat.fluffy.unifiedpush.registered', false),
  unifiedPushEndpoint<String>('chat.fluffy.unifiedpush.endpoint', ''),
  pushNotificationsGatewayUrl<String>(
    'pushNotificationsGatewayUrl',
    'https://push.fluffychat.im/_matrix/push/v1/notify',
  ),
  pushNotificationsPusherFormat<String>(
    'pushNotificationsPusherFormat',
    'event_id_only',
  ),
  renderHtml<bool>('chat.fluffy.renderHtml', true),
  messageBubbleGradient<bool>('chat.fluffy.message_bubble_gradient', true),
  fontSizeFactor<double>('chat.fluffy.font_size_factor', 1.0),
  fontFamily<String>('chat.fluffy.font_family', 'system'),
  hideRedactedEvents<bool>('chat.fluffy.hideRedactedEvents', false),
  hideUnknownEvents<bool>('chat.fluffy.hideUnknownEvents', true),
  autoplayImages<bool>('chat.fluffy.autoplay_images', true),
  compressImagesByDefault<bool>('chat.fluffy.compress_images_by_default', true),
  imageFormatPolicy<String>('chat.fluffy.image_format_policy', 'legacyOnly'),
  preferredImageFormat<String>('chat.fluffy.preferred_image_format', 'webp'),
  imageMaxDimension<int>('chat.fluffy.image_max_dimension', 1600),
  sendTypingNotifications<bool>('chat.fluffy.send_typing_notifications', true),
  sendPublicReadReceipts<bool>('chat.fluffy.send_public_read_receipts', true),
  swipeRightToLeftToReply<bool>('chat.fluffy.swipeRightToLeftToReply', true),
  sendOnEnter<bool>('chat.fluffy.send_on_enter', false),
  displayNavigationRail<bool>('chat.fluffy.display_navigation_rail', false),
  shareKeysWith<String>('chat.fluffy.share_keys_with_2', 'all'),
  noEncryptionWarningShown<bool>(
    'chat.fluffy.no_encryption_warning_shown',
    false,
  ),
  displayChatDetailsColumn('chat.fluffy.display_chat_details_column', false),
  // AppConfig-mirrored settings
  productName<String>(
    LegacyMigration.productNameKey,
    LegacyMigration.legacyProductDefault,
  ),
  applicationName<String>(
    LegacyMigration.applicationNameKey,
    LegacyMigration.applicationDefault,
  ),
  defaultHomeserver<String>('chat.fluffy.default_homeserver', 'matrix.org'),
  // colorSchemeSeed stored as ARGB int
  colorSchemeSeedInt<int>('chat.fluffy.color_scheme_seed', 0xFF5625BA),
  emojiSuggestionLocale<String>('emoji_suggestion_locale', ''),
  enableSoftLogout<bool>('chat.fluffy.enable_soft_logout', true),
  enableMatrixNativeOIDC<bool>('chat.fluffy.enable_matrix_native_oidc', true),
  presetHomeserver<String>('chat.fluffy.preset_homeserver', ''),
  welcomeText<String>('chat.fluffy.welcome_text', ''),
  website<String>('chat.fluffy.website_url', 'https://fluffychat.im'),
  logoUrl<String>(LegacyMigration.logoUrlKey, LegacyMigration.logoUrlDefault),
  privacyPolicy<String>(
    'chat.fluffy.privacy_policy_url',
    'https://fluffychat.im/privacy',
  ),
  tos<String>('chat.fluffy.tos_url', 'https://fluffychat.im/tos'),
  showSupportFluffyChat<bool>('chat.fluffy.show_support_fluffy_chat', true),
  sendTimelineEventTimeout<int>('chat.fluffy.send_timeline_event_timeout', 15),
  webNotificationSound<bool>('chat.fluffy.web_notification_sound', true),
  chatFilter<String>('chat.fluffy.chat_filter', 'allChats'),
  hideRoomsInSpaces<bool>('chat.fluffy.hideRoomsInSpaces', false),
  showThumbnailsInTimeline<bool>('chat.fluffy.showThumbnailsInTimeline', true),
  doubleTapToReact<bool>('chat.fluffy.double_tap_to_react', false),
  doubleTapReaction<String>('chat.fluffy.double_tap_reaction', '❤️'),
  benchmarksInLogs<bool>('chat.fluffy.benchmarks_in_logs', false),
  autoSendErrorReports<bool?>('chat.fluffy.auto_send_eror_reports', null),
  knownErrorHashes<List<String>>('chat.fluffy.known_crash_hashes', []),
  checkForUpdates<bool>('chat.fluffy.check_for_updates', true),
  latestReleaseApiUrl<String>(
    'chat.fluffy.latest_release_api_url',
    'https://api.github.com/repos/exp-3/oh-my-fluffychat/releases/latest',
  ),
  lastUpdateCheckDate<String>('chat.fluffy.last_update_check_date', ''),
  fallbackLiveKitInstance<String>('chat.fluffy.fallback_live_kit_instance', ''),
  roomCreationMaxInvite<int>('chat.fluffy.room_creation_max_invite', 10),
  translationSystemPrompt<String>(
    'chat.fluffy.translation.system_prompt',
    TranslationApiClient.defaultSystemPrompt,
  ),
  translationLogOutputOnError<bool>(
    'chat.fluffy.translation.log_output_on_error',
    false,
  ),
  translationPlaceholderScale<double>(
    'chat.fluffy.translation.placeholder_scale',
    1.0,
  ),
  translationPlaceholderMaxLines<int>(
    'chat.fluffy.translation.placeholder_max_lines',
    5,
  );

  final String key;
  final T _defaultValue;

  const AppSettings(this.key, this._defaultValue);

  static SharedPreferences get store => _store!;
  static SharedPreferences? _store;
  static Future<SharedPreferences>? _initializing;

  static Map<String, Object?>? _platformConfiguration;

  T get defaultValue {
    if (this == AppSettings.productName) return _defaultValue;
    final platformConfig = _normalizeValue(_platformConfiguration?[name]);
    if (platformConfig is T) return platformConfig;
    return _defaultValue;
  }

  T get value {
    final result = Result(() => _normalizeValue(AppSettings.store.get(key)));
    final storedValue = result.asValue?.value;
    if (storedValue != null && storedValue is T) {
      return storedValue as T;
    }
    if (result.isError || storedValue != null) {
      Logs().w('Invalid stored setting $key. Using the default value.');
    }
    return defaultValue;
  }

  Object? _normalizeValue(Object? candidate) {
    if (this == AppSettings.translationSystemPrompt &&
        candidate is String &&
        candidate.trim().isEmpty) {
      return null;
    }
    if (this is AppSettings<List<String>> &&
        candidate is List<Object?> &&
        candidate.every((item) => item is String)) {
      return List<String>.from(candidate);
    }
    return candidate;
  }

  T parseInput(String input) {
    Object? parsed;
    if (this is AppSettings<String>) {
      parsed = _normalizeValue(input);
    }
    if (this is AppSettings<int>) {
      final text = input.trim();
      if (RegExp(r'^-?[0-9]+$').hasMatch(text)) parsed = int.tryParse(text);
    }
    if (this is AppSettings<double>) parsed = double.tryParse(input.trim());
    if (this is AppSettings<bool?>) parsed = jsonDecode(input);
    if (this is AppSettings<List<String>>) {
      final Object? decoded = jsonDecode(input);
      if (decoded is List<Object?> && decoded.every((item) => item is String)) {
        parsed = List<String>.from(decoded);
      }
    }
    if (parsed is! T) {
      throw FormatException('Invalid input for $key');
    }
    return parsed;
  }

  Future<void> setItem(T nextValue) async {
    final saved = await switch (nextValue) {
      null => AppSettings.store.remove(key),
      final bool value => AppSettings.store.setBool(key, value),
      final String value => AppSettings.store.setString(key, value),
      final int value => AppSettings.store.setInt(key, value),
      final double value => AppSettings.store.setDouble(key, value),
      final List<String> value => AppSettings.store.setStringList(key, value),
      _ => throw ArgumentError('Unsupported setting type for $key'),
    };
    if (!saved) throw StateError('Unable to save setting $key');
    if (this == AppSettings.applicationName && nextValue is String) {
      applicationNameNotifier.value = nextValue;
    }
    if (this == AppSettings.messageBubbleGradient && nextValue is bool) {
      messageBubbleGradientNotifier.value = nextValue;
    }
  }

  static Future<void> reset({bool loadWebConfigFile = true}) async {
    for (final setting in AppSettings.values) {
      if (setting == AppSettings.productName) continue;
      await AppSettings.store.remove(setting.key);
    }
    applicationNameNotifier.value = AppSettings.applicationName.value;
    messageBubbleGradientNotifier.value =
        AppSettings.messageBubbleGradient.defaultValue;
    await init(loadWebConfigFile: loadWebConfigFile);
  }

  static Future<SharedPreferences> init({bool loadWebConfigFile = true}) async {
    final initializing = _initializing;
    if (initializing != null) return initializing;
    if (AppSettings._store != null) return AppSettings.store;

    final operation = _initialize(loadWebConfigFile: loadWebConfigFile);
    _initializing = operation;
    try {
      return await operation;
    } catch (_) {
      _store = null;
      _platformConfiguration = null;
      rethrow;
    } finally {
      _initializing = null;
    }
  }

  static Future<SharedPreferences> _initialize({
    required bool loadWebConfigFile,
  }) async {
    final store = AppSettings._store = await SharedPreferences.getInstance();
    messageBubbleGradientNotifier.value =
        Result(
          () => store.getBool(AppSettings.messageBubbleGradient.key),
        ).asValue?.value ??
        AppSettings.messageBubbleGradient.defaultValue;

    // Migrate wrong datatype for fontSizeFactor
    final fontSizeFactorString = Result(
      () => store.getString(AppSettings.fontSizeFactor.key),
    ).asValue?.value;
    if (fontSizeFactorString != null) {
      Logs().i('Migrate wrong datatype for fontSizeFactor!');
      await store.remove(AppSettings.fontSizeFactor.key);
      final fontSizeFactor = double.tryParse(fontSizeFactorString);
      if (fontSizeFactor != null) {
        await store.setDouble(AppSettings.fontSizeFactor.key, fontSizeFactor);
      }
    }

    if (store.get(AppSettings.sendOnEnter.key) is! bool) {
      await store.setBool(AppSettings.sendOnEnter.key, !PlatformInfos.isMobile);
    }
    if (store.get(AppSettings.doubleTapToReact.key) is! bool) {
      await store.setBool(
        AppSettings.doubleTapToReact.key,
        PlatformInfos.isMobile,
      );
    }

    // Load configuration from config.json file or MDM:
    if (PlatformInfos.isMobile) {
      _platformConfiguration =
          await ManagedConfigurations().getManagedConfigurations;
    } else if (kIsWeb && loadWebConfigFile) {
      try {
        final configJsonString = utf8.decode(
          (await http.get(Uri.parse('config.json'))).bodyBytes,
        );
        _platformConfiguration =
            json.decode(configJsonString) as Map<String, Object?>;
      } on FormatException catch (_) {
        Logs().v('[ConfigLoader] config.json not found');
      } catch (e) {
        Logs().v('[ConfigLoader] config.json not found', e);
      }
    }

    final configuredApplicationName =
        _platformConfiguration?['applicationName'];
    await LegacyMigration.migrateSettings(
      store,
      configuredApplicationName: configuredApplicationName is String
          ? configuredApplicationName
          : null,
    );
    applicationNameNotifier.value = AppSettings.applicationName.value;

    // Web configuration may provide a value for this preference when the
    // local store did not contain one yet, so refresh the notifier after the
    // configuration pass as well.
    messageBubbleGradientNotifier.value =
        Result(
          () => store.getBool(AppSettings.messageBubbleGradient.key),
        ).asValue?.value ??
        AppSettings.messageBubbleGradient.defaultValue;

    return store;
  }
}
