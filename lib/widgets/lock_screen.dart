// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/widgets/app_lock.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';

class LockScreen extends StatelessWidget {
  const LockScreen({super.key});

  @override
  Widget build(BuildContext context) => Overlay(
    initialEntries: [OverlayEntry(builder: (_) => const _LockScreenContent())],
  );
}

class _LockScreenContent extends StatefulWidget {
  const _LockScreenContent();

  @override
  State<_LockScreenContent> createState() => _LockScreenContentState();
}

class _LockScreenContentState extends State<_LockScreenContent> {
  bool _invalidInput = false;
  int _coolDownSeconds = 5;
  int _remainingSeconds = 0;
  Timer? _coolDownTimer;
  final TextEditingController _textEditingController = TextEditingController();
  late final _availableBiometrics = LocalAuthentication()
      .getAvailableBiometrics();

  bool get _inputBlocked => _remainingSeconds > 0;

  Future<void> _tryUnlockWithBiometrics() async {
    if (_inputBlocked) return;
    setState(() => _invalidInput = false);
    final success = await AppLock.of(context).unlockWithBiometrics();
    if (!mounted || success || _inputBlocked) return;
    _startCoolDown();
  }

  void _tryUnlock(String text) {
    if (_inputBlocked) return;
    final pin = text.trim();
    if (int.tryParse(pin) == null) {
      setState(() => _invalidInput = true);
      _textEditingController.clear();
      return;
    }
    if (AppLock.of(context).unlock(pin)) {
      _textEditingController.clear();
      return;
    }
    _startCoolDown();
  }

  void _startCoolDown() {
    final seconds = _coolDownSeconds;
    setState(() {
      _invalidInput = false;
      _remainingSeconds = seconds;
    });
    _textEditingController.clear();
    _coolDownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      final remaining = seconds - timer.tick;
      if (remaining > 0) {
        setState(() => _remainingSeconds = remaining);
        return;
      }
      timer.cancel();
      _coolDownTimer = null;
      setState(() {
        _remainingSeconds = 0;
        _coolDownSeconds *= 2;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final errorText = _inputBlocked
        ? l10n.wrongPinEntered(_remainingSeconds)
        : _invalidInput
        ? l10n.invalidInput
        : null;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.pleaseEnterYourPin), centerTitle: true),
      body: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(16.0),
        children: [
          Center(
            child: Image.asset(
              'assets/logo/mini/logo_mono_mini.png',
              width: 128,
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: TextField(
              controller: _textEditingController,
              textInputAction: TextInputAction.go,
              keyboardType: TextInputType.number,
              obscureText: true,
              autofocus: true,
              textAlign: TextAlign.center,
              readOnly: _inputBlocked,
              onChanged: (text) {
                if (text.length >= 6) _tryUnlock(text);
              },
              onSubmitted: _tryUnlock,
              style: const TextStyle(fontSize: 40),
              inputFormatters: [LengthLimitingTextInputFormatter(6)],
              decoration: InputDecoration(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(40),
                ),
                errorText: errorText,
                hintText: '✱✱✱✱',
                hintStyle: TextStyle(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                ),
                prefix: AppLock.of(context).useBiometrics
                    ? IconButton(
                        tooltip: l10n.unlockWithBiometrics,
                        icon: FutureBuilder(
                          future: _availableBiometrics,
                          builder: (context, snapshot) {
                            final availableBiometrics = snapshot.data ?? [];
                            if (availableBiometrics.contains(
                              BiometricType.face,
                            )) {
                              return Icon(Icons.face_unlock_outlined);
                            }
                            return Icon(Icons.fingerprint_outlined);
                          },
                        ),
                        onPressed: _inputBlocked
                            ? null
                            : _tryUnlockWithBiometrics,
                      )
                    : IconButton(
                        tooltip: l10n.reset,
                        icon: Icon(Icons.cancel_outlined),
                        onPressed: _inputBlocked
                            ? null
                            : _textEditingController.clear,
                      ),
                suffix: IconButton(
                  tooltip: l10n.unlock,
                  icon: Icon(Icons.send_outlined),
                  onPressed: _inputBlocked
                      ? null
                      : () => _tryUnlock(_textEditingController.text),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _coolDownTimer?.cancel();
    _textEditingController.dispose();
    super.dispose();
  }
}
