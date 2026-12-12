// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:matrix/matrix.dart';

class TranslationTestLogs {
  final _previous = Set<LogEvent>.identity()..addAll(Logs().outputEvents);

  List<String> get warnings => _messages(Level.warning);
  List<String> get errors => _messages(Level.error);

  List<String> _messages(Level level) => Logs().outputEvents
      .where((event) => !_previous.contains(event) && event.level == level)
      .map(
        (event) => [
          event.title,
          ?event.exception,
          ?event.stackTrace,
        ].join('\n'),
      )
      .where((message) => message.startsWith('[Translation]'))
      .toList();
}
