// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:math' as math;

import 'package:fluffychat/config/app_config.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/config/themes.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/event_checkbox_extension.dart';
import 'package:fluffychat/utils/file_description.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_placeholder.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:fluffychat/utils/url_launcher.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';

import 'html_message.dart';

final _whitespacePattern = RegExp(r'\s+', unicode: true);
const _messagePadding = EdgeInsets.symmetric(horizontal: 16, vertical: 8);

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

bool _canReserveTranslationSpace(Event event) {
  final runtime = TranslationRuntime.instance;
  return runtime.displayMode == TranslationDisplayMode.bilingual &&
      runtime.bilingualStyle != TranslationBilingualStyle.flip &&
      runtime.shouldAutoTranslate(event) &&
      AppSettings.translationPlaceholderMaxLines.value != 0 &&
      AppSettings.translationPlaceholderScale.value != 0;
}

bool _needsTranslationPlaceholder(TranslationResultState state, bool waiting) =>
    waiting &&
    state.translation == null &&
    state.status != TranslationStatus.failed;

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

Color _translationTextColor(
  TranslationBilingualColor color,
  Color textColor,
  ColorScheme colorScheme, {
  bool ownMessage = false,
}) => switch (color) {
  TranslationBilingualColor.body => textColor,
  TranslationBilingualColor.accent =>
    ownMessage ? colorScheme.primaryFixed : colorScheme.primary,
  TranslationBilingualColor.secondary =>
    ownMessage ? colorScheme.secondaryFixed : colorScheme.secondary,
  TranslationBilingualColor.tertiary =>
    ownMessage ? colorScheme.tertiaryFixed : colorScheme.tertiary,
  TranslationBilingualColor.muted => textColor.withAlpha(170),
};

bool _useFoldedLineCount(Event event) =>
    event.isRichMessage &&
    AppSettings.renderHtml.value &&
    event.fileDescription == null;

// Capture the width before the outermost IntrinsicWidth. LayoutBuilder cannot
// answer the intrinsic queries of a reply containing a translated message.
class _MeasureTranslationWidth extends StatelessWidget {
  final Widget child;

  const _MeasureTranslationWidth({required this.child});

  @override
  Widget build(BuildContext context) {
    if (_TranslationWidth.maybeOf(context) != null) return child;
    return LayoutBuilder(
      builder: (context, constraints) =>
          _TranslationWidth(width: constraints.maxWidth, child: child),
    );
  }
}

class _TranslationWidth extends InheritedWidget {
  final double width;

  const _TranslationWidth({required this.width, required super.child});

  static double? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TranslationWidth>()?.width;

  @override
  bool updateShouldNotify(_TranslationWidth oldWidget) =>
      width != oldWidget.width;
}

class _OriginalMessageLayout extends InheritedWidget {
  final ValueNotifier<int> foldedLines;
  final bool showOriginal;

  const _OriginalMessageLayout({
    required this.foldedLines,
    this.showOriginal = false,
    required super.child,
  });

  static _OriginalMessageLayout? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_OriginalMessageLayout>();

  @override
  bool updateShouldNotify(_OriginalMessageLayout oldWidget) =>
      foldedLines != oldWidget.foldedLines ||
      showOriginal != oldWidget.showOriginal;
}

class TranslationBubble extends StatefulWidget {
  final Event event;
  final Timeline timeline;
  final Widget child;
  final bool ownMessage;
  final VoidCallback? onLongPress;
  final List<Shadow>? textShadows;
  final bool selectionMode;

  const TranslationBubble({
    super.key,
    required this.event,
    required this.timeline,
    required this.ownMessage,
    required this.child,
    this.onLongPress,
    this.textShadows,
    this.selectionMode = false,
  });

  @override
  State<TranslationBubble> createState() => _TranslationBubbleState();
}

class _TranslationBubbleState extends State<TranslationBubble> {
  final _bubbleKey = GlobalKey();
  final _foldedLines = ValueNotifier<int>(1);

