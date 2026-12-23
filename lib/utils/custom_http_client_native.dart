// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:cronet_http/cronet_http.dart';
import 'package:cupertino_http/cupertino_http.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:matrix/matrix_api_lite/utils/logs.dart';

import 'android_isrg_roots.dart';

/// Let's Encrypt roots for older Android versions come from
/// `android/app/src/main/res/xml/network_security_config.xml`, which Cronet
/// respects.
http.Client createPlatformHttpClient() {
  if (Platform.isAndroid) {
    try {
      return CronetClient.fromCronetEngine(
        CronetEngine.build(),
        closeEngine: true,
      );
    } catch (_) {
      Logs().d(
        'No Cronet provider available. Using the Android Dart HTTP fallback.',
      );
      final context = SecurityContext(withTrustedRoots: true);
      for (final root in androidIsrgRoots) {
        try {
          context.setTrustedCertificatesBytes(utf8.encode(root));
        } on TlsException catch (error) {
          if (error.osError?.message.contains('CERT_ALREADY_IN_HASH_TABLE') !=
              true) {
            rethrow;
          }
        }
      }
      return IOClient(HttpClient(context: context));
    }
  }
  if (Platform.isIOS || Platform.isMacOS) {
    return CupertinoClient.defaultSessionConfiguration();
  }
  return http.Client();
}
