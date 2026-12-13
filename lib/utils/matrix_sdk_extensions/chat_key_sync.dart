// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:matrix/encryption/utils/pickle_key.dart';
import 'package:matrix/encryption/utils/session_key.dart';
import 'package:matrix/matrix.dart';
import 'package:synchronized/synchronized.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

class ChatKeySync {
  static const _eventType = 'io.github.exp-3.oh-my-fluffychat.chat_key_sync.v1';
  static const _timeout = Duration(seconds: 45);
  static const _batchSize = 32;
  static const _batchBytes = 16 * 1024;
  static final _instances = Expando<ChatKeySync>();

  static ChatKeySync of(Client client) =>
      _instances[client] ??= ChatKeySync._(client);

  static void detach(Client client) {
    _instances[client]?._dispose();
    _instances[client] = null;
  }

  final Client _client;
  final _requestLock = Lock();
  late final StreamSubscription<ToDeviceEvent> _subscription;
  bool _disposed = false;
  bool _initiating = false;
  _IncomingSync? _incoming;
  Timer? _idleTimer;
  ({
    DeviceKeys peer,
    String id,
    String type,
    int? sequence,
    String? challenge,
    Completer<Map<String, Object?>?> reply,
  })?
  _expected;

  ChatKeySync._(this._client) {
    _subscription = _client.onToDeviceEvent.stream
        .where((event) => event.type == _eventType)
        .listen(_onEvent);
  }

  Future<({int received, int sent})> syncWith(DeviceKeys device) async {
    if (_initiating || _incoming != null) {
      throw StateError('A chat key sync is already running.');
    }
    final peer = _checkedPeer(device);
    _initiating = true;
    try {
      final local = (await _snapshot()).iterator;
      final id = _newToken();
      final ready = await _exchange(peer, id, 'start', 'ready');
      final challenge = ready['challenge'];
      if (challenge is! String || challenge.length != 24) {
        throw const FormatException('Invalid chat key sync challenge.');
      }

      var received = 0;
      var sent = 0;
      var sequence = 0;
      while (true) {
        final keys = local.moveNext()
            ? local.current
            : <Map<String, Object?>>[];
        final reply = await _exchange(
          peer,
          id,
          'batch',
          'reply',
          sequence: sequence++,
          challenge: challenge,
          keys: keys,
        );
        final imported = reply['imported'];
        if (imported is! int || imported < 0 || imported > keys.length) {
          throw const FormatException('Invalid chat key sync count.');
        }
        sent += imported;
        final remote = _readBatch(reply);
        if (keys.isEmpty && remote.isEmpty) {
          return (received: received, sent: sent);
        }
        received += await _importBatch(peer, remote);
      }
    } finally {
      _initiating = false;
    }
  }

  String _newToken() {
    final random = Random.secure();
    return base64UrlEncode(List<int>.generate(18, (_) => random.nextInt(256)));
  }

  DeviceKeys? _peer(String? deviceId, String? curveKey) {
    if (_disposed ||
        !_client.isLogged() ||
        !_client.encryptionEnabled ||
        _client.deviceID == null ||
        deviceId == null ||
        deviceId == _client.deviceID ||
        curveKey == null ||
        curveKey.isEmpty) {
      return null;
    }
    final device = _client.userDeviceKeys[_client.userID]?.deviceKeys[deviceId];
    if (device == null ||
        device.userId != _client.userID ||
        device.curve25519Key != curveKey ||
        !device.verified ||
        device.blocked ||
        !device.encryptToDevice) {
      return null;
    }
    return device;
  }

  DeviceKeys _checkedPeer(DeviceKeys device) =>
      _peer(device.deviceId, device.curve25519Key) ??
      (throw StateError('The chat key sync device is unavailable.'));

  Future<void> _send(
    DeviceKeys peer,
    String id,
    String type,
    Map<String, Object?> fields,
  ) => _client
      .sendToDeviceEncrypted(
        [_checkedPeer(peer)],
        _eventType,
        {
          ...fields,
          'id': id,
          'type': type,
          'from_device': _client.deviceID,
          'to_device': peer.deviceId,
        },
        onlyVerified: true,
      )
      .timeout(_timeout);

  Future<Map<String, Object?>> _exchange(
    DeviceKeys peer,
    String id,
    String type,
    String replyType, {
    int? sequence,
    String? challenge,
    List<Map<String, Object?>>? keys,
  }) async {
    final reply = Completer<Map<String, Object?>?>();
    _expected = (
      peer: peer,
      id: id,
      type: replyType,
      sequence: sequence,
      challenge: challenge,
      reply: reply,
    );
    try {
      await _send(peer, id, type, {
        'sequence': ?sequence,
        'challenge': ?challenge,
        'keys': ?keys,
      });
      final response = await reply.future.timeout(_timeout);
      if (response == null || response['type'] == 'error') {
        throw StateError('The chat key sync was interrupted.');
      }
      return response;
    } finally {
      _expected = null;
    }
  }

