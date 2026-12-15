// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

typedef TranslationPlaceholderLayout = ({
  String? text,
  int foldedLines,
  TextStyle style,
  double originalFontSize,
  TextScaler scaler,
  TextDirection direction,
  Locale? locale,
  double width,
  int previewLines,
  double scale,
  int maxLines,
});

double translationPlaceholderHeight(TranslationPlaceholderLayout layout) {
  if (layout.maxLines == 0 || layout.scale == 0) return 0;
  final painter = TextPainter(
    text: TextSpan(style: layout.style),
    textDirection: layout.direction,
    textScaler: layout.scaler,
    locale: layout.locale,
    maxLines: layout.previewLines > 0 ? layout.previewLines : null,
  );
  try {
    final lineHeight = painter.preferredLineHeight;
    if (layout.text == null) {
      final scaled = layout.foldedLines * layout.scale;
      final count = scaled.clamp(1, layout.maxLines).ceil();
      return lineHeight * count;
    }
    painter.text = TextSpan(
      text: layout.text,
      style: layout.style.copyWith(fontSize: layout.originalFontSize),
    );
    painter.layout(maxWidth: layout.width);
    final lines = painter.computeLineMetrics();
    var paragraphWidth = 0.0;
    var count = 0;
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      paragraphWidth += line.width;
      // A folded preview can end in the middle of a soft-wrapped paragraph.
      if (!line.hardBreak && index < lines.length - 1) continue;

      // Ignore subpixel rounding noise at exact line boundaries.
      final scaled = (paragraphWidth * layout.scale - 0.01) / layout.width;
      count += scaled.clamp(1, layout.maxLines - count).ceil();
      if (count >= layout.maxLines) break;
      paragraphWidth = 0;
    }
    return lineHeight * math.max(1, count);
  } finally {
    painter.dispose();
  }
}
