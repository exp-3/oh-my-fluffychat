// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/config/themes.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/pages/chat/events/file_caption_text.dart';
import 'package:fluffychat/pages/chat/events/html_message.dart';
import 'package:fluffychat/pages/chat/events/translated_message.dart';
import 'package:fluffychat/utils/translation/translation_cache.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_preferences.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'utils/translation_test_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bubbleKey = ValueKey('bubble');
  const availableKey = ValueKey('available');
  final runtime = TranslationRuntime.instance;
  late final _LayoutCache cache;
  final room = Room(id: '!layout:test', client: _LayoutClient());
  var nextId = 0;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({
      'chat.fluffy.translation.enabled': true,
      'chat.fluffy.translation.privacy_accepted': true,
    });
    await AppSettings.init(loadWebConfigFile: false);
    final secrets = _LayoutSecrets();
    cache = _LayoutCache(secrets);
    await runtime.initialize(AppSettings.store, secrets: secrets, cache: cache);
  });

  setUp(() async {
    await AppSettings.messagePreviewMaxLines.setItem(0);
    await runtime.setSecondMessageTextColor(SecondMessageTextColor.tertiary);
  });

  tearDownAll(runtime.dispose);

  void testLayout(String description, WidgetTesterCallback callback) {
    testWidgets(description, (tester) async {
      try {
        await callback(tester);
      } finally {
        // Cache listeners must finish inside this test's FakeAsync zone.
        cache.releaseAll();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    });
  }

  _LayoutEvent event(String body, {bool own = false}) => _LayoutEvent(
    room: room,
    body: body,
    eventId: 'layout-${nextId++}',
    senderId: own ? '@self:test' : '@sender:test',
  );

  void setTranslation(Event event, String? translation) {
    final state =
        runtime.stateForEvent(event) as ValueNotifier<TranslationResultState>;
    state.value = translation == null
        ? TranslationResultState.idle
        : TranslationResultState.translated(translation);
  }

  String placeholderLayoutDetails(WidgetTester tester) {
    final placeholder = find.byKey(const ValueKey('translation-placeholder'));
    List<Map<String, Object?>> paragraphs(Finder parent) => find
        .descendant(of: parent, matching: find.byType(RichText))
        .evaluate()
        .map((element) {
          final widget = element.widget as RichText;
          final paragraph = element.renderObject! as RenderParagraph;
          return {
            'text': widget.text.toPlainText(includeSemanticsLabels: false),
            'size': paragraph.size.toString(),
            'constraints': paragraph.constraints.toString(),
            'maxLines': widget.maxLines,
            'softWrap': widget.softWrap,
          };
        })
        .toList();
    return jsonEncode({
      'originalParagraphs': paragraphs(find.byType(HtmlMessage)),
      'placeholderLines': tester
          .widgetList<ValueListenableBuilder<int>>(
            find.ancestor(
              of: placeholder,
              matching: find.byWidgetPredicate(
                (widget) => widget is ValueListenableBuilder<int>,
              ),
            ),
          )
          .map((widget) => widget.valueListenable.value)
          .toList(),
      'placeholderText': tester
          .widgetList<Text>(
            find.descendant(of: placeholder, matching: find.byType(Text)),
          )
          .map((widget) => widget.data)
          .toList(),
      'placeholderParagraphs': paragraphs(placeholder),
    });
  }

  Future<void> showMessage(
    WidgetTester tester,
    Event event, {
    String? translation,
    SecondMessageTextStyle style = SecondMessageTextStyle.divider,
    TranslationDisplayMode mode = TranslationDisplayMode.bilingual,
    bool swap = false,
    TranslationResultState? initialState,
    double width = 480,
    double textScale = 1,
    Widget? originalChild,
    OriginalMessageTextBuilder? originalChildBuilder,
    VoidCallback? onOutsideLongPress,
    VoidCallback? onBubbleDoubleTap,
  }) async {
    await runtime.setDisplayMode(mode);
    await runtime.setSecondMessageTextStyle(style);
    await runtime.setSwapOriginalAndTranslation(swap);
    setTranslation(event, translation);
    if (initialState != null) {
      (runtime.stateForEvent(event) as ValueNotifier<TranslationResultState>)
              .value =
          initialState;
    }
    if (initialState?.status == TranslationStatus.loading) {
      cache.hold(event);
    }
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
            child: SingleChildScrollView(
              child: SizedBox(
                key: availableKey,
                width: width,
                child: Align(
                  alignment: event.senderId == '@self:test'
                      ? Alignment.topRight
                      : Alignment.topLeft,
                  child: DefaultTextStyle(
                    style: const TextStyle(fontFamily: 'Ahem', height: 1),
                    child: OutsideBubbleSecondMessageText(
                      event: event,
                      timeline: _LayoutTimeline(),
                      onLongPress: onOutsideLongPress,
                      child: GestureDetector(
                        onDoubleTap: onBubbleDoubleTap,
                        child: DecoratedBox(
                          key: bubbleKey,
                          decoration: const BoxDecoration(color: Colors.blue),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              maxWidth: FluffyThemes.columnWidth * 1.5,
                            ),
                            child: TranslatedMessage(
                              event: event,
                              originalHtml: event.body,
                              originalChildBuilder:
                                  originalChildBuilder ??
                                  (originalChild == null
                                      ? null
                                      : ({
                                          required textColor,
                                          required linkColor,
                                          required fontSize,
                                          textShadows,
                                          onFoldedLineCountChanged,
                                        }) => originalChild),
                              textColor: Colors.black,
                              linkColor: Colors.blue,
                              originalFontSize: 16,
                              timeline: _LayoutTimeline(),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (initialState?.status == TranslationStatus.loading) {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // Layout probes report after the frame; render their updated line count.
      await tester.pump();
      expect(runtime.waitingForEvent(event).value, isTrue);
      expect(tester.takeException(), isNull);
      return;
    }
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(tester.takeException(), isNull);
  }

  for (final style in SecondMessageTextStyle.values) {
    for (final swap in [false, true]) {
      testLayout('${style.name} styles the second text (swap: $swap)', (
        tester,
      ) async {
        await runtime.setSecondMessageTextColor(SecondMessageTextColor.accent);
        await showMessage(
          tester,
          event('original text'),
          translation: 'translated',
          style: style,
          swap: swap,
        );
        final first = find.byWidgetPredicate(
          (widget) =>
              widget is HtmlMessage &&
              widget.html == (swap ? 'translated' : 'original text'),
        );
        final second = find.byWidgetPredicate(
          (widget) =>
              widget is HtmlMessage &&
              widget.html == (swap ? 'original text' : 'translated'),
        );
        final accent = Theme.of(tester.element(first)).colorScheme.primary;
        expect(tester.widget<HtmlMessage>(first).textColor, Colors.black);
        expect(tester.widget<HtmlMessage>(second).textColor, accent);
        expect(
          tester.getRect(first).bottom,
          lessThanOrEqualTo(tester.getRect(second).top),
        );
        expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(240, 1));
        expect(tester.widget<HtmlMessage>(first).textShadows, isNull);
        expect(
          tester.widget<HtmlMessage>(second).textShadows,
          style == SecondMessageTextStyle.glow ? isNotEmpty : isNull,
        );
        if (style == SecondMessageTextStyle.background ||
            style == SecondMessageTextStyle.duotone) {
          final background = find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).color ==
                    Colors.black.withAlpha(38),
          );
          expect(find.ancestor(of: first, matching: background), findsNothing);
          expect(
            find.ancestor(of: second, matching: background),
            findsOneWidget,
          );
        }
        if (style == SecondMessageTextStyle.outsideBubble) {
          expect(
            find.descendant(of: find.byKey(bubbleKey), matching: first),
            findsOneWidget,
          );
          expect(
            find.descendant(of: find.byKey(bubbleKey), matching: second),
            findsNothing,
          );
        }
      });

      testLayout('${style.name} reserves height without width (swap: $swap)', (
        tester,
      ) async {
        final message = event('short\nshort\nshort');
        await showMessage(
          tester,
          message,
          style: style,
          swap: swap,
          initialState: TranslationResultState.loading,
        );
        final placeholder = find.byKey(
          const ValueKey('translation-placeholder'),
        );
        expect(placeholder, findsOneWidget);
        expect(
          tester.getSize(placeholder).height,
          closeTo(48, 1),
          reason: placeholderLayoutDetails(tester),
        );
        expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(112, 1));
        final original = find.byType(HtmlMessage);
        expect(original, findsOneWidget);
        expect(
          swap
              ? tester.getRect(placeholder).bottom
              : tester.getRect(original).bottom,
          lessThanOrEqualTo(
            swap
                ? tester.getRect(original).top
                : tester.getRect(placeholder).top,
          ),
        );

        setTranslation(message, 'translated');
        await tester.pumpAndSettle();
        expect(placeholder, findsNothing);
        expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(192, 1));
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final lineCount in [1, 5, 8]) {
    testLayout('placeholder caps $lineCount original lines at five', (
      tester,
    ) async {
      await showMessage(
        tester,
        event(List.filled(lineCount, 'short').join('\n')),
        initialState: TranslationResultState.loading,
      );
      expect(
        tester
            .getSize(find.byKey(const ValueKey('translation-placeholder')))
            .height,
        closeTo((lineCount > 5 ? 5 : lineCount) * 16, 1),
        reason: placeholderLayoutDetails(tester),
      );
    });
  }

  testLayout('expanded original keeps the folded placeholder line count', (
    tester,
  ) async {
    await AppSettings.messagePreviewMaxLines.setItem(2);
    await showMessage(
      tester,
      event(List.filled(8, 'short').join('\n')),
      initialState: TranslationResultState.loading,
    );
    final placeholder = find.byKey(const ValueKey('translation-placeholder'));
    expect(
      tester.getSize(placeholder).height,
      closeTo(32, 1),
      reason: placeholderLayoutDetails(tester),
    );
    await tester.tap(find.widgetWithText(TextButton, 'Show more'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.getSize(placeholder).height,
      closeTo(32, 1),
      reason: placeholderLayoutDetails(tester),
    );
    expect(find.text('Show less'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (index, state) in [
    TranslationResultState.idle,
    TranslationResultState.failed(StateError('unavailable')),
    const TranslationResultState.translated('short'),
    const TranslationResultState.translated(' short '),
  ].indexed) {
    testLayout('unusable result $index removes the slot', (tester) async {
      final message = event('short');
      await showMessage(
        tester,
        message,
        swap: true,
        style: SecondMessageTextStyle.outsideBubble,
        initialState: TranslationResultState.loading,
      );
      (runtime.stateForEvent(message) as ValueNotifier<TranslationResultState>)
              .value =
          state;
      cache.release(message);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('translation-placeholder')),
        findsNothing,
      );
      final original = find.byType(HtmlMessage);
      expect(original, findsOneWidget);
      expect(tester.widget<HtmlMessage>(original).textColor, Colors.black);
      expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(112, 1));
      expect(tester.takeException(), isNull);
    });
  }

  testLayout('completed waiting removes a stale loading placeholder', (
    tester,
  ) async {
    final message = event('short');
    await showMessage(
      tester,
      message,
      swap: true,
      style: SecondMessageTextStyle.outsideBubble,
      initialState: TranslationResultState.loading,
    );
    final placeholder = find.byKey(const ValueKey('translation-placeholder'));
    expect(placeholder, findsOneWidget);

    cache.release(message);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(runtime.waitingForEvent(message).value, isFalse);
    expect(
      runtime.stateForEvent(message).value.status,
      TranslationStatus.loading,
    );
    expect(placeholder, findsNothing);
    final original = find.byType(HtmlMessage);
    expect(original, findsOneWidget);
    expect(tester.widget<HtmlMessage>(original).textColor, Colors.black);
    expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(112, 1));
    expect(tester.takeException(), isNull);
  });

  testLayout('refreshing keeps the previous result instead of a placeholder', (
    tester,
  ) async {
    await showMessage(
      tester,
      event('short'),
      swap: true,
      initialState: const TranslationResultState.refreshing('translated'),
    );
    expect(find.byType(HtmlMessage), findsNWidgets(2));
    expect(find.byKey(const ValueKey('translation-placeholder')), findsNothing);
    expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(192, 1));
  });

  testLayout('translated-only loading does not reserve a second text', (
    tester,
  ) async {
    await showMessage(
      tester,
      event('short'),
      swap: true,
      mode: TranslationDisplayMode.translatedOnly,
      initialState: TranslationResultState.loading,
    );
    expect(find.byKey(const ValueKey('translation-placeholder')), findsNothing);
    expect(find.byType(HtmlMessage), findsOneWidget);
    expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(112, 1));
  });

  testLayout('original caption receives the second text color and glow', (
    tester,
  ) async {
    await runtime.setSecondMessageTextColor(SecondMessageTextColor.accent);
    await showMessage(
      tester,
      event('caption'),
      translation: 'translated',
      swap: true,
      style: SecondMessageTextStyle.glow,
      originalChildBuilder:
          ({
            required textColor,
            required linkColor,
            required fontSize,
            textShadows,
            onFoldedLineCountChanged,
          }) => FileCaptionText(
            description: 'caption',
            textColor: textColor,
            linkColor: linkColor,
            fontSize: fontSize,
            textShadows: textShadows,
            onFoldedLineCountChanged: onFoldedLineCountChanged,
          ),
    );
    final caption = tester.widget<FileCaptionText>(
      find.byType(FileCaptionText),
    );
    expect(
      caption.textColor,
      Theme.of(
        tester.element(find.byType(FileCaptionText)),
      ).colorScheme.primary,
    );
    expect(caption.textShadows, isNotEmpty);
    expect(
      tester.widget<HtmlMessage>(find.byType(HtmlMessage)).textColor,
      Colors.black,
    );
  });

  for (final style in SecondMessageTextStyle.values) {
    for (final originalWider in [true, false]) {
      testLayout('${style.name} uses the wider visible text ($originalWider)', (
        tester,
      ) async {
        final source = originalWider ? 'original' : 'short';
        final translation = originalWider ? 'brief' : 'translated';
        await showMessage(
          tester,
          event(source),
          translation: translation,
          style: style,
        );

        expect(
          tester.getSize(find.byKey(bubbleKey)).width,
          closeTo(
            (originalWider ? source.length : translation.length) * 16 + 32,
            1,
          ),
        );
      });
    }
  }

  testLayout('translated-only width ignores the hidden original', (
    tester,
  ) async {
    await showMessage(
      tester,
      event('A considerably longer original message'),
      translation: 'brief',
      mode: TranslationDisplayMode.translatedOnly,
    );

    expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(112, 1));
    expect(find.byType(HtmlMessage), findsOneWidget);
  });

  for (final own in [false, true]) {
    testLayout('outside translation shares the bubble edges (own: $own)', (
      tester,
    ) async {
      await showMessage(
        tester,
        event('short', own: own),
        translation: 'translated',
        style: SecondMessageTextStyle.outsideBubble,
      );

      final bubble = tester.getRect(find.byKey(bubbleKey));
      final available = tester.getRect(find.byKey(availableKey));
      final translation = tester.getRect(find.byType(HtmlMessage).last);
      expect(translation.left, closeTo(bubble.left + 16, 1));
      expect(translation.right, closeTo(bubble.right - 16, 1));
      expect(
        own ? bubble.right : bubble.left,
        closeTo(own ? available.right : available.left, 1),
      );
    });
  }

  testLayout('missing or identical translations preserve the original width', (
    tester,
  ) async {
    final message = event('short');
    for (final translation in [null, 'short', ' short ']) {
      await showMessage(
        tester,
        message,
        translation: translation,
        style: SecondMessageTextStyle.outsideBubble,
      );

      expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(112, 1));
      expect(find.byType(HtmlMessage), findsOneWidget);
    }
  });

  testLayout('clearing an outside translation shrinks the existing bubble', (
    tester,
  ) async {
    final message = event('short');
    await showMessage(
      tester,
      message,
      translation: 'translated',
      style: SecondMessageTextStyle.outsideBubble,
    );
    expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(192, 1));

    setTranslation(message, null);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(112, 1));
    expect(find.byType(HtmlMessage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testLayout('switching styles keeps the shared content width', (tester) async {
    await showMessage(tester, event('short'), translation: 'translated');
    for (final style in SecondMessageTextStyle.values) {
      await runtime.setSecondMessageTextStyle(style);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(192, 1));
      expect(tester.takeException(), isNull);
    }
  });

  testLayout('outside layout changes preserve the bubble state', (
    tester,
  ) async {
    final message = event('short');
    var mounts = 0;
    var disposals = 0;
    await runtime.setDisplayMode(TranslationDisplayMode.bilingual);
    await runtime.setSecondMessageTextStyle(
      SecondMessageTextStyle.outsideBubble,
    );
    setTranslation(message, null);
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: OutsideBubbleSecondMessageText(
            event: message,
            timeline: _LayoutTimeline(),
            child: _TrackedBubble(
              onMount: () => mounts++,
              onDispose: () => disposals++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );

    for (final translation in ['translated', null, 'translated']) {
      setTranslation(message, translation);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      expect(mounts, 1);
      expect(disposals, 0);
    }
    for (final swap in [true, false]) {
      await runtime.setSwapOriginalAndTranslation(swap);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      expect(mounts, 1);
      expect(disposals, 0);
    }
    for (final style in [
      SecondMessageTextStyle.plain,
      SecondMessageTextStyle.outsideBubble,
    ]) {
      await runtime.setSecondMessageTextStyle(style);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      expect(mounts, 1);
      expect(disposals, 0);
    }
    expect(tester.takeException(), isNull);
  });

  testLayout('outside long press and bubble double tap remain independent', (
    tester,
  ) async {
    var longPresses = 0;
    var doubleTaps = 0;
    await showMessage(
      tester,
      event('short'),
      translation: 'translated',
      style: SecondMessageTextStyle.outsideBubble,
      onOutsideLongPress: () => longPresses++,
      onBubbleDoubleTap: () => doubleTaps++,
    );

    await tester.longPress(find.byType(HtmlMessage).last);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(longPresses, 1);
    expect(doubleTaps, 0);

    await tester.tap(find.byKey(bubbleKey));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(bubbleKey));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(longPresses, 1);
    expect(doubleTaps, 1);
    expect(tester.takeException(), isNull);
  });

  for (final style in [
    SecondMessageTextStyle.divider,
    SecondMessageTextStyle.outsideBubble,
  ]) {
    testLayout('${style.name} respects narrow width and text scaling', (
      tester,
    ) async {
      await showMessage(
        tester,
        event('short'),
        translation: 'A much longer translation that needs several lines',
        style: style,
        width: 240,
        textScale: 1.5,
      );

      expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(240, 1));
      expect(
        tester.getSize(find.byType(OutsideBubbleSecondMessageText)).height,
        greaterThan(40),
      );
    });

    testLayout('${style.name} retains the bubble width limit on wide screens', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await showMessage(
        tester,
        event('short'),
        translation: List.filled(30, 'translated').join(' '),
        style: style,
        width: 1000,
      );

      expect(
        tester.getSize(find.byKey(bubbleKey)).width,
        closeTo(FluffyThemes.columnWidth * 1.5, 1),
      );
    });
  }

  testLayout('rich text and a scrollable table support shared width', (
    tester,
  ) async {
    await showMessage(
      tester,
      event('<p><b>Bold</b> and <code>code</code></p>'),
      translation: '<table><tr><td>Translated</td><td>cell</td></tr></table>',
      width: 240,
    );

    expect(find.byType(Table), findsOneWidget);
    expect(tester.getSize(find.byKey(bubbleKey)).width, lessThanOrEqualTo(240));
  });

  testLayout('folding and unfolding retain a valid translated layout', (
    tester,
  ) async {
    await AppSettings.messagePreviewMaxLines.setItem(2);
    await showMessage(
      tester,
      event('first<br>second<br>third<br>fourth'),
      translation: 'brief',
    );
    final initialHeight = tester.getSize(find.byKey(bubbleKey)).height;
    await tester.tap(find.widgetWithText(TextButton, 'Show more'));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(
      tester.getSize(find.byKey(bubbleKey)).height,
      greaterThan(initialHeight),
    );

    await tester.tap(find.widgetWithText(TextButton, 'Show less'));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(
      tester.getSize(find.byKey(bubbleKey)).height,
      closeTo(initialHeight, 1),
    );
    expect(tester.takeException(), isNull);
  });

  testLayout('outside translation preserves an existing fixed content width', (
    tester,
  ) async {
    await showMessage(
      tester,
      event('caption'),
      translation: 'brief',
      style: SecondMessageTextStyle.outsideBubble,
      originalChild: const SizedBox(width: 256, height: 100),
    );

    expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(288, 1));
  });
}

