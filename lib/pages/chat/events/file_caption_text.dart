// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/utils/url_launcher.dart';
import 'package:flutter_linkify/flutter_linkify.dart';
import 'package:material_ui/material_ui.dart';

import 'html_message.dart';

class FileCaptionText extends StatelessWidget {
  final String description;
  final Color textColor;
  final Color? linkColor;
  final double fontSize;
  final List<Shadow>? textShadows;
  final ValueChanged<int>? onFoldedLineCountChanged;

  const FileCaptionText({
    super.key,
    required this.description,
    required this.textColor,
    required this.linkColor,
    required this.fontSize,
    this.textShadows,
    this.onFoldedLineCountChanged,
  });

  @override
  Widget build(BuildContext context) {
    final text = Linkify(
      text: description,
      textScaleFactor: MediaQuery.textScalerOf(context).scale(1),
      style: TextStyle(
        color: textColor,
        fontSize: fontSize,
        shadows: textShadows,
      ),
      options: const LinkifyOptions(humanize: false),
      linkStyle: TextStyle(
        color: linkColor,
        fontSize: fontSize,
        decoration: TextDecoration.underline,
        decorationColor: linkColor,
        shadows: textShadows,
      ),
      onOpen: (url) => UrlLauncher(context, url.url).launchUrl(),
    );
    if (onFoldedLineCountChanged == null) return text;
    return MessageTextLayoutProbe(
      onFoldedLineCountChanged: onFoldedLineCountChanged,
      child: text,
    );
  }
}
