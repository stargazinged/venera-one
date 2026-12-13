import 'dart:async' show Future;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/js_engine.dart';
import 'package:venera/network/images.dart';
import 'package:venera/utils/io.dart';
import 'base_image_provider.dart';
import 'reader_image.dart' as image_provider;
import 'package:venera/foundation/appdata.dart';

class ReaderImageProvider
    extends BaseImageProvider<image_provider.ReaderImageProvider> {
  /// Image provider for normal image.
  const ReaderImageProvider(
    this.imageKey,
    this.sourceKey,
    this.cid,
    this.eid,
    this.page, {
    this.enableResize = false,
  });

  final String imageKey;

  final String? sourceKey;

  final String cid;

  final String eid;

  final int page;

  @override
  final bool enableResize;

  @override
  Future<Uint8List> load(chunkEvents, checkStop) async {
    Uint8List? imageBytes;
    if (imageKey.startsWith('file://')) {
      var file = File(imageKey.substring(7));
      if (await file.exists()) {
        imageBytes = await file.readAsBytes();
      } else {
        // The downloaded file was moved or deleted after the chapter was
        // opened. Recover by loading the same page from the network source.
        var networkKey = await _resolveNetworkKeyForLocalFile(file);
        if (networkKey == null) {
          throw "Error: File not found.";
        }
        await for (var event in ImageDownloader.loadComicImage(
          networkKey,
          sourceKey,
          cid,
          eid,
        )) {
          checkStop();
          chunkEvents.add(
            ImageChunkEvent(
              cumulativeBytesLoaded: event.currentBytes,
              expectedTotalBytes: event.totalBytes,
            ),
          );
          if (event.imageBytes != null) {
            imageBytes = event.imageBytes;
            break;
          }
        }
      }
    } else {
      await for (var event in ImageDownloader.loadComicImage(
        imageKey,
        sourceKey,
        cid,
        eid,
      )) {
        checkStop();
        chunkEvents.add(
          ImageChunkEvent(
            cumulativeBytesLoaded: event.currentBytes,
            expectedTotalBytes: event.totalBytes,
          ),
        );
        if (event.imageBytes != null) {
          imageBytes = event.imageBytes;
          break;
        }
      }
    }
    if (imageBytes == null) {
      throw "Error: Empty response body.";
    }
    if (appdata.settings['enableCustomImageProcessing']) {
      var script = appdata.settings['customImageProcessing'].toString();
      if (!script.contains('function processImage')) {
        return imageBytes;
      }
      var func = JsEngine().runCode('''
        (() => {
          $script
          return processImage;
        })()
      ''');
      if (func is JSInvokable) {
        var autoFreeFunc = JSAutoFreeFunction(func);
        var result = autoFreeFunc([imageBytes, cid, eid, page, sourceKey]);
        if (result is Uint8List) {
          imageBytes = result;
        } else if (result is Future) {
          var futureResult = await result;
          if (futureResult is Uint8List) {
            imageBytes = futureResult;
          }
        } else if (result is Map) {
          var image = result['image'];
          if (image is Uint8List) {
            imageBytes = image;
          } else if (image is Future) {
            JSAutoFreeFunction? onCancel;
            if (result['onCancel'] is JSInvokable) {
              onCancel = JSAutoFreeFunction(result['onCancel']);
            }
            if (onCancel == null) {
              var futureImage = await image;
              if (futureImage is Uint8List) {
                imageBytes = futureImage;
              }
            } else {
              dynamic futureImage;
              image.then((value) {
                futureImage = value;
                futureImage ??= Uint8List(0);
              });
              while (futureImage == null) {
                try {
                  checkStop();
                } catch (e) {
                  onCancel([]);
                  rethrow;
                }
                await Future.delayed(Duration(milliseconds: 50));
              }
              if (futureImage is Uint8List) {
                imageBytes = futureImage;
              }
            }
          }
        }
      }
    }
    return imageBytes!;
  }

  static final Map<String, Future<List<String>?>> _inflightChapterPages = {};

  /// Maps a missing local page file back to its network image url.
  ///
  /// Downloaded pages are stored with their zero-based page index as the file
  /// name (e.g. `0.jpg`, `1.jpg`), so the index is used to look up the matching
  /// entry in the chapter's network page list.
  Future<String?> _resolveNetworkKeyForLocalFile(File file) async {
    if (sourceKey == null) return null;
    var source = ComicSource.find(sourceKey!);
    if (source?.loadComicPages == null) return null;
    var pageIndex = int.tryParse(file.name.split('.').first);
    if (pageIndex == null) return null;
    final chapterKey = "$sourceKey@$cid@$eid";
    final pagesFuture = _inflightChapterPages.putIfAbsent(chapterKey, () async {
      try {
        var res = await source!.loadComicPages!(cid, eid == '0' ? null : eid);
        if (res.error) return null;
        return res.data;
      } finally {
        _inflightChapterPages.remove(chapterKey);
      }
    });
    var pages = await pagesFuture;
    if (pages == null || pageIndex < 0 || pageIndex >= pages.length) {
      return null;
    }
    return pages[pageIndex];
  }

  @override
  Future<ReaderImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  String get key => "$imageKey@$sourceKey@$cid@$eid@$enableResize";

  @override
  String? get diskCacheKey => imageKey.startsWith('file://')
      ? null
      : ImageDownloader.comicImageCacheKey(imageKey, sourceKey, cid, eid);
}
