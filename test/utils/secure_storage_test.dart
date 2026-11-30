// SPDX-FileCopyrightText: 2026 The Oh-My-FluffyChat Project
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fluffychat/utils/secure_storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  test('fresh data persists protected mode without keeping probes', () async {
    final fixture = await _Fixture.create();

    expect(await fixture.selector.getStorage(), same(fixture.protected));

    expect(await fixture.savedState(), {
      'version': 1,
      'backend': 'dataProtection',
    });
    expect(fixture.protected.writes, hasLength(1));
    expect(fixture.protected.reads, fixture.protected.writes);
    expect(fixture.protected.deletes, fixture.protected.writes);
    expect(fixture.protected.values, isEmpty);
    expect(fixture.traditional.writes, isEmpty);
  });

  test('existing traditional secrets stay in their original storage', () async {
    final fixture = await _Fixture.create();
    fixture.traditional.values['database_password'] = 'existing-key';

    expect(await fixture.selector.getStorage(), same(fixture.traditional));

    expect(await fixture.savedState(), {
      'version': 1,
      'backend': 'traditional',
    });
    expect(fixture.traditional.values, {'database_password': 'existing-key'});
    expect(fixture.traditional.writes, isEmpty);
    expect(fixture.protected.calls, 0);
  });

  test('abandoned probes do not count as traditional user data', () async {
    final fixture = await _Fixture.create();
    const key = 'chat.fluffy.promax.secure_storage_probe.abandoned';
    fixture.traditional.values[key] = 'probe';

    expect(await fixture.selector.getStorage(), same(fixture.protected));

    expect((await fixture.savedState())['backend'], 'dataProtection');
  });

  test('missing entitlement requires a successful traditional probe', () async {
    final fixture = await _Fixture.create();
    fixture.protected.writeError = PlatformException(
      code: 'write-error',
      details: -34018,
    );

    expect(await fixture.selector.getStorage(), same(fixture.traditional));

    expect((await fixture.savedState())['backend'], 'traditional');
    expect(fixture.traditional.writes, hasLength(1));
    expect(fixture.traditional.reads, fixture.traditional.writes);
    expect(fixture.traditional.deletes, fixture.traditional.writes);
    expect(fixture.traditional.values, isEmpty);
  });

  for (final status in <Object>[-25308, -25293, -128, '-34018']) {
    test('protected error $status does not switch storage', () async {
      final fixture = await _Fixture.create();
      fixture.protected.writeError = PlatformException(
        code: 'write-error',
        details: status,
      );

      await expectLater(
        fixture.selector.getStorage(),
        throwsA(isA<SecureStorageInitializationFailure>()),
      );

      expect(fixture.traditional.writes, isEmpty);
      expect(await fixture.state.exists(), isFalse);
    });
  }

  test('a failed traditional fallback does not publish a mode', () async {
    final fixture = await _Fixture.create();
    fixture.protected.writeError = PlatformException(
      code: 'write-error',
      details: -34018,
    );
    fixture.traditional.writeError = PlatformException(
      code: 'write-error',
      details: -25308,
    );

    await expectLater(
      fixture.selector.getStorage(),
      throwsA(isA<SecureStorageInitializationFailure>()),
    );

    expect(await fixture.state.exists(), isFalse);
  });

  test('an unreadable legacy store is not treated as an empty store', () async {
    final fixture = await _Fixture.create();
    fixture.traditional.readAllError = PlatformException(
      code: 'read-error',
      details: -25308,
    );

    await expectLater(
      fixture.selector.getStorage(),
      throwsA(isA<SecureStorageInitializationFailure>()),
    );

    expect(fixture.protected.calls, 0);
    expect(await fixture.state.exists(), isFalse);
  });

  test('probe readback must match before a mode can be saved', () async {
    final fixture = await _Fixture.create();
    fixture.protected.readOverride = 'different-value';

    await expectLater(
      fixture.selector.getStorage(),
      throwsA(isA<SecureStorageInitializationFailure>()),
    );

    expect(await fixture.state.exists(), isFalse);
    expect(fixture.traditional.writes, isEmpty);
  });

  test('probe deletion failure cannot authorize a backend switch', () async {
    final fixture = await _Fixture.create();
    fixture.protected.deleteError = PlatformException(
      code: 'delete-error',
      details: -34018,
    );

    await expectLater(
      fixture.selector.getStorage(),
      throwsA(isA<SecureStorageInitializationFailure>()),
    );

    expect(fixture.protected.writes, hasLength(1));
    expect(fixture.protected.reads, fixture.protected.writes);
    expect(fixture.protected.deletes, fixture.protected.writes);
    expect(fixture.traditional.writes, isEmpty);
    expect(await fixture.state.exists(), isFalse);
  });

  test('probe cleanup preserves the original temporary read error', () async {
    final fixture = await _Fixture.create();
    final readError = PlatformException(code: 'read-error', details: -25308);
    fixture.protected.readError = readError;
    fixture.protected.deleteError = PlatformException(
      code: 'delete-error',
      details: -34018,
    );

    await expectLater(
      fixture.selector.getStorage(),
      throwsA(
        isA<SecureStorageInitializationFailure>().having(
          (failure) => failure.cause,
          'cause',
          same(readError),
        ),
      ),
    );

    expect(fixture.protected.deletes, fixture.protected.writes);
    expect(fixture.traditional.writes, isEmpty);
    expect(await fixture.state.exists(), isFalse);
  });

  for (final mode in ['dataProtection', 'traditional']) {
    test('saved $mode mode is used without any new probe', () async {
      final fixture = await _Fixture.create();
      await fixture.state.writeAsString(
        jsonEncode({'version': 1, 'backend': mode}),
      );
      final expected = mode == 'dataProtection'
          ? fixture.protected
          : fixture.traditional;

      expect(await fixture.selector.getStorage(), same(expected));
      expect(await fixture.newSelector().getStorage(), same(expected));

      expect(fixture.protected.calls, 0);
      expect(fixture.traditional.calls, 0);
    });
  }

  for (final invalid in [
    '{broken',
    '{"version":1,"backend":"unknown"}',
    '{"version":2,"backend":"traditional"}',
  ]) {
    test('invalid state never causes reselection: $invalid', () async {
      final fixture = await _Fixture.create();
      await fixture.state.writeAsString(invalid);

      await expectLater(
        fixture.selector.getStorage(),
        throwsA(isA<SecureStorageInitializationFailure>()),
      );

      expect(await fixture.state.readAsString(), invalid);
      expect(fixture.protected.calls, 0);
      expect(fixture.traditional.calls, 0);
    });
  }

  test('concurrent initialization shares a single selection', () async {
    final fixture = await _Fixture.create();
    final started = Completer<void>();
    final release = Completer<void>();
    fixture.protected.beforeWrite = () async {
      started.complete();
      await release.future;
    };
    final pending = List.generate(4, (_) => fixture.selector.getStorage());
    await started.future;

    expect(await fixture.state.exists(), isFalse);
    release.complete();
    final selected = await Future.wait(pending);

    expect(selected, everyElement(same(fixture.protected)));
    expect(fixture.protected.writes, hasLength(1));
    expect(fixture.traditional.readAllCalls, 1);
  });

  test('temporary access errors can be retried without switching', () async {
    final fixture = await _Fixture.create();
    fixture.protected.writeError = PlatformException(
      code: 'write-error',
      details: -25308,
    );
    await expectLater(
      fixture.selector.getStorage(),
      throwsA(isA<SecureStorageInitializationFailure>()),
    );
    fixture.protected.writeError = null;

    expect(await fixture.selector.getStorage(), same(fixture.protected));

    expect((await fixture.savedState())['backend'], 'dataProtection');
    expect(fixture.traditional.writes, isEmpty);
  });

  test('failed persistence retries the same mode without probing', () async {
    final fixture = await _Fixture.create();
    final obstruction = Directory(fixture.state.path);
    fixture.protected.afterDelete = () async {
      await obstruction.create();
    };

    await expectLater(
      fixture.selector.getStorage(),
      throwsA(isA<SecureStorageInitializationFailure>()),
    );

    expect(await fixture.state.exists(), isFalse);
    expect(await obstruction.exists(), isTrue);
    final protectedCalls = fixture.protected.calls;
    final traditionalCalls = fixture.traditional.calls;
    fixture.protected.afterDelete = null;
    await obstruction.delete();

    expect(await fixture.selector.getStorage(), same(fixture.protected));

    expect((await fixture.savedState())['backend'], 'dataProtection');
    expect(fixture.protected.calls, protectedCalls);
    expect(fixture.traditional.calls, traditionalCalls);
  });
}

