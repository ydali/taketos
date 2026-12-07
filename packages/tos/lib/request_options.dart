part of 'tos.dart';

/// Cancels only the requests and response streams using this token.
class TosCancellation {
  final _listeners = <void Function()>{};
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = _listeners.toList();
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }

  void throwIfCancelled() {
    if (_cancelled) throw TosCancelled();
  }

  void Function() _listen(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
    return () => _listeners.remove(listener);
  }

  Future<T> _guard<T>(Future<T> future) async {
    final stopped = Completer<T>();
    final unregister = _listen(() => stopped.completeError(TosCancelled()));
    try {
      return await Future.any([future, stopped.future]);
    } finally {
      unregister();
    }
  }
}

class TosCancelled extends TosException implements Exception {
  @override
  String toString() => 'TOS request cancelled';
}

/// Progress is reported as bytes transferred in the current request attempt.
class TosRequestOptions {
  const TosRequestOptions({
    this.cancellation,
    this.timeout,
    this.readIdleTimeout,
    this.onUpload,
    this.onDownload,
    this.retry = true,
    this.maxRetries,
  });

  final TosCancellation? cancellation;
  final Duration? timeout;
  final Duration? readIdleTimeout;
  final void Function(int bytes, int? total)? onUpload;
  final void Function(int bytes)? onDownload;
  final bool retry;

  /// Overrides the client's retry count for eligible requests.
  final int? maxRetries;

  Stream<List<int>> _upload(Stream<List<int>> stream, int length) async* {
    cancellation?.throwIfCancelled();
    final total = length >= 0 ? length : null;
    var sent = 0;
    onUpload?.call(sent, total);
    await for (final chunk in stream) {
      cancellation?.throwIfCancelled();
      yield chunk;
      sent += chunk.length;
      onUpload?.call(sent, total);
    }
  }

  Stream<List<int>> _download(Stream<List<int>> source) {
    final idle = readIdleTimeout;
    final stream = idle == null || idle <= Duration.zero
        ? source
        : source.timeout(idle);
    StreamSubscription<List<int>>? subscription;
    void Function()? unregister;
    late final StreamController<List<int>> output;

    Future<void> stop() async {
      unregister?.call();
      await subscription?.cancel();
    }

    void fail(Object error, [StackTrace? stack]) {
      if (output.isClosed) return;
      output.addError(error, stack);
      unawaited(stop());
      unawaited(output.close());
    }

    var received = 0;
    output = StreamController<List<int>>(
      onListen: () {
        subscription = stream.listen(
          (chunk) {
            received += chunk.length;
            onDownload?.call(received);
            output.add(chunk);
          },
          onError: fail,
          onDone: () {
            unregister?.call();
            unawaited(output.close());
          },
        );
        unregister = cancellation?._listen(() => fail(TosCancelled()));
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: stop,
    );
    return output.stream;
  }
}
