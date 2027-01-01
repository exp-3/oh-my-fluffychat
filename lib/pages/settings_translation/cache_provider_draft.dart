// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/utils/translation/translation_roaming.dart';
import 'package:material_ui/material_ui.dart';

typedef _CacheConnectionValues = ({
  String host,
  String port,
  String username,
  String database,
  String endpoint,
  String prefix,
  String days,
  bool tls,
  bool readOnly,
});

class CacheProviderDraft {
  final TranslationRoamingConfig _saved;
  final TextEditingController host;
  final TextEditingController port;
  final TextEditingController username;
  final TextEditingController database;
  final TextEditingController endpoint;
  final TextEditingController prefix;
  final TextEditingController psk = TextEditingController();
  final TextEditingController days;
  bool tls;
  bool readOnly;
  bool pskVisible = false;
  late final _CacheConnectionValues _savedConnection;
  String _savedKey = '';
  String _initialKey = '';

  CacheProviderDraft(TranslationRoamingConfig saved)
    : _saved = saved,
      host = TextEditingController(text: saved.host),
      port = TextEditingController(text: saved.port.toString()),
      username = TextEditingController(text: saved.username),
      database = TextEditingController(text: saved.database.toString()),
      endpoint = TextEditingController(text: saved.endpoint),
      prefix = TextEditingController(text: saved.keyPrefix),
      days = TextEditingController(text: saved.retentionDays.toString()),
      tls = saved.tls,
      readOnly = saved.readOnly {
    _savedConnection = _connectionValues;
  }

  _CacheConnectionValues get _connectionValues => (
    host: host.text,
    port: port.text,
    username: username.text,
    database: database.text,
    endpoint: endpoint.text,
    prefix: prefix.text,
    days: days.text,
    tls: tls,
    readOnly: readOnly,
  );

  bool get isDirty =>
      _savedConnection != _connectionValues || psk.text.trim() != _initialKey;

  bool get hasSavedKey => _savedKey.isNotEmpty;
  bool get keyChanged => psk.text.trim() != _savedKey;

  void prepareKey() {
    if (psk.text.isNotEmpty || _initialKey.isNotEmpty) return;
    psk.text = _initialKey = TranslationRoamingCrypto.generatePreSharedKey();
  }

  void setSavedKey(String value) {
    _savedKey = value.trim();
    psk.text = _initialKey = _savedKey;
    prepareKey();
  }

  void fillConnection(TranslationRoamingConfig config) {
    host.text = config.host;
    port.text = config.port.toString();
    username.text = config.username;
    database.text = config.database.toString();
    endpoint.text = config.endpoint;
    prefix.text = config.keyPrefix;
    days.text = config.retentionDays.toString();
    tls = config.tls;
    readOnly = config.readOnly;
  }

  TranslationRoamingConfig? config(
    TranslationRoamingType type, {
    required bool enabled,
  }) {
    int? number(String text, int min, int max, int fallback) {
      final value = int.tryParse(text.trim());
      if (value != null && value >= min && value <= max) return value;
      return enabled ? null : fallback;
    }

    final useRedis = type == TranslationRoamingType.redis;
    final portNumber = useRedis
        ? number(port.text, 1, 65535, _saved.port)
        : _saved.port;
    final databaseNumber = useRedis
        ? number(database.text, 0, 2147483647, _saved.database)
        : _saved.database;
    final retention = number(days.text, 1, 104249991374, _saved.retentionDays);
    if (portNumber == null || databaseNumber == null || retention == null) {
      return null;
    }
    return _saved.copyWith(
      type: type,
      enabled: enabled,
      readOnly: readOnly,
      host: host.text.trim(),
      port: portNumber,
      username: username.text.trim(),
      database: databaseNumber,
      tls: tls,
      endpoint: useRedis ? '' : endpoint.text.trim(),
      keyPrefix: prefix.text.trim(),
      retentionDays: retention,
    );
  }

  void dispose() {
    for (final field in [
      host,
      port,
      username,
      database,
      endpoint,
      prefix,
      psk,
      days,
    ]) {
      field.dispose();
    }
  }
}
