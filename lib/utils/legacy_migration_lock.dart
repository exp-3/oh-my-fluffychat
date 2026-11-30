// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

export 'legacy_migration_lock_native.dart'
    if (dart.library.html) 'legacy_migration_lock_web.dart';
