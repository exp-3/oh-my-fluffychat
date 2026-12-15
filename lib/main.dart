// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:collection/collection.dart';
import 'package:fluffychat/config/app_config.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/client_manager.dart';
import 'package:fluffychat/utils/error_reporter.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/flutter_matrix_dart_sdk_database/builder.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/flutter_matrix_dart_sdk_database/cipher.dart';
import 'package:fluffychat/utils/notifications/background_push.dart';
import 'package:fluffychat/utils/notifications/notification_background_handler.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/secure_storage.dart';
import 'package:fluffychat/utils/start_push_foreground_service.dart';
import 'package:fluffychat/utils/translation/translation_api_client.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as vod;
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_html/universal_html.dart' as web;

import 'config/setting_keys.dart';
import 'widgets/database_recovery_app.dart';
import 'widgets/fluffy_chat_app.dart';

ReceivePort? mainIsolateReceivePort;

bool _vodozemacInitialized = false;
List<Client> _notificationClients = [];

bool isIntegrationTest = false;

void main(List<String> args) => runZonedGuarded(() async {
  // Forward Flutter errors to global error reporter
  FlutterError.onError = (details) => Zone.current.handleUncaughtError(
    details.exception,
    details.stack ?? StackTrace.current,
  );

  isIntegrationTest = args.singleOrNull == 'integration_test';
  if (PlatformInfos.isAndroid) {
    final port = mainIsolateReceivePort = ReceivePort();
    IsolateNameServer.removePortNameMapping(AppConfig.mainIsolatePortName);
    IsolateNameServer.registerPortWithName(
      port.sendPort,
      AppConfig.mainIsolatePortName,
    );
    await waitForPushIsolateDone();
  }

  // Sanitize hash for OIDC:
  if (kIsWeb) {
    final hash = web.window.location.hash;
    if (hash.isNotEmpty && !hash.startsWith('/')) {
      web.window.location.hash = hash.replaceFirst('#', '#?');
    }
  }

  // Our background push shared isolate accesses flutter-internal things very early in the startup proccess
  // To make sure that the parts of flutter needed are started up already, we need to ensure that the
  // widget bindings are initialized already.
  WidgetsFlutterBinding.ensureInitialized();

  final store = await AppSettings.init();
  final uiLocale = basicLocaleListResolution(
    WidgetsBinding.instance.platformDispatcher.locales,
    L10n.supportedLocales,
  );
  await TranslationRuntime.instance.initialize(
    store,
    defaultTargetLanguage: uiLocale.toLanguageTag(),
    apiClient: TranslationApiClient.withSystemPrompt(
      readSystemPrompt: () => AppSettings.translationSystemPrompt.value,
      readLogOutputOnError: () => AppSettings.translationLogOutputOnError.value,
    ),
  );
  await ClientManager.initializeNotifications(
    locale: uiLocale,
    onDidReceiveNotificationResponse: (response) async {
      final context =
          FluffyChatApp.router.routerDelegate.navigatorKey.currentContext;
      if (context == null || !context.mounted || _notificationClients.isEmpty) {
        return;
      }
      try {
        await notificationTap(
          response,
          clients: _notificationClients,
          router: FluffyChatApp.router,
        );
      } catch (error, stackTrace) {
        Logs().w('Unable to handle notification tap', error, stackTrace);
      }
    },
  );
  Logs().i('Welcome to ${AppSettings.applicationName.value} <3');

  kEnableMatrixSdkBenchmarks = AppSettings.benchmarksInLogs.value;

  if (!_vodozemacInitialized) {
    await vod.init(
      wasmPath: './assets/assets/vodozemac/${AppConfig.vodozemacVersion}/',
    );
    _vodozemacInitialized = true;
  }

  Logs().nativeColors = !PlatformInfos.isIOS;

  // If the app starts in detached mode, we assume that it is in
  // background fetch mode for processing push notifications. This is
  // currently only supported on Android.
  if (PlatformInfos.isAndroid &&
      AppLifecycleState.detached == WidgetsBinding.instance.lifecycleState) {
    await ForegroundServices.startService('background_push');

    late final List<Client> clients;
    try {
      clients = await ClientManager.getClients(store: store);
      _notificationClients = clients;
    } on MatrixDatabaseInitializationFailure catch (failure, stackTrace) {
      Logs().e('Unable to initialize the local archive', failure, stackTrace);
      if (WidgetsBinding.instance.lifecycleState !=
          AppLifecycleState.detached) {
        startDatabaseRecoveryGui(failure, store);
        return;
      }
      WidgetsBinding.instance.addObserver(
        DatabaseRecoveryAppStarter(failure, store),
      );
      return;
    }

    // Do not send online presences when app is in background fetch mode.
    for (final client in clients) {
      client.backgroundSync = false;
      client.syncPresence = PresenceType.offline;
    }

    // In the background fetch mode we do not want to waste ressources with
    // starting the Flutter engine but process incoming push notifications.
    BackgroundPush.clientOnly(clients);
    // To start the flutter engine afterwards we add an custom observer.
    WidgetsBinding.instance.addObserver(AppStarter(clients, store));
    Logs().i(
      '${AppSettings.applicationName.value} started in background-fetch mode. No GUI will be created unless the app is no longer detached.',
    );
    return;
  }

  late final List<Client> clients;
  try {
    clients = await ClientManager.getClients(store: store);
    _notificationClients = clients;
  } on MatrixDatabaseInitializationFailure catch (failure, stackTrace) {
    Logs().e('Unable to initialize the local archive', failure, stackTrace);
    startDatabaseRecoveryGui(failure, store);
    return;
  }

  // Started in foreground mode.
  Logs().i(
    '${AppSettings.applicationName.value} started in foreground mode. Rendering GUI...',
  );
  try {
    await startGui(clients, store);
  } on MatrixDatabaseInitializationFailure catch (failure, stackTrace) {
    await _closeClientsAfterStartupFailure(clients);
    Logs().e('Unable to initialize secure storage', failure, stackTrace);
    startDatabaseRecoveryGui(failure, store);
  }
}, ErrorReporter.onFlutterError);