  void _onEvent(ToDeviceEvent event) {
    final content = event.content;
    final envelope = event.encryptedContent;
    final deviceId = content['from_device'];
    final curveKey = envelope?['sender_key'];
    final id = content['id'];
    if (event.sender != _client.userID ||
        envelope?['algorithm'] != AlgorithmTypes.olmV1Curve25519AesSha2 ||
        content['to_device'] != _client.deviceID ||
        deviceId is! String ||
        curveKey is! String ||
        id is! String ||
        id.length != 24) {
      return;
    }
    final peer = _peer(deviceId, curveKey);
    if (peer == null) return;
    final type = content['type'];
    final expected = _expected;
    if (expected != null &&
        !expected.reply.isCompleted &&
        id == expected.id &&
        deviceId == expected.peer.deviceId &&
        curveKey == expected.peer.curve25519Key &&
        (type == expected.type || type == 'error') &&
        content['sequence'] == expected.sequence &&
        (expected.challenge == null ||
            content['challenge'] == expected.challenge)) {
      expected.reply.complete(content);
      return;
    }
    if (type == 'start' || type == 'batch') {
      unawaited(_requestLock.synchronized(() => _respond(peer, id, content)));
    }
  }

  Future<void> _respond(
    DeviceKeys device,
    String id,
    Map<String, Object?> request,
  ) async {
    final peer = _peer(device.deviceId, device.curve25519Key);
    if (peer == null) return;
    final current = _incoming;
    final sequence = request['sequence'];
    final challenge = request['challenge'];
    final starting = request['type'] == 'start';
    if (!starting &&
        (current == null ||
            id != current.id ||
            peer.deviceId != current.peer.deviceId ||
            peer.curve25519Key != current.peer.curve25519Key ||
            challenge != current.challenge ||
            sequence != current.sequence)) {
      return;
    }
    var active = starting ? null : current;
    try {
      if (starting) {
        if (_initiating ||
            (current != null &&
                (peer.deviceId != current.peer.deviceId ||
                    peer.curve25519Key != current.peer.curve25519Key))) {
          throw StateError('A chat key sync is already running.');
        }
        active = _IncomingSync(peer, id, _newToken());
        _idleTimer?.cancel();
        _incoming = active;
        await _send(peer, id, 'ready', {'challenge': active.challenge});
        _setIncoming(active);
        return;
      }

      final incoming = current!;
      _idleTimer?.cancel();
      final local = incoming.local ??= (await _snapshot()).iterator;
      final remote = _readBatch(request);
      final keys = local.moveNext() ? local.current : <Map<String, Object?>>[];
      final imported = await _importBatch(peer, remote);
      await _send(peer, id, 'reply', {
        'challenge': challenge,
        'sequence': sequence,
        'keys': keys,
        'imported': imported,
      });
      incoming.sequence++;
      _setIncoming(keys.isEmpty && remote.isEmpty ? null : incoming);
    } catch (_) {
      if (identical(_incoming, active)) _setIncoming(null);
      try {
        await _send(peer, id, 'error', {
          'sequence': sequence,
          'challenge': challenge,
        });
      } catch (_) {
        // The peer will time out if the connection is gone.
      }
    }
  }

  void _setIncoming(_IncomingSync? sync) {
    _idleTimer?.cancel();
    _incoming = _disposed ? null : sync;
    if (_incoming != null) {
      _idleTimer = Timer(_timeout, () => _setIncoming(null));
    }
  }

  Future<Iterable<List<Map<String, Object?>>>> _snapshot() async {
    final userId = _client.userID;
    if (userId == null) throw StateError('No Matrix account is signed in.');
    final sessions = await _client.database.getAllInboundGroupSessions();
    return _batches(sessions.map((row) => SessionKey.fromDb(row, userId)));
  }

  Iterable<List<Map<String, Object?>>> _batches(
    Iterable<SessionKey> sessions,
  ) sync* {
    var batch = <Map<String, Object?>>[];
    var bytes = 2;
    for (final session in sessions) {
      final inbound = session.inboundGroupSession;
      if (inbound == null || inbound.sessionId != session.sessionId) continue;
      final sender = session.content['sender_key'];
      final key = <String, Object?>{
        'room_id': session.roomId,
        'session_id': session.sessionId,
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'session_key': inbound.exportAtFirstKnownIndex(),
        'sender_key': sender is String && sender.isNotEmpty
            ? sender
            : session.senderKey,
        if (session.senderClaimedKeys['ed25519'] case final String ed25519)
          'sender_claimed_ed25519_key': ed25519,
        'forwarding_curve25519_key_chain': session.forwardingCurve25519KeyChain,
      };
      final size = utf8.encode(jsonEncode(key)).length + 1;
      if (size + 2 > _batchBytes) {
        throw const FormatException('Chat key sync entry is too large.');
      }
      if (batch.length == _batchSize || bytes + size > _batchBytes) {
        yield batch;
        batch = [];
        bytes = 2;
      }
      batch.add(key);
      bytes += size;
    }
    if (batch.isNotEmpty) yield batch;
  }

