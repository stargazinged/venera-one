import 'dart:async';
import 'dart:collection';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:lodepng_flutter/lodepng_flutter.dart' as lodepng;

class Image {
  final Uint32List _data;

  final int width;

  final int height;

  Image(this._data, this.width, this.height) {
    if (_data.length != width * height) {
      throw ArgumentError(
          'Invalid argument: data length must be equal to width * height.');
    }
  }

  Image.empty(this.width, this.height) : _data = Uint32List(width * height);

  static Future<Image> decodeImage(Uint8List data) async {
    var codec = await ui.instantiateImageCodec(data);
    var frame = await codec.getNextFrame();
    codec.dispose();
    try {
      var info = await frame.image
          .toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      if (info == null) {
        throw Exception('Failed to decode image');
      }
      return Image(
        info.buffer.asUint32List(info.offsetInBytes, info.lengthInBytes ~/ 4),
        frame.image.width,
        frame.image.height,
      );
    } finally {
      frame.image.dispose();
    }
  }

  Color getPixelAtIndex(int index) {
    if (index < 0 || index >= _data.length) {
      throw ArgumentError(
          'Invalid argument: index must be in the range of [0, ${_data.length}).');
    }
    return Color.fromValue(_data[index]);
  }

  Image copyRange(int x, int y, int width, int height) {
    if (width + x > this.width) {
      throw ArgumentError('''
        Invalid argument: x + width must be less than or equal to the image width.
        x: $x, width: $width, image width: ${this.width}
      '''
          .trim());
    }
    if (height + y > this.height) {
      throw ArgumentError('''
        Invalid argument: y + height must be less than or equal to the image height.
        y: $y, height: $height, image height: ${this.height}
      '''
          .trim());
    }
    var data = Uint32List(width * height);
    final srcStride = this.width;
    if (x == 0 && width == srcStride) {
      data.setRange(0, width * height, _data, y * srcStride);
    } else {
      for (var j = 0; j < height; j++) {
        final dstStart = j * width;
        final srcStart = (j + y) * srcStride + x;
        data.setRange(dstStart, dstStart + width, _data, srcStart);
      }
    }
    return Image(data, width, height);
  }

  void fillImageAt(int x, int y, Image image) {
    if (x + image.width > width) {
      throw ArgumentError('''
        Invalid argument: x + image width must be less than or equal to the image width.
        x: $x, image width: ${image.width}, image width: $width
      '''
          .trim());
    }
    if (y + image.height > height) {
      throw ArgumentError('''
        Invalid argument: y + image height must be less than or equal to the image height.
        y: $y, image height: ${image.height}, image height: $height
      '''
          .trim());
    }
    final copyWidth = image.width;
    final copyHeight = image.height;
    if (x == 0 && copyWidth == width) {
      _data.setRange(y * width, (y + copyHeight) * width, image._data, 0);
    } else {
      for (var j = 0; j < copyHeight; j++) {
        final dstStart = (j + y) * width + x;
        _data.setRange(
          dstStart,
          dstStart + copyWidth,
          image._data,
          j * copyWidth,
        );
      }
    }
  }

  void fillImageRangeAt(
      int x, int y, Image image, int srcX, int srcY, int width, int height) {
    if (x + width > this.width) {
      throw ArgumentError('''
        Invalid argument: x + width must be less than or equal to the image width.
        x: $x, width: $width, image width: ${this.width}
      '''
          .trim());
    }
    if (y + height > this.height) {
      throw ArgumentError('''
        Invalid argument: y + height must be less than or equal to the image height.
        y: $y, height: $height, image height: ${this.height}
      '''
          .trim());
    }
    if (srcX + width > image.width) {
      throw ArgumentError('''
        Invalid argument: srcX + width must be less than or equal to the image width.
        srcX: $srcX, width: $width, image width: ${image.width}
      '''
          .trim());
    }
    if (srcY + height > image.height) {
      throw ArgumentError('''
        Invalid argument: srcY + height must be less than or equal to the image height.
        srcY: $srcY, height: $height, image height: ${image.height}
      '''
          .trim());
    }
    final dstStride = this.width;
    final srcStride = image.width;
    if (x == 0 && srcX == 0 && width == dstStride && width == srcStride) {
      _data.setRange(
        y * dstStride,
        (y + height) * dstStride,
        image._data,
        srcY * srcStride,
      );
    } else {
      for (var j = 0; j < height; j++) {
        final dstStart = (j + y) * dstStride + x;
        final srcStart = (j + srcY) * srcStride + srcX;
        _data.setRange(dstStart, dstStart + width, image._data, srcStart);
      }
    }
  }

