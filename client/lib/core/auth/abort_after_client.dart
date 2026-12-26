import 'dart:async';

import 'package:http/http.dart' as http;

/// Aborts a request that has no complete answer within [limit], so a token
/// request that never returns cannot hold the refresh lock. The abort throws an
/// [http.RequestAbortedException]: a network failure, not a rejection.
class AbortAfterClient extends http.BaseClient {
  AbortAfterClient(this.limit, {this._inner});

  final Duration limit;
  final http.Client? _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // What `post` builds, the only method this is used with.
    final original = request as http.Request;
    final abort = Completer<void>();
    final deadline = Timer(limit, abort.complete);
    final copy =
        http.AbortableRequest(
            original.method,
            original.url,
            abortTrigger: abort.future,
          )
          ..headers.addAll(original.headers)
          ..bodyBytes = original.bodyBytes;
    final inner = _inner ?? http.Client();
    try {
      final answer = await inner.send(copy);
      // Read here, so the limit covers the body too.
      final body = await answer.stream.toBytes();
      return http.StreamedResponse(
        Stream.value(body),
        answer.statusCode,
        request: original,
        headers: answer.headers,
      );
    } finally {
      deadline.cancel();
      if (_inner == null) inner.close();
    }
  }
}
