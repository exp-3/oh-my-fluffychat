// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/config/themes.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/code_highlight_theme.dart';
import 'package:fluffychat/utils/event_checkbox_extension.dart';
import 'package:fluffychat/utils/translation/translation_cache.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:fluffychat/widgets/avatar.dart';
import 'package:fluffychat/widgets/future_loading_dialog.dart';
import 'package:fluffychat/widgets/mxc_image.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_linkify/flutter_linkify.dart';
import 'package:highlight/highlight.dart' show highlight;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as parser;
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';

import '../../../utils/url_launcher.dart';

class HtmlMessage extends StatelessWidget {
  final String html;
  final bool preserveWhitespace;
  final Room room;
  final Color textColor;
  final List<Shadow>? textShadows;
  final double fontSize;
  final TextStyle linkStyle;
  final void Function(LinkableElement) onOpen;
  final String? eventId;
  final String previewVariant;
  final bool persistPreview;
  final Set<Event>? checkboxCheckedEvents;
  final ValueChanged<int>? onFoldedLineCountChanged;

  const HtmlMessage({
    super.key,
    required this.html,
    required this.room,
    required this.fontSize,
    required this.linkStyle,
    this.textColor = Colors.black,
    this.preserveWhitespace = false,
    this.textShadows,
    required this.onOpen,
    this.eventId,
    this.previewVariant = 'original',
    this.persistPreview = true,
    this.checkboxCheckedEvents,
    this.onFoldedLineCountChanged,
  });

  /// Keep in sync with: https://spec.matrix.org/latest/client-server-api/#mroommessage-msgtypes
  static const Set<String> allowedHtmlTags = {
    'font',
    'del',
    's',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'blockquote',
    'p',
    'a',
    'ul',
    'ol',
    'sup',
    'sub',
    'li',
    'b',
    'i',
    'u',
    'strong',
    'em',
    'strike',
    'code',
    'hr',
    'br',
    'div',
    'table',
    'thead',
    'tbody',
    'tr',
    'th',
    'td',
    'caption',
    'pre',
    'span',
    'img',
    'details',
    'summary',
    // Not in the allowlist of the matrix spec yet but should be harmless:
    'ruby',
    'rp',
    'rt',
    'html',
    'body',
  };

  static const Set<String> ignoredHtmlTags = {'mx-reply'};

  /// We add line breaks before these tags:
  static const Set<String> blockHtmlTags = {
    'p',
    'ul',
    'ol',
    'pre',
    'div',
    'table',
    'details',
    'blockquote',
  };

  /// We add line breaks before these tags:
  static const Set<String> fullLineHtmlTag = {
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'li',
  };

  static final _htmlWhitespace = RegExp(r'[ \t\n\f\r]+');

  static bool _breaksLine(dom.Node node) =>
      node is dom.Element &&
      (blockHtmlTags.contains(node.localName) ||
          fullLineHtmlTag.contains(node.localName) ||
          node.localName == 'br');

  /// Adding line breaks before block elements.
  List<InlineSpan> _renderWithLineBreaks(
    dom.NodeList nodes,
    BuildContext context, {
    int depth = 1,
  }) {
    final lastElement = nodes.lastIndexWhere((node) => node is dom.Element);
    return [
      for (var i = 0; i < nodes.length; i++) ...[
        // Ignore indentation at block boundaries and keep spaces between
        // inline neighbors.
        if (preserveWhitespace ||
            nodes[i] is! dom.Text ||
            !nodes[i].text!.contains('\n') ||
            nodes[i].text!.replaceAll(_htmlWhitespace, ' ') != ' ' ||
            (i > 0 &&
                i < nodes.length - 1 &&
                !_breaksLine(nodes[i - 1]) &&
                !_breaksLine(nodes[i + 1])))
          _renderHtml(nodes[i], context, depth: depth + 1),
        // Add linebreaks between blocks:
        if (i < lastElement && nodes[i] is dom.Element) ...[
          if (blockHtmlTags.contains((nodes[i] as dom.Element).localName))
            const TextSpan(text: '\n\n'),
          if (fullLineHtmlTag.contains((nodes[i] as dom.Element).localName))
            const TextSpan(text: '\n'),
        ],
      ],
    ];
  }

  InlineSpan _renderCodeBlockNode(dom.Node node) {
    if (node is! dom.Element) {
      return TextSpan(text: node.text);
    }
    final style =
        atomOneDarkTheme[node.className.split('-').last] ??
        atomOneDarkTheme['root'];

    return TextSpan(
      children: node.nodes.map(_renderCodeBlockNode).toList(),
      style: style,
    );
  }

