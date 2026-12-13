// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:collection/collection.dart';
import 'package:fluffychat/config/app_config.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/custom_http_client.dart';
import 'package:fluffychat/utils/custom_image_resizer.dart';
import 'package:fluffychat/utils/init_with_restore.dart';
import 'package:fluffychat/utils/matrix_live_kit_calls/matrix_live_kit_call_member.dart';
import 'package:fluffychat/utils/notifications/notification_background_handler.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as vod;
import 'package:matrix/encryption/utils/key_verification.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'matrix_sdk_extensions/flutter_matrix_dart_sdk_database/builder.dart';
import 'matrix_sdk_extensions/flutter_matrix_dart_sdk_database/cipher.dart';

abstract class ClientManager {
  static const String clientNamespace = 'im.fluffychat.store.clients';
  static bool _notificationsInitialized = false;
  static int _lastClientTimestamp = 0;

  static String generateClientName() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final timestamp = now > _lastClientTimestamp
        ? now
        : _lastClientTimestamp + 1;
    _lastClientTimestamp = timestamp;
    return '${AppSettings.productName.value}-$timestamp';
  }

  static Future<List<Client>> getClients({
    bool initialize = true,
    required SharedPreferences store,
  }) async {
    clearPendingDatabaseEncryptionWarning();
    final clientNames = <String>{};
    try {
      final clientNamesList = store.getStringList(clientNamespace) ?? [];
      clientNames.addAll(clientNamesList);
    } catch (e, s) {
      Logs().w('Client names in store are corrupted', e, s);
      await store.remove(clientNamespace);
    }
    if (clientNames.isEmpty) {
      clientNames.add(generateClientName());
      await store.setStringList(clientNamespace, clientNames.toList());
    }
    final createdClients = <Client>[];
    try {
      final clients = await Future.wait(
        clientNames.map((name) async {
          final client = await createClient(name, store);
          createdClients.add(client);
          return client;
        }),
      );
      if (initialize) {
        await Future.wait(
          clients.map(
            (client) => client
                .initWithRestore(
                  onMigration: () async {
                    final l10n = await lookupL10n(
                      PlatformDispatcher.instance.locale,
                    );
                    sendInitNotification(
                      l10n.databaseMigrationTitle,
                      l10n.databaseMigrationBody,
                    );
                  },
                )
                .catchError((Object error, StackTrace stackTrace) {
                  if (error is MatrixDatabaseInitializationFailure) {
                    Error.throwWithStackTrace(error, stackTrace);
                  }
                  Logs().e('Unable to initialize client', error, stackTrace);
                }),
          ),
        );
      }
      if (clients.length > 1 && clients.any((c) => !c.isLogged())) {
        final loggedOutClients = clients.where((c) => !c.isLogged()).toList();
        for (final client in loggedOutClients) {
          Logs().w(
            'Multi account is enabled but client ${client.userID} is not logged in. Removing...',
          );
          clientNames.remove(client.clientName);
          clients.remove(client);
        }
        await store.setStringList(clientNamespace, clientNames.toList());
      }
      return clients;
    } catch (error, stackTrace) {
      await Future.wait(
        createdClients.map((client) async {
          try {
            await client.dispose(closeDatabase: true);
          } catch (error, stackTrace) {
            Logs().w(
              'Unable to close a partially initialized client',
              error,
              stackTrace,
            );
          }
        }),
      );
      clearPendingDatabaseEncryptionWarning();
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  static Future<void> addClientNameToStore(
    String clientName,
    SharedPreferences store,
  ) async {
    final clientNamesList = store.getStringList(clientNamespace) ?? [];
    clientNamesList.add(clientName);
    await store.setStringList(clientNamespace, clientNamesList);
  }

  static Future<void> removeClientNameFromStore(
    String clientName,
    SharedPreferences store,
  ) async {
    final clientNamesList = store.getStringList(clientNamespace) ?? [];
    clientNamesList.remove(clientName);
    await store.setStringList(clientNamespace, clientNamesList);
  }

  static NativeImplementations get nativeImplementations => kIsWeb
      ? NativeImplementationsWebWorker(
          Uri.parse('native_executor.js'),
          timeout: const Duration(minutes: 1),
        )
      : NativeImplementationsIsolate(
          compute,
          vodozemacInit: () => vod.init(
            wasmPath:
                './assets/assets/vodozemac/${AppConfig.vodozemacVersion}/',
          ),
        );

  static Future<Client> createClient(
    String clientName,
    SharedPreferences store,
  ) async {
    final shareKeysWith = AppSettings.shareKeysWith.value;
    final enableSoftLogout = AppSettings.enableSoftLogout.value;

    return Client(
      clientName,
      httpClient: CustomHttpClient.createHTTPClient(),
      verificationMethods: {
        KeyVerificationMethod.numbers,
        if (kIsWeb || PlatformInfos.isMobile || PlatformInfos.isLinux)
          KeyVerificationMethod.emoji,
      },
      importantStateEvents: <String>{
        // To make room emotes work
        'im.ponies.room_emotes',
        // To display call state in chat list
        MatrixRtcCallMember.eventType,
      },
      customImageResizer: PlatformInfos.supportsCustomImageResizer
          ? customImageResizer
          : null,
      logLevel: Level.verbose,
      database: await flutterMatrixSdkDatabaseBuilder(clientName),
      supportedLoginTypes: {
        AuthenticationTypes.password,
        AuthenticationTypes.sso,
      },
      nativeImplementations: nativeImplementations,
      defaultNetworkRequestTimeout: const Duration(minutes: 30),
      enableDehydratedDevices: true,
      shareKeysWith:
          ShareKeysWith.values.singleWhereOrNull(
            (share) => share.name == shareKeysWith,
          ) ??
          ShareKeysWith.all,
      onSoftLogout: enableSoftLogout ? (c) => c.refreshAccessToken() : null,
      sendTimelineEventTimeout: Duration(
        seconds: AppSettings.sendTimelineEventTimeout.value,
      ),
    );
  }

  static WindowsInitializationSettings get windowsNotificationSettings =>
      WindowsInitializationSettings(
        appName: AppSettings.applicationName.value,
        appUserModelId: AppConfig.appId,
        guid: AppConfig.windowsNotificationGuid,
      );

  static Future<void> initializeNotifications({
    required DidReceiveNotificationResponseCallback
    onDidReceiveNotificationResponse,
    Locale? locale,
  }) async {
    try {
      final notificationCategories = [
        if (locale != null && (PlatformInfos.isIOS || PlatformInfos.isMacOS))
          messageNotificationCategory(
            await L10n.delegate.load(locale),
            foreground: PlatformInfos.isIOS,
          ),
      ];
      final initialized = await FlutterLocalNotificationsPlugin().initialize(
        settings: InitializationSettings(
          android: const AndroidInitializationSettings('notifications_icon'),
          iOS: DarwinInitializationSettings(
            notificationCategories: notificationCategories,
          ),
          linux: LinuxInitializationSettings(
            defaultActionName: FluffyChatNotificationActions.open.name,
          ),
          windows: windowsNotificationSettings,
          macOS: DarwinInitializationSettings(
            notificationCategories: notificationCategories,
          ),
        ),
        onDidReceiveNotificationResponse: onDidReceiveNotificationResponse,
        onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
      );
      _notificationsInitialized = initialized == true;
      if (!_notificationsInitialized) {
        Logs().w('Unable to initialize Flutter local notifications');
      }
    } catch (error, stackTrace) {
      _notificationsInitialized = false;
      Logs().w(
        'Unable to initialize Flutter local notifications',
        error,
        stackTrace,
      );
    }
  }

  static Future<bool> sendInitNotification(
    String title,
    String body, {
    int id = 0,
  }) async {
    if (!_notificationsInitialized) return false;
    try {
      if (kIsWeb &&
          WebFlutterLocalNotificationsPlugin().permissionStatus != .granted) {
        return false;
      }
      await FlutterLocalNotificationsPlugin().show(
        id: id,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'error_message',
            'Error Messages',
            importance: Importance.high,
            priority: Priority.max,
          ),
          iOS: DarwinNotificationDetails(sound: 'notification.caf'),
          windows: WindowsNotificationDetails(),
        ),
      );
      return true;
    } catch (error, stackTrace) {
      Logs().w('Unable to send initialization notification', error, stackTrace);
      return false;
    }
  }
}
