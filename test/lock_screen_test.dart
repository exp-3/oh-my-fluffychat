// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/widgets/app_lock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('PIN retry countdown updates and keeps input blocked', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: AppLockWidget(
          pincode: '1234',
          useBiometrics: false,
          isLoggedIn: true,
          child: SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final field = find.byType(TextField);
    final l10n = L10n.of(tester.element(field));

    await tester.enterText(field, '4321');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();

    expect(
      tester.widget<TextField>(field).decoration?.errorText,
      l10n.wrongPinEntered(5),
    );
    expect(tester.widget<TextField>(field).readOnly, isTrue);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.pump(const Duration(seconds: 1));
    expect(
      tester.widget<TextField>(field).decoration?.errorText,
      l10n.wrongPinEntered(4),
    );
    tester.widget<TextField>(field).onSubmitted!('1234');
    await tester.pump();
    expect(field, findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    expect(tester.widget<TextField>(field).readOnly, isFalse);
    expect(tester.widget<TextField>(field).decoration?.errorText, isNull);

    await tester.enterText(field, '4321');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    expect(
      tester.widget<TextField>(field).decoration?.errorText,
      l10n.wrongPinEntered(10),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });
}