  Image copyAndRotate90() {
    var data = Uint32List(width * height);
    for (var j = 0; j < height; j++) {
      for (var i = 0; i < width; i++) {
        data[i * height + height - j - 1] = _data[j * width + i];
      }
    }
    return Image(data, height, width);
  }

  Color getPixel(int x, int y) {
    if (x < 0 || x >= width) {
      throw ArgumentError(
          'Invalid argument: x must be in the range of [0, $width).');
    }
    if (y < 0 || y >= height) {
      throw ArgumentError(
          'Invalid argument: y must be in the range of [0, $height).');
    }
    return Color.fromValue(_data[y * width + x]);
  }

  void setPixel(int x, int y, Color color) {
    if (x < 0 || x >= width) {
      throw ArgumentError(
          'Invalid argument: x must be in the range of [0, $width).');
    }
    if (y < 0 || y >= height) {
      throw ArgumentError(
          'Invalid argument: y must be in the range of [0, $height).');
    }
    _data[y * width + x] = color.value;
  }

  static final void Function(Pointer<Void>) _freeLodepngPtr = lodepng
      .ByteBuffer.finalizer
      .cast<NativeFunction<Void Function(Pointer<Void>)>>()
      .asFunction();

  TransferableTypedData toTransferableRgba() {
    return TransferableTypedData.fromList([_data]);
  }

  static Image fromTransferableRgba(
    TransferableTypedData data,
    int width,
    int height,
  ) {
    final buffer = data.materialize();
    final expectedBytes = width * height * Uint32List.bytesPerElement;
    if (buffer.lengthInBytes != expectedBytes) {
      throw ArgumentError(
        'Invalid transferable image byte length: expected $expectedBytes, got ${buffer.lengthInBytes}.',
      );
    }
    return Image(
      buffer.asUint32List(0, width * height),
      width,
      height,
    );
  }

  Uint8List encodePng() {
    var data = lodepng.encodePngToPointer(lodepng.Image(
      _data.buffer.asUint8List(_data.offsetInBytes, _data.lengthInBytes),
      width,
      height,
    ));
    return Pointer<Uint8>.fromAddress(data.address).asTypedList(data.length,
        finalizer: lodepng.ByteBuffer.finalizer);
  }

  TransferableTypedData encodePngTransferable() {
    final encoded = lodepng.encodePngToPointer(lodepng.Image(
      _data.buffer.asUint8List(_data.offsetInBytes, _data.lengthInBytes),
      width,
      height,
    ));
    if (encoded.address == 0 || encoded.length == 0) {
      if (encoded.address != 0) {
        _freeLodepngPtr(Pointer<Void>.fromAddress(encoded.address));
      }
      return TransferableTypedData.fromList(const []);
    }
    final ptr = Pointer<Uint8>.fromAddress(encoded.address);
    try {
      return TransferableTypedData.fromList([ptr.asTypedList(encoded.length)]);
    } finally {
      _freeLodepngPtr(ptr.cast<Void>());
    }
  }
}

class Color {
  final int value;

  Color(int r, int g, int b, [int a = 255])
      : value = (a << 24) | (r << 16) | (g << 8) | b;

  Color.fromValue(this.value);

  int get r => value & 0xFF;

  int get g => (value >> 8) & 0xFF;

  int get b => (value >> 16) & 0xFF;

  int get a => (value >> 24) & 0xFF;
}

class JsEngine {
  static JsEngine? _instance;

