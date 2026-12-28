// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'settings_translation_input_view.dart';

class SettingsTranslationInput extends StatefulWidget {
  const SettingsTranslationInput({super.key});

  @override
  State<SettingsTranslationInput> createState() =>
      SettingsTranslationInputController();
}

class SettingsTranslationInputController
    extends State<SettingsTranslationInput> {
  final runtime = TranslationRuntime.instance;
  late String sourceLanguage;
  late String targetLanguage;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_loadLanguages());
  }

  Future<void> _loadLanguages() async {
    await runtime.waitForInputLanguageSaves();
    if (!mounted) return;
    setState(() {
      sourceLanguage = runtime.inputSourceLanguage;
      targetLanguage = runtime.inputTargetLanguage;
      _loading = false;
    });
  }

  void _save(Future<void> operation) {
    unawaited(
      operation.onError((Object error, StackTrace stackTrace) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).oopsSomethingWentWrong)),
        );
      }),
    );
  }

  void _saveLanguages() {
    _save(
      runtime.setInputLanguages(source: sourceLanguage, target: targetLanguage),
    );
  }

  bool get loading => _loading;

  void changeManualEnabled(bool value) =>
      _save(runtime.setManualInputTranslationEnabled(value));

  void changeAutomaticEnabled(bool value) =>
      _save(runtime.setAutomaticInputTranslationEnabled(value));

  void changeTrigger(InputTranslationTrigger? value) {
    if (value == null) return;
    _save(runtime.setInputTrigger(value));
  }

  void changeSendMode(InputTranslationSendMode? value) {
    if (value == null) return;
    _save(runtime.setInputSendMode(value));
  }

  void changeScope(InputTranslationScope? value) {
    if (value == null) return;
    _save(runtime.setInputScope(value));
  }

  void changeSourceLanguage(String? value) {
    if (value == null) return;
    setState(() => sourceLanguage = value);
    _saveLanguages();
  }

  void changeTargetLanguage(String? value) {
    if (value == null) return;
    setState(() => targetLanguage = value);
    _saveLanguages();
  }

  void changePreferRoomLanguage(bool? value) {
    if (value == null) return;
    _save(runtime.setPreferRoomLanguageForInputTarget(value));
  }

  void back() => context.go('/rooms/settings/translation');

  @override
  Widget build(BuildContext context) => SettingsTranslationInputView(this);
}
