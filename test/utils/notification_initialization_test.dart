// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/utils/client_manager.dart';
import 'package:fluffychat/utils/notifications/notification_background_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  TargetPlatform? previousTargetPlatform;
  late _RecordingNotifications notifications;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
  });

  setUp(() {
    previousTargetPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    notifications = _RecordingNotifications();
    FlutterLocalNotificationsPlatform.instance = notifications;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = previousTargetPlatform;
  });

  test('startup notifications preserve click callbacks', () async {
    final received = <NotificationResponse>[];
    final onResponse = received.add;
    await ClientManager.initializeNotifications(
      onDidReceiveNotificationResponse: onResponse,
    );

    expect(
      await ClientManager.sendInitNotification('Warning', 'First warning'),
      isTrue,
    );
    expect(
      await ClientManager.sendInitNotification('Warning', 'Second warning'),
      isTrue,
    );

    expect(notifications.initializeCalls, 1);
    expect(notifications.showCalls, 2);
    expect(notifications.onResponse, same(onResponse));
    expect(notifications.onBackgroundResponse, notificationTapBackground);

    final response = NotificationResponse(
      notificationResponseType: NotificationResponseType.selectedNotification,
      payload: 'client|!room:example.org|event',
    );
    notifications.onResponse!(response);
    expect(received, [response]);
  });

  test('startup warnings can use separate notification IDs', () async {
    await ClientManager.initializeNotifications(
      onDidReceiveNotificationResponse: (_) {},
    );

    expect(
      await ClientManager.sendInitNotification('Plaintext database', ''),
      isTrue,
    );
    expect(
      await ClientManager.sendInitNotification(
        'Database key storage unavailable',
        '',
        id: 1,
      ),
      isTrue,
    );

    expect(notifications.shownIds, [0, 1]);
    expect(notifications.initializeCalls, 1);
  });

  for (final throwOnInitialize in [false, true]) {
    test(
      'failed initialization (${throwOnInitialize ? 'exception' : 'false'})',
      () async {
        await ClientManager.initializeNotifications(
          onDidReceiveNotificationResponse: (_) {},
        );
        notifications.initializeResult = false;
        if (throwOnInitialize) {
          notifications.initializeError = StateError('Initialization failed');
        }

        await ClientManager.initializeNotifications(
          onDidReceiveNotificationResponse: (_) {},
        );

        expect(
          await ClientManager.sendInitNotification('Warning', 'Details'),
          isFalse,
        );
        expect(notifications.initializeCalls, 2);
        expect(notifications.showCalls, 0);
      },
    );
  }

  test('send failure returns false without reinitializing', () async {
    await ClientManager.initializeNotifications(
      onDidReceiveNotificationResponse: (_) {},
    );
    notifications.showError = StateError('Send failed');

    expect(
      await ClientManager.sendInitNotification('Warning', 'Details'),
      isFalse,
    );
    expect(notifications.initializeCalls, 1);
    expect(notifications.showCalls, 1);
  });

  test('clicks ignore empty accounts', () async {
    await notificationTap(
      NotificationResponse(
        notificationResponseType: NotificationResponseType.selectedNotification,
        payload: 'client|!room:example.org|event',
      ),
      clients: [],
    );
    expect(notifications.showCalls, 0);
  });
}

class _RecordingNotifications extends AndroidFlutterLocalNotificationsPlugin {
  var initializeCalls = 0;
  var showCalls = 0;
  final shownIds = <int>[];
  var initializeResult = true;
  Object? initializeError;
  Object? showError;
  DidReceiveNotificationResponseCallback? onResponse;
  DidReceiveBackgroundNotificationResponseCallback? onBackgroundResponse;

  @override
  Future<bool> initialize({
    required AndroidInitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
    DidReceiveBackgroundNotificationResponseCallback?
    onDidReceiveBackgroundNotificationResponse,
  }) async {
    initializeCalls++;
    onResponse = onDidReceiveNotificationResponse;
    onBackgroundResponse = onDidReceiveBackgroundNotificationResponse;
    final error = initializeError;
    if (error != null) throw error;
    return initializeResult;
  }

  @override
  Future<void> show({
    required int id,
    String? title,
    String? body,
    AndroidNotificationDetails? notificationDetails,
    String? payload,
  }) async {
    showCalls++;
    shownIds.add(id);
    final error = showError;
    if (error != null) throw error;
  }
}
