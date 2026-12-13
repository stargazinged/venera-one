import 'dart:async' show Future, StreamController, scheduleMicrotask;
import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui show Codec;
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/log.dart';

abstract class BaseImageProvider<T extends BaseImageProvider<T>>
    extends ImageProvider<T> {
  const BaseImageProvider();

  static const int maxImagePixel = 2560 * 1440;
  static const int maxTallImageWidth = 1440;

  @visibleForTesting
  static TargetImageSize computeTargetSize(int width, int height) {
    // ignore invalid size
    if (width <= 0 || height <= 0) {
      return TargetImageSize(width: width, height: height);
    }
    final imageRatio = width / height;
    // For tall webtoon strips, clamp width independently while preserving
    // aspect ratio instead of decoding full-width multi-megapixel bitmaps.
    if (imageRatio < 0.5) {
      if (width > maxTallImageWidth) {
        final scale = maxTallImageWidth / width;
        return TargetImageSize(
          width: maxTallImageWidth,
          height: max(1, (height * scale).round()),
        );
      }
      return TargetImageSize(width: width, height: height);
    }
    // ignore too wide panoramic images
    if (imageRatio > 2) {
      return TargetImageSize(width: width, height: height);
    }
    // resize if too large
    if (width * height > maxImagePixel) {
      final ratio = sqrt(maxImagePixel / (width * height));
      return TargetImageSize(
        width: (width * ratio).round(),
        height: (height * ratio).round(),
      );
    }
    return TargetImageSize(width: width, height: height);
  }

  @override
  ImageStreamCompleter loadImage(T key, ImageDecoderCallback decode) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(
      codec: _loadBufferAsync(key, chunkEvents, decode),
      chunkEvents: chunkEvents.stream,
      scale: 1.0,
      informationCollector: () sync* {
        yield DiagnosticsProperty<ImageProvider>(
          'Image provider: $this \n Image key: $key',
          this,
          style: DiagnosticsTreeStyle.errorProperty,
        );
      },
    );
  }

  static bool isNonTransientError(String msg) {
    return msg.contains("Invalid Status Code: 404") ||
        msg.contains("Invalid Status Code: 403") ||
        msg.contains("Comic not found") ||
        msg.contains("Cover not found") ||
        msg.contains("Error: File not found.") ||
        msg.contains("PathNotFoundException") ||
        msg.contains("No such file or directory");
  }

  static bool isTransientError(String msg) {
    return msg.contains("handshake") ||
        msg.contains("tls handshake") ||
        msg.contains("UnexpectedEof") ||
        msg.contains("RhttpConnectionException") ||
        msg.contains("RhttpTimeoutException") ||
        msg.contains("Connection error") ||
        msg.contains("timed out");
  }

  static int maxRetriesForError(String msg) {
    return isTransientError(msg) ? 5 : 3;
  }

  static int retryDelaySeconds(int attempt) {
    return min(1 << attempt, 8);
  }

  Future<ui.Codec> _loadBufferAsync(
    T key,
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
  ) async {
    try {
      int attempt = 0;

      bool stop = false;

      chunkEvents.onCancel = () {
        stop = true;
      };

      Uint8List? data;

      while (data == null && !stop) {
        try {
          data = await load(chunkEvents, () {
            if (stop) {
              throw const _ImageLoadingStopException();
            }
          });
        } on _ImageLoadingStopException {
          rethrow;
        } catch (e) {
          final msg = e.toString();
          if (isNonTransientError(msg)) {
            rethrow;
          }
          final maxRetries = maxRetriesForError(msg);
          if (attempt >= maxRetries || stop) {
            rethrow;
          }
          final delaySeconds = retryDelaySeconds(attempt);
          attempt++;
          await Future.delayed(Duration(seconds: delaySeconds));
        }
      }

      if (stop) {
        throw const _ImageLoadingStopException();
      }

      if (data!.isEmpty) {
        throw Exception("Empty image data");
      }

      try {
        final buffer = await ImmutableBuffer.fromUint8List(data);
        return await decode(
          buffer,
          getTargetSize: enableResize ? computeTargetSize : null,
        );
      } catch (e) {
        final cacheKey = diskCacheKey;
        if (cacheKey != null) {
          await CacheManager().delete(cacheKey);
        }
        if (data.length < 2 * 1024) {
          // data is too short, it's likely that the data is text, not image
          String? text;
          try {
            text = const Utf8Codec(allowMalformed: false).decoder.convert(data);
          } catch (_) {
            // Not valid UTF-8 text; rethrow original decode error below.
          }
          if (text != null) {
            throw Exception("Expected image data, but got text: $text");
          }
        }
        rethrow;
      }
    } on _ImageLoadingStopException {
      rethrow;
    } catch (e, s) {
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      Log.error("Image Loading", e, s);
      rethrow;
    } finally {
      chunkEvents.close();
    }
  }

  Future<Uint8List> load(
    StreamController<ImageChunkEvent> chunkEvents,
    void Function() checkStop,
  );

  String get key;

  /// The disk cache key used in [CacheManager], or null if this provider does
  /// not store its payload in [CacheManager].
  String? get diskCacheKey => null;

  @override
  bool operator ==(Object other) {
    return other is BaseImageProvider<T> && key == other.key;
  }

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() {
    return "$runtimeType($key)";
  }

  bool get enableResize => false;
}

typedef FileDecoderCallback = Future<ui.Codec> Function(Uint8List);

class _ImageLoadingStopException implements Exception {
  const _ImageLoadingStopException();
}