class _TrackedBubble extends StatefulWidget {
  final VoidCallback onMount;
  final VoidCallback onDispose;

  const _TrackedBubble({required this.onMount, required this.onDispose});

  @override
  State<_TrackedBubble> createState() => _TrackedBubbleState();
}

class _TrackedBubbleState extends State<_TrackedBubble> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox(width: 160, height: 40);
}

class _LayoutEvent implements Event {
  @override
  final Room room;
  @override
  final String body;
  @override
  final String eventId;
  @override
  final String senderId;

  _LayoutEvent({
    required this.room,
    required this.body,
    required this.eventId,
    required this.senderId,
  });

  @override
  String get type => EventTypes.Message;
  @override
  String get messageType => MessageTypes.Text;
  @override
  bool get redacted => false;
  @override
  bool get isRichMessage => false;
  @override
  String? get relationshipType => null;

  @override
  Object? noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #aggregatedEvents) return <Event>{};
    throw StateError('Unexpected event call: ${invocation.memberName}');
  }
}

class _LayoutClient implements Client {
  @override
  String get userID => '@self:test';

  @override
  bool isLogged() => false;

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected client call: ${invocation.memberName}');
}

class _LayoutTimeline implements Timeline {
  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected timeline call: ${invocation.memberName}');
}

class _LayoutSecrets implements TranslationSecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

class _LayoutCache extends TranslationCache {
  final _pending = <String, Completer<TranslationCacheLookup>>{};

  _LayoutCache(TranslationSecretStore secrets)
    : super(secrets, MemoryTranslationBackend()..unavailable = true);

  void hold(Event event) {
    _pending.putIfAbsent(event.eventId, Completer<TranslationCacheLookup>.new);
  }

  void release(Event event) {
    _pending
        .remove(event.eventId)
        ?.complete(TranslationCacheLookup.unavailable);
  }

  void releaseAll() {
    for (final pending in _pending.values) {
      pending.complete(TranslationCacheLookup.unavailable);
    }
    _pending.clear();
  }

  @override
  Future<TranslationCacheLookup> lookup(TranslationCacheKey key) =>
      _pending[key.eventId]?.future ??
      Future.value(TranslationCacheLookup.unavailable);
}