  List<Map<String, Object?>> _readBatch(Map<String, Object?> message) {
    final keys = message['keys'];
    if (keys is! List<Object?> ||
        keys.length > _batchSize ||
        utf8.encode(jsonEncode(keys)).length > _batchBytes) {
      throw const FormatException('Invalid chat key sync batch.');
    }
    return keys.cast<Map<String, Object?>>();
  }

  Future<int> _importBatch(
    DeviceKeys peer,
    List<Map<String, Object?>> keys,
  ) async {
    var imported = 0;
    for (final key in keys) {
      final senderDevice = _checkedPeer(peer);
      final manager = _client.encryption!.keyManager;
      final rawRoomId = key['room_id'];
      final sessionId = key['session_id'];
      final senderKey = key['sender_key'];
      final exported = key['session_key'];
      final signatureKey = key['sender_claimed_ed25519_key'];
      final chain = key['forwarding_curve25519_key_chain'];
      if (rawRoomId is! String ||
          !rawRoomId.startsWith('!') ||
          sessionId is! String ||
          senderKey is! String ||
          exported is! String ||
          (signatureKey != null && signatureKey is! String) ||
          chain is! List<Object?> ||
          chain.any((deviceKey) => deviceKey is! String) ||
          key['algorithm'] != AlgorithmTypes.megolmV1AesSha2) {
        throw const FormatException('Invalid chat key sync entry.');
      }
      final roomId = RoomId(rawRoomId);
      final incoming = vod.InboundGroupSession.import(exported);
      if (incoming.sessionId != sessionId) {
        throw const FormatException('Chat key sync session ID mismatch.');
      }
      final cached = manager.getInboundGroupSession(roomId, sessionId);
      if (cached == null) {
        final row = await _client.database.getInboundGroupSession(
          roomId,
          sessionId,
        );
        if (row != null && row.roomId != roomId) {
          throw const FormatException('Chat key sync room mismatch.');
        }
      }
      final previous =
          cached ?? await manager.loadInboundGroupSession(roomId, sessionId);
      if (previous != null && previous.roomId != roomId) {
        throw const FormatException('Chat key sync room mismatch.');
      }
      final stored = previous?.inboundGroupSession;
      if (stored != null) {
        if (stored.firstKnownIndex <= incoming.firstKnownIndex) continue;
        if (stored.exportAtFirstKnownIndex() !=
            incoming.exportAt(stored.firstKnownIndex)) {
          throw const FormatException('Chat key sync session mismatch.');
        }
      }
      _checkedPeer(senderDevice);
      final forwarding = [...chain.cast<String>(), senderDevice.curve25519Key!];
      final previousSender = previous?.content['sender_key'];
      final originalSender =
          previousSender is String && previousSender.isNotEmpty
          ? previousSender
          : senderKey;
      final claimedKeys = <String, String>{
        if (signatureKey is String) 'ed25519': signatureKey,
        ...?previous?.senderClaimedKeys,
      };
      final content = <String, dynamic>{
        'room_id': roomId,
        'session_id': sessionId,
        'algorithm': AlgorithmTypes.megolmV1AesSha2,
        'session_key': exported,
        'sender_key': originalSender,
        if (claimedKeys['ed25519'] case final String ed25519)
          'sender_claimed_ed25519_key': ed25519,
        'forwarding_curve25519_key_chain': forwarding,
      };
      if (previous == null) {
        await manager.setInboundGroupSession(
          roomId,
          sessionId,
          originalSender,
          content,
          forwarded: true,
          senderClaimedKeys: claimedKeys,
        );
        imported++;
        continue;
      }

      // The SDK's replacement path clears replay indexes before notifying rooms.
      await _client.database.storeInboundGroupSession(
        roomId,
        sessionId,
        incoming.toPickleEncrypted(_client.userID!.toPickleKey()),
        jsonEncode(content),
        jsonEncode(previous.indexes),
        jsonEncode(previous.allowedAtIndex),
        originalSender,
        jsonEncode(claimedKeys),
      );
      if (!identical(
        manager.getInboundGroupSession(roomId, sessionId),
        previous,
      )) {
        continue;
      }
      previous.inboundGroupSession = incoming;
      previous.content = content;
      previous.senderKey = originalSender;
      previous.senderClaimedKeys = claimedKeys;
      _client.getRoomById(roomId)?.onSessionKeyReceived.add(sessionId);
      imported++;
    }
    return imported;
  }

  void _dispose() {
    _disposed = true;
    _setIncoming(null);
    final reply = _expected?.reply;
    if (reply != null && !reply.isCompleted) reply.complete(null);
    unawaited(_subscription.cancel());
  }
}

class _IncomingSync {
  final DeviceKeys peer;
  final String id;
  final String challenge;
  int sequence = 0;
  Iterator<List<Map<String, Object?>>>? local;

  _IncomingSync(this.peer, this.id, this.challenge);
}
