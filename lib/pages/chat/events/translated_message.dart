// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:fluffychat/config/app_config.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/config/themes.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/event_checkbox_extension.dart';
import 'package:fluffychat/utils/file_description.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:fluffychat/utils/url_launcher.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';

import 'file_caption_text.dart';
import 'html_message.dart';

typedef OriginalMessageTextBuilder =
    Widget Function({
      required Color textColor,
      required Color linkColor,
      required double fontSize,
      List<Shadow>? textShadows,
      ValueChanged<int>? onFoldedLineCountChanged,
    });

final _whitespacePattern = RegExp(r'\s+', unicode: true);

bool _sameTextIgnoringWhitespace(String first, String second) =>
    first.replaceAll(_whitespacePattern, '') ==
    second.replaceAll(_whitespacePattern, '');

String? _visibleTranslation(Event event, TranslationResultState state) {
  final translation = state.translation;
  if (translation == null ||
      translation.trim().isEmpty ||
      _sameTextIgnoringWhitespace(
        translation,
        TranslationRuntime.instance.sourceForEvent(event),
      )) {
    return null;
  }
  return translation;
}

bool _needsTranslationPlaceholder(TranslationResultState state, bool waiting) =>
    state.translation == null && waiting;

String originalHtmlForEvent(Event event) {
  final description = event.fileDescription;
  if (description != null) {
    return const HtmlEscape(HtmlEscapeMode.element).convert(description);
  }
  final html = AppSettings.renderHtml.value && event.isRichMessage
      ? event.formattedText
      : event.body.replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  return event.messageType == MessageTypes.Emote ? '* $html' : html;
}

@visibleForTesting
String translationHtmlForEvent(Event event, String translation) {
  if (event.fileDescription != null) {
    // Captions use plain text, including any literal tags and HTML entities.
    return const HtmlEscape(HtmlEscapeMode.element).convert(translation);
  }
  return event.messageType == MessageTypes.Emote
      ? '* $translation'
      : translation;
}

Color _secondMessageTextColor(
  SecondMessageTextColor color,
  Color textColor,
  ColorScheme colorScheme, {
  bool ownMessage = false,
}) => switch (color) {
  SecondMessageTextColor.body => textColor,
  SecondMessageTextColor.accent =>
    ownMessage ? colorScheme.primaryFixed : colorScheme.primary,
  SecondMessageTextColor.secondary =>
    ownMessage ? colorScheme.secondaryFixed : colorScheme.secondary,
  SecondMessageTextColor.tertiary =>
    ownMessage ? colorScheme.tertiaryFixed : colorScheme.tertiary,
  SecondMessageTextColor.muted => textColor.withAlpha(170),
};

int _placeholderLineCount(int count) => count < 1
    ? 1
    : count > 5
    ? 5
    : count;

class _OriginalMessageLayout extends InheritedWidget {
  final ValueNotifier<int> foldedLines;

  const _OriginalMessageLayout({
    required this.foldedLines,
    required super.child,
  });

  static ValueNotifier<int>? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_OriginalMessageLayout>()
      ?.foldedLines;

  @override
  bool updateShouldNotify(_OriginalMessageLayout oldWidget) =>
      foldedLines != oldWidget.foldedLines;
}

class OutsideBubbleSecondMessageText extends StatefulWidget {
  final Event event;
  final Timeline timeline;
  final Widget child;
  final VoidCallback? onLongPress;
  final List<Shadow>? textShadows;
  final double originalFontSize;

  const OutsideBubbleSecondMessageText({
    super.key,
    required this.event,
    required this.timeline,
    required this.child,
    this.onLongPress,
    this.textShadows,
    this.originalFontSize = AppConfig.messageFontSize,
  });

  @override
  State<OutsideBubbleSecondMessageText> createState() =>
      _OutsideBubbleSecondMessageTextState();
}

