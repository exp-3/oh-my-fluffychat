// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/flutter_matrix_dart_sdk_database/failure.dart';
import 'package:fluffychat/widgets/database_recovery_app.dart';
import 'package:fluffychat/widgets/recovery_page.dart';
import 'package:fluffychat/widgets/settings_checkbox_list_tile.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  String? copiedDetails;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
  });

  setUp(() async {
    await AppSettings.store.clear();
    copiedDetails = null;
    binding.platformDispatcher.localeTestValue = const Locale('en');
    for (final channel in const [
      MethodChannel('dynamic_color'),
      MethodChannel('fluffychat/window_theme'),
    ]) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => null,
      );
    }
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final arguments = call.arguments as Map<Object?, Object?>;
          copiedDetails = arguments['text'] as String;
        }
        return null;
      },
    );
  });

  tearDown(() {
    for (final channel in const [
      MethodChannel('dynamic_color'),
      MethodChannel('fluffychat/window_theme'),
      SystemChannels.platform,
    ]) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    }
    binding.platformDispatcher.clearLocaleTestValue();
  });

  testWidgets('startup shows recovery without a dialog or automatic reset', (
    tester,
  ) async {
    final requests = <bool>[];
    final l10n = await _showRecovery(
      tester,
      _failure(DatabaseFailureReason.initializationFailed),
      (_, {required reset}) async => requests.add(reset),
    );

    expect(find.text(l10n.databaseInitializationFailed), findsOneWidget);
    expect(find.text(l10n.databaseRecoveryPreserved), findsOneWidget);
    expect(find.text(l10n.databaseRecoveryReset), findsOneWidget);
    expect(find.byType(SettingsCheckboxListTile), findsNothing);
    expect(requests, isEmpty);
    _expectNoDialog(tester);
    expect(tester.takeException(), isNull);
  });

  for (final reason in [
    DatabaseFailureReason.encryptionKeyUnavailable,
    DatabaseFailureReason.secureStorageUnavailable,
  ]) {
    testWidgets('${reason.name} allows copying details and retrying only', (
      tester,
    ) async {
      final requests = <bool>[];
      final l10n = await _showRecovery(
        tester,
        _failure(reason),
        (_, {required reset}) async => requests.add(reset),
      );
      final secureStorageUnavailable =
          reason == DatabaseFailureReason.secureStorageUnavailable;
      final title = secureStorageUnavailable
          ? l10n.databaseRecoverySecureStorageUnavailable
          : l10n.databaseRecoveryKeyUnavailable;
      final description = secureStorageUnavailable
          ? l10n.databaseRecoverySecureStorageUnavailableBody
          : l10n.databaseRecoveryKeyUnavailableBody;

      expect(find.text(title), findsOneWidget);
      expect(find.text(description), findsOneWidget);
      expect(find.text(l10n.databaseRecoveryReset), findsNothing);
      expect(find.text(l10n.databaseRecoveryResetNow), findsNothing);
      expect(find.byType(SettingsCheckboxListTile), findsNothing);

      await tester.ensureVisible(find.text(l10n.copyToClipboard));
      await tester.tap(find.text(l10n.copyToClipboard));
      await tester.pumpAndSettle();
      expect(copiedDetails, contains(title));
      expect(copiedDetails, contains('account-one'));
      expect(copiedDetails, contains('Original database failure'));
      expect(copiedDetails, contains('original-stack'));
      expect(find.text(l10n.copiedToClipboard), findsOneWidget);
      expect(requests, isEmpty);

      await tester.ensureVisible(find.text(l10n.tryAgain));
      await tester.tap(find.text(l10n.tryAgain));
      await tester.pump();
      expect(requests, [false]);
      _expectNoDialog(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('reset needs an inline acknowledgement and cancel keeps data', (
    tester,
  ) async {
    final requests = <bool>[];
    final l10n = await _showRecovery(
      tester,
      _failure(DatabaseFailureReason.databaseOpenFailed),
      (_, {required reset}) async => requests.add(reset),
    );

    await tester.ensureVisible(find.text(l10n.databaseRecoveryReset));
    await tester.tap(find.text(l10n.databaseRecoveryReset));
    await tester.pumpAndSettle();

    expect(requests, isEmpty);
    expect(find.text(l10n.databaseRecoveryResetWarning), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(_action(l10n.databaseRecoveryResetNow))
          .onPressed,
      isNull,
    );
    _expectNoDialog(tester);

    await tester.ensureVisible(find.text(l10n.cancel));
    await tester.tap(find.text(l10n.cancel));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(find.byType(SettingsCheckboxListTile), findsNothing);
    expect(find.text(l10n.databaseRecoveryResetNow), findsNothing);
    _expectNoDialog(tester);

    await tester.ensureVisible(find.text(l10n.databaseRecoveryReset));
    await tester.tap(find.text(l10n.databaseRecoveryReset));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(_action(l10n.databaseRecoveryResetNow))
          .onPressed,
      isNull,
    );
    await tester.ensureVisible(find.byType(SettingsCheckboxListTile));
    await tester.tap(find.byType(SettingsCheckboxListTile));
    await tester.pump();
    expect(requests, isEmpty);

    await tester.ensureVisible(find.text(l10n.databaseRecoveryResetNow));
    await tester.tap(find.text(l10n.databaseRecoveryResetNow));
    await tester.pump();
    expect(requests, [true]);
    _expectNoDialog(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a busy retry cannot repeat and new key failures remove reset', (
    tester,
  ) async {
    final requests = <bool>[];
    final retry = Completer<void>();
    final l10n = await _showRecovery(
      tester,
      _failure(DatabaseFailureReason.databaseOpenFailed),
      (_, {required reset}) {
        requests.add(reset);
        return retry.future;
      },
    );

    await tester.ensureVisible(find.text(l10n.tryAgain));
    await tester.tap(find.text(l10n.tryAgain));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    for (final label in [
      l10n.tryAgain,
      l10n.copyToClipboard,
      l10n.databaseRecoveryReset,
    ]) {
      expect(
        tester.widget<ButtonStyleButton>(_action(label)).onPressed,
        isNull,
      );
    }
    await tester.tap(find.text(l10n.tryAgain));
    await tester.pump();
    expect(requests, [false]);

    retry.completeError(
      _failure(DatabaseFailureReason.encryptionKeyUnavailable),
    );
    await tester.pumpAndSettle();

    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text(l10n.databaseRecoveryKeyUnavailable), findsOneWidget);
    expect(find.text(l10n.databaseRecoveryReset), findsNothing);
    expect(find.text(l10n.databaseRecoveryResetNow), findsNothing);
    expect(
      tester.widget<ButtonStyleButton>(_action(l10n.tryAgain)).onPressed,
      isNotNull,
    );
    _expectNoDialog(tester);
    expect(tester.takeException(), isNull);
  });
}

MatrixDatabaseInitializationFailure _failure(DatabaseFailureReason reason) =>
    MatrixDatabaseInitializationFailure(
      'account-one',
      StateError('Original database failure'),
      reason: reason,
      stackTrace: StackTrace.fromString('original-stack'),
    );

Future<L10n> _showRecovery(
  WidgetTester tester,
  MatrixDatabaseInitializationFailure failure,
  DatabaseRecoveryCallback recover,
) async {
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
  });
  await tester.runAsync(() => L10n.delegate.load(const Locale('en')));
  await tester.pumpWidget(
    MediaQuery(
      data: const MediaQueryData(size: Size(800, 600)),
      child: DatabaseRecoveryApp(failure: failure, recover: recover),
    ),
  );
  await tester.pumpAndSettle();
  return L10n.of(tester.element(find.byType(RecoveryPage)));
}

Finder _action(String label) => find
    .ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton),
    )
    .first;

void _expectNoDialog(WidgetTester tester) {
  expect(find.byType(Dialog), findsNothing);
  expect(find.byType(AlertDialog), findsNothing);
  expect(find.byType(CupertinoAlertDialog), findsNothing);
  expect(find.byType(BottomSheet), findsNothing);
  expect(find.byType(CupertinoActionSheet), findsNothing);
  final recoveryRoute = ModalRoute.of(
    tester.element(find.byType(RecoveryPage)),
  );
  expect(recoveryRoute, isNotNull);
  expect(recoveryRoute!.isCurrent, isTrue);
}
