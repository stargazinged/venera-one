import 'dart:async';
import 'dart:collection';

class Channel<T> {
  final Queue<T> _queue;

  final int size;

  Channel(this.size) : _queue = Queue<T>();

  Completer<void>? _releaseCompleter;

  Completer<void>? _pushCompleter;

  int get currentSize => _queue.length;

  var isClosed = false;

  Future<void> push(T item) async {
    while (currentSize >= size) {
      if (isClosed) {
        return;
      }
      _releaseCompleter ??= Completer<void>();
      await _releaseCompleter!.future;
    }
    if (isClosed) {
      return;
    }
    _queue.addLast(item);
    final pushCompleter = _pushCompleter;
    if (pushCompleter != null && !pushCompleter.isCompleted) {
      _pushCompleter = null;
      pushCompleter.complete();
    }
  }

  Future<T?> pop() async {
    while (_queue.isEmpty) {
      if (isClosed) {
        return null;
      }
      _pushCompleter ??= Completer<void>();
      await _pushCompleter!.future;
    }
    var item = _queue.removeFirst();
    final releaseCompleter = _releaseCompleter;
    if (releaseCompleter != null &&
        !releaseCompleter.isCompleted &&
        currentSize < size) {
      _releaseCompleter = null;
      releaseCompleter.complete();
    }
    return item;
  }

  void close() {
    if (isClosed) {
      return;
    }
    isClosed = true;
    final pushCompleter = _pushCompleter;
    _pushCompleter = null;
    if (pushCompleter != null && !pushCompleter.isCompleted) {
      pushCompleter.complete();
    }
    final releaseCompleter = _releaseCompleter;
    _releaseCompleter = null;
    if (releaseCompleter != null && !releaseCompleter.isCompleted) {
      releaseCompleter.complete();
    }
  }
}