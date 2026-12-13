// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:matrix/matrix.dart';

class RoomWithTestState extends Room {
  RoomWithTestState({required super.id, required super.client});

  final _testState = <(String, String), StrippedStateEvent>{};

  void putTestState(StrippedStateEvent state) {
    _testState[(state.type, state.stateKey!)] = state;
    client.onRoomState.add((roomId: id, state: state));
  }

  @override
  StrippedStateEvent? getState(String typeKey, [String stateKey = '']) =>
      _testState[(typeKey, stateKey)] ?? super.getState(typeKey, stateKey);
}
