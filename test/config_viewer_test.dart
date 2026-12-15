// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/widgets/config_viewer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
  });

  setUp(() => AppSettings.store.clear());

  Future<void> showSettings(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const ConfigViewer(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> editSetting(WidgetTester tester, String name) async {
    await showSettings(tester);
    await tester.enterText(find.byType(TextField), name);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, name));
    await tester.pumpAndSettle();
    expect(find.bySubtype<AlertDialog>(), findsOneWidget);
  }

  Finder inputField() => find.descendant(
    of: find.bySubtype<AlertDialog>(),
    matching: find.byType(TextField),
  );

  testWidgets('reset requires explicit confirmation', (tester) async {
    await AppSettings.imageMaxDimension.setItem(2048);
    const prompt = AppSettings.translationSystemPrompt;
    const logOutput = AppSettings.translationLogOutputOnError;
    const customPrompt = 'Translate in a friendly tone.';
    await prompt.setItem(customPrompt);
    await logOutput.setItem(true);
    await AppSettings.translationPlaceholderScale.setItem(0.7);
    await AppSettings.translationPlaceholderMaxLines.setItem(8);
    await showSettings(tester);
    final resetButton = find.descendant(
      of: find.byType(AppBar),
      matching: find.widgetWithText(TextButton, 'Reset'),
    );

    await tester.tap(resetButton);
    await tester.pumpAndSettle();
    expect(find.text('Reset settings?'), findsOneWidget);
    expect(AppSettings.imageMaxDimension.value, 2048);

    await tester.tap(
      find.byKey(const Key('ok_cancel_alert_dialog_cancel_button')),
    );
    await tester.pumpAndSettle();
    expect(find.bySubtype<AlertDialog>(), findsNothing);
    expect(AppSettings.imageMaxDimension.value, 2048);
    expect(prompt.value, customPrompt);
    expect(logOutput.value, isTrue);

    await tester.tap(resetButton);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.bySubtype<AlertDialog>(), findsNothing);
    expect(AppSettings.imageMaxDimension.value, 2048);

    await tester.tap(resetButton);
    await tester.pumpAndSettle();
    expect(AppSettings.imageMaxDimension.value, 2048);
    await tester.tap(find.byKey(const Key('ok_cancel_alert_dialog_ok_button')));
    await tester.pumpAndSettle();
    expect(find.bySubtype<AlertDialog>(), findsNothing);
    expect(
      AppSettings.imageMaxDimension.value,
      AppSettings.imageMaxDimension.defaultValue,
    );
    expect(prompt.value, prompt.defaultValue);
    expect(AppSettings.store.containsKey(prompt.key), isFalse);
    expect(logOutput.value, isFalse);
    expect(AppSettings.store.containsKey(logOutput.key), isFalse);
    expect(AppSettings.translationPlaceholderScale.value, 1.0);
    expect(AppSettings.translationPlaceholderMaxLines.value, 5);
    expect(tester.takeException(), isNull);
  });

  testWidgets('translation output logging is a searchable opt-in switch', (
    tester,
  ) async {
    const setting = AppSettings.translationLogOutputOnError;
    await showSettings(tester);
    await tester.enterText(find.byType(TextField), setting.name);
    await tester.pumpAndSettle();

    final row = find.widgetWithText(SwitchListTile, setting.name);
    expect(tester.widget<SwitchListTile>(row).value, isFalse);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(AppSettings.store.getBool(setting.key), isTrue);
    expect(tester.widget<SwitchListTile>(row).value, isTrue);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(AppSettings.store.getBool(setting.key), isFalse);
  });

  testWidgets('translation placeholder settings can be found and edited', (
    tester,
  ) async {
    const scale = AppSettings.translationPlaceholderScale;
    const lines = AppSettings.translationPlaceholderMaxLines;
    await editSetting(tester, scale.name);
    await tester.enterText(inputField(), '1.25');
    await tester.tap(find.text('Ok'));
    await tester.pumpAndSettle();
    expect(AppSettings.store.getDouble(scale.key), 1.25);

    await tester.enterText(find.byType(TextField), lines.name);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, lines.name));
    await tester.pumpAndSettle();
    await tester.enterText(inputField(), '0');
    await tester.tap(find.text('Ok'));
    await tester.pumpAndSettle();
    expect(AppSettings.store.getInt(lines.key), 0);
  });

  testWidgets('invalid integer stays in the dialog and preserves the value', (
    tester,
  ) async {
    await AppSettings.imageMaxDimension.setItem(2048);
    await editSetting(tester, 'imageMaxDimension');

    for (final input in ['abc', '1.5', '']) {
      await tester.enterText(inputField(), input);
      await tester.tap(find.text('Ok'));
      await tester.pumpAndSettle();

      expect(find.text('Invalid input!'), findsOneWidget);
      expect(find.bySubtype<AlertDialog>(), findsOneWidget);
      expect(AppSettings.imageMaxDimension.value, 2048);
      expect(tester.takeException(), isNull);
    }

    await tester.enterText(inputField(), '-5');
    await tester.tap(find.text('Ok'));
    await tester.pumpAndSettle();
    expect(find.bySubtype<AlertDialog>(), findsNothing);
    expect(AppSettings.imageMaxDimension.value, -5);
  });

  testWidgets('malformed double stays in the dialog and preserves the value', (
    tester,
  ) async {
    await editSetting(tester, 'fontSizeFactor');

    for (final input in ['abc', '']) {
      await tester.enterText(inputField(), input);
      await tester.tap(find.text('Ok'));
      await tester.pumpAndSettle();

      expect(find.text('Invalid input!'), findsOneWidget);
      expect(AppSettings.fontSizeFactor.value, 1.0);
      expect(tester.takeException(), isNull);
    }

    await tester.enterText(inputField(), '3');
    await tester.tap(find.text('Ok'));
    await tester.pumpAndSettle();
    expect(find.bySubtype<AlertDialog>(), findsNothing);
    expect(AppSettings.fontSizeFactor.value, 3.0);
  });

  testWidgets('string settings accept custom values', (tester) async {
    await editSetting(tester, 'imageFormatPolicy');
    await tester.enterText(inputField(), 'unknown');
    await tester.tap(find.text('Ok'));
    await tester.pumpAndSettle();

    expect(find.bySubtype<AlertDialog>(), findsNothing);
    expect(AppSettings.imageFormatPolicy.value, 'unknown');
  });

  testWidgets('searchable system prompt preserves multiline edits', (
    tester,
  ) async {
    const prompt = AppSettings.translationSystemPrompt;
    await editSetting(tester, prompt.name);
    final editor = tester.widget<TextField>(inputField());
    expect(editor.keyboardType, TextInputType.multiline);
    expect(editor.controller?.text, prompt.defaultValue);

    await tester.enterText(inputField(), ' \n  ');
    await tester.tap(find.text('Ok'));
    await tester.pumpAndSettle();
    expect(find.text('Invalid input!'), findsOneWidget);
    expect(AppSettings.store.containsKey(prompt.key), isFalse);

    const customPrompt =
        '  Translate into natural prose.\nKeep paragraph breaks.  ';
    await tester.enterText(inputField(), customPrompt);
    await tester.tap(find.text('Ok'));
    await tester.pumpAndSettle();
    expect(find.bySubtype<AlertDialog>(), findsNothing);
    expect(AppSettings.store.getString(prompt.key), customPrompt);
    final row = tester.widget<ListTile>(
      find.widgetWithText(ListTile, prompt.name),
    );
    expect((row.subtitle as Text).maxLines, 2);
  });
}