  factory JsEngine() => _instance ??= JsEngine.create();

  JsEngine.create() {
    _engine = FlutterQjs();
    _engine!.dispatch();
    var setGlobalFunc =
        _engine!.evaluate("(key, value) => { this[key] = value; }");
    (setGlobalFunc as JSInvokable)(["sendMessage", _messageReceiver]);
    setGlobalFunc.free();
  }

  FlutterQjs? _engine;

  dynamic runCode(String js, [String? name]) {
    return _engine!.evaluate(js, name: name);
  }

  void clearImages() {
    images.clear();
    _key = 0;
  }

  void dispose() {
    if (identical(_instance, this)) {
      _instance = null;
    }
    final engine = _engine;
    _engine = null;
    try {
      engine?.close();
    } finally {
      engine?.port.close();
      clearImages();
    }
  }

  var images = <int, Image>{};

  int _key = 0;

  int setImage(Image image) {
    var key = _key++;
    images[key] = image;
    return key;
  }

  Object? _messageReceiver(dynamic message) {
    if (message is! Map) return null;
    var method = message['method'];
    if (method == 'image') {
      switch (message['function']) {
        case 'copyRange':
          var key = message['key'];
          var image = images[key];
          if (image == null) return null;
          var x = message['x'];
          var y = message['y'];
          var width = message['width'];
          var height = message['height'];
          var newImage = image.copyRange(x, y, width, height);
          return setImage(newImage);
        case 'copyAndRotate90':
          var key = message['key'];
          var image = images[key];
          if (image == null) return null;
          var newImage = image.copyAndRotate90();
          return setImage(newImage);
        case 'fillImageAt':
          var key = message['key'];
          var image = images[key];
          if (image == null) return null;
          var x = message['x'];
          var y = message['y'];
          var key2 = message['image'];
          var image2 = images[key2];
          if (image2 == null) return null;
          image.fillImageAt(x, y, image2);
          return null;
        case 'fillImageRangeAt':
          var key = message['key'];
          var image = images[key];
          if (image == null) return null;
          var x = message['x'];
          var y = message['y'];
          var key2 = message['image'];
          var image2 = images[key2];
          if (image2 == null) return null;
          var srcX = message['srcX'];
          var srcY = message['srcY'];
          var width = message['width'];
          var height = message['height'];
          image.fillImageRangeAt(x, y, image2, srcX, srcY, width, height);
          return null;
        case 'getWidth':
          var key = message['key'];
          var image = images[key];
          if (image == null) return null;
          return image.width;
        case 'getHeight':
          var key = message['key'];
          var image = images[key];
          if (image == null) return null;
          return image.height;
        case 'emptyImage':
          var width = message['width'];
          var height = message['height'];
          var newImage = Image.empty(width, height);
          return setImage(newImage);
      }
    }
    return null;
  }
}

Future<String>? _cachedInitJsFuture;

Future<String> _loadInitJs() {
  final cached = _cachedInitJsFuture;
  if (cached != null) return cached;
  late final Future<String> future;
  future = rootBundle
      .loadString('assets/init.js')
      .catchError((Object e, StackTrace s) {
    if (identical(_cachedInitJsFuture, future)) {
      _cachedInitJsFuture = null;
    }
    Error.throwWithStackTrace(e, s);
  });
  _cachedInitJsFuture = future;
  return future;
}

@visibleForTesting
TransferableTypedData packTransferableBytes(TypedData data) {
  return TransferableTypedData.fromList([data]);
}

@visibleForTesting
Uint8List unpackTransferableBytes(TransferableTypedData data) {
  return data.materialize().asUint8List();
}

@visibleForTesting
String wrapModifyImageScript(String script) {
  return '''
(() => {
$script
;
return ((__fn) => {
  if (typeof __fn !== 'function') {
    throw new TypeError('modifyImage is not a function');
  }
  return (key) => {
    const __img = new Image(key);
    const __res = __fn(__img);
    return __res.key;
  };
})(modifyImage);
})()
''';
}

