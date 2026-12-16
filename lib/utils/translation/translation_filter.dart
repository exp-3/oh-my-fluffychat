// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_linkify/flutter_linkify.dart'
    show LinkifyOptions, TextElement, UrlElement, UrlLinkifier;

final _latinLetter = RegExp(
  r'^(?=\p{L})\p{Script=Latin}\p{M}*$',
  unicode: true,
);

const _emojiBase =
    r'(?:\p{Emoji_Presentation}|(?=\p{Emoji})\p{Extended_Pictographic})'
    r'\uFE0F?\p{Emoji_Modifier}?';

final _nonVerbalToken = RegExp(
  r'\u{1F3F4}[\u{E0020}-\u{E007E}]+\u{E007F}'
  r'|[0-9#*]\uFE0F?\u20E3'
  '|$_emojiBase(?:\\u200D$_emojiBase)*'
  r'|[+＋−](?=\p{Nd})'
  r'|[\p{Nd}\p{White_Space}\p{P}]',
  unicode: true,
);

bool shouldSkipTranslation(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return false;
  if (trimmed == '=' || _latinLetter.hasMatch(trimmed)) return true;

  var offset = 0;
  while (offset < trimmed.length) {
    final match = _nonVerbalToken.matchAsPrefix(trimmed, offset);
    if (match == null) break;
    offset = match.end;
  }
  if (offset == trimmed.length) return true;

  final elements = const UrlLinkifier().parse([
    TextElement(text),
  ], const LinkifyOptions(humanize: false));
  return elements.length == 1 &&
      elements.single is UrlElement &&
      elements.single.originText == text;
}
