// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:js_interop';

import 'package:web/web.dart' as web;

@JS('navigator.locks')
external web.LockManager? get _locks;

// ignore: unused-code
Future<void> coordinateLegacyMigration(Future<void> Function() action) async {
  final locks = _locks;
  if (locks == null) return action();
  Future<JSAny?> run() async {
    await action();
    return null;
  }

  await locks
      .request('fluffychat.legacy.names', ((web.Lock _) => run().toJS).toJS)
      .toDart;
}