@visibleForTesting
class LruCache<K, V> {
  final int maxEntries;
  final void Function(V value)? onEvict;
  final LinkedHashMap<K, V> _entries = LinkedHashMap<K, V>();

  LruCache({required this.maxEntries, this.onEvict}) : assert(maxEntries > 0);

  int get length => _entries.length;

  V? get(K key) {
    final value = _entries.remove(key);
    if (value != null) {
      _entries[key] = value;
    }
    return value;
  }

  void put(K key, V value) {
    final existing = _entries.remove(key);
    if (existing != null && !identical(existing, value)) {
      onEvict?.call(existing);
    }
    _entries[key] = value;
    while (_entries.length > maxEntries) {
      final oldestKey = _entries.keys.first;
      final evicted = _entries.remove(oldestKey);
      if (evicted != null) {
        onEvict?.call(evicted);
      }
    }
  }

  void clear() {
    if (onEvict != null) {
      for (final value in _entries.values) {
        onEvict!(value);
      }
    }
    _entries.clear();
  }
}

@visibleForTesting
class ImageWorkerInitMessage {
  final SendPort mainPort;
  final String initJs;

  const ImageWorkerInitMessage(this.mainPort, this.initJs);
}

@visibleForTesting
class ImageWorkerReadyMessage {
  final SendPort workerPort;

  const ImageWorkerReadyMessage(this.workerPort);
}

@visibleForTesting
class ImageWorkerInitErrorMessage {
  final String error;

  const ImageWorkerInitErrorMessage(this.error);
}

@visibleForTesting
class ImageWorkerTaskMessage {
  final int taskId;
  final int width;
  final int height;
  final TransferableTypedData rgba;
  final String script;

  const ImageWorkerTaskMessage(
    this.taskId,
    this.width,
    this.height,
    this.rgba,
    this.script,
  );
}

@visibleForTesting
class ImageWorkerTaskResultMessage {
  final int taskId;
  final TransferableTypedData? png;
  final String? error;

  const ImageWorkerTaskResultMessage(
    this.taskId, {
    this.png,
    this.error,
  });
}

@visibleForTesting
class ImageWorkerShutdownMessage {
  const ImageWorkerShutdownMessage();
}

void _imageModifyWorkerEntry(ImageWorkerInitMessage init) {
  final mainPort = init.mainPort;
  final workerPort = ReceivePort();
  JsEngine? jsEngine;
  final scriptCache = LruCache<String, JSInvokable>(
    maxEntries: 32,
    onEvict: (fn) => fn.free(),
  );

  try {
    jsEngine = JsEngine.create();
    jsEngine.runCode(init.initJs, '<init>');
  } catch (e, s) {
    scriptCache.clear();
    jsEngine?.dispose();
    workerPort.close();
    mainPort.send(ImageWorkerInitErrorMessage('$e\n$s'));
    return;
  }

  mainPort.send(ImageWorkerReadyMessage(workerPort.sendPort));

  workerPort.listen((message) {
    if (message is ImageWorkerShutdownMessage) {
      scriptCache.clear();
      jsEngine?.dispose();
      workerPort.close();
      return;
    }
    if (message is ImageWorkerTaskMessage) {
      final engine = jsEngine!;
      try {
        var fn = scriptCache.get(message.script);
        if (fn == null) {
          final compiled = engine.runCode(
            wrapModifyImageScript(message.script),
            '<modifyImage>',
          );
          if (compiled is! JSInvokable) {
            JSRef.freeRecursive(compiled);
            throw StateError('modifyImage script did not compile to a function');
          }
          scriptCache.put(message.script, compiled);
          fn = compiled;
        }
        final image = Image.fromTransferableRgba(
          message.rgba,
          message.width,
          message.height,
        );
        final key = engine.setImage(image);
        final res = fn([key]);
        if (res is! int) {
          JSRef.freeRecursive(res);
          throw StateError(
              'modifyImage must return an Image with an integer key');
        }
        final newImage = engine.images[res];
        if (newImage == null) {
          throw StateError('modifyImage returned unknown image key: $res');
        }
        final encoded = newImage.encodePngTransferable();
        mainPort.send(
          ImageWorkerTaskResultMessage(message.taskId, png: encoded),
        );
      } catch (e, s) {
        mainPort.send(
          ImageWorkerTaskResultMessage(message.taskId, error: '$e\n$s'),
        );
      } finally {
        engine.clearImages();
      }
    }
  });
}

