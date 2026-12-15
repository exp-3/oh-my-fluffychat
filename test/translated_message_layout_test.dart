// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/config/themes.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/pages/chat/events/file_caption.dart';
import 'package:fluffychat/pages/chat/events/html_message.dart';
import 'package:fluffychat/pages/chat/events/message_content.dart';
import 'package:fluffychat/pages/chat/events/translated_message.dart';
import 'package:fluffychat/utils/translation/translation_cache.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_preferences.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/rendering.dart';
import 'package:flutter_linkify/flutter_linkify.dart';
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
  final simultaneousStyles = TranslationBilingualStyle.values.where(
    (style) => style != TranslationBilingualStyle.flip,
  );
  late final _LayoutCache cache;
  late final _LoadedL10nDelegate translations;
  final room = Room(id: RoomId('!layout:test'), client: _LayoutClient());
  var nextId = 0;

  setUpAll(() async {
    // Load deferred resources before measuring the first frame of each bubble.
    translations = _LoadedL10nDelegate(
      await L10n.delegate.load(const Locale('en')),
    );
    SharedPreferences.setMockInitialValues({
      'chat.fluffy.translation.enabled': true,
      'chat.fluffy.translation.privacy_accepted': true,
      'chat.fluffy.translation.swap_original_and_translation': true,
    });
    await AppSettings.init(loadWebConfigFile: false);
    final secrets = _LayoutSecrets();
    cache = _LayoutCache(secrets);
    await runtime.initialize(AppSettings.store, secrets: secrets, cache: cache);
  });

  setUp(() async {
    await AppSettings.messagePreviewMaxLines.setItem(0);
    await AppSettings.store.remove(AppSettings.translationPlaceholderScale.key);
    await AppSettings.store.remove(
      AppSettings.translationPlaceholderMaxLines.key,
    );
    await runtime.setScope(TranslationScope.allRooms);
    if (runtime.roomControl(room).overrideValue != null) {
      await runtime.setRoomTranslationOverride(room, null);
    }
    await runtime.setBilingualColor(TranslationBilingualColor.tertiary);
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

  _LayoutEvent event(String body, {bool own = false, bool rich = false}) =>
      _LayoutEvent(
        room: room,
        body: body,
        eventId: EventId('layout-${nextId++}'),
        senderId: UserId(own ? '@self:test' : '@sender:test'),
        isRichMessage: rich,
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
      'placeholderSize': tester.getSize(placeholder).toString(),
      'scale': AppSettings.translationPlaceholderScale.value,
      'maxLines': AppSettings.translationPlaceholderMaxLines.value,
    });
  }

  Future<void> showMessage(
    WidgetTester tester,
    Event event, {
    String? translation,
    TranslationBilingualStyle style = TranslationBilingualStyle.divider,
    TranslationDisplayMode mode = TranslationDisplayMode.bilingual,
    TranslationResultState? initialState,
    bool firstFrameOnly = false,
    bool useExistingState = false,
    double width = 480,
    double textScale = 1,
    Widget? originalChild,
    Widget? messageContent,
    Widget? reply,
    bool selectionMode = false,
    VoidCallback? onLongPress,
    VoidCallback? onBubbleDoubleTap,
  }) async {
    await runtime.setDisplayMode(mode);
    await runtime.setBilingualStyle(style);
    if (!useExistingState) setTranslation(event, translation);
    if (initialState != null) {
      (runtime.stateForEvent(event) as ValueNotifier<TranslationResultState>)
              .value =
          initialState;
    }
    if (!useExistingState &&
        (firstFrameOnly || initialState?.status == TranslationStatus.loading)) {
      cache.hold(event);
    }
    final ownMessage = event.senderId == '@self:test';
    final timeline = _LayoutTimeline();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: [translations],
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
            child: SingleChildScrollView(
              child: SizedBox(
                key: availableKey,
                width: width,
                child: Align(
                  alignment: ownMessage
                      ? Alignment.topRight
                      : Alignment.topLeft,
                  child: DefaultTextStyle(
                    style: const TextStyle(fontFamily: 'Ahem', height: 1),
                    child: TranslationBubble(
                      event: event,
                      timeline: timeline,
                      ownMessage: ownMessage,
                      selectionMode: selectionMode,
                      onLongPress: onLongPress,
                      child: GestureDetector(
                        onDoubleTap: onBubbleDoubleTap,
                        onLongPress: onLongPress,
                        child: DecoratedBox(
                          key: bubbleKey,
                          decoration: const BoxDecoration(color: Colors.blue),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              maxWidth: FluffyThemes.columnWidth * 1.5,
                            ),
                            child: MessageBubbleContent(
                              event: event,
                              reply: reply,
                              child:
                                  messageContent ??
                                  TranslatedMessage(
                                    event: event,
                                    originalHtml: event.body,
                                    originalChild: originalChild,
                                    textColor: Colors.black,
                                    linkColor: Colors.blue,
                                    originalFontSize: 16,
                                    timeline: timeline,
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
      ),
    );
    if (firstFrameOnly) return;
    if (initialState?.status == TranslationStatus.loading) {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // Rich text reports its folded line count after layout.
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

  testLayout('prefetched text is present on the first frame and on remount', (
    tester,
  ) async {
    final message = _LayoutEvent(
      room: Room(
        id: RoomId('!prefetch:test'),
        client: _LayoutClient(loggedIn: true),
      ),
      body: 'source',
      eventId: EventId('prefetched'),
      senderId: UserId('@sender:test'),
    );
    final prefetch = TranslationTimelinePrefetch(runtime);
    addTearDown(prefetch.dispose);
    cache.hold(message);
    final pending = prefetch.updateEvents([message]);
    await tester.pump();
    cache.hit(message, 'local result');
    await pending;
    for (final style in [
      TranslationBilingualStyle.divider,
      TranslationBilingualStyle.outside,
    ]) {
      await showMessage(
        tester,
        message,
        style: style,
        useExistingState: true,
        firstFrameOnly: true,
      );
      expect(
        find.byWidgetPredicate(
          (widget) => widget is HtmlMessage && widget.html == 'local result',
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('translation-placeholder')),
        findsNothing,
      );
      expect(runtime.waitingForEvent(message).value, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  for (final style in simultaneousStyles) {
    testLayout('${style.name} keeps original first with legacy swap enabled', (
      tester,
    ) async {
      await runtime.setBilingualColor(TranslationBilingualColor.accent);
      await showMessage(
        tester,
        event('original text'),
        translation: 'translated',
        style: style,
      );
      final original = find.byWidgetPredicate(
        (widget) => widget is HtmlMessage && widget.html == 'original text',
      );
      final translated = find.byWidgetPredicate(
        (widget) => widget is HtmlMessage && widget.html == 'translated',
      );
      final accent = Theme.of(tester.element(original)).colorScheme.primary;
      expect(tester.widget<HtmlMessage>(original).textColor, Colors.black);
      expect(tester.widget<HtmlMessage>(translated).textColor, accent);
      expect(
        tester.getRect(original).bottom,
        lessThanOrEqualTo(tester.getRect(translated).top),
      );
      expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(240, 1));
      expect(tester.widget<HtmlMessage>(original).textShadows, isNull);
      expect(
        tester.widget<HtmlMessage>(translated).textShadows,
        style == TranslationBilingualStyle.glow ? isNotEmpty : isNull,
      );
      if (style == TranslationBilingualStyle.background ||
          style == TranslationBilingualStyle.duotone) {
        final background = find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).color ==
                  Colors.black.withAlpha(38),
        );
        expect(find.ancestor(of: original, matching: background), findsNothing);
        expect(
          find.ancestor(of: translated, matching: background),
          findsOneWidget,
        );
      }
      if (style == TranslationBilingualStyle.outside) {
        expect(
          find.descendant(of: find.byKey(bubbleKey), matching: original),
          findsOneWidget,
        );
        expect(
          find.descendant(of: find.byKey(bubbleKey), matching: translated),
          findsNothing,
        );
      }
    });

    testLayout('${style.name} reserves height without width', (tester) async {
      final message = event('short\nshort\nshort');
      await showMessage(
        tester,
        message,
        style: style,
        initialState: TranslationResultState.loading,
      );
      final placeholder = find.byKey(const ValueKey('translation-placeholder'));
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
        tester.getRect(original).bottom,
        lessThanOrEqualTo(tester.getRect(placeholder).top),
      );

      setTranslation(message, 'translated');
      await tester.pumpAndSettle();
      expect(placeholder, findsNothing);
      expect(
        tester.getSize(find.byKey(bubbleKey)).width,
        closeTo(style == TranslationBilingualStyle.outside ? 112 : 192, 1),
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final style in [
    TranslationBilingualStyle.divider,
    TranslationBilingualStyle.outside,
  ]) {
    testLayout('${style.name} skips the slot with room auto off', (
      tester,
    ) async {
      await runtime.setRoomTranslationOverride(room, false);
      final message = event('original');
      final slot = find.byKey(const ValueKey('translation-placeholder'));
      await showMessage(tester, message, style: style, firstFrameOnly: true);
      expect(runtime.waitingForEvent(message).value, isTrue);
      expect(slot, findsNothing);

      final manual = runtime.translateEvent(message, manual: true);
      await tester.pump();
      expect(runtime.waitingForEvent(message).value, isTrue);
      expect(slot, findsNothing);
      cache.release(message);
      await manual;
      setTranslation(message, 'translated');
      await tester.pumpAndSettle();
      expect(find.byType(HtmlMessage), findsNWidgets(2));
    });

    testLayout('${style.name} reserves scaled paragraphs on the first frame', (
      tester,
    ) async {
      await AppSettings.translationPlaceholderScale.setItem(0.7);
      final message = event('abcdefghijklm\n\nabcdef');
      await showMessage(
        tester,
        message,
        style: style,
        width: 192,
        firstFrameOnly: true,
      );
      final slot = find.byKey(const ValueKey('translation-placeholder'));
      // 13 glyphs wrap at 10, but scaled to 70% they fit on one line.
      expect(tester.getSize(slot).height, closeTo(48, 1));
      final element = tester.element(slot);
      final state =
          runtime.stateForEvent(message)
              as ValueNotifier<TranslationResultState>;
      state.value = TranslationResultState.loading;
      await tester.pump();
      expect(tester.element(slot), same(element));
      expect(tester.getSize(slot).height, closeTo(48, 1));
    });
  }

  testLayout('a room override enables the slot even when scope is none', (
    tester,
  ) async {
    await runtime.setScope(TranslationScope.none);
    final message = event('first\nsecond');
    await showMessage(tester, message, firstFrameOnly: true);
    final slot = find.byKey(const ValueKey('translation-placeholder'));
    expect(slot, findsNothing);
    await runtime.setRoomTranslationOverride(room, true);
    await tester.pump();
    expect(tester.getSize(slot).height, closeTo(32, 1));
    await runtime.setRoomTranslationOverride(room, null);
    await tester.pump();
    expect(slot, findsNothing);
  });

  testLayout('scaled length uses the available width before reply sizing', (
    tester,
  ) async {
    await AppSettings.translationPlaceholderScale.setItem(1.5);
    await showMessage(
      tester,
      event('abcdef'),
      width: 192,
      reply: const SizedBox(width: 80, height: 20),
      firstFrameOnly: true,
    );
    final slot = find.byKey(const ValueKey('translation-placeholder'));
    expect(tester.getSize(slot).height, closeTo(16, 1));
    expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(128, 1));
  });

  testLayout('text scaling and the configured line cap affect the estimate', (
    tester,
  ) async {
    await AppSettings.translationPlaceholderScale.setItem(2.0);
    await AppSettings.translationPlaceholderMaxLines.setItem(3);
    final message = event('abcdefghij');
    final slot = find.byKey(const ValueKey('translation-placeholder'));
    await showMessage(tester, message, width: 352, firstFrameOnly: true);
    expect(
      tester.getSize(slot).height,
      closeTo(16, 1),
      reason: placeholderLayoutDetails(tester),
    );
    await showMessage(tester, message, width: 351, firstFrameOnly: true);
    expect(tester.getSize(slot).height, closeTo(32, 1));
    await showMessage(tester, message, width: 192, firstFrameOnly: true);
    expect(
      tester.getSize(slot).height,
      closeTo(32, 1),
      reason: placeholderLayoutDetails(tester),
    );
    await showMessage(
      tester,
      message,
      width: 192,
      textScale: 2,
      firstFrameOnly: true,
    );
    expect(tester.getSize(slot).height, closeTo(96, 1));
  });

  for (final (scale, limit) in [(0.0, 5), (1.0, 0)]) {
    testLayout('zero disables the slot (scale $scale, limit $limit)', (
      tester,
    ) async {
      await AppSettings.translationPlaceholderScale.setItem(scale);
      await AppSettings.translationPlaceholderMaxLines.setItem(limit);
      final message = event('original');
      await showMessage(tester, message, firstFrameOnly: true);
      expect(runtime.waitingForEvent(message).value, isTrue);
      expect(
        find.byKey(const ValueKey('translation-placeholder')),
        findsNothing,
      );
      expect(find.byType(Divider), findsNothing);
      setTranslation(message, 'translated');
      cache.release(message);
      await tester.pumpAndSettle();
      expect(find.byType(HtmlMessage), findsNWidgets(2));
    });
  }

  for (final scale in [-1.0, double.nan, double.infinity]) {
    testLayout('invalid scale $scale and negative limit use defaults', (
      tester,
    ) async {
      await AppSettings.translationPlaceholderScale.setItem(scale);
      await AppSettings.translationPlaceholderMaxLines.setItem(-1);
      await showMessage(
        tester,
        event('abcdefghijklm'),
        width: 192,
        firstFrameOnly: true,
      );
      final slot = find.byKey(const ValueKey('translation-placeholder'));
      expect(tester.getSize(slot).height, closeTo(32, 1));
    });
  }

  testLayout('duotone fills the width of a wider reply', (tester) async {
    final message = event('short');
    const replyKey = ValueKey('wide-reply');
    const placeholderKey = ValueKey('translation-placeholder');
    await showMessage(
      tester,
      message,
      style: TranslationBilingualStyle.duotone,
      initialState: TranslationResultState.loading,
      reply: const SizedBox(key: replyKey, width: 280, height: 40),
    );

    final bubble = find.byKey(bubbleKey);
    final reply = find.byKey(replyKey);
    final stripe = find.descendant(
      of: bubble,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).color ==
                Colors.black.withAlpha(38),
      ),
    );
    final replyElement = tester.element(reply);

    void expectFullStripe() {
      expect(tester.getSize(bubble).width, tester.getSize(reply).width);
      expect(tester.getTopLeft(stripe).dx, tester.getTopLeft(bubble).dx);
      expect(tester.getTopRight(stripe).dx, tester.getTopRight(bubble).dx);
    }

    expect(find.byKey(placeholderKey), findsOneWidget);
    expectFullStripe();

    setTranslation(message, 'brief');
    cache.release(message);
    await tester.pumpAndSettle();
    expect(find.byKey(placeholderKey), findsNothing);
    expectFullStripe();

    final state =
        runtime.stateForEvent(message) as ValueNotifier<TranslationResultState>;
    state.value = TranslationResultState.failed(
      StateError('unavailable'),
      previous: 'brief',
    );
    await tester.pumpAndSettle();
    expectFullStripe();

    await runtime.setBilingualStyle(TranslationBilingualStyle.plain);
    await tester.pumpAndSettle();
    expect(stripe, findsNothing);
    expect(tester.element(reply), same(replyElement));

    await runtime.setBilingualStyle(TranslationBilingualStyle.duotone);
    await tester.pumpAndSettle();
    expectFullStripe();
    expect(tester.element(reply), same(replyElement));
    expect(tester.takeException(), isNull);
  });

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

  testLayout('rich tables scale the folded line count', (tester) async {
    await AppSettings.translationPlaceholderScale.setItem(0.5);
    final rows = List.filled(3, '<tr><td>row</td></tr>').join();
    await showMessage(
      tester,
      event('<table>$rows</table>', rich: true),
      initialState: TranslationResultState.loading,
    );
    final slot = find.byKey(const ValueKey('translation-placeholder'));
    expect(find.byType(Table), findsOneWidget);
    expect(tester.getSize(slot).height, closeTo(32, 1));
  });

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
        style: TranslationBilingualStyle.outside,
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
      style: TranslationBilingualStyle.outside,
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
      mode: TranslationDisplayMode.translatedOnly,
      initialState: TranslationResultState.loading,
    );
    expect(find.byKey(const ValueKey('translation-placeholder')), findsNothing);
    expect(find.byType(HtmlMessage), findsOneWidget);
    expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(112, 1));
  });

  testLayout('caption keeps its links during and after translation', (
    tester,
  ) async {
    const description = 'caption\nhttps://example.com\nlast line';
    final message = _LayoutEvent(
      room: room,
      body: description,
      eventId: EventId('layout-${nextId++}'),
      senderId: UserId('@sender:test'),
      messageType: MessageTypes.Image,
      content: const {
        'msgtype': MessageTypes.Image,
        'body': description,
        'filename': 'example.jpg',
      },
    );
    await AppSettings.messagePreviewMaxLines.setItem(1);
    await runtime.setDisplayMode(TranslationDisplayMode.bilingual);
    await runtime.setBilingualStyle(TranslationBilingualStyle.glow);
    await runtime.setBilingualColor(TranslationBilingualColor.accent);
    cache.hold(message);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: [translations],
        home: Scaffold(
          body: DefaultTextStyle(
            style: const TextStyle(fontFamily: 'Ahem', height: 1),
            child: FileCaption(
              event: message,
              description: description,
              textColor: Colors.black,
              linkColor: Colors.blue,
              fontSize: 16,
              timeline: _LayoutTimeline(),
            ),
          ),
        ),
      ),
    );
    final placeholder = find.byKey(const ValueKey('translation-placeholder'));
    expect(tester.getSize(placeholder).height, closeTo(48, 1));

    setTranslation(message, 'translated');
    cache.release(message);
    await tester.pumpAndSettle();
    expect(placeholder, findsNothing);
    final caption = tester.widget<Linkify>(find.byType(Linkify));
    expect(caption.text, description);
    expect(caption.style?.color, Colors.black);
    expect(caption.linkStyle?.color, Colors.blue);
    expect(caption.onOpen, isNotNull);
    final translation = find.byType(HtmlMessage);
    expect(tester.widget<HtmlMessage>(translation).html, 'translated');
    expect(
      tester.widget<HtmlMessage>(translation).textColor,
      Theme.of(tester.element(translation)).colorScheme.primary,
    );
    expect(tester.widget<HtmlMessage>(translation).textShadows, isNotEmpty);
  });

  for (final style in simultaneousStyles.where(
    (style) => style != TranslationBilingualStyle.outside,
  )) {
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

  testLayout('tap to switch sizes the bubble to the visible language', (
    tester,
  ) async {
    const style = TranslationBilingualStyle.flip;
    final message = event('original');
    await showMessage(tester, message, translation: 'brief', style: style);
    final bubble = find.byKey(bubbleKey);
    final text = find.byType(HtmlMessage);
    final color = Theme.of(tester.element(text)).colorScheme.tertiary;
    expect(tester.widget<HtmlMessage>(text).html, 'brief');
    expect(tester.widget<HtmlMessage>(text).textColor, color);
    expect(tester.getSize(bubble).width, closeTo(112, 1));

    await tester.tapAt(tester.getTopLeft(bubble) + const Offset(4, 4));
    await tester.pump();
    expect(tester.widget<HtmlMessage>(text).html, 'original');
    expect(tester.widget<HtmlMessage>(text).textColor, Colors.black);
    expect(tester.getSize(bubble).width, closeTo(160, 1));

    setTranslation(message, 'updated');
    await tester.pump();
    expect(tester.widget<HtmlMessage>(text).html, 'original');
    await tester.tap(bubble);
    await tester.pump();
    expect(tester.widget<HtmlMessage>(text).html, 'updated');

    await tester.tap(bubble);
    await tester.pump();
    await showMessage(tester, event('next'), translation: 'new', style: style);
    expect(tester.widget<HtmlMessage>(text).html, 'new');
  });

  testLayout('tap to switch waits for a distinct translation', (tester) async {
    final message = event('short');
    await showMessage(
      tester,
      message,
      style: TranslationBilingualStyle.flip,
      initialState: TranslationResultState.loading,
    );
    final bubble = find.byKey(bubbleKey);
    final text = find.byType(HtmlMessage);
    expect(find.byKey(const ValueKey('translation-placeholder')), findsNothing);
    expect(tester.widget<HtmlMessage>(text).html, 'short');
    await tester.tap(bubble);
    cache.release(message);
    for (final translation in [null, ' short ', 'translated']) {
      setTranslation(message, translation);
      await tester.pumpAndSettle();
      expect(
        tester.widget<HtmlMessage>(text).html,
        translation == 'translated' ? 'translated' : 'short',
      );
      await tester.tap(bubble);
      await tester.pump();
      expect(tester.widget<HtmlMessage>(text).html, 'short');
    }
  });

  testLayout('tap to switch respects other bubble actions and selection', (
    tester,
  ) async {
    final message = event('original');
    const style = TranslationBilingualStyle.flip;
    var doubleTaps = 0;
    var longPresses = 0;
    var childTaps = 0;
    await showMessage(
      tester,
      message,
      translation: 'translated',
      style: style,
      originalChild: TextButton(
        onPressed: () => childTaps++,
        child: const Text('Open link'),
      ),
      onBubbleDoubleTap: () => doubleTaps++,
      onLongPress: () => longPresses++,
    );
    final bubble = find.byKey(bubbleKey);
    await tester.longPress(bubble);
    await tester.tap(bubble);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(bubble);
    await tester.pumpAndSettle();
    expect(longPresses, 1);
    expect(doubleTaps, 1);
    final text = find.byType(HtmlMessage);
    expect(tester.widget<HtmlMessage>(text).html, 'translated');

    await tester.tap(bubble);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('Open link'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(childTaps, 1);
    expect(find.text('Open link'), findsOneWidget);

    await showMessage(
      tester,
      event('next'),
      translation: 'another',
      style: style,
      selectionMode: true,
    );
    await tester.tap(bubble);
    await tester.pump();
    expect(tester.widget<HtmlMessage>(text).html, 'another');
  });

  for (final own in [false, true]) {
    for (final translationWider in [false, true]) {
      testLayout(
        'outside widths are independent (own: $own, wider: $translationWider)',
        (tester) async {
          final source = translationWider ? 'short' : 'original';
          final translatedText = translationWider ? 'translated' : 'brief';
          await showMessage(
            tester,
            event(source, own: own),
            translation: translatedText,
            style: TranslationBilingualStyle.outside,
          );

          final bubble = tester.getRect(find.byKey(bubbleKey));
          final available = tester.getRect(find.byKey(availableKey));
          final translation = tester.getRect(find.byType(HtmlMessage).last);
          expect(bubble.width, closeTo(source.length * 16 + 32, 1));
          expect(translation.width, closeTo(translatedText.length * 16, 1));
          expect(
            own ? translation.right : translation.left,
            closeTo(own ? bubble.right - 16 : bubble.left + 16, 1),
          );
          expect(
            own ? bubble.right : bubble.left,
            closeTo(own ? available.right : available.left, 1),
          );
        },
      );
    }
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
        style: TranslationBilingualStyle.outside,
      );

      expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(112, 1));
      expect(find.byType(HtmlMessage), findsOneWidget);
    }
  });

  testLayout('clearing an outside translation preserves the bubble width', (
    tester,
  ) async {
    final message = event('short');
    await showMessage(
      tester,
      message,
      translation: 'translated',
      style: TranslationBilingualStyle.outside,
    );
    expect(tester.getSize(find.byKey(bubbleKey)).width, closeTo(112, 1));
    expect(find.byType(HtmlMessage), findsNWidgets(2));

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

  testLayout('switching styles updates the bubble width', (tester) async {
    await showMessage(tester, event('short'), translation: 'translated');
    for (final style in simultaneousStyles) {
      await runtime.setBilingualStyle(style);
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      expect(
        tester.getSize(find.byKey(bubbleKey)).width,
        closeTo(style == TranslationBilingualStyle.outside ? 112 : 192, 1),
      );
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
    await runtime.setBilingualStyle(TranslationBilingualStyle.outside);
    setTranslation(message, null);
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: TranslationBubble(
            event: message,
            timeline: _LayoutTimeline(),
            ownMessage: false,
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
    for (final style in [
      TranslationBilingualStyle.plain,
      TranslationBilingualStyle.flip,
      TranslationBilingualStyle.outside,
    ]) {
      await runtime.setBilingualStyle(style);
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
      style: TranslationBilingualStyle.outside,
      onLongPress: () => longPresses++,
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
    TranslationBilingualStyle.divider,
    TranslationBilingualStyle.outside,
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

      expect(
        tester.getSize(find.byKey(bubbleKey)).width,
        closeTo(style == TranslationBilingualStyle.outside ? 152 : 240, 1),
      );
      final translationSize = tester.getSize(find.byType(HtmlMessage).last);
      expect(translationSize.width, closeTo(208, 1));
      expect(translationSize.height, greaterThan(24));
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

      const maxWidth = FluffyThemes.columnWidth * 1.5;
      expect(
        tester.getSize(find.byKey(bubbleKey)).width,
        closeTo(style == TranslationBilingualStyle.outside ? 112 : maxWidth, 1),
      );
      final translationSize = tester.getSize(find.byType(HtmlMessage).last);
      expect(translationSize.width, closeTo(maxWidth - 32, 1));
      expect(translationSize.height, greaterThan(16));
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

  testLayout('long outside translation preserves the image bubble width', (
    tester,
  ) async {
    final image = _LayoutEvent(
      room: room,
      body: 'caption',
      eventId: EventId('layout-${nextId++}'),
      senderId: UserId('@sender:test'),
      messageType: MessageTypes.Image,
      content: const {
        'msgtype': MessageTypes.Image,
        'body': 'caption',
        'filename': 'example.jpg',
        'info': {'w': 100, 'h': 200},
      },
    );
    await showMessage(
      tester,
      image,
      style: TranslationBilingualStyle.outside,
      messageContent: MessageContent(
        image,
        timeline: _LayoutTimeline(),
        textColor: Colors.black,
        linkColor: Colors.blue,
        borderRadius: BorderRadius.zero,
        selected: false,
        bigEmojis: const {},
      ),
    );

    final bubble = find.byKey(bubbleKey);
    expect(tester.getSize(bubble).width, closeTo(128, 1));
    expect(find.byType(HtmlMessage), findsNothing);

    setTranslation(image, List.filled(10, 'translated').join(' '));
    await tester.pumpAndSettle();
    expect(tester.getSize(bubble).width, closeTo(128, 1));
    expect(tester.getSize(find.byType(FileCaption)).width, closeTo(128, 1));
    final translationSize = tester.getSize(find.byType(HtmlMessage));
    expect(translationSize.width, greaterThan(128));
    expect(translationSize.height, greaterThan(16));

    setTranslation(image, null);
    await tester.pumpAndSettle();
    expect(find.byType(HtmlMessage), findsNothing);
    expect(tester.getSize(bubble).width, closeTo(128, 1));
    expect(tester.takeException(), isNull);
  });
}

class _LoadedL10nDelegate extends LocalizationsDelegate<L10n> {
  final L10n translations;

  const _LoadedL10nDelegate(this.translations);

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'en';

  @override
  Future<L10n> load(Locale locale) => SynchronousFuture(translations);

  @override
  bool shouldReload(_LoadedL10nDelegate old) => false;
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
  final EventId eventId;
  @override
  final UserId senderId;
  @override
  final String messageType;
  @override
  final bool isRichMessage;
  @override
  final Map<String, Object?> content;

  _LayoutEvent({
    required this.room,
    required this.body,
    required this.eventId,
    required this.senderId,
    this.messageType = MessageTypes.Text,
    this.isRichMessage = false,
    this.content = const {},
  });

  @override
  String get type => EventTypes.Message;
  @override
  EventStatus get status => EventStatus.sent;
  @override
  bool get redacted => false;
  @override
  String? get relationshipType => null;
  @override
  String? get transactionId => null;
  @override
  Map<String, Object?> get infoMap =>
      content.tryGetMap<String, Object?>('info') ?? const {};

  @override
  Object? noSuchMethod(Invocation invocation) =>
      switch (invocation.memberName) {
        #aggregatedEvents => <Event>{},
        #calcUnlocalizedBody => body,
        #formattedText => body,
        _ => throw StateError(
          'Unexpected event call: ${invocation.memberName}',
        ),
      };
}

class _LayoutClient implements Client {
  final bool loggedIn;
  _LayoutClient({this.loggedIn = false});

  @override
  UserId get userID => UserId('@self:test');

  @override
  bool isLogged() => loggedIn;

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

  void hit(Event event, String translation) {
    _pending
        .remove(event.eventId)!
        .complete(
          TranslationCacheLookup(
            TranslationCacheLookupStatus.hit,
            translation: translation,
          ),
        );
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