  /// Transforms a Node to an InlineSpan.
  InlineSpan _renderHtml(dom.Node node, BuildContext context, {int depth = 1}) {
    // We must not render elements nested more than 100 elements deep:
    if (depth >= 100) return const TextSpan();

    if (node is dom.Element &&
        ignoredHtmlTags.contains(node.localName?.toLowerCase())) {
      return const TextSpan();
    }

    // This is a text node or not permitted node, so we render it as text:
    if (node is! dom.Element || !allowedHtmlTags.contains(node.localName)) {
      final raw = node.text ?? '';
      final text = preserveWhitespace
          ? raw
          : raw.replaceAll(_htmlWhitespace, ' ');

      return LinkifySpan(
        text: text,
        options: const LinkifyOptions(humanize: false),
        linkStyle: linkStyle,
        onOpen: onOpen,
      );
    }

    switch (node.localName) {
      case 'br':
        return const TextSpan(text: '\n');
      case 'a':
        final href = node.attributes['href'];
        if (href == null) continue block;
        final matrixId = node.attributes['href']
            ?.parseIdentifierIntoParts()
            ?.primaryIdentifier;
        if (matrixId != null) {
          if (matrixId.sigil == '@') {
            final user = room.unsafeGetUserFromMemoryOrFallback(
              UserId(matrixId),
            );
            return WidgetSpan(
              child: MatrixPill(
                key: Key('user_pill_$matrixId'),
                name: user.calcDisplayname(),
                avatar: user.avatarUrl,
                uri: href,
                outerContext: context,
                fontSize: fontSize,
                color: linkStyle.color,
              ),
            );
          }
          if (matrixId.sigil == '#' || matrixId.sigil == '!') {
            final room = matrixId.sigil == '!'
                ? this.room.client.getRoomById(RoomId(matrixId))
                : this.room.client.getRoomByAlias(RoomAlias(matrixId));
            return WidgetSpan(
              child: MatrixPill(
                name: room?.getLocalizedDisplayname() ?? matrixId,
                avatar: room?.avatar,
                uri: href,
                outerContext: context,
                fontSize: fontSize,
                color: linkStyle.color,
              ),
            );
          }
        }
        return WidgetSpan(
          child: Tooltip(
            message: href,
            child: InkWell(
              splashColor: Colors.transparent,
              onTap: () => UrlLauncher(context, href, node.text).launchUrl(),
              child: Text.rich(
                TextSpan(
                  children: _renderWithLineBreaks(
                    node.nodes,
                    context,
                    depth: depth,
                  ),
                  style: linkStyle,
                ),
                style: const TextStyle(height: 1.25),
              ),
            ),
          ),
        );
      case 'li':
        if (!{'ol', 'ul'}.contains(node.parent?.localName)) {
          continue block;
        }
        final eventId = this.eventId;

        final isCheckbox = node.className == 'task-list-item';
        final checkboxIndex = isCheckbox
            ? node.rootElement
                      .getElementsByClassName('task-list-item')
                      .indexOf(node) +
                  1
            : null;
        final checkedByReaction = !isCheckbox
            ? null
            : checkboxCheckedEvents?.firstWhereOrNull(
                (event) => event.checkedCheckboxId == checkboxIndex,
              );
        final staticallyChecked =
            isCheckbox && node.children.first.attributes['checked'] == 'true';

        return WidgetSpan(
          child: Padding(
            padding: EdgeInsetsDirectional.only(start: fontSize),
            child: Text.rich(
              TextSpan(
                children: [
                  if (!isCheckbox) ...[
                    if (node.parent?.localName == 'ul')
                      const TextSpan(text: '• '),
                    if (node.parent?.localName == 'ol')
                      TextSpan(
                        text:
                            '${(node.parent?.nodes.whereType<dom.Element>().toList().indexOf(node) ?? 0) + (int.tryParse(node.parent?.attributes['start'] ?? '1') ?? 1)}. ',
                      ),
                  ],
                  if (node.className == 'task-list-item')
                    WidgetSpan(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8.0),
                        child: SizedBox.square(
                          dimension: fontSize + 2,
                          child: CupertinoCheckbox(
                            checkColor: textColor,
                            side: BorderSide(color: textColor),
                            activeColor: textColor.withAlpha(64),
                            value:
                                staticallyChecked || checkedByReaction != null,
                            onChanged:
                                eventId == null ||
                                    checkboxIndex == null ||
                                    staticallyChecked ||
                                    !room.canSendDefaultMessages ||
                                    (checkedByReaction != null &&
                                        checkedByReaction.senderId !=
                                            room.client.userID)
                                ? null
                                : (_) => showFutureLoadingDialog(
                                    context: context,
                                    future: () => checkedByReaction != null
                                        ? room.redactEvent(
                                            checkedByReaction.eventId,
                                          )
                                        : room.checkCheckbox(
                                            eventId,
                                            checkboxIndex,
                                          ),
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ..._renderWithLineBreaks(node.nodes, context, depth: depth),
                ],
                style: TextStyle(fontSize: fontSize, color: textColor),
              ),
            ),
          ),
        );
      case 'blockquote':
        return WidgetSpan(
          child: Container(
            padding: const EdgeInsetsDirectional.only(start: 8.0),
            decoration: BoxDecoration(
              border: BorderDirectional(
                start: BorderSide(color: textColor, width: 5),
              ),
            ),
            child: Text.rich(
              TextSpan(
                children: _renderWithLineBreaks(
                  node.nodes,
                  context,
                  depth: depth,
                ),
              ),
              style: TextStyle(
                fontStyle: FontStyle.italic,
                fontSize: fontSize,
                color: textColor,
              ),
            ),
          ),
        );
      case 'pre':
        if (node.children.length == 1 &&
            node.children.first.localName == 'code') {
          return _renderHtml(node.children.first, context, depth: depth + 1);
        }
        continue code;
      code:
      case 'code':
        final isInline =
            node.localName == 'code' && node.parent?.localName != 'pre';
        final lang =
            node.className
                .split(' ')
                .singleWhereOrNull(
                  (className) => className.startsWith('language-'),
                )
                ?.split('language-')
                .last ??
            'md';
        final highlightedHtml = highlight
            .parse(node.text, language: lang)
            .toHtml();
        final element = parser.parse(highlightedHtml).body;
        if (element == null) {
          return const TextSpan(text: 'Unable to render code block!');
        }

        final codeBlock = Material(
          color: atomOneBackgroundColor,
          shape: RoundedRectangleBorder(
            side: const BorderSide(color: hightlightTextColor),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Padding(
            padding: isInline
                ? const EdgeInsets.symmetric(horizontal: 4.0)
                : const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
            child: Text.rich(
              TextSpan(children: [_renderCodeBlockNode(element)]),
              selectionColor: hightlightTextColor.withAlpha(128),
            ),
          ),
        );
        return WidgetSpan(child: codeBlock);
      case 'img':
        final mxcUrl = Uri.tryParse(node.attributes['src'] ?? '');
        if (mxcUrl == null || mxcUrl.scheme != 'mxc') {
          return TextSpan(text: node.attributes['alt']);
        }

        final width = double.tryParse(node.attributes['width'] ?? '');
        final height = double.tryParse(node.attributes['height'] ?? '');
        const defaultDimension = 64.0;
        final actualWidth = width ?? height ?? defaultDimension;
        final actualHeight = height ?? width ?? defaultDimension;

        return WidgetSpan(
          child: SizedBox(
            width: actualWidth,
            height: actualHeight,
            child: MxcImage(
              uri: mxcUrl,
              width: actualWidth,
              height: actualHeight,
              isThumbnail: (actualWidth * actualHeight) > (256 * 256),
            ),
          ),
        );
      case 'table':
        return WidgetSpan(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              border: TableBorder.all(color: textColor.withAlpha(100)),
              children: node.nodes
                  .whereType<dom.Element>()
                  .expand(
                    (e) =>
                        e.localName == 'thead' ||
                            e.localName == 'tbody' ||
                            e.localName == 'tfoot'
                        ? e.nodes.whereType<dom.Element>()
                        : [e],
                  )
                  .where((e) => e.localName == 'tr')
                  .map(
                    (tr) => TableRow(
                      children: tr.nodes
                          .whereType<dom.Element>()
                          .where(
                            (e) => e.localName == 'td' || e.localName == 'th',
                          )
                          .map(
                            (cell) => Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 3,
                              ),
                              child: Text.rich(
                                TextSpan(
                                  children: _renderWithLineBreaks(
                                    cell.nodes,
                                    context,
                                    depth: depth,
                                  ),
                                  style: cell.localName == 'th'
                                      ? const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        )
                                      : null,
                                ),
                                style: TextStyle(
                                  fontSize: fontSize,
                                  color: textColor,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  )
                  .toList(),
            ),
          ),
        );
      case 'thead':
      case 'tbody':
      case 'tfoot':
      case 'tr':
      case 'th':
      case 'td':
      case 'caption':
        // These are handled by the 'table' case above; if encountered
        // outside a table, render children inline as fallback.
        return TextSpan(
          children: _renderWithLineBreaks(node.nodes, context, depth: depth),
        );
      case 'hr':
        return const WidgetSpan(child: Divider());
      case 'details':
        final obscure = ValueNotifier(true);
        final summary = node.nodes
            .where((node) => node is dom.Element && node.localName == 'summary')
            .map((node) => _renderHtml(node, context, depth: depth))
            .toList();
        final details = _renderWithLineBreaks(
          node.nodes,
          context,
          depth: depth,
        );
        return WidgetSpan(
          child: ValueListenableBuilder<bool>(
            valueListenable: obscure,
            builder: (context, hidden, _) => InkWell(
              splashColor: Colors.transparent,
              onTap: () => obscure.value = !obscure.value,
              child: Text.rich(
                TextSpan(
                  children: [
                    WidgetSpan(
                      child: Icon(
                        hidden ? Icons.arrow_right : Icons.arrow_drop_down,
                        size: fontSize * 1.2,
                        color: textColor,
                      ),
                    ),
                    ...(hidden ? summary : details),
                  ],
                ),
                style: TextStyle(fontSize: fontSize, color: textColor),
              ),
            ),
          ),
        );
      case 'span':
        if (!node.attributes.containsKey('data-mx-spoiler')) {
          continue block;
        }
        final obscure = ValueNotifier(true);
        final spoiler = _renderWithLineBreaks(
          node.nodes,
          context,
          depth: depth,
        );
        return WidgetSpan(
          child: ValueListenableBuilder<bool>(
            valueListenable: obscure,
            builder: (context, hidden, _) => InkWell(
              splashColor: Colors.transparent,
              onTap: () => obscure.value = !obscure.value,
              child: Text.rich(
                TextSpan(children: spoiler),
                style: TextStyle(
                  fontSize: fontSize,
                  color: textColor,
                  backgroundColor: hidden ? textColor : null,
                ),
              ),
            ),
          ),
        );
      block:
      default:
        return TextSpan(
          style: switch (node.localName) {
            'body' => TextStyle(fontSize: fontSize, color: textColor),
            'a' => linkStyle,
            'strong' || 'b' => const TextStyle(fontWeight: FontWeight.bold),
            'em' || 'i' => const TextStyle(fontStyle: FontStyle.italic),
            'del' || 's' || 'strikethrough' => const TextStyle(
              decoration: TextDecoration.lineThrough,
            ),
            'u' => const TextStyle(decoration: TextDecoration.underline),
            'h1' => TextStyle(fontSize: fontSize * 1.6, height: 2),
            'h2' => TextStyle(fontSize: fontSize * 1.5, height: 2),
            'h3' => TextStyle(fontSize: fontSize * 1.4, height: 2),
            'h4' => TextStyle(fontSize: fontSize * 1.3, height: 1.75),
            'h5' => TextStyle(fontSize: fontSize * 1.2, height: 1.75),
            'h6' => TextStyle(fontSize: fontSize * 1.1, height: 1.5),
            'span' => TextStyle(
              color:
                  node.attributes['color']?.hexToColor ??
                  node.attributes['data-mx-color']?.hexToColor ??
                  textColor,
              backgroundColor: node.attributes['data-mx-bg-color']?.hexToColor,
            ),
            'sup' => const TextStyle(
              fontFeatures: [FontFeature.superscripts()],
            ),
            'sub' => const TextStyle(fontFeatures: [FontFeature.subscripts()]),
            _ => null,
          },
          children: _renderWithLineBreaks(node.nodes, context, depth: depth),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final element = parser.parse(html).body ?? dom.Element.html('');
    for (final reply in element.querySelectorAll('mx-reply')) {
      reply.remove();
    }
    final configuredMaxLines = AppSettings.messagePreviewMaxLines.value;
    final maxLines = configuredMaxLines <= 0 ? null : configuredMaxLines;
    final span = _renderHtml(element, context);
    final style = TextStyle(
      fontSize: fontSize,
      color: textColor,
      shadows: textShadows,
    );

    if (maxLines == null) {
      final text = Text.rich(
        span,
        style: style,
        selectionColor: textColor.withAlpha(128),
      );
      if (onFoldedLineCountChanged == null) return text;
      return MessageTextLayoutProbe(
        onFoldedLineCountChanged: onFoldedLineCountChanged,
        child: text,
      );
    }

    return _CollapsibleText(
      span: span,
      html: html,
      preserveWhitespace: preserveWhitespace,
      linkStyle: linkStyle,
      previewKey: eventId == null || !persistPreview
          ? null
          : (roomId: room.id, eventId: eventId!, variant: previewVariant),
      style: style,
      maxLines: maxLines,
      textColor: textColor,
      linkColor: linkStyle.color ?? textColor,
      onFoldedLineCountChanged: onFoldedLineCountChanged,
    );
  }
}

typedef _PreviewLayoutResult = ({int? cutoff, int foldedLineCount});

class _CollapsibleText extends StatefulWidget {
  final InlineSpan span;
  final String html;
  final bool preserveWhitespace;
  final TextStyle style;
  final TextStyle linkStyle;
  final int maxLines;
  final Color textColor;
  final Color linkColor;
  final MessagePreviewKey? previewKey;
  final ValueChanged<int>? onFoldedLineCountChanged;

  const _CollapsibleText({
    required this.span,
    required this.html,
    required this.preserveWhitespace,
    required this.style,
    required this.linkStyle,
    required this.maxLines,
    required this.textColor,
    required this.linkColor,
    this.previewKey,
    this.onFoldedLineCountChanged,
  });

  @override
  State<_CollapsibleText> createState() => _CollapsibleTextState();
}

class _CollapsibleTextState extends State<_CollapsibleText> {
  bool _expanded = false;
  int? _foldedLineCount;
  int? _reportedLineCount;
  bool _reportScheduled = false;

  @override
  void didUpdateWidget(_CollapsibleText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.previewKey != widget.previewKey) _expanded = false;
    if (oldWidget.onFoldedLineCountChanged != widget.onFoldedLineCountChanged) {
      _reportedLineCount = null;
    }
  }

  void _report(int lines) {
    _foldedLineCount = lines;
    if (widget.onFoldedLineCountChanged == null ||
        _reportedLineCount == lines ||
        _reportScheduled) {
      return;
    }
    _reportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      if (!mounted) return;
      final lines = _foldedLineCount;
      final callback = widget.onFoldedLineCountChanged;
      if (callback == null || lines == null || lines == _reportedLineCount) {
        return;
      }
      _reportedLineCount = lines;
      callback(lines);
    });
  }

  @override
  Widget build(BuildContext context) {
    final span = widget.span;
    var needsRenderedMeasurement =
        MediaQuery.maybeLineHeightScaleFactorOverrideOf(context) != null ||
        MediaQuery.maybeLetterSpacingOverrideOf(context) != null ||
        MediaQuery.maybeWordSpacingOverrideOf(context) != null;
    span.visitChildren((child) {
      needsRenderedMeasurement |= child is PlaceholderSpan;
      return !needsRenderedMeasurement;
    });
    final text = _PreviewText(context, widget.style, span);
    final plainText = span.toPlainText(includeSemanticsLabels: false);
    final key = widget.previewKey;
    final cache =
        key == null ||
            needsRenderedMeasurement ||
            plainText.length <= widget.maxLines
        ? null
        : TranslationRuntime.instance.messageMetadataCache;
    final persistence = key != null && cache != null
        ? (
            key: key,
            cache: cache,
            signature: text.signature(
              widget.html,
              widget.preserveWhitespace,
              widget.linkStyle,
              widget.maxLines,
            ),
          )
        : null;
    final l10n = L10n.of(context);
    return _MessagePreviewLayout(
      measurement: needsRenderedMeasurement
          ? _PreviewMeasurement(
              child: TickerMode(
                enabled: false,
                child: ExcludeFocus(
                  child: SelectionContainer.disabled(
                    child: Text.rich(span, style: widget.style),
                  ),
                ),
              ),
            )
          : null,
      text: text,
      measure: (constraints, paragraph) {
        if (paragraph != null) {
          final result = _PreviewLineMeasurement.fromParagraph(
            paragraph,
            widget.maxLines,
          );
          _report(result.foldedLineCount);
          return result;
        }
        final width = constraints.maxWidth;
        final signature = persistence == null
            ? null
            : '${persistence.signature}/$width';
        final saved = persistence?.cache.messagePreview(persistence.key);
        final cutoff = saved?.cutoff;
        final _PreviewLayoutResult result;
        if (saved != null &&
            saved.signature == signature &&
            cutoff != null &&
            cutoff > 0 &&
            cutoff < plainText.length &&
            saved.foldedLines > 0 &&
            saved.foldedLines <= widget.maxLines) {
          result = (cutoff: cutoff, foldedLineCount: saved.foldedLines);
        } else {
          final painter = text.painter()..layout(maxWidth: width);
          try {
            result = _PreviewLineMeasurement.measure(
              _ParagraphLayout(painter, const []),
              text.span,
              widget.maxLines,
            );
          } finally {
            painter.dispose();
          }
          final cutoff = result.cutoff;
          if (persistence != null && signature != null && cutoff != null) {
            persistence.cache.rememberMessagePreview(persistence.key, (
              signature: signature,
              cutoff: cutoff,
              foldedLines: result.foldedLineCount,
            ));
          }
        }
        _report(result.foldedLineCount);
        return result;
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final cutoff = (constraints as _PreviewConstraints).cutoff;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedSize(
                duration: FluffyThemes.animationDuration,
                curve: FluffyThemes.animationCurve,
                alignment: AlignmentDirectional.topStart,
                child: Text.rich(
                  !_expanded && cutoff != null ? _takeSpan(span, cutoff) : span,
                  style: widget.style,
                  selectionColor: widget.textColor.withAlpha(128),
                ),
              ),
              if (cutoff != null)
                Center(
                  child: TextButton.icon(
                    onPressed: () => setState(() => _expanded = !_expanded),
                    style: TextButton.styleFrom(
                      foregroundColor: widget.linkColor,
                    ),
                    icon: Icon(
                      _expanded ? Icons.arrow_drop_up : Icons.arrow_drop_down,
                    ),
                    label: Text(_expanded ? l10n.showLess : l10n.showMore),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _PreviewText {
  final InlineSpan span;
  final TextStyle style;
  final TextDirection direction;
  final TextAlign align;
  final TextScaler scaler;
  final Locale? locale;
  final TextWidthBasis widthBasis;
  final TextHeightBehavior? heightBehavior;

  factory _PreviewText(BuildContext context, TextStyle style, InlineSpan span) {
    final defaults = DefaultTextStyle.of(context);
    var effectiveStyle = defaults.style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      effectiveStyle = effectiveStyle.merge(
        const TextStyle(fontWeight: FontWeight.bold),
      );
    }
    return _PreviewText._(
      span: TextSpan(style: effectiveStyle, children: [span]),
      style: effectiveStyle,
      direction: Directionality.of(context),
      align: defaults.textAlign ?? TextAlign.start,
      scaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      widthBasis: defaults.textWidthBasis,
      heightBehavior:
          defaults.textHeightBehavior ??
          DefaultTextHeightBehavior.maybeOf(context),
    );
  }

  const _PreviewText._({
    required this.span,
    required this.style,
    required this.direction,
    required this.align,
    required this.scaler,
    required this.locale,
    required this.widthBasis,
    required this.heightBehavior,
  });

  TextPainter painter() => TextPainter(
    text: span,
    textDirection: direction,
    textAlign: align,
    textScaler: scaler,
    locale: locale,
    textWidthBasis: widthBasis,
    textHeightBehavior: heightBehavior,
  );

  String signature(
    String html,
    bool preserveWhitespace,
    TextStyle linkStyle,
    int maxLines,
  ) {
    List<Object?> font(TextStyle style) => [
      style.fontFamily,
      style.fontFamilyFallback,
      style.fontSize,
      scaler.scale(style.fontSize ?? 14),
      style.fontWeight?.value,
      style.fontStyle?.index,
      style.letterSpacing,
      style.wordSpacing,
      style.height,
      style.textBaseline?.index,
      style.leadingDistribution?.index,
      style.locale?.toLanguageTag(),
      style.fontFeatures?.map((item) => [item.feature, item.value]).toList(),
      style.fontVariations?.map((item) => [item.axis, item.value]).toList(),
    ];
    final input = jsonEncode([
      1,
      html,
      preserveWhitespace,
      maxLines,
      direction.index,
      align.index,
      locale?.toLanguageTag(),
      widthBasis.index,
      heightBehavior?.applyHeightToFirstAscent,
      heightBehavior?.applyHeightToLastDescent,
      heightBehavior?.leadingDistribution.index,
      font(style),
      font(linkStyle),
    ]);
    return sha256.convert(utf8.encode(input)).toString();
  }
}

typedef _MeasurePreview =
    _PreviewLayoutResult Function(
      BoxConstraints constraints,
      RenderParagraph? paragraph,
    );

class _MessagePreviewLayout extends MultiChildRenderObjectWidget {
  final _PreviewText text;
  final _MeasurePreview measure;

  _MessagePreviewLayout({
    required Widget child,
    Widget? measurement,
    required this.text,
    required this.measure,
  }) : super(children: [child, ?measurement]);

  @override
  _RenderMessagePreviewLayout createRenderObject(BuildContext context) =>
      _RenderMessagePreviewLayout(text, measure);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMessagePreviewLayout renderObject,
  ) {
    renderObject.updateMeasurement(text, measure);
  }
}

class _PreviewConstraints extends BoxConstraints {
  final int? cutoff;

  _PreviewConstraints(BoxConstraints constraints, this.cutoff)
    : super(
        minWidth: constraints.minWidth,
        maxWidth: constraints.maxWidth,
        minHeight: constraints.minHeight,
        maxHeight: constraints.maxHeight,
      );

  @override
  bool operator ==(Object other) =>
      other is _PreviewConstraints && super == other && cutoff == other.cutoff;

  @override
  int get hashCode => Object.hash(super.hashCode, cutoff);
}

class _PreviewMeasurement extends Offstage {
  const _PreviewMeasurement({required super.child});

  @override
  RenderOffstage createRenderObject(BuildContext context) =>
      _RenderPreviewMeasurement();
}

class _RenderPreviewMeasurement extends RenderOffstage {
  _RenderPreviewMeasurement() : super(offstage: true);

  int layoutRevision = 0;

  @override
  bool get sizedByParent => false;

  @override
  void performLayout() {
    child?.layout(constraints, parentUsesSize: true);
    size = constraints.smallest;
    layoutRevision++;
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      child?.getMinIntrinsicWidth(height) ?? 0;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      child?.getMaxIntrinsicWidth(height) ?? 0;
}

class _PreviewParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderMessagePreviewLayout extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _PreviewParentData> {
  _PreviewText _text;
  _MeasurePreview _measure;
  (double, _RenderPreviewMeasurement?, int?)? _measuredLayout;
  int? _cutoff;

  _RenderMessagePreviewLayout(this._text, this._measure);

  _RenderPreviewMeasurement? get _measurement =>
      childCount == 2 ? lastChild as _RenderPreviewMeasurement : null;

  void updateMeasurement(_PreviewText text, _MeasurePreview measure) {
    _text = text;
    _measure = measure;
    _measuredLayout = null;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _PreviewParentData) {
      child.parentData = _PreviewParentData();
    }
  }

  @override
  void performLayout() {
    final visible = firstChild!;
    final widthConstraints = BoxConstraints(maxWidth: constraints.maxWidth);
    final measurement = _measurement;
    measurement?.layout(widthConstraints, parentUsesSize: true);
    final layout = (
      constraints.maxWidth,
      measurement,
      measurement?.layoutRevision,
    );
    if (_measuredLayout != layout) {
      // Flutter permits reading nested placeholder sizes in a layout callback.
      invokeLayoutCallback<BoxConstraints>((_) {
        _cutoff = _measure(
          widthConstraints,
          measurement == null ? null : _findParagraph(measurement),
        ).cutoff;
      });
      _measuredLayout = layout;
    }
    visible.layout(
      _PreviewConstraints(constraints, _cutoff),
      parentUsesSize: true,
    );
    size = visible.size;
  }

  double _textWidth({required bool minimum}) {
    final painter = _text.painter()..layout();
    try {
      return minimum ? painter.minIntrinsicWidth : painter.maxIntrinsicWidth;
    } finally {
      painter.dispose();
    }
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _measurement?.getMinIntrinsicWidth(height) ?? _textWidth(minimum: true);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _measurement?.getMaxIntrinsicWidth(height) ?? _textWidth(minimum: false);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      firstChild!.hitTest(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      context.paintChild(firstChild!, offset);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    final visible = firstChild;
    if (visible != null) visitor(visible);
  }
}

InlineSpan _takeSpan(InlineSpan span, int length) {
  var remaining = length;
  InlineSpan take(InlineSpan span) {
    if (span is! TextSpan) {
      remaining = math.max(
        0,
        remaining - span.toPlainText(includeSemanticsLabels: false).length,
      );
      return span;
    }
    final text = span.text;
    final textLength = text?.length ?? 0;
    final visibleLength = math.min(remaining, textLength);
    remaining -= visibleLength;
    final originalChildren = span.children ?? const <InlineSpan>[];
    final children = <InlineSpan>[];
    var complete = visibleLength == textLength;
    for (final child in originalChildren) {
      if (remaining == 0) {
        complete = false;
        break;
      }
      final prefix = take(child);
      children.add(prefix);
      if (!identical(prefix, child)) complete = false;
    }
    if (complete) return span;
    return TextSpan(
      text: text?.substring(0, visibleLength),
      children: children,
      style: span.style,
      recognizer: span.recognizer,
      mouseCursor: span.mouseCursor,
      onEnter: span.onEnter,
      onExit: span.onExit,
      locale: span.locale,
      spellOut: span.spellOut,
    );
  }

  return take(span);
}

class MessageTextLayoutProbe extends SingleChildRenderObjectWidget {
  final ValueChanged<int>? onFoldedLineCountChanged;

  const MessageTextLayoutProbe({
    super.key,
    this.onFoldedLineCountChanged,
    required super.child,
  });

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMessageLayoutProbe(onFoldedLineCountChanged);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    final probe = renderObject as _RenderMessageLayoutProbe;
    probe
      ..onFoldedLineCountChanged = onFoldedLineCountChanged
      ..markNeedsLayout();
  }
}

class _RenderMessageLayoutProbe extends RenderProxyBox {
  _RenderMessageLayoutProbe(this._onFoldedLineCountChanged);

  ValueChanged<int>? _onFoldedLineCountChanged;
  bool _measurementPending = false;
  int _measurementGeneration = 0;
  int? _lastFoldedLineCount;
  InlineSpan? _lastSpan;

  set onFoldedLineCountChanged(ValueChanged<int>? value) {
    if (_onFoldedLineCountChanged == value) return;
    _onFoldedLineCountChanged = value;
    _lastFoldedLineCount = null;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    markNeedsLayout();
  }

  @override
  void detach() {
    _measurementGeneration++;
    _measurementPending = false;
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    if (_measurementPending) return;
    _measurementPending = true;
    final generation = _measurementGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (generation != _measurementGeneration) return;
      _measurementPending = false;
      if (!attached || !hasSize) return;
      // Inline widgets are descendants of the paragraph. Their sizes may only
      // be inspected once the active layout pass has finished.
      final paragraph = child == null ? null : _findParagraph(child!);
      if (paragraph == null || !paragraph.hasSize) return;
      if (_lastSpan != paragraph.text) _lastFoldedLineCount = null;
      _lastSpan = paragraph.text;
      final result = _PreviewLineMeasurement.fromParagraph(paragraph, null);
      if (result.foldedLineCount == _lastFoldedLineCount) return;
      _lastFoldedLineCount = result.foldedLineCount;
      _onFoldedLineCountChanged?.call(result.foldedLineCount);
    });
  }
}

RenderParagraph? _findParagraph(RenderObject node) {
  if (node is RenderParagraph) return node;
  RenderParagraph? paragraph;
  node.visitChildren((child) {
    paragraph ??= _findParagraph(child);
  });
  return paragraph;
}

class _PreviewLineMeasurement {
  static _PreviewLayoutResult fromParagraph(
    RenderParagraph paragraph,
    int? maxLines,
  ) {
    final layout = _layoutParagraph(paragraph);
    try {
      return measure(layout, paragraph.text, maxLines);
    } finally {
      layout.painter.dispose();
    }
  }

  static _PreviewLayoutResult measure(
    _ParagraphLayout layout,
    InlineSpan span,
    int? maxLines,
  ) {
    final lines = layout.painter.computeLineMetrics();
    if (layout.placeholders.isEmpty &&
        (maxLines == null || lines.length <= maxLines)) {
      return (cutoff: null, foldedLineCount: lines.length);
    }
    var remainingLines = maxLines;
    int? cutoff;
    for (var index = 0; index < lines.length; index++) {
      final linesLeft = remainingLines;
      if (linesLeft == null) break;
      final line = lines[index];
      final boundary = layout.painter.getLineBoundary(
        layout.painter.getPositionForOffset(Offset(line.left, line.baseline)),
      );
      final placeholders = layout.placeholders.where(
        (placeholder) =>
            placeholder.offset >= boundary.start &&
            placeholder.offset < boundary.end,
      );
      final lineCount = placeholders.fold(
        1,
        (count, placeholder) => math.max(count, placeholder.lines),
      );
      if (linesLeft < lineCount) {
        final crossing = placeholders.where(
          (placeholder) => placeholder.lines > linesLeft,
        );
        final offset = crossing.isNotEmpty
            ? crossing.first.offset
            : boundary.start;
        cutoff = _nonemptyPrefix(span, offset);
        break;
      }
      remainingLines = linesLeft - lineCount;
      if (remainingLines == 0 && index < lines.length - 1) {
        cutoff = _nonemptyPrefix(span, boundary.end);
        break;
      }
    }
    final foldedCutoff = cutoff;
    var foldedLineCount = 0;
    for (final line in lines) {
      final boundary = layout.painter.getLineBoundary(
        layout.painter.getPositionForOffset(Offset(line.left, line.baseline)),
      );
      if (foldedCutoff != null && boundary.start >= foldedCutoff) break;
      foldedLineCount += layout.placeholders
          .where(
            (placeholder) =>
                placeholder.offset >= boundary.start &&
                placeholder.offset < boundary.end &&
                (foldedCutoff == null || placeholder.offset < foldedCutoff),
          )
          .fold(1, (count, placeholder) => math.max(count, placeholder.lines));
    }
    return (cutoff: cutoff, foldedLineCount: foldedLineCount);
  }

  static _ParagraphLayout _layoutParagraph(RenderParagraph paragraph) {
    final dimensions = <PlaceholderDimensions>[];
    final placeholders = <({int offset, int lines})>[];
    var textOffset = 0;
    var placeholder = paragraph.firstChild;
    paragraph.text.visitChildren((span) {
      if (span is TextSpan) {
        textOffset += span.text?.length ?? 0;
        return true;
      }
      if (span is PlaceholderSpan) {
        final box = placeholder;
        if (box != null) {
          dimensions.add(
            PlaceholderDimensions(
              size: box.size,
              alignment: span.alignment,
              baseline: span.baseline,
              baselineOffset: span.alignment == PlaceholderAlignment.baseline
                  ? box.getDryBaseline(box.constraints, span.baseline!)
                  : null,
            ),
          );
          placeholders.add((offset: textOffset, lines: _countLines(box)));
          placeholder = paragraph.childAfter(box);
        }
        textOffset++;
      }
      return true;
    });
    final painter = TextPainter(
      text: paragraph.text,
      textAlign: paragraph.textAlign,
      textDirection: paragraph.textDirection,
      textScaler: paragraph.textScaler,
      locale: paragraph.locale,
      strutStyle: paragraph.strutStyle,
      textWidthBasis: paragraph.textWidthBasis,
      textHeightBehavior: paragraph.textHeightBehavior,
    );
    painter
      ..setPlaceholderDimensions(dimensions)
      ..layout(
        minWidth: paragraph.constraints.minWidth,
        maxWidth: paragraph.constraints.maxWidth,
      );
    return _ParagraphLayout(painter, placeholders);
  }

  static int _countLines(RenderObject node) {
    if (node is RenderTable) {
      var count = 0;
      for (var row = 0; row < node.rows; row++) {
        count += node
            .row(row)
            .fold(1, (lines, cell) => math.max(lines, _countLines(cell)));
      }
      return count;
    }
    if (node is RenderParagraph) {
      final layout = _layoutParagraph(node);
      try {
        return layout.painter.computeLineMetrics().fold(0, (count, line) {
          final boundary = layout.painter.getLineBoundary(
            layout.painter.getPositionForOffset(
              Offset(line.left, line.baseline),
            ),
          );
          return count +
              layout.placeholders
                  .where(
                    (placeholder) =>
                        placeholder.offset >= boundary.start &&
                        placeholder.offset < boundary.end,
                  )
                  .fold(
                    1,
                    (lines, placeholder) => math.max(lines, placeholder.lines),
                  );
        });
      } finally {
        layout.painter.dispose();
      }
    }
    var count = 1;
    node.visitChildren((child) {
      count = math.max(count, _countLines(child));
    });
    return count;
  }

  static int? _nonemptyPrefix(InlineSpan span, int offset) {
    final text = span.toPlainText(includeSemanticsLabels: false);
    if (offset >= text.length || text.substring(offset).trim().isEmpty) {
      return null;
    }
    final prefix = text.substring(0, offset).trimRight();
    if (prefix.trim().isEmpty) return null;
    return prefix.length;
  }
}

class _ParagraphLayout {
  final TextPainter painter;
  final List<({int offset, int lines})> placeholders;

  const _ParagraphLayout(this.painter, this.placeholders);
}

class MatrixPill extends StatelessWidget {
  final String name;
  final BuildContext outerContext;
  final Uri? avatar;
  final String uri;
  final double? fontSize;
  final Color? color;

  const MatrixPill({
    super.key,
    required this.name,
    required this.outerContext,
    this.avatar,
    required this.uri,
    required this.fontSize,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      splashColor: Colors.transparent,
      onTap: UrlLauncher(outerContext, uri).launchUrl,
      child: Text.rich(
        TextSpan(
          children: [
            WidgetSpan(
              child: Padding(
                padding: const EdgeInsetsDirectional.only(end: 4.0),
                child: Avatar(mxContent: avatar, name: name, size: 16),
              ),
            ),
            TextSpan(
              text: name,
              style: TextStyle(
                color: color,
                decorationColor: color,
                decoration: TextDecoration.underline,
                fontSize: fontSize,
                height: 1.25,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

extension on String {
  Color? get hexToColor {
    var hexCode = this;
    if (hexCode.startsWith('#')) hexCode = hexCode.substring(1);
    if (hexCode.length == 6) hexCode = 'FF$hexCode';
    final colorValue = int.tryParse(hexCode, radix: 16);
    return colorValue == null ? null : Color(colorValue);
  }
}

extension on dom.Element {
  dom.Element get rootElement => parent?.rootElement ?? this;
}