class _InFlightWorkerTask {
  final int id;
  final Completer<Uint8List> completer;

  const _InFlightWorkerTask(this.id, this.completer);
}

class _QueuedImageTask {
  final String initJs;
  final String script;
  final Future<Image> Function() decodeImage;
  final Completer<Uint8List> completer;

  _QueuedImageTask({
    required this.initJs,
    required this.script,
    required this.decodeImage,
  }) : completer = Completer<Uint8List>();
}

typedef ImageWorkerEntryPoint = void Function(ImageWorkerInitMessage init);

class _ImageWorkerSlot {
  final String _initJs;
  final ImageWorkerEntryPoint _entryPoint;
  final Duration _idleTimeout;
  final void Function(_ImageWorkerSlot slot) _onIdle;
  final void Function(_ImageWorkerSlot slot) _onDead;

  Isolate? _isolate;
  ReceivePort? _receivePort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  SendPort? _workerPort;
  Completer<void>? _readyCompleter;
  Timer? _idleTimer;
  Timer? _shutdownKillTimer;
  _InFlightWorkerTask? _currentTask;
  int _nextTaskId = 0;
  bool _busy = false;
  bool _disposed = false;

  _ImageWorkerSlot({
    required String initJs,
    required ImageWorkerEntryPoint entryPoint,
    required Duration idleTimeout,
    required void Function(_ImageWorkerSlot slot) onIdle,
    required void Function(_ImageWorkerSlot slot) onDead,
  })  : _initJs = initJs,
        _entryPoint = entryPoint,
        _idleTimeout = idleTimeout,
        _onIdle = onIdle,
        _onDead = onDead;

  bool get isBusy => _busy;

  bool get isDisposed => _disposed;

  void markBusy() {
    _idleTimer?.cancel();
    _idleTimer = null;
    _busy = true;
  }

  void markIdle() {
    _busy = false;
  }

