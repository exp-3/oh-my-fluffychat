// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/pages/settings_translation/settings_translation.dart';
import 'package:fluffychat/utils/translation/translation_cache.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_preferences.dart';
import 'package:fluffychat/utils/translation/translation_roaming.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:fluffychat/widgets/settings_checkbox_list_tile.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'utils/translation_test_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final runtime = TranslationRuntime.instance;
  final secrets = _PreviewSecrets();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({
      'chat.fluffy.translation.enabled': true,
      'chat.fluffy.translation.privacy_accepted': true,
      'chat.fluffy.translation.input.source_language': 'auto',
      'chat.fluffy.translation.input.target_language': 'en',
      TranslationRoamingPreferences.configKey: jsonEncode(
        const TranslationRoamingConfig(host: 'redis.example.invalid').toJson(),
      ),
    });
    await runtime.initialize(
      await SharedPreferences.getInstance(),
      secrets: secrets,
      cache: TranslationCache(secrets, MemoryTranslationBackend()),
    );
  });

  tearDownAll(runtime.dispose);

  testWidgets('input preview follows both input translation switches', (
    tester,
  ) async {
    await _showSettings(tester);
    final l10n = L10n.of(tester.element(find.byType(SettingsTranslation)));
    final entry = _entry(l10n.inputTranslation);

    for (final mode in InputTranslationMode.values) {
      await runtime.setInputMode(mode);
      await tester.pumpAndSettle();
      final subtitle = tester.widget<ListTile>(entry).subtitle! as Text;
      expect(
        subtitle.data,
        mode == InputTranslationMode.disabled
            ? l10n.roomTranslationAlwaysOff
            : '${l10n.translationAutoDetect} → English',
        reason: 'Input mode: $mode',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('roaming preview follows the saved switch and connection type', (
    tester,
  ) async {
    await tester.runAsync(() => runtime.setRoamingEnabled(false));
    await _showSettings(tester);
    final l10n = L10n.of(tester.element(find.byType(SettingsTranslation)));
    final entry = _entry(l10n.translationRoaming);
    expect(
      (tester.widget<ListTile>(entry).subtitle! as Text).data,
      l10n.roomTranslationAlwaysOff,
    );

    final roamingSecrets = TranslationRoamingSecrets(
      restToken: 'test-token',
      preSharedKey: TranslationRoamingCrypto.generatePreSharedKey(),
    );
    for (final type in TranslationRoamingType.values) {
      await tester.runAsync(
        () => runtime.saveRoaming(
          runtime.roamingConfig.copyWith(
            enabled: true,
            type: type,
            endpoint: 'https://cache.example.invalid',
          ),
          roamingSecrets,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        (tester.widget<ListTile>(entry).subtitle! as Text).data,
        type == TranslationRoamingType.redis
            ? l10n.translationRoamingNative
            : l10n.translationRoamingUpstash,
      );
    }

    await tester.runAsync(() => runtime.setRoamingEnabled(false));
    await tester.pumpAndSettle();
    expect(
      (tester.widget<ListTile>(entry).subtitle! as Text).data,
      l10n.roomTranslationAlwaysOff,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('automatic translation scopes fit a narrow settings page', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _showSettings(tester);
    final l10n = L10n.of(tester.element(find.byType(SettingsTranslation)));
    final dropdown = find.byType(DropdownButtonFormField<TranslationScope>);
    expect(tester.takeException(), isNull);

    for (final (scope, label) in [
      (TranslationScope.none, l10n.translationScopeNone),
      (TranslationScope.allRooms, l10n.translationScopeAllRooms),
      (
        TranslationScope.unencryptedRooms,
        l10n.translationScopeUnencryptedRooms,
      ),
    ]) {
      await tester.ensureVisible(dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'Open scope: $scope');
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
      expect(runtime.scope, scope);
      expect(tester.takeException(), isNull, reason: 'Selected scope: $scope');
    }
  });

  testWidgets('swap option stays saved while its settings group is hidden', (
    tester,
  ) async {
    final previousEnabled = runtime.enabled;
    final previousMode = runtime.displayMode;
    final previousSwap = runtime.swapOriginalAndTranslation;
    addTearDown(() async {
      await runtime.setEnabled(previousEnabled);
      await runtime.setDisplayMode(previousMode);
      await runtime.setSwapOriginalAndTranslation(previousSwap);
    });
    // Cache refresh reads storage outside the fake clock.
    await tester.runAsync(
      () => runtime.setEnabled(true).timeout(const Duration(seconds: 10)),
    );
    await runtime.setDisplayMode(TranslationDisplayMode.bilingual);
    await runtime.setSwapOriginalAndTranslation(false);
    await _showSettings(tester);
    final l10n = L10n.of(tester.element(find.byType(SettingsTranslation)));
    final swap = find.widgetWithText(
      SettingsCheckboxListTile,
      l10n.swapOriginalAndTranslation,
    );
    final color = find.byType(DropdownButtonFormField<SecondMessageTextColor>);
    final style = find.byType(DropdownButtonFormField<SecondMessageTextStyle>);
    expect(swap, findsOneWidget);
    expect(tester.widget<SettingsCheckboxListTile>(swap).value, isFalse);
    expect(
      tester
          .widget<InputDecorator>(
            find.descendant(of: color, matching: find.byType(InputDecorator)),
          )
          .decoration
          .labelText,
      'Translation text color',
    );
    expect(
      tester
          .widget<InputDecorator>(
            find.descendant(of: style, matching: find.byType(InputDecorator)),
          )
          .decoration
          .labelText,
      'Bilingual style',
    );

    await tester.ensureVisible(swap);
    for (final dropdown in [color, style]) {
      expect(
        tester.getTopLeft(swap).dy,
        greaterThan(tester.getBottomLeft(dropdown).dy),
      );
    }
    await tester.tap(find.text(l10n.swapOriginalAndTranslation));
    await tester.pumpAndSettle();
    expect(runtime.swapOriginalAndTranslation, isTrue);
    expect(tester.widget<SettingsCheckboxListTile>(swap).value, isTrue);

    await runtime.setDisplayMode(TranslationDisplayMode.translatedOnly);
    await tester.pumpAndSettle();
    expect(swap, findsNothing);
    expect(color, findsNothing);
    expect(style, findsNothing);
    expect(runtime.swapOriginalAndTranslation, isTrue);

    await runtime.setDisplayMode(TranslationDisplayMode.bilingual);
    await tester.pumpAndSettle();
    expect(tester.widget<SettingsCheckboxListTile>(swap).value, isTrue);
    await tester.runAsync(
      () => runtime.setEnabled(false).timeout(const Duration(seconds: 10)),
    );
    await tester.pumpAndSettle();
    expect(swap, findsNothing);
    expect(runtime.swapOriginalAndTranslation, isTrue);

    await tester.runAsync(
      () => runtime.setEnabled(true).timeout(const Duration(seconds: 10)),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<SettingsCheckboxListTile>(swap).value, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final locale in [const Locale('ar'), const Locale('de')]) {
    testWidgets('narrow scaled swap option (${locale.languageCode})', (
      tester,
    ) async {
      final previousMode = runtime.displayMode;
      final previousSwap = runtime.swapOriginalAndTranslation;
      await tester.binding.setSurfaceSize(const Size(320, 900));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
        await runtime.setDisplayMode(previousMode);
        await runtime.setSwapOriginalAndTranslation(previousSwap);
      });
      await runtime.setDisplayMode(TranslationDisplayMode.bilingual);
      await runtime.setSwapOriginalAndTranslation(false);
      await _showSettings(tester, locale: locale, textScale: 1.5);
      final l10n = L10n.of(tester.element(find.byType(SettingsTranslation)));
      final swap = find.widgetWithText(
        SettingsCheckboxListTile,
        l10n.swapOriginalAndTranslation,
      );
      await tester.ensureVisible(swap);
      final row = tester.getRect(swap);
      final label = tester.getRect(find.text(l10n.swapOriginalAndTranslation));
      expect(label.left, greaterThanOrEqualTo(row.left));
      expect(label.right, lessThanOrEqualTo(row.right));
      await tester.tap(find.text(l10n.swapOriginalAndTranslation));
      await tester.pumpAndSettle();
      expect(runtime.swapOriginalAndTranslation, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> _showSettings(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  double textScale = 1,
}) async {
  final localizations = await tester.runAsync(() => L10n.delegate.load(locale));
  expect(localizations, isNotNull);
  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      locale: locale,
      localizationsDelegates: [
        _LoadedL10nDelegate(locale, localizations!),
        ...L10n.localizationsDelegates,
        ...GlobalMaterialLocalizations.delegates,
        ...GlobalCupertinoLocalizations.delegates,
      ],
      supportedLocales: L10n.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: const SettingsTranslation(),
    ),
  );
  await tester.pumpAndSettle();
}

class _LoadedL10nDelegate extends LocalizationsDelegate<L10n> {
  final Locale locale;
  final L10n localizations;

  const _LoadedL10nDelegate(this.locale, this.localizations);

  @override
  bool isSupported(Locale locale) => locale == this.locale;

  @override
  Future<L10n> load(Locale locale) => SynchronousFuture(localizations);

  @override
  bool shouldReload(_LoadedL10nDelegate old) => locale != old.locale;
}

Finder _entry(String title) => find.byWidgetPredicate(
  (widget) =>
      widget is ListTile &&
      widget.title is Text &&
      (widget.title! as Text).data == title,
);

class _PreviewSecrets implements TranslationSecretStore {
  final _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;

  @override
  Future<void> delete(String key) async => _values.remove(key);
}
