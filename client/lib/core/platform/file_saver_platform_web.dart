import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'file_saver_platform.dart';

FileSaverPlatform makeFileSaverPlatform() => _WebFileSaverPlatform();

class _WebFileSaverPlatform implements FileSaverPlatform {
  @override
  Future<bool> save(Uint8List bytes, String filename) async {
    final file = web.File(
      [bytes.toJS].toJS,
      filename,
      web.FilePropertyBag(type: 'application/zip'),
    );
    // An app installed on iOS has no downloads: it shares the file instead.
    final navigator = web.window.navigator as JSObject;
    final data = web.ShareData(files: [file].toJS);
    if (navigator['standalone'].dartify() == true &&
        navigator.has('canShare') &&
        web.window.navigator.canShare(data)) {
      try {
        await web.window.navigator.share(data).toDart;
        return true;
      } catch (e) {
        if ('$e'.contains('AbortError')) return false;
        rethrow;
      }
    }
    final url = web.URL.createObjectURL(file);
    final anchor = web.HTMLAnchorElement()
      ..href = url
      ..download = filename;
    web.document.body!.append(anchor);
    anchor.click();
    anchor.remove();
    // Late: the browser may still be reading it.
    Timer(const Duration(seconds: 60), () => web.URL.revokeObjectURL(url));
    return true;
  }
}