  void startIdleTimer() {
    if (_disposed || _busy) return;
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleTimeout, () {
      if (!_busy && !_disposed) {
        shutdown();
      }
    });
  }

  Future<void> ensureStarted() {
    if (_disposed) {
      return Future.error(StateError('Image worker is disposed'));
    }
    final existing = _readyCompleter;
    if (existing != null) {
      return existing.future;
    }
    final completer = Completer<void>();
    _readyCompleter = completer;

    _receivePort = ReceivePort()..listen(_onMessage);
    _errorPort = ReceivePort()..listen(_onError);
    _exitPort = ReceivePort()..listen(_onExit);

    Isolate.spawn<ImageWorkerInitMessage>(
      _entryPoint,
      ImageWorkerInitMessage(_receivePort!.sendPort, _initJs),
      onError: _errorPort!.sendPort,
      onExit: _exitPort!.sendPort,
      errorsAreFatal: true,
    ).then((isolate) {
      if (_disposed) {
        isolate.kill(priority: Isolate.immediate);
      } else {
        _isolate = isolate;
      }
    }, onError: (Object e, StackTrace s) {
      if (!completer.isCompleted) {
        completer.completeError(e, s);
      }
      shutdown(immediate: true);
    });

    return completer.future;
  }

  Future<Uint8List> execute({
    required int width,
    required int height,
    required TransferableTypedData rgba,
    required String script,
  }) {
    if (_disposed || _workerPort == null) {
      return Future.error(StateError('Image worker is not ready'));
    }
    final taskId = _nextTaskId++;
    final completer = Completer<Uint8List>();
    _currentTask = _InFlightWorkerTask(taskId, completer);
    _workerPort!.send(
      ImageWorkerTaskMessage(taskId, width, height, rgba, script),
    );
    return completer.future;
  }

  void _onMessage(dynamic message) {
    if (message is ImageWorkerReadyMessage) {
      if (_disposed) {
        message.workerPort.send(const ImageWorkerShutdownMessage());
        return;
      }
      _workerPort = message.workerPort;
      if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
        _readyCompleter!.complete();
      }
      return;
    }
    if (message is ImageWorkerInitErrorMessage) {
      if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
        _readyCompleter!.completeError(Exception(message.error));
      }
      shutdown(immediate: true);
      return;
    }
    if (message is ImageWorkerTaskResultMessage) {
      final task = _currentTask;
      if (task == null || task.id != message.taskId) {
        return;
      }
      _currentTask = null;
      if (message.error != null) {
        shutdown();
        if (!task.completer.isCompleted) {
          task.completer.completeError(Exception(message.error));
        }
        return;
      }
      final png = message.png;
      if (png == null) {
        shutdown();
        if (!task.completer.isCompleted) {
          task.completer.completeError(
            StateError('Image worker returned empty payload'),
          );
        }
        return;
      }
      final bytes = unpackTransferableBytes(png);
      _busy = false;
      if (!task.completer.isCompleted) {
        task.completer.complete(bytes);
      }
      _onIdle(this);
    }
  }

  void _onError(dynamic message) {
    final err = Exception('Image worker crashed: $message');
    if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
      _readyCompleter!.completeError(err);
    }
    final task = _currentTask;
    _currentTask = null;
    shutdown(immediate: true);
    if (task != null && !task.completer.isCompleted) {
      task.completer.completeError(err);
    }
  }

  void _onExit(dynamic _) {
    _shutdownKillTimer?.cancel();
    _shutdownKillTimer = null;
    if (!_disposed) {
      _disposed = true;
      _busy = false;
      _idleTimer?.cancel();
      _idleTimer = null;
      final err = StateError('Image worker exited unexpectedly');
      if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
        _readyCompleter!.completeError(err);
      }
      final task = _currentTask;
      _currentTask = null;
      _onDead(this);
      if (task != null && !task.completer.isCompleted) {
        task.completer.completeError(err);
      }
    }
    _closePorts();
  }

  void shutdown({bool immediate = false}) {
    if (_disposed) return;
    _disposed = true;
    _busy = false;
    _idleTimer?.cancel();
    _idleTimer = null;
    if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
      _readyCompleter!
          .completeError(StateError('Image worker shut down before ready'));
    }
    final task = _currentTask;
    _currentTask = null;
    if (task != null && !task.completer.isCompleted) {
      task.completer.completeError(StateError('Image worker shut down'));
    }
    _onDead(this);
    if (immediate || _workerPort == null) {
      _forceKillAndClose();
    } else {
      _workerPort!.send(const ImageWorkerShutdownMessage());
      _shutdownKillTimer = Timer(
        const Duration(seconds: 2),
        _forceKillAndClose,
      );
    }
  }

  void _forceKillAndClose() {
    _shutdownKillTimer?.cancel();
    _shutdownKillTimer = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _closePorts();
  }

  void _closePorts() {
    _receivePort?.close();
    _receivePort = null;
    _errorPort?.close();
    _errorPort = null;
    _exitPort?.close();
    _exitPort = null;
    _workerPort = null;
  }
}

@visibleForTesting
class ImageModifyWorkerPool {
  final int maxWorkers;
  final Duration idleTimeout;
  final ImageWorkerEntryPoint _workerEntryPoint;

  final List<_ImageWorkerSlot> _workers = [];
  final Queue<_QueuedImageTask> _queue = Queue<_QueuedImageTask>();
  bool _disposed = false;

  ImageModifyWorkerPool({
    this.maxWorkers = 2,
    this.idleTimeout = const Duration(seconds: 60),
    ImageWorkerEntryPoint workerEntryPoint = _imageModifyWorkerEntry,
  })  : assert(maxWorkers > 0),
        _workerEntryPoint = workerEntryPoint;

  int get activeWorkerCount => _workers.length;