class _Fixture {
  final File state;
  final _MemorySecureStorage protected = _MemorySecureStorage();
  final _MemorySecureStorage traditional = _MemorySecureStorage();
  late final selector = newSelector();

  _Fixture(this.state);

  static Future<_Fixture> create() async {
    final directory = await Directory.systemTemp.createTemp(
      'fluffychat-secure-storage-',
    );
    addTearDown(() => directory.delete(recursive: true));
    return _Fixture(File(path.join(directory.path, 'secure_storage.json')));
  }

  MacOsSecureStorageSelector newSelector() => MacOsSecureStorageSelector(
    stateFile: () async => state,
    dataProtectionStorage: protected,
    traditionalStorage: traditional,
  );

  Future<Map<String, Object?>> savedState() async =>
      (jsonDecode(await state.readAsString()) as Map).cast<String, Object?>();
}

class _MemorySecureStorage extends FlutterSecureStorage {
  final values = <String, String>{};
  final writes = <String>[];
  final reads = <String>[];
  final deletes = <String>[];
  var readAllCalls = 0;
  Object? writeError;
  Object? readError;
  Object? deleteError;
  Object? readAllError;
  String? readOverride;
  Future<void> Function()? beforeWrite;
  Future<void> Function()? afterDelete;

  int get calls => writes.length + reads.length + deletes.length + readAllCalls;

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    writes.add(key);
    await beforeWrite?.call();
    final error = writeError;
    if (error != null) throw error;
    if (value == null) {
      values.remove(key);
      return;
    }
    values[key] = value;
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    reads.add(key);
    final error = readError;
    if (error != null) throw error;
    return readOverride ?? values[key];
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    deletes.add(key);
    final error = deleteError;
    if (error != null) throw error;
    values.remove(key);
    await afterDelete?.call();
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    readAllCalls++;
    final error = readAllError;
    if (error != null) throw error;
    return Map.of(values);
  }
}