class _OutsideBubbleSecondMessageTextState
    extends State<OutsideBubbleSecondMessageText> {
  final _bubbleKey = GlobalKey();
  final _foldedLines = ValueNotifier<int>(1);

  void _updateFoldedLines(int count) {
    if (!mounted) return;
    _foldedLines.value = _placeholderLineCount(count);
  }

  @override
  void dispose() {
    _foldedLines.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final runtime = TranslationRuntime.instance;
    final event = widget.event;
    final child = _OriginalMessageLayout(
      foldedLines: _foldedLines,
      child: KeyedSubtree(key: _bubbleKey, child: widget.child),
    );
    return AnimatedBuilder(
      animation: runtime,
      builder: (context, _) {
        if (!runtime.canTranslateEvent(event) ||
            runtime.displayMode != TranslationDisplayMode.bilingual ||
            runtime.secondMessageTextStyle !=
                SecondMessageTextStyle.outsideBubble) {
          return child;
        }
        runtime.scheduleRestoreEvent(event);
        final state = runtime.stateForEvent(event);
        final waiting = runtime.waitingForEvent(event);
        return AnimatedBuilder(
          animation: Listenable.merge([state, waiting]),
          builder: (context, _) {
            final translation = _visibleTranslation(event, state.value);
            final placeholder = _needsTranslationPlaceholder(
              state.value,
              waiting.value,
            );
            if (translation == null && !placeholder) return child;
            final colorScheme = Theme.of(context).colorScheme;
            final secondColor = _secondMessageTextColor(
              runtime.secondMessageTextColor,
              colorScheme.onSurface,
              colorScheme,
            );
            const padding = EdgeInsets.symmetric(horizontal: 16, vertical: 4);
            final description = event.fileDescription;
            final secondMessageText = runtime.swapOriginalAndTranslation
                ? description != null
                      ? Padding(
                          padding: padding,
                          child: FileCaptionText(
                            description: description,
                            textColor: secondColor,
                            linkColor: colorScheme.primary,
                            fontSize: widget.originalFontSize,
                            textShadows: widget.textShadows,
                            onFoldedLineCountChanged: placeholder
                                ? _updateFoldedLines
                                : null,
                          ),
                        )
                      : _MessageTextHtml(
                          event: event,
                          html: originalHtmlForEvent(event),
                          textColor: secondColor,
                          linkColor: colorScheme.primary,
                          fontSize: widget.originalFontSize,
                          timeline: widget.timeline,
                          padding: padding,
                          textShadows: widget.textShadows,
                          onFoldedLineCountChanged: placeholder
                              ? _updateFoldedLines
                              : null,
                        )
                : placeholder
                ? Padding(
                    padding: padding,
                    child: _TranslationPlaceholder(foldedLines: _foldedLines),
                  )
                : _MessageTextHtml(
                    event: event,
                    html: translationHtmlForEvent(event, translation!),
                    textColor: secondColor,
                    linkColor: colorScheme.primary,
                    fontSize: AppConfig.messageFontSize,
                    timeline: widget.timeline,
                    padding: padding,
                    textShadows: widget.textShadows,
                  );
            return ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: FluffyThemes.columnWidth * 1.5,
              ),
              child: IntrinsicWidth(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    child,
                    GestureDetector(
                      onLongPress: widget.onLongPress,
                      child: secondMessageText,
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class TranslatedMessage extends StatefulWidget {
  final Event event;
  final String originalHtml;
  final OriginalMessageTextBuilder? originalChildBuilder;
  final Color textColor;
  final Color linkColor;
  final double originalFontSize;
  final Timeline timeline;

  const TranslatedMessage({
    super.key,
    required this.event,
    required this.originalHtml,
    this.originalChildBuilder,
    required this.textColor,
    required this.linkColor,
    required this.originalFontSize,
    required this.timeline,
  });

  @override
  State<TranslatedMessage> createState() => _TranslatedMessageState();
}

class _TranslatedMessageState extends State<TranslatedMessage> {
  final runtime = TranslationRuntime.instance;
  final _foldedLines = ValueNotifier<int>(1);

  @override
  void dispose() {
    _foldedLines.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final foldedLines = _OriginalMessageLayout.maybeOf(context) ?? _foldedLines;
    return AnimatedBuilder(
      animation: runtime,
      builder: (context, _) {
        final original = _OriginalMessageText(
          event: widget.event,
          originalHtml: widget.originalHtml,
          originalChildBuilder: widget.originalChildBuilder,
          textColor: widget.textColor,
          linkColor: widget.linkColor,
          originalFontSize: widget.originalFontSize,
          timeline: widget.timeline,
        );
        if (!runtime.canTranslateEvent(widget.event)) return original;
        runtime.scheduleRestoreEvent(widget.event);
        final state = runtime.stateForEvent(widget.event);
        final waiting = runtime.waitingForEvent(widget.event);
        return AnimatedBuilder(
          animation: Listenable.merge([state, waiting]),
          builder: (context, _) {
            final result = state.value;
            final translation = _visibleTranslation(widget.event, result);
            final placeholder =
                runtime.displayMode == TranslationDisplayMode.bilingual &&
                _needsTranslationPlaceholder(result, waiting.value);
            final content = translation != null || placeholder
                ? _TranslatedContent(
                    event: widget.event,
                    originalHtml: widget.originalHtml,
                    originalChildBuilder: widget.originalChildBuilder,
                    textColor: widget.textColor,
                    linkColor: widget.linkColor,
                    originalFontSize: widget.originalFontSize,
                    timeline: widget.timeline,
                    translation: translation,
                    displayMode: runtime.displayMode,
                    secondMessageTextColor: runtime.secondMessageTextColor,
                    secondMessageTextStyle: runtime.secondMessageTextStyle,
                    swapOriginalAndTranslation:
                        runtime.swapOriginalAndTranslation,
                    showPlaceholder: placeholder,
                    foldedLines: foldedLines,
                  )
                : original;
            if (result.status != TranslationStatus.loading &&
                result.status != TranslationStatus.failed) {
              return content;
            }
            return Stack(
              children: [
                content,
                Positioned(
                  top: 4,
                  right: 4,
                  child: result.status == TranslationStatus.loading
                      ? const SizedBox.square(
                          dimension: 12,
                          child: CircularProgressIndicator(strokeWidth: 1.5),
                        )
                      : Tooltip(
                          message: L10n.of(context).translationFailed,
                          child: Icon(
                            Icons.translate_outlined,
                            size: 14,
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _TranslatedContent extends StatelessWidget {
  final Event event;
  final String originalHtml;
  final OriginalMessageTextBuilder? originalChildBuilder;
  final Color textColor;
  final Color linkColor;
  final double originalFontSize;
  final Timeline timeline;
  final String? translation;
  final TranslationDisplayMode displayMode;
  final SecondMessageTextColor secondMessageTextColor;
  final SecondMessageTextStyle secondMessageTextStyle;
  final bool swapOriginalAndTranslation;
  final bool showPlaceholder;
  final ValueNotifier<int> foldedLines;

  const _TranslatedContent({
    required this.event,
    required this.originalHtml,
    this.originalChildBuilder,
    required this.textColor,
    required this.linkColor,
    required this.originalFontSize,
    required this.timeline,
    required this.translation,
    required this.displayMode,
    required this.secondMessageTextColor,
    required this.secondMessageTextStyle,
    required this.swapOriginalAndTranslation,
    required this.showPlaceholder,
    required this.foldedLines,
  });

  void _updateFoldedLines(int count) =>
      foldedLines.value = _placeholderLineCount(count);

  @override
  Widget build(BuildContext context) {
    final translatedHtml = translation == null
        ? null
        : translationHtmlForEvent(event, translation!);
    if (displayMode == TranslationDisplayMode.translatedOnly) {
      return _MessageTextHtml(
        event: event,
        html: translatedHtml!,
        textColor: textColor,
        linkColor: linkColor,
        fontSize: AppConfig.messageFontSize,
        timeline: timeline,
      );
    }
    final outside =
        secondMessageTextStyle == SecondMessageTextStyle.outsideBubble;
    final colorScheme = Theme.of(context).colorScheme;
    final backgroundColor = textColor.withAlpha(38);
    final secondColor = _secondMessageTextColor(
      secondMessageTextColor,
      textColor,
      colorScheme,
      ownMessage: event.senderId == event.room.client.userID,
    );
    final background =
        secondMessageTextStyle == SecondMessageTextStyle.background;
    final glow = secondMessageTextStyle == SecondMessageTextStyle.glow;
    final glowShadows = glow
        ? [
            for (final offset in const [
              Offset(-1, 0),
              Offset(1, 0),
              Offset(0, -1),
              Offset(0, 1),
              Offset(-0.7, -0.7),
              Offset(0.7, -0.7),
              Offset(-0.7, 0.7),
              Offset(0.7, 0.7),
            ])
              Shadow(color: backgroundColor, offset: offset, blurRadius: 0.75),
            Shadow(color: backgroundColor, blurRadius: 4),
          ]
        : null;
    final firstPadding = outside
        ? const EdgeInsets.symmetric(horizontal: 16, vertical: 8)
        : EdgeInsets.fromLTRB(16, 8, 16, glow ? 3 : 4);
    final secondPadding = background
        ? const EdgeInsets.symmetric(horizontal: 8, vertical: 6)
        : EdgeInsets.fromLTRB(16, glow ? 3 : 4, 16, 8);
    final original = _OriginalMessageText(
      event: event,
      originalHtml: originalHtml,
      originalChildBuilder: originalChildBuilder,
      textColor: swapOriginalAndTranslation ? secondColor : textColor,
      linkColor: linkColor,
      originalFontSize: originalFontSize,
      timeline: timeline,
      padding: swapOriginalAndTranslation ? secondPadding : firstPadding,
      textShadows: swapOriginalAndTranslation ? glowShadows : null,
      onFoldedLineCountChanged: showPlaceholder ? _updateFoldedLines : null,
    );
    final translated = showPlaceholder
        ? Padding(
            padding: swapOriginalAndTranslation ? firstPadding : secondPadding,
            child: _TranslationPlaceholder(foldedLines: foldedLines),
          )
        : _MessageTextHtml(
            event: event,
            html: translatedHtml!,
            textColor: swapOriginalAndTranslation ? textColor : secondColor,
            linkColor: linkColor,
            fontSize: AppConfig.messageFontSize,
            timeline: timeline,
            textShadows: swapOriginalAndTranslation ? null : glowShadows,
            padding: swapOriginalAndTranslation ? firstPadding : secondPadding,
          );
    final firstMessageText = swapOriginalAndTranslation ? translated : original;
    if (outside) return firstMessageText;
    final secondMessageText = swapOriginalAndTranslation
        ? original
        : translated;
    const backgroundInset = 8.0;
    return IntrinsicWidth(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          firstMessageText,
          if (secondMessageTextStyle == SecondMessageTextStyle.divider)
            Divider(height: 1, color: secondColor.withAlpha(64)),
          switch (secondMessageTextStyle) {
            SecondMessageTextStyle.background => Padding(
              padding: const EdgeInsets.fromLTRB(
                backgroundInset,
                2,
                backgroundInset,
                backgroundInset,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: backgroundColor,
                  borderRadius: BorderRadius.circular(
                    AppConfig.borderRadius - backgroundInset,
                  ),
                ),
                child: secondMessageText,
              ),
            ),
            SecondMessageTextStyle.duotone => DecoratedBox(
              decoration: BoxDecoration(color: backgroundColor),
              child: secondMessageText,
            ),
            _ => secondMessageText,
          },
        ],
      ),
    );
  }
}

class _TranslationPlaceholder extends StatelessWidget {
  final ValueNotifier<int> foldedLines;

  const _TranslationPlaceholder({required this.foldedLines});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: foldedLines,
    builder: (context, count, _) => ExcludeSemantics(
      key: const ValueKey('translation-placeholder'),
      child: IgnorePointer(
        child: SelectionContainer.disabled(
          child: SizedBox(
            width: 0,
            child: Text(
              List.filled(_placeholderLineCount(count), ' ').join('\n'),
              softWrap: false,
              style: const TextStyle(fontSize: AppConfig.messageFontSize),
            ),
          ),
        ),
      ),
    ),
  );
}

class _OriginalMessageText extends StatelessWidget {
  final Event event;
  final String originalHtml;
  final OriginalMessageTextBuilder? originalChildBuilder;
  final Color textColor;
  final Color linkColor;
  final double originalFontSize;
  final Timeline timeline;
  final EdgeInsetsGeometry padding;
  final List<Shadow>? textShadows;
  final ValueChanged<int>? onFoldedLineCountChanged;

  const _OriginalMessageText({
    required this.event,
    required this.originalHtml,
    this.originalChildBuilder,
    required this.textColor,
    required this.linkColor,
    required this.originalFontSize,
    required this.timeline,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    this.textShadows,
    this.onFoldedLineCountChanged,
  });

  @override
  Widget build(BuildContext context) {
    final builder = originalChildBuilder;
    if (builder != null) {
      return Padding(
        padding: padding,
        child: builder(
          textColor: textColor,
          linkColor: linkColor,
          fontSize: originalFontSize,
          textShadows: textShadows,
          onFoldedLineCountChanged: onFoldedLineCountChanged,
        ),
      );
    }
    return _MessageTextHtml(
      event: event,
      html: originalHtml,
      textColor: textColor,
      linkColor: linkColor,
      fontSize: originalFontSize,
      timeline: timeline,
      padding: padding,
      textShadows: textShadows,
      onFoldedLineCountChanged: onFoldedLineCountChanged,
    );
  }
}

class _MessageTextHtml extends StatelessWidget {
  final Event event;
  final String html;
  final Color textColor;
  final Color linkColor;
  final double fontSize;
  final Timeline timeline;
  final EdgeInsetsGeometry padding;
  final List<Shadow>? textShadows;
  final ValueChanged<int>? onFoldedLineCountChanged;

  const _MessageTextHtml({
    required this.event,
    required this.html,
    required this.textColor,
    required this.linkColor,
    required this.fontSize,
    required this.timeline,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    this.textShadows,
    this.onFoldedLineCountChanged,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: HtmlMessage(
      html: html,
      textColor: textColor,
      textShadows: textShadows,
      room: event.room,
      fontSize: fontSize,
      onFoldedLineCountChanged: onFoldedLineCountChanged,
      linkStyle: TextStyle(
        color: linkColor,
        fontSize: AppConfig.messageFontSize,
        decoration: TextDecoration.underline,
        decorationColor: linkColor,
        shadows: textShadows,
      ),
      onOpen: (url) => UrlLauncher(context, url.url).launchUrl(),
      eventId: event.eventId,
      checkboxCheckedEvents: event.aggregatedEvents(
        timeline,
        EventCheckboxRoomExtension.relationshipType,
      ),
    ),
  );
}
