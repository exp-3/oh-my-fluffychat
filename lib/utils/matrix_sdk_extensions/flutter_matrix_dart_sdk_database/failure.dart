// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

enum DatabaseFailureReason {
  encryptionKeyUnavailable,
  secureStorageUnavailable,
  databaseOpenFailed,
  initializationFailed,
}

class MatrixDatabaseInitializationFailure implements Exception {
  final String clientName;
  final Object cause;
  final DatabaseFailureReason reason;
  final StackTrace? stackTrace;

  const MatrixDatabaseInitializationFailure(
    this.clientName,
    this.cause, {
    this.reason = DatabaseFailureReason.initializationFailed,
    this.stackTrace,
  });

  @override
  String toString() =>
      'Unable to initialize the local archive for "$clientName": $cause';
}

class DatabaseEncryptionKeyUnavailable implements Exception {
  final Object cause;

  const DatabaseEncryptionKeyUnavailable(this.cause);

  @override
  String toString() => 'The existing database key is unavailable: $cause';
}