  @override
  void dispose() {
    _foldedLines.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final runtime = TranslationRuntime.instance;
    final event = widget.event;
    final bubble = KeyedSubtree(key: _bubbleKey, child: widget.child);
    final child = _OriginalMessageLayout(
      foldedLines: _foldedLines,
      child: bubble,
    );
    return AnimatedBuilder(
      animation: runtime,
      builder: (context, _) {
        final style = runtime.bilingualStyle;
        if (runtime.displayMode != TranslationDisplayMode.bilingual ||
            (style != TranslationBilingualStyle.flip &&
                style != TranslationBilingualStyle.outside) ||
            !runtime.canTranslateEvent(event)) {
          return child;
        }
        final state = runtime.stateForEvent(event);
        if (style == TranslationBilingualStyle.flip) {
          return ValueListenableBuilder<TranslationResultState>(
            valueListenable: state,
            builder: (context, result, _) {
              if (_visibleTranslation(event, result) == null) return child;
              return _TapToSwitchBubble(
                key: ObjectKey(state),
                enabled: !widget.selectionMode,
                foldedLines: _foldedLines,
                child: bubble,
              );
            },
          );
        }
        runtime.scheduleRestoreEvent(event);
        final waiting = _canReserveTranslationSpace(event)
            ? runtime.waitingForEvent(event)
            : null;
        return AnimatedBuilder(
          animation: Listenable.merge([state, waiting]),
          builder: (context, _) {
            final translation = _visibleTranslation(event, state.value);
            final placeholder = _needsTranslationPlaceholder(
              state.value,
              waiting?.value == true,
            );
            if (translation == null && !placeholder) return child;
            final colorScheme = Theme.of(context).colorScheme;
            final translationColor = _translationTextColor(
              runtime.bilingualColor,
              colorScheme.onSurface,
              colorScheme,
            );
            const padding = EdgeInsets.symmetric(horizontal: 16, vertical: 4);
            final translatedContent = translation == null
                ? _MeasureTranslationWidth(
                    child: Padding(
                      padding: padding,
                      child: _TranslationPlaceholder(
                        event: event,
                        foldedLines: _foldedLines,
                      ),
                    ),
                  )
                : _TranslationHtml(
                    event: event,
                    html: translationHtmlForEvent(event, translation),
                    textColor: translationColor,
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
              child: Column(
                textDirection: TextDirection.ltr,
                crossAxisAlignment: widget.ownMessage
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  child,
                  GestureDetector(
                    onLongPress: widget.onLongPress,
                    child: translatedContent,
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class MessageBubbleContent extends StatelessWidget {
  final Event event;
  final Widget? reply;
  final Widget child;

  const MessageBubbleContent({
    super.key,
    required this.event,
    this.reply,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final reply = this.reply;
    if (reply == null ||
        !const {
          MessageTypes.Text,
          MessageTypes.Notice,
          MessageTypes.Emote,
        }.contains(event.messageType)) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [?reply, child],
      );
    }

    final runtime = TranslationRuntime.instance;
    return AnimatedBuilder(
      animation: runtime,
      builder: (context, _) {
        final stretch =
            runtime.displayMode == TranslationDisplayMode.bilingual &&
            runtime.bilingualStyle == TranslationBilingualStyle.duotone &&
            runtime.canTranslateEvent(event);
        final content = IntrinsicWidth(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: stretch
                ? CrossAxisAlignment.stretch
                : CrossAxisAlignment.start,
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: 1,
                child: reply,
              ),
              child,
            ],
          ),
        );
        if (!_canReserveTranslationSpace(event) ||
            runtime.bilingualStyle == TranslationBilingualStyle.outside) {
          return content;
        }
        return _MeasureTranslationWidth(child: content);
      },
    );
  }
}

class _TapToSwitchBubble extends StatefulWidget {
  final bool enabled;
  final ValueNotifier<int> foldedLines;
  final Widget child;

  const _TapToSwitchBubble({
    super.key,
    required this.enabled,
    required this.foldedLines,
    required this.child,
  });

  @override
  State<_TapToSwitchBubble> createState() => _TapToSwitchBubbleState();
}

class _TapToSwitchBubbleState extends State<_TapToSwitchBubble> {
  bool _showOriginal = false;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: widget.enabled
        ? () => setState(() => _showOriginal = !_showOriginal)
        : null,
    child: _OriginalMessageLayout(
      foldedLines: widget.foldedLines,
      showOriginal: _showOriginal,
      child: widget.child,
    ),
  );
}

class TranslatedMessage extends StatefulWidget {
  final Event event;
  final String originalHtml;
  final Widget? originalChild;
  final Color textColor;
  final Color linkColor;
  final double originalFontSize;
  final Timeline timeline;

  const TranslatedMessage({
    super.key,
    required this.event,
    required this.originalHtml,
    this.originalChild,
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
    return AnimatedBuilder(
      animation: runtime,
      builder: (context, _) {
        final original = _OriginalTranslation(
          event: widget.event,
          originalHtml: widget.originalHtml,
          originalChild: widget.originalChild,
          textColor: widget.textColor,
          linkColor: widget.linkColor,
          originalFontSize: widget.originalFontSize,
          timeline: widget.timeline,
        );
        if (!runtime.canTranslateEvent(widget.event)) return original;
        runtime.scheduleRestoreEvent(widget.event);
        final state = runtime.stateForEvent(widget.event);
        final waiting = _canReserveTranslationSpace(widget.event)
            ? runtime.waitingForEvent(widget.event)
            : null;
        return AnimatedBuilder(
          animation: Listenable.merge([state, waiting]),
          builder: (context, _) {
            final layout = _OriginalMessageLayout.maybeOf(context);
            final result = state.value;
            final translation = _visibleTranslation(widget.event, result);
            final placeholder = _needsTranslationPlaceholder(
              result,
              waiting?.value == true,
            );
            final showTranslation =
                layout?.showOriginal != true &&
                (translation != null || placeholder);
            final content = showTranslation
                ? _TranslatedContent(
                    event: widget.event,
                    originalHtml: widget.originalHtml,
                    originalChild: widget.originalChild,
                    textColor: widget.textColor,
                    linkColor: widget.linkColor,
                    originalFontSize: widget.originalFontSize,
                    timeline: widget.timeline,
                    translation: translation,
                    displayMode: runtime.displayMode,
                    bilingualColor: runtime.bilingualColor,
                    bilingualStyle: runtime.bilingualStyle,
                    foldedLines: layout?.foldedLines ?? _foldedLines,
                  )
                : original;
            final loading = result.status == TranslationStatus.loading;
            final failed = result.status == TranslationStatus.failed;
            if (!placeholder && !loading && !failed) return content;
            return Stack(
              fit: StackFit.passthrough,
              children: [
                content,
                if (loading || failed)
                  Positioned(
                    top: 4,
                    right: 4,
                    child: loading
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
  final Widget? originalChild;
  final Color textColor;
  final Color linkColor;
  final double originalFontSize;
  final Timeline timeline;
  final String? translation;
  final TranslationDisplayMode displayMode;
  final TranslationBilingualColor bilingualColor;
  final TranslationBilingualStyle bilingualStyle;
  final ValueNotifier<int> foldedLines;

  const _TranslatedContent({
    required this.event,
    required this.originalHtml,
    this.originalChild,
    required this.textColor,
    required this.linkColor,
    required this.originalFontSize,
    required this.timeline,
    required this.translation,
    required this.displayMode,
    required this.bilingualColor,
    required this.bilingualStyle,
    required this.foldedLines,
  });

  void _updateFoldedLines(int count) => foldedLines.value = count;

  @override
  Widget build(BuildContext context) {
    final translation = this.translation;
    final translatedOnly = displayMode == TranslationDisplayMode.translatedOnly;
    late final translationColor = _translationTextColor(
      bilingualColor,
      textColor,
      Theme.of(context).colorScheme,
      ownMessage: event.senderId == event.room.client.userID,
    );
    if (translatedOnly || bilingualStyle == TranslationBilingualStyle.flip) {
      return _TranslationHtml(
        event: event,
        html: translationHtmlForEvent(event, translation!),
        textColor: translatedOnly ? textColor : translationColor,
        linkColor: linkColor,
        fontSize: AppConfig.messageFontSize,
        timeline: timeline,
      );
    }
    final outside = bilingualStyle == TranslationBilingualStyle.outside;
    final glow = bilingualStyle == TranslationBilingualStyle.glow;
    final measureLines = translation == null && _useFoldedLineCount(event);
    final original = _OriginalTranslation(
      event: event,
      originalHtml: originalHtml,
      originalChild: originalChild,
      textColor: textColor,
      linkColor: linkColor,
      originalFontSize: originalFontSize,
      timeline: timeline,
      padding: outside
          ? _messagePadding
          : _messagePadding.copyWith(bottom: glow ? 3 : 4),
      onFoldedLineCountChanged: measureLines ? _updateFoldedLines : null,
    );
    if (outside) return original;
    final backgroundColor = textColor.withAlpha(38);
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
    final background = bilingualStyle == TranslationBilingualStyle.background;
    final translationPadding = background
        ? const EdgeInsets.symmetric(horizontal: 8, vertical: 6)
        : _messagePadding.copyWith(top: glow ? 3 : 4);
    final translatedContent = translation == null
        ? Padding(
            padding: translationPadding,
            child: _TranslationPlaceholder(
              event: event,
              foldedLines: foldedLines,
              originalFontSize: originalFontSize,
            ),
          )
        : _TranslationHtml(
            event: event,
            html: translationHtmlForEvent(event, translation),
            textColor: translationColor,
            linkColor: linkColor,
            fontSize: AppConfig.messageFontSize,
            timeline: timeline,
            textShadows: glowShadows,
            padding: translationPadding,
          );
    const backgroundInset = 8.0;
    final content = IntrinsicWidth(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          original,
          if (bilingualStyle == TranslationBilingualStyle.divider)
            Divider(height: 1, color: translationColor.withAlpha(64)),
          switch (bilingualStyle) {
            TranslationBilingualStyle.background => Padding(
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
                child: translatedContent,
              ),
            ),
            TranslationBilingualStyle.duotone => DecoratedBox(
              decoration: BoxDecoration(color: backgroundColor),
              child: translatedContent,
            ),
            _ => translatedContent,
          },
        ],
      ),
    );
    return translation == null
        ? _MeasureTranslationWidth(child: content)
        : content;
  }
}

class _TranslationPlaceholder extends StatefulWidget {
  final Event event;
  final ValueNotifier<int> foldedLines;
  final double originalFontSize;

  const _TranslationPlaceholder({
    required this.event,
    required this.foldedLines,
    this.originalFontSize = AppConfig.messageFontSize,
  });

  @override
  State<_TranslationPlaceholder> createState() =>
      _TranslationPlaceholderState();
}

class _TranslationPlaceholderState extends State<_TranslationPlaceholder> {
  TranslationPlaceholderLayout? _lastLayout;
  SizedBox? _space;

  @override
  Widget build(BuildContext context) {
    final event = widget.event;
    final caption = event.fileDescription;
    final rich = _useFoldedLineCount(event);
    late final body = caption ?? event.calcUnlocalizedBody(hideReply: true);
    late final text = event.messageType == MessageTypes.Emote
        ? '* $body'
        : body;
    final width = _TranslationWidth.maybeOf(context)!;
    final available = width.isFinite ? width : FluffyThemes.columnWidth * 1.5;
    final scale = AppSettings.translationPlaceholderScale.value;
    final maxLines = AppSettings.translationPlaceholderMaxLines.value;
    final style = DefaultTextStyle.of(
      context,
    ).style.copyWith(fontSize: AppConfig.messageFontSize);
    return ValueListenableBuilder<int>(
      valueListenable: widget.foldedLines,
      builder: (context, lines, _) {
        final layout = (
          text: rich ? null : text,
          foldedLines: rich ? lines : 1,
          style: style,
          originalFontSize: widget.originalFontSize,
          scaler: MediaQuery.textScalerOf(context),
          direction: Directionality.of(context),
          locale: Localizations.maybeLocaleOf(context),
          width: math.max(1.0, available - _messagePadding.horizontal),
          previewLines: caption == null
              ? AppSettings.messagePreviewMaxLines.value
              : 0,
          scale: scale.isFinite && scale >= 0 ? scale : 1.0,
          maxLines: maxLines < 0 ? 5 : maxLines,
        );
        if (layout != _lastLayout) {
          final height = translationPlaceholderHeight(layout);
          _lastLayout = layout;
          if (height != _space?.height) {
            _space = SizedBox(
              key: const ValueKey('translation-placeholder'),
              width: 0,
              height: height,
            );
          }
        }
        return _space!;
      },
    );
  }
}

class _OriginalTranslation extends StatelessWidget {
  final Event event;
  final String originalHtml;
  final Widget? originalChild;
  final Color textColor;
  final Color linkColor;
  final double originalFontSize;
  final Timeline timeline;
  final EdgeInsetsGeometry padding;
  final ValueChanged<int>? onFoldedLineCountChanged;

  const _OriginalTranslation({
    required this.event,
    required this.originalHtml,
    this.originalChild,
    required this.textColor,
    required this.linkColor,
    required this.originalFontSize,
    required this.timeline,
    this.padding = _messagePadding,
    this.onFoldedLineCountChanged,
  });

  @override
  Widget build(BuildContext context) {
    final child = originalChild;
    if (child != null) {
      return Padding(
        padding: padding,
        child: onFoldedLineCountChanged == null
            ? child
            : MessageTextLayoutProbe(
                onFoldedLineCountChanged: onFoldedLineCountChanged,
                child: child,
              ),
      );
    }
    return _TranslationHtml(
      event: event,
      html: originalHtml,
      showOriginal: true,
      textColor: textColor,
      linkColor: linkColor,
      fontSize: originalFontSize,
      timeline: timeline,
      padding: padding,
      onFoldedLineCountChanged: onFoldedLineCountChanged,
    );
  }
}

class _TranslationHtml extends StatelessWidget {
  final Event event;
  final String html;
  final bool showOriginal;
  final Color textColor;
  final Color linkColor;
  final double fontSize;
  final Timeline timeline;
  final EdgeInsetsGeometry padding;
  final List<Shadow>? textShadows;
  final ValueChanged<int>? onFoldedLineCountChanged;

  const _TranslationHtml({
    required this.event,
    required this.html,
    this.showOriginal = false,
    required this.textColor,
    required this.linkColor,
    required this.fontSize,
    required this.timeline,
    this.padding = _messagePadding,
    this.textShadows,
    this.onFoldedLineCountChanged,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: HtmlMessage(
      html: html,
      previewVariant: showOriginal ? 'original' : 'translated',
      persistPreview: event.status.isSent,
      preserveWhitespace:
          !event.isRichMessage ||
          event.fileDescription != null ||
          (showOriginal && !AppSettings.renderHtml.value),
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
