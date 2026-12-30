import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'file_saver_platform_stub.dart'
    if (dart.library.js_interop) 'file_saver_platform_web.dart';

/// Hands a file the app built to the person.
abstract interface class FileSaverPlatform {
  /// Call it straight from a tap: sharing needs the user activation. False
  /// when the person cancelled. True does not mean the file was saved, which a
  /// browser does not tell.
  Future<bool> save(Uint8List bytes, String filename);
}

final fileSaverProvider = Provider<FileSaverPlatform>(
  (ref) => makeFileSaverPlatform(),
);
