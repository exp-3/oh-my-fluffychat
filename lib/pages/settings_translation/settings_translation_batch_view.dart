// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:fluffychat/widgets/settings_checkbox_list_tile.dart';
import 'package:material_ui/material_ui.dart';

typedef TranslationBatchDraft = ({
  TranslationBatchSettings settings,
  bool applyToOthers,
});

class SettingsTranslationBatch extends StatefulWidget {
  final TranslationBatchSettings settings;
  final bool applyToOthers;

  const SettingsTranslationBatch({
    super.key,
    required this.settings,
    required this.applyToOthers,
  });

  @override
  State<SettingsTranslationBatch> createState() =>
      SettingsTranslationBatchController();
}

class SettingsTranslationBatchController
    extends State<SettingsTranslationBatch> {
  late final TextEditingController mergeWindow;
  late final TextEditingController maxMessages;
  late final TextEditingController maxCharacters;
  late bool applyToOthers;

  @override
  void initState() {
    super.initState();
    final settings = widget.settings;
    mergeWindow = TextEditingController(
      text: settings.mergeWindowMs.toString(),
    );
    maxMessages = TextEditingController(text: settings.maxMessages.toString());
    maxCharacters = TextEditingController(
      text: settings.maxCharacters.toString(),
    );
    applyToOthers = widget.applyToOthers;
  }

  @override
  void dispose() {
    mergeWindow.dispose();
    maxMessages.dispose();
    maxCharacters.dispose();
    super.dispose();
  }

  TranslationBatchSettings get _settings => TranslationBatchSettings(
    mergeWindowMs: _parseNumber(mergeWindow),
    maxMessages: _parseNumber(maxMessages),
    maxCharacters: _parseNumber(maxCharacters),
  );

  static int _parseNumber(TextEditingController field) =>
      int.tryParse(field.text.trim()) ?? -1;

  bool get canApply => _settings.isValid;

  bool numberValid(TextEditingController field, int min, int max) {
    final value = _parseNumber(field);
    return value >= min && value <= max;
  }

  void settingsChanged() => setState(() {});

  void changeNumber(
    TextEditingController field,
    int delta, {
    required int min,
    required int max,
  }) {
    final parsed = int.tryParse(field.text.trim()) ?? min;
    field.text = (parsed + delta).clamp(min, max).toString();
    settingsChanged();
  }

  void changeApplyToOthers(bool? value) =>
      setState(() => applyToOthers = value ?? false);

  void cancel() => Navigator.of(context).pop();

  void apply() {
    final settings = _settings;
    if (!settings.isValid) return;
    Navigator.of(context).pop<TranslationBatchDraft>((
      settings: settings,
      applyToOthers: applyToOthers,
    ));
  }

  @override
  Widget build(BuildContext context) => SettingsTranslationBatchView(this);
}

class SettingsTranslationBatchView extends StatelessWidget {
  final SettingsTranslationBatchController controller;

  const SettingsTranslationBatchView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return AlertDialog(
      title: Text(l10n.batchTranslation),
      scrollable: true,
      contentPadding: const EdgeInsetsDirectional.fromSTEB(
        SettingsSpacing.inset,
        SettingsSpacing.field,
        SettingsSpacing.inset,
        SettingsSpacing.related,
      ),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: SettingsSpacing.field,
          children: [
            _NumberSetting(
              controller: controller.mergeWindow,
              label: l10n.translationMergeWait,
              min: TranslationBatchSettings.minMergeWindowMs,
              max: TranslationBatchSettings.maxMergeWindowMs,
              suffix: 'ms',
              settingsController: controller,
            ),
            _NumberSetting(
              controller: controller.maxMessages,
              label: l10n.translationMaxMessages,
              min: TranslationBatchSettings.minMessages,
              max: TranslationBatchSettings.maxMessagesPerBatch,
              settingsController: controller,
            ),
            _NumberSetting(
              controller: controller.maxCharacters,
              label: l10n.translationMaxCharacters,
              min: TranslationBatchSettings.minCharacters,
              max: TranslationBatchSettings.maxCharactersPerBatch,
              step: 100,
              settingsController: controller,
            ),
            SettingsCheckboxListTile(
              value: controller.applyToOthers,
              title: Text(l10n.translationApplyBatchToOthers),
              onChanged: controller.changeApplyToOthers,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: controller.cancel, child: Text(l10n.cancel)),
        FilledButton(
          onPressed: controller.canApply ? controller.apply : null,
          child: Text(l10n.ok),
        ),
      ],
    );
  }
}

class _NumberSetting extends StatelessWidget {
  final TextEditingController controller;
  final SettingsTranslationBatchController settingsController;
  final String label;
  final int min;
  final int max;
  final int step;
  final String? suffix;

  const _NumberSetting({
    required this.controller,
    required this.settingsController,
    required this.label,
    required this.min,
    required this.max,
    this.step = 1,
    this.suffix,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return TextField(
      controller: controller,
      keyboardType: TextInputType.number,
      decoration: InputDecoration(
        labelText: label,
        helperText: '$min–$max',
        suffixText: suffix,
        errorText: settingsController.numberValid(controller, min, max)
            ? null
            : l10n.invalidInput,
        suffixIconConstraints: const BoxConstraints(
          minWidth: 96,
          minHeight: 48,
        ),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.remove),
              tooltip: l10n.decrease,
              onPressed: () => settingsController.changeNumber(
                controller,
                -step,
                min: min,
                max: max,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.add),
              tooltip: l10n.increase,
              onPressed: () => settingsController.changeNumber(
                controller,
                step,
                min: min,
                max: max,
              ),
            ),
          ],
        ),
      ),
      onChanged: (_) => settingsController.settingsChanged(),
    );
  }
}
