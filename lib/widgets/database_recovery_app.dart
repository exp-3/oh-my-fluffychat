// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/config/themes.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/custom_scroll_behaviour.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/flutter_matrix_dart_sdk_database/builder.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:fluffychat/widgets/recovery_page.dart';
import 'package:fluffychat/widgets/settings_checkbox_list_tile.dart';
import 'package:fluffychat/widgets/theme_builder.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';

typedef DatabaseRecoveryCallback =
    Future<void> Function(
      MatrixDatabaseInitializationFailure failure, {
      required bool reset,
    });

class DatabaseRecoveryApp extends StatelessWidget {
  final MatrixDatabaseInitializationFailure failure;
  final DatabaseRecoveryCallback recover;

  const DatabaseRecoveryApp({
    required this.failure,
    required this.recover,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return ThemeBuilder(
      builder: (context, themeMode, primaryColor, fontFamily) => MaterialApp(
        title: AppSettings.applicationName.value,
        themeMode: themeMode,
        theme: FluffyThemes.buildTheme(
          context,
          Brightness.light,
          primaryColor,
          fontFamily,
        ),
        darkTheme: FluffyThemes.buildTheme(
          context,
          Brightness.dark,
          primaryColor,
          fontFamily,
        ),
        scrollBehavior: CustomScrollBehavior(),
        localizationsDelegates: [
          ...L10n.localizationsDelegates,
          ...GlobalMaterialLocalizations.delegates,
          ...GlobalCupertinoLocalizations.delegates,
        ],
        supportedLocales: L10n.supportedLocales,
        home: _DatabaseRecoveryPage(failure: failure, recover: recover),
      ),
    );
  }
}

class _DatabaseRecoveryPage extends StatefulWidget {
  final MatrixDatabaseInitializationFailure failure;
  final DatabaseRecoveryCallback recover;

  const _DatabaseRecoveryPage({required this.failure, required this.recover});

  @override
  State<_DatabaseRecoveryPage> createState() => _DatabaseRecoveryPageState();
}

class _DatabaseRecoveryPageState extends State<_DatabaseRecoveryPage> {
  late MatrixDatabaseInitializationFailure failure = widget.failure;
  Object? _operationError;
  StackTrace? _operationStackTrace;
  var busy = false;
  var confirmingReset = false;
  var resetAcknowledged = false;
  var detailsCopied = false;
  String? _resetClientName;

  bool get canReset => switch (failure.reason) {
    DatabaseFailureReason.encryptionKeyUnavailable ||
    DatabaseFailureReason.secureStorageUnavailable => false,
    DatabaseFailureReason.databaseOpenFailed ||
    DatabaseFailureReason.initializationFailed => true,
  };

  String get title => switch (failure.reason) {
    DatabaseFailureReason.encryptionKeyUnavailable => L10n.of(
      context,
    ).databaseRecoveryKeyUnavailable,
    DatabaseFailureReason.secureStorageUnavailable => L10n.of(
      context,
    ).databaseRecoverySecureStorageUnavailable,
    DatabaseFailureReason.databaseOpenFailed => L10n.of(
      context,
    ).databaseRecoveryOpenFailed,
    DatabaseFailureReason.initializationFailed => L10n.of(
      context,
    ).databaseInitializationFailed,
  };

  String get description => switch (failure.reason) {
    DatabaseFailureReason.encryptionKeyUnavailable => L10n.of(
      context,
    ).databaseRecoveryKeyUnavailableBody,
    DatabaseFailureReason.secureStorageUnavailable => L10n.of(
      context,
    ).databaseRecoverySecureStorageUnavailableBody,
    DatabaseFailureReason.databaseOpenFailed => L10n.of(
      context,
    ).databaseRecoveryOpenFailedBody,
    DatabaseFailureReason.initializationFailed => L10n.of(
      context,
    ).databaseRecoveryInitializationFailedBody,
  };

  String get preservationMessage {
    if (_resetClientName != null) {
      return [
        L10n.of(context).databaseRecoveryResetAttempted,
        _resetClientName,
      ].join('\n');
    }
    return L10n.of(context).databaseRecoveryPreserved;
  }

  String get details => [
    '${L10n.of(context).account}: ${failure.clientName}',
    title,
    failure.cause.toString(),
    if (failure.stackTrace != null) failure.stackTrace.toString(),
    if (_operationError != null) ...[
      L10n.of(context).recoveryOperationFailed,
      _operationError.toString(),
      if (_operationStackTrace != null) _operationStackTrace.toString(),
    ],
  ].join('\n\n');

