// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:material_ui/material_ui.dart';

class RecoveryPage extends StatelessWidget {
  final String title;
  final String description;
  final String details;
  final IconData icon;
  final List<Widget> information;
  final List<Widget> actions;
  final bool busy;

  const RecoveryPage({
    required this.title,
    required this.description,
    required this.details,
    required this.actions,
    this.icon = Icons.warning_amber_rounded,
    this.information = const [],
    this.busy = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(SettingsSpacing.section),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 40, color: theme.colorScheme.error),
                      const SizedBox(width: SettingsSpacing.inset),
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            title,
                            style: theme.textTheme.headlineSmall,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: SettingsSpacing.inset),
                  Text(description),
                  for (final section in information) ...[
                    const SizedBox(height: SettingsSpacing.inset),
                    section,
                  ],
                  const SizedBox(height: SettingsSpacing.section),
                  if (busy) ...[
                    const LinearProgressIndicator(),
                    const SizedBox(height: SettingsSpacing.inset),
                  ],
                  Wrap(
                    spacing: SettingsSpacing.actions,
                    runSpacing: SettingsSpacing.actions,
                    children: actions,
                  ),
                  const SizedBox(height: SettingsSpacing.section),
                  Text(
                    L10n.of(context).recoveryTechnicalDetails,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: SettingsSpacing.actions),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(SettingsSpacing.inset),
                      child: SelectableText(
                        details,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
