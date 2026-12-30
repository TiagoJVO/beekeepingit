import 'dart:typed_data';

import 'file_saver_platform.dart';

/// VM/non-web stub; widget tests override the provider.
FileSaverPlatform makeFileSaverPlatform() => _StubFileSaverPlatform();

class _StubFileSaverPlatform implements FileSaverPlatform {
  @override
  Future<bool> save(Uint8List bytes, String filename) =>
      throw UnsupportedError('Saving a file is only available on web');
}