  void showResetConfirmation() {
    if (busy || !canReset) return;
    setState(() {
      confirmingReset = true;
      resetAcknowledged = false;
    });
  }

  void cancelReset() {
    if (busy) return;
    setState(() {
      confirmingReset = false;
      resetAcknowledged = false;
    });
  }

  void acknowledgeReset(bool? acknowledged) {
    if (busy) return;
    setState(() => resetAcknowledged = acknowledged == true);
  }

  Future<void> copyDetails() async {
    if (busy) return;
    try {
      await Clipboard.setData(ClipboardData(text: details));
      if (mounted && !busy) setState(() => detailsCopied = true);
    } catch (error, stackTrace) {
      if (!mounted || busy) return;
      setState(() {
        detailsCopied = false;
        _operationError = error;
        _operationStackTrace = stackTrace;
      });
    }
  }

  Future<void> retry() => _recover(reset: false);

  Future<void> reset() async {
    if (!canReset || !confirmingReset || !resetAcknowledged) return;
    await _recover(reset: true);
  }

  Future<void> _recover({required bool reset}) async {
    if (busy) return;
    var recovered = false;
    setState(() {
      busy = true;
      confirmingReset = false;
      resetAcknowledged = false;
      detailsCopied = false;
      _operationError = null;
      _operationStackTrace = null;
      if (reset) _resetClientName = failure.clientName;
    });
    try {
      await widget.recover(failure, reset: reset);
      recovered = true;
    } catch (error, stackTrace) {
      Logs().e('Unable to recover the local archive', error, stackTrace);
      if (!mounted) return;
      setState(() {
        _operationError = error;
        _operationStackTrace = stackTrace;
        if (error is MatrixDatabaseInitializationFailure) {
          failure = error;
          _operationError = null;
          _operationStackTrace = null;
        }
      });
    } finally {
      if (!recovered && mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _DatabaseRecoveryView(this);
}

class _DatabaseRecoveryView extends StatelessWidget {
  final _DatabaseRecoveryPageState controller;

  const _DatabaseRecoveryView(this.controller);

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    return RecoveryPage(
      title: controller.title,
      description: controller.description,
      details: controller.details,
      icon: controller.canReset ? Icons.storage_rounded : Icons.key_off_rounded,
      busy: controller.busy,
      information: [
        SelectableText('${l10n.account}: ${controller.failure.clientName}'),
        Text(controller.preservationMessage),
        if (controller.confirmingReset)
          Material(
            color: colorScheme.errorContainer,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(SettingsSpacing.inset),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.databaseRecoveryResetWarning,
                    style: TextStyle(color: colorScheme.onErrorContainer),
                  ),
                  const SizedBox(height: SettingsSpacing.field),
                  SettingsCheckboxListTile(
                    title: Text(l10n.databaseRecoveryResetConfirm),
                    value: controller.resetAcknowledged,
                    onChanged: controller.busy
                        ? null
                        : controller.acknowledgeReset,
                  ),
                ],
              ),
            ),
          ),
        if (controller.detailsCopied)
          Semantics(liveRegion: true, child: Text(l10n.copiedToClipboard)),
        if (controller._operationError != null)
          Semantics(
            liveRegion: true,
            child: Text(
              l10n.recoveryOperationFailed,
              style: TextStyle(color: colorScheme.error),
            ),
          ),
      ],
      actions: [
        FilledButton.icon(
          onPressed: controller.busy ? null : controller.retry,
          icon: const Icon(Icons.refresh_rounded),
          label: Text(l10n.tryAgain),
        ),
        OutlinedButton.icon(
          onPressed: controller.busy ? null : controller.copyDetails,
          icon: const Icon(Icons.copy_rounded),
          label: Text(l10n.copyToClipboard),
        ),
        if (controller.canReset && !controller.confirmingReset)
          TextButton(
            onPressed: controller.busy
                ? null
                : controller.showResetConfirmation,
            style: TextButton.styleFrom(foregroundColor: colorScheme.error),
            child: Text(l10n.databaseRecoveryReset),
          ),
        if (controller.confirmingReset) ...[
          TextButton(
            onPressed: controller.busy ? null : controller.cancelReset,
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: controller.busy || !controller.resetAcknowledged
                ? null
                : controller.reset,
            style: FilledButton.styleFrom(
              backgroundColor: colorScheme.error,
              foregroundColor: colorScheme.onError,
            ),
            child: Text(l10n.databaseRecoveryResetNow),
          ),
        ],
      ],
    );
  }
}