Future<void> _closeClientsAfterStartupFailure(List<Client> clients) async {
  _notificationClients = [];
  await Future.wait(
    clients.map((client) async {
      try {
        await client.dispose(closeDatabase: true);
      } catch (error, stackTrace) {
        Logs().w(
          'Unable to close a client after startup failed',
          error,
          stackTrace,
        );
      }
    }),
  );
}

void startDatabaseRecoveryGui(
  MatrixDatabaseInitializationFailure failure,
  SharedPreferences store,
) {
  _notificationClients = [];
  runApp(
    DatabaseRecoveryApp(
      failure: failure,
      recover: (currentFailure, {required reset}) async {
        if (reset) {
          if (currentFailure.reason ==
                  DatabaseFailureReason.encryptionKeyUnavailable ||
              currentFailure.reason ==
                  DatabaseFailureReason.secureStorageUnavailable) {
            throw StateError(
              'Restore access to secure storage and the database key before reset.',
            );
          }
          await resetMatrixSdkDatabase(currentFailure.clientName);
        }
        final clients = await ClientManager.getClients(store: store);
        _notificationClients = clients;
        try {
          await startGui(clients, store);
        } catch (error, stackTrace) {
          await _closeClientsAfterStartupFailure(clients);
          Error.throwWithStackTrace(error, stackTrace);
        }
      },
    ),
  );
}

/// Fetch the pincode for the applock and start the flutter engine.
Future<void> startGui(List<Client> clients, SharedPreferences store) async {
  // Fetch the pin for the applock if existing for mobile applications.
  String? pin;
  var useBiometrics = false;
  if (PlatformInfos.supportsAppLock) {
    try {
      final storage = await getAppSecureStorage();
      pin = await storage.read(key: 'chat.fluffy.app_lock');
      useBiometrics =
          (await storage.read(key: 'chat.fluffy.use_biometrics')) == 'true';
    } catch (e, s) {
      if (PlatformInfos.isMacOS) {
        Error.throwWithStackTrace(
          MatrixDatabaseInitializationFailure(
            clients.firstOrNull?.clientName ??
                ClientManager.generateClientName(),
            e,
            reason: DatabaseFailureReason.secureStorageUnavailable,
            stackTrace: s,
          ),
          s,
        );
      }
      Logs().d('Unable to read PIN from Secure storage', e, s);
    }
  }

  if (PlatformInfos.isLinux || PlatformInfos.isWindows) {
    try {
      JustAudioMediaKit.ensureInitialized();
    } catch (e, s) {
      Logs().w('Unable to initialize media_kit, audio playback disabled', e, s);
    }
  }

  // Preload first client
  final firstClient = clients.firstOrNull;
  await firstClient?.roomsLoading;
  await firstClient?.accountDataLoading;

  runApp(
    FluffyChatApp(
      clients: clients,
      appLockSettings: (pincode: pin, useBiometrics: useBiometrics),
      store: store,
    ),
  );
  unawaited(showPendingDatabaseEncryptionWarning());
}

/// Watches the lifecycle changes to start the application when it
/// is no longer detached.
class AppStarter with WidgetsBindingObserver {
  final List<Client> clients;
  final SharedPreferences store;
  bool guiStarted = false;

  AppStarter(this.clients, this.store);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (guiStarted) return;
    if (state == AppLifecycleState.detached) return;

    Logs().i(
      '${AppSettings.applicationName.value} switches from the detached background-fetch mode to ${state.name} mode. Rendering GUI...',
    );
    // Switching to foreground mode needs to reenable send online sync presence.
    for (final client in clients) {
      client.backgroundSync = true;
      client.syncPresence = PresenceType.online;
    }
    startGui(clients, store);
    // We must make sure that the GUI is only started once.
    guiStarted = true;
  }
}

class DatabaseRecoveryAppStarter with WidgetsBindingObserver {
  final MatrixDatabaseInitializationFailure failure;
  final SharedPreferences store;
  bool guiStarted = false;

  DatabaseRecoveryAppStarter(this.failure, this.store);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (guiStarted || state == AppLifecycleState.detached) return;
    guiStarted = true;
    WidgetsBinding.instance.removeObserver(this);
    startDatabaseRecoveryGui(failure, store);
  }
}
