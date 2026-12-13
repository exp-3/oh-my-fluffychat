// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/pages/chat_access_settings/chat_access_settings_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Visibility;
import 'package:matrix/matrix.dart';

import 'utils/room_with_test_state.dart';

void main() {
  testWidgets('history visibility requires permission and one save at a time', (
    tester,
  ) async {
    final client = _HistoryVisibilityClient();
    final room = RoomWithTestState(id: RoomId('!room:test'), client: client);

    void setRoomState(String type, Map<String, Object?> content) {
      room.putTestState(
        StrippedStateEvent(
          type: type,
          stateKey: '',
          senderId: UserId('@moderator:test'),
          content: content,
        ),
      );
    }

    void setPowerLevel(int level) => setRoomState(EventTypes.RoomPowerLevels, {
      'state_default': 50,
      'users': {client.userID: level},
    });

    final original = HistoryVisibility.values.first;
    final next = HistoryVisibility.values.last;
    setRoomState(EventTypes.RoomCreate, {'room_version': '11'});
    setRoomState(EventTypes.HistoryVisibility, {
      'history_visibility': original.text,
    });
    setPowerLevel(0);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: _ChatAccessSettings(room),
      ),
    );
    await tester.pumpAndSettle();

    final tiles = find.byType(RadioListTile<HistoryVisibility>);
    final group = find.byType(RadioGroup<HistoryVisibility>);
    final nextTile = find.byWidgetPredicate(
      (widget) =>
          widget is RadioListTile<HistoryVisibility> && widget.value == next,
    );
    RadioGroup<HistoryVisibility> readGroup() => tester.widget(group);
    bool? nextTileEnabled() =>
        tester.widget<RadioListTile<HistoryVisibility>>(nextTile).enabled;
    final change = readGroup().onChanged;

    expect(tiles, findsNWidgets(HistoryVisibility.values.length));
    expect(readGroup().groupValue, original);
    expect(
      tester
          .widgetList<RadioListTile<HistoryVisibility>>(tiles)
          .map((tile) => tile.enabled),
      everyElement(isFalse),
    );
    await tester.tap(nextTile);
    change(next);
    expect(client.requests, isEmpty);

    setPowerLevel(50);
    await tester.pumpAndSettle();
    expect(nextTileEnabled(), isTrue);
    await tester.tap(nextTile);
    change(next);
    await tester.pumpAndSettle();
    expect(client.requests, [next.text]);
    expect(nextTileEnabled(), isFalse);

    setRoomState(EventTypes.HistoryVisibility, {
      'history_visibility': next.text,
    });
    client.save.complete(EventId(r'$visibility'));
    await tester.pumpAndSettle();
    expect(readGroup().groupValue, next);
    expect(nextTileEnabled(), isTrue);
  });
}

class _ChatAccessSettings extends ChatAccessSettings {
  final Room testRoom;

  _ChatAccessSettings(this.testRoom) : super(roomId: testRoom.id);

  @override
  State<ChatAccessSettings> createState() => _ChatAccessSettingsController();
}

class _ChatAccessSettingsController extends ChatAccessSettingsController {
  @override
  Room get room => (widget as _ChatAccessSettings).testRoom;
}

class _HistoryVisibilityClient extends Client {
  final requests = <Object?>[];
  final save = Completer<EventId>();

  _HistoryVisibilityClient()
    : super('Room settings test', database: _UnusedDatabase());

  @override
  UserId get userID => UserId('@member:test');

  @override
  Future<EventId> setRoomStateWithKey(
    RoomId roomId,
    String eventType,
    String stateKey,
    Map<String, Object?> body,
  ) {
    expect(eventType, EventTypes.HistoryVisibility);
    requests.add(body['history_visibility']);
    return save.future;
  }
}

class _UnusedDatabase implements DatabaseApi {
  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
