import 'dart:async' show Future;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/io.dart';
import 'base_image_provider.dart';
import 'local_comic_image.dart' as image_provider;

class LocalComicImageProvider
    extends BaseImageProvider<image_provider.LocalComicImageProvider> {
  /// Image provider for normal image.
  ///
  /// [url] is the url of the image. Local file path is also supported.
  const LocalComicImageProvider(this.comic);

  final LocalComic comic;

  static const _imageExts = {
    "jpg",
    "jpeg",
    "png",
    "webp",
    "gif",
    "jpe",
  };

  Future<File?> _findFallbackCover(Directory dir) async {
    Directory? firstDir;
    await for (var entity in dir.list()) {
      if (entity is File) {
        if (_imageExts.contains(entity.extension)) {
          return entity;
        }
      } else if (entity is Directory) {
        firstDir ??= entity;
      }
    }
    if (firstDir != null) {
      await for (var entity in firstDir.list()) {
        if (entity is File && _imageExts.contains(entity.extension)) {
          return entity;
        }
      }
    }
    return null;
  }

  @override
  Future<Uint8List> load(chunkEvents, checkStop) async {
    File? file = comic.coverFile;
    final dir = Directory(comic.baseDir);

    Future<bool> canRead(File f) async {
      try {
        if (!await f.exists()) return false;
        // exists() can be true for cloud placeholders that still fail to open.
        final raf = await f.open();
        await raf.close();
        return true;
      } catch (_) {
        return false;
      }
    }

    if (!await canRead(file)) {
      file = null;
      if (!await dir.exists()) {
        throw "Error: Comic not found.";
      }
      try {
        file = await _findFallbackCover(dir);
      } catch (_) {
        file = null;
      }
    }
    if (file == null) {
      throw "Error: Cover not found.";
    }
    checkStop();
    try {
      var data = await file.readAsBytes();
      if (data.isEmpty) {
        throw "Exception: Empty file(${file.path}).";
      }
      return data;
    } on FileSystemException catch (e) {
      // Missing / cloud-evicted files should not become unhandled crashes.
      throw "Error: Cover not found. ($e)";
    }
  }

  @override
  Future<LocalComicImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  String get key => "local${comic.id}${comic.comicType.value}";
}