  int get queuedTaskCount => _queue.length;

  Future<Uint8List> runWithDecoder({
    required String initJs,
    required String script,
    required Future<Image> Function() decodeImage,
  }) {
    if (_disposed) {
      return Future.error(StateError('ImageModifyWorkerPool is disposed'));
    }
    final task = _QueuedImageTask(
      initJs: initJs,
      script: script,
      decodeImage: decodeImage,
    );
    _queue.addLast(task);
    _drainQueue();
    return task.completer.future;
  }

  void _drainQueue() {
    if (_disposed) {
      while (_queue.isNotEmpty) {
        final task = _queue.removeFirst();
        if (!task.completer.isCompleted) {
          task.completer.completeError(
            StateError('ImageModifyWorkerPool is disposed'),
          );
        }
      }
      return;
    }
    while (_queue.isNotEmpty) {
      _ImageWorkerSlot? slot;
      for (final candidate in _workers) {
        if (!candidate.isBusy && !candidate.isDisposed) {
          slot = candidate;
          break;
        }
      }
      if (slot == null) {
        if (_workers.length >= maxWorkers) {
          return;
        }
        final nextTask = _queue.removeFirst();
        slot = _ImageWorkerSlot(
          initJs: nextTask.initJs,
          entryPoint: _workerEntryPoint,
          idleTimeout: idleTimeout,
          onIdle: _onSlotIdle,
          onDead: _onSlotDead,
        );
        slot.markBusy();
        _workers.add(slot);
        unawaited(_executeOnSlot(slot, nextTask));
        continue;
      }
      final nextTask = _queue.removeFirst();
      slot.markBusy();
      unawaited(_executeOnSlot(slot, nextTask));
    }
  }

  Future<void> _executeOnSlot(
    _ImageWorkerSlot slot,
    _QueuedImageTask task,
  ) async {
    try {
      final startFuture = slot.ensureStarted();
      final Image image;
      try {
        image = await task.decodeImage();
      } catch (e, s) {
        unawaited(startFuture.then(
          (_) {
            if (!slot.isDisposed) {
              slot.markIdle();
              _onSlotIdle(slot);
            }
          },
          onError: (_) {},
        ));
        if (!task.completer.isCompleted) {
          task.completer.completeError(e, s);
        }
        return;
      }
      await startFuture;
      if (_disposed || slot.isDisposed) {
        throw StateError('Image worker disposed before execution');
      }
      final result = await slot.execute(
        width: image.width,
        height: image.height,
        rgba: image.toTransferableRgba(),
        script: task.script,
      );
      if (!task.completer.isCompleted) {
        task.completer.complete(result);
      }
    } catch (e, s) {
      if (!task.completer.isCompleted) {
        task.completer.completeError(e, s);
      }
    }
  }

  void _onSlotIdle(_ImageWorkerSlot slot) {
    if (_disposed || slot.isDisposed) {
      return;
    }
    if (_queue.isNotEmpty) {
      final nextTask = _queue.removeFirst();
      slot.markBusy();
      unawaited(_executeOnSlot(slot, nextTask));
    } else {
      slot.startIdleTimer();
    }
  }

  void _onSlotDead(_ImageWorkerSlot slot) {
    _workers.remove(slot);
    _drainQueue();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    while (_queue.isNotEmpty) {
      final task = _queue.removeFirst();
      if (!task.completer.isCompleted) {
        task.completer.completeError(
          StateError('ImageModifyWorkerPool is disposed'),
        );
      }
    }
    final active = List<_ImageWorkerSlot>.of(_workers);
    _workers.clear();
    for (final slot in active) {
      slot.shutdown(immediate: true);
    }
  }
}

final _defaultImageModifyPool = ImageModifyWorkerPool();

Future<Uint8List> modifyImageWithScript(Uint8List data, String script) async {
  final initJs = await _loadInitJs();
  return _defaultImageModifyPool.runWithDecoder(
    initJs: initJs,
    script: script,
    decodeImage: () => Image.decodeImage(data),
  );
}
