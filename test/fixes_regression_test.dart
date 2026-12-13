import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/js_ui.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/image_provider/base_image_provider.dart';
import 'package:venera/foundation/image_provider/cached_image.dart';
import 'package:venera/foundation/image_provider/image_favorites_provider.dart';
import 'package:venera/foundation/image_provider/reader_image.dart';
import 'package:venera/network/images.dart';
import 'package:venera/network/proxy.dart';
import 'package:venera/utils/channel.dart';
import 'package:venera/utils/epub.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/pdf.dart';

class _TestImageProvider extends BaseImageProvider<_TestImageProvider> {
  _TestImageProvider({
    required this.providerKey,
    required this.onLoad,
    this.cacheKey,
  });

  final String providerKey;
  final String? cacheKey;
  final Future<Uint8List> Function() onLoad;

  @override
  Future<Uint8List> load(
    StreamController<ImageChunkEvent> chunkEvents,
    void Function() checkStop,
  ) {
    return onLoad();
  }

  @override
  Future<_TestImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  String get key => providerKey;

  @override
  String? get diskCacheKey => cacheKey;
}

Future<Object?> _captureImageLoadError(
  _TestImageProvider provider,
  ImageDecoderCallback decode,
) async {
  final completer = Completer<Object?>();
  final stream = provider.loadImage(provider, decode);
  late ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      info.dispose();
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    },
    onError: (error, _) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete(error);
      }
    },
  );
  stream.addListener(listener);
  return completer.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late Directory dataDir;
  late Directory cacheDir;

  setUpAll(() async {
    tempRoot = await Directory.systemTemp.createTemp('venera_test_');
    dataDir = Directory('${tempRoot.path}/data')..createSync(recursive: true);
    cacheDir = Directory('${tempRoot.path}/cache')..createSync(recursive: true);
    App.dataPath = dataDir.path;
    App.cachePath = cacheDir.path;

    // Mock path_provider (both standard and macOS/iOS pigeon channel) so
    // appdata.init() stays inside tempRoot.
    const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
      switch (call.method) {
        case 'getApplicationSupportDirectory':
        case 'getApplicationDocumentsDirectory':
          return dataDir.path;
        case 'getTemporaryDirectory':
        case 'getApplicationCacheDirectory':
          return cacheDir.path;
        default:
          return dataDir.path;
      }
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
      'dev.flutter.pigeon.path_provider_foundation.PathProviderApi.getDirectoryPath',
      (ByteData? message) async {
        return const StandardMessageCodec().encodeMessage(<Object?>[dataDir.path]);
      },
    );

    await appdata.init();
    await LocalFavoritesManager().init();
    await HistoryManager().init();
    // Allow CacheManager initial background scan to settle cleanly.
    CacheManager();
    await Future<void>.delayed(const Duration(milliseconds: 100));
  });

  tearDownAll(() async {
    try {
      LocalFavoritesManager().close();
    } catch (_) {}
    try {
      HistoryManager().close();
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 100));
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  group('P0-1: ImageDownloader disk cache hit avoids network', () {
    test('loadThumbnail returns cached bytes without hitting network', () async {
      const url = 'http://127.0.0.1:1/never-fetched-thumb.jpg';
      final expected = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);
      final key = ImageDownloader.thumbnailCacheKey(url, null, 'c1');
      await CacheManager().writeCache(key, expected);

      final events = await ImageDownloader.loadThumbnail(url, null, 'c1')
          .toList();
      expect(events.length, 1);
      expect(events.first.imageBytes, expected);
      expect(events.first.currentBytes, expected.length);
      expect(events.first.totalBytes, expected.length);
    });

    test('loadComicImage returns cached bytes without hitting network', () async {
      const imageKey = 'http://127.0.0.1:1/never-fetched-page.jpg';
      final expected = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 9, 8, 7]);
      final key = ImageDownloader.comicImageCacheKey(imageKey, null, 'c2', 'e1');
      await CacheManager().writeCache(key, expected);

      final events = await ImageDownloader.loadComicImage(
        imageKey,
        null,
        'c2',
        'e1',
      ).toList();
      expect(events.length, 1);
      expect(events.first.imageBytes, expected);
    });

    test('CacheManager handles non-ASCII keys via UTF-8 hashing', () async {
      const unicodeKey = 'https://example.com/漫画/第1话.jpg@src';
      final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);
      await CacheManager().writeCache(unicodeKey, bytes);
      final file = await CacheManager().findCache(unicodeKey);
      expect(file, isNotNull);
      expect(await file!.readAsBytes(), bytes);
    });
  });

  group('P0-2: BaseImageProvider retry policy, diskCacheKey, text error', () {
    test('retry counts and backoff delays are separated properly', () {
      expect(BaseImageProvider.isNonTransientError('Invalid Status Code: 404'), isTrue);
      expect(BaseImageProvider.isNonTransientError('Invalid Status Code: 403'), isTrue);
      expect(BaseImageProvider.isNonTransientError('Error: File not found.'), isTrue);
      expect(BaseImageProvider.isNonTransientError('Comic not found'), isTrue);
      expect(BaseImageProvider.isNonTransientError('PathNotFoundException'), isTrue);

      expect(BaseImageProvider.isTransientError('tls handshake failed'), isTrue);
      expect(BaseImageProvider.isTransientError('RhttpTimeoutException'), isTrue);
      expect(BaseImageProvider.isTransientError('UnexpectedEof'), isTrue);
      expect(BaseImageProvider.isTransientError('Some generic error'), isFalse);

      expect(BaseImageProvider.maxRetriesForError('RhttpConnectionException'), 5);
      expect(BaseImageProvider.maxRetriesForError('Some generic error'), 3);

      expect(BaseImageProvider.retryDelaySeconds(0), 1);
      expect(BaseImageProvider.retryDelaySeconds(1), 2);
      expect(BaseImageProvider.retryDelaySeconds(2), 4);
      expect(BaseImageProvider.retryDelaySeconds(3), 8);
      expect(BaseImageProvider.retryDelaySeconds(4), 8);
      expect(BaseImageProvider.retryDelaySeconds(5), 8);
    });

    test('diskCacheKey matches ImageDownloader keys for Reader and Cached providers', () {
      const readerNet = ReaderImageProvider(
        'https://img.example/1.jpg',
        'srcA',
        'cid1',
        'eid2',
        3,
        enableResize: true,
      );
      expect(
        readerNet.diskCacheKey,
        ImageDownloader.comicImageCacheKey(
          'https://img.example/1.jpg',
          'srcA',
          'cid1',
          'eid2',
        ),
      );
      expect(readerNet.diskCacheKey, isNot(readerNet.key));

      const readerLocal = ReaderImageProvider(
        'file:///tmp/1.jpg',
        'srcA',
        'cid1',
        'eid2',
        1,
      );
      expect(readerLocal.diskCacheKey, isNull);

      const cachedNet = CachedImageProvider(
        'https://img.example/cover.jpg',
        sourceKey: 'srcA',
        cid: 'cid1',
      );
      expect(
        cachedNet.diskCacheKey,
        ImageDownloader.thumbnailCacheKey(
          'https://img.example/cover.jpg',
          'srcA',
          'cid1',
        ),
      );
      expect(cachedNet.diskCacheKey, isNot(cachedNet.key));

      const cachedLocal = CachedImageProvider('file:///tmp/cover.jpg');
      expect(cachedLocal.diskCacheKey, isNull);
    });

    test('File not found error aborts immediately with zero retries', () async {
      var calls = 0;
      final provider = _TestImageProvider(
        providerKey: 'file_not_found_test',
        onLoad: () async {
          calls++;
          throw 'Error: File not found.';
        },
      );

      final err = await _captureImageLoadError(
        provider,
        (buffer, {getTargetSize}) => throw UnimplementedError(),
      );
      expect(calls, 1);
      expect(err.toString(), contains('Error: File not found.'));
    });

    test('decode failure deletes diskCacheKey and surfaces UTF-8 text error', () async {
      const diskKey = 'bad_img_url@src@c@e';
      final htmlPayload = Uint8List.fromList(utf8.encode('<html>blocked</html>'));
      await CacheManager().writeCache(diskKey, htmlPayload);
      expect(await CacheManager().findCache(diskKey), isNotNull);

      final provider = _TestImageProvider(
        providerKey: 'provider_key_different_from_disk_key',
        cacheKey: diskKey,
        onLoad: () async => htmlPayload,
      );

      final err = await _captureImageLoadError(
        provider,
        (ui.ImmutableBuffer buffer, {ui.TargetImageSizeCallback? getTargetSize}) {
          buffer.dispose();
          return Future<ui.Codec>.error(Exception('Invalid image data'));
        },
      );

      expect(
        err.toString(),
        contains('Expected image data, but got text: <html>blocked</html>'),
      );
      expect(await CacheManager().findCache(diskKey), isNull);
    });
  });

  group('P0-3 / P0-5 / P1-3: Favorites security, null-safety & integrity', () {
    test('markAsRead is null-safe when followUpdatesFolder is null or missing', () {
      appdata.settings['followUpdatesFolder'] = null;
      expect(
        () => LocalFavoritesManager().markAsRead('123', const ComicType(1)),
        returnsNormally,
      );

      appdata.settings['followUpdatesFolder'] = 'non_existent_folder';
      expect(
        () => LocalFavoritesManager().markAsRead('123', const ComicType(1)),
        returnsNormally,
      );
    });

    test('folder validation blocks quotes, NUL, and SQLite/internal tables', () {
      expect(LocalFavoritesManager.isValidFolderName('normal_folder'), isTrue);
      expect(LocalFavoritesManager.isValidFolderName(''), isFalse);
      expect(LocalFavoritesManager.isValidFolderName('bad"name'), isFalse);
      expect(LocalFavoritesManager.isValidFolderName('bad\x00name'), isFalse);
      expect(LocalFavoritesManager.isValidFolderName('folder_order'), isFalse);
      expect(LocalFavoritesManager.isValidFolderName('folder_sync'), isFalse);
      expect(LocalFavoritesManager.isValidFolderName('FOLDER_ORDER'), isFalse);
      expect(LocalFavoritesManager.isValidFolderName('sqlite_master'), isFalse);
      expect(LocalFavoritesManager.isValidFolderName('SQLITE_sequence'), isFalse);

      expect(
        () => LocalFavoritesManager().createFolder('bad"folder'),
        throwsArgumentError,
      );
      expect(
        () => LocalFavoritesManager().createFolder('folder_order'),
        throwsArgumentError,
      );
      expect(
        () => LocalFavoritesManager().createFolder('sqlite_temp'),
        throwsArgumentError,
      );
      expect(
        () => LocalFavoritesManager().rename('folder_order', 'new_ok'),
        throwsArgumentError,
      );
    });

    test('createFolder duplicate rename loop, search, move/copy & tag edits work cleanly', () {
      final mgr = LocalFavoritesManager();
      final f1 = mgr.createFolder('dup_test');
      final f2 = mgr.createFolder('dup_test', true);
      final f3 = mgr.createFolder('dup_test', true);
      expect(f1, 'dup_test');
      expect(f2, 'dup_test0');
      expect(f3, 'dup_test1');

      final comicA = FavoriteItem(
        id: 'same_id',
        name: 'Alpha Comic',
        coverPath: 'https://example.com/a.jpg',
        author: 'AuthorA',
        type: const ComicType(101),
        tags: ['tag1'],
      );
      final comicB = FavoriteItem(
        id: 'same_id',
        name: 'Beta Comic',
        coverPath: 'https://example.com/b.jpg',
        author: 'AuthorB',
        type: const ComicType(202),
        tags: ['tag2'],
      );

      mgr.addComic(f1, comicA);
      mgr.addComic(f1, comicB);

      // editTags and addTagTo must filter by (id, type) and not touch other types
      mgr.editTags('same_id', const ComicType(101), f1, ['edited']);
      mgr.addTagTo(f1, 'same_id', const ComicType(101), 'added');
      expect(mgr.getComic(f1, 'same_id', const ComicType(101)).tags, ['added', 'edited']);
      expect(mgr.getComic(f1, 'same_id', const ComicType(202)).tags, ['tag2']);

      // moveFavorite updates counts and preserves item
      mgr.moveFavorite(f1, f2, 'same_id', const ComicType(101));
      expect(mgr.folderComics(f1), 1);
      expect(mgr.folderComics(f2), 1);
      expect(mgr.comicExists(f2, 'same_id', const ComicType(101)), isTrue);

      // search across multiple folders finds comics in later folders too
      final results = mgr.search('Alpha');
      expect(results.any((e) => e.name == 'Alpha Comic'), isTrue);
    });

    test('HistoryManager isolates cachedHistories by (id, type)', () {
      final hm = HistoryManager();
      final h1 = History.fromMap({
        'type': 11,
        'time': DateTime.now().millisecondsSinceEpoch,
        'title': 'Comic Source 1',
        'subtitle': '',
        'cover': '',
        'ep': 1,
        'page': 5,
        'id': 'shared_id',
        'readEpisode': ['1'],
        'max_page': 10,
      });
      final h2 = History.fromMap({
        'type': 22,
        'time': DateTime.now().millisecondsSinceEpoch,
        'title': 'Comic Source 2',
        'subtitle': '',
        'cover': '',
        'ep': 2,
        'page': 9,
        'id': 'shared_id',
        'readEpisode': ['2'],
        'max_page': 20,
      });
      hm.addHistory(h1);
      hm.addHistory(h2);

      expect(hm.find('shared_id', const ComicType(11))?.title, 'Comic Source 1');
      expect(hm.find('shared_id', const ComicType(22))?.title, 'Comic Source 2');
    });
  });

  group('P0-5: Path traversal & external URL scheme whitelist', () {
    test('safeJoinWithin allows nested paths and blocks traversal', () {
      final base = '${tempRoot.path}/sandbox';
      expect(
        safeJoinWithin(base, 'sub/file.txt'),
        endsWith('/sandbox/sub/file.txt'),
      );
      expect(() => safeJoinWithin(base, '../escape.txt'), throwsArgumentError);
      expect(() => safeJoinWithin(base, 'a/../../escape.txt'), throwsArgumentError);
      expect(() => safeJoinWithin(base, '/etc/passwd'), throwsArgumentError);
      expect(() => safeJoinWithin(base, 'bad\x00name'), throwsArgumentError);
    });

    test('copyDirectory skips symbolic links', () async {
      final src = Directory('${tempRoot.path}/copy_src')..createSync();
      final dst = Directory('${tempRoot.path}/copy_dst')..createSync();
      final secret = File('${tempRoot.path}/secret.txt')
        ..writeAsStringSync('secret');
      File('${src.path}/normal.txt').writeAsStringSync('hello');
      Link('${src.path}/symlink.txt').createSync(secret.path);

      await copyDirectory(src, dst);
      expect(File('${dst.path}/normal.txt').existsSync(), isTrue);
      expect(File('${dst.path}/symlink.txt').existsSync(), isFalse);
      expect(Link('${dst.path}/symlink.txt').existsSync(), isFalse);
    });

    test('isAllowedExternalUrl allows only http and https schemes with host', () {
      expect(isAllowedExternalUrl('https://example.com/path'), isTrue);
      expect(isAllowedExternalUrl('http://localhost:8080/test'), isTrue);
      expect(isAllowedExternalUrl('HTTPS://EXAMPLE.COM'), isTrue);

      expect(isAllowedExternalUrl('file:///etc/passwd'), isFalse);
      expect(isAllowedExternalUrl('javascript:alert(1)'), isFalse);
      expect(isAllowedExternalUrl('tel:+123456'), isFalse);
      expect(isAllowedExternalUrl('mailto:a@b.com'), isFalse);
      expect(isAllowedExternalUrl('smb://host/share'), isFalse);
      expect(isAllowedExternalUrl('http://'), isFalse);
      expect(isAllowedExternalUrl(''), isFalse);
    });
  });

  group('P1-2 / P1-4 / P2: Proxy, EPUB, PDF, ImageFavorites, ComicSourceManager, Channel', () {
    test('parseSystemProxy accepts localhost, IPv4, and socks5 URLs', () {
      expect(parseSystemProxy('127.0.0.1:7890'), '127.0.0.1:7890');
      expect(parseSystemProxy('localhost:7890'), 'localhost:7890');
      expect(parseSystemProxy('socks5://127.0.0.1:1080'), 'socks5://127.0.0.1:1080');
      expect(parseSystemProxy('socks5://localhost:1080'), 'socks5://localhost:1080');
      expect(parseSystemProxy('http://localhost:8080'), 'http://localhost:8080');
      expect(parseSystemProxy('http=127.0.0.1:8080;https=127.0.0.1:8443'), '127.0.0.1:8443');
      expect(parseSystemProxy('No Proxy'), isNull);
      expect(parseSystemProxy(''), isNull);
      expect(parseSystemProxy('not a proxy'), isNull);
    });

    test('escapeEpubXml escapes all XML special characters', () {
      expect(
        escapeEpubXml('<Title & "Author" \'1\'>'),
        '&lt;Title &amp; &quot;Author&quot; &apos;1&apos;&gt;',
      );
    });

    test('PdfGenerator.encodeUtf16be encodes BMP, CJK, and emoji runes', () {
      // 'A' (U+0041) -> 00 41
      expect(PdfGenerator.encodeUtf16be('A'), [0x00, 0x41]);
      // '中' (U+4E2D) -> 4E 2D
      expect(PdfGenerator.encodeUtf16be('中'), [0x4E, 0x2D]);
      // '😀' (U+1F600) -> surrogate pair D8 3D DE 00 (previously corrupted to FF FD FF FD)
      expect(PdfGenerator.encodeUtf16be('😀'), [0xD8, 0x3D, 0xDE, 0x00]);
    });

    test('ImageFavoritesProvider uses unified cache key for write/read/delete', () async {
      final fav = ImageFavorite(1, 'img_key_1', null, 'e1', 'c1', 1, 'src', 'Ch 1');
      final provider = ImageFavoritesProvider(fav);
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      await provider.writeToCache(bytes);
      expect(await provider.readFromCache(), bytes);
      await ImageFavoritesProvider.deleteFromCache(fav);
      expect(await provider.readFromCache(), isNull);
    });

    test('ComicSourceManager.removeAvailableUpdate mutates internal map', () {
      final mgr = ComicSourceManager();
      mgr.updateAvailableUpdates({'src_a': '2.0.0', 'src_b': '3.0.0'});
      expect(mgr.availableUpdates['src_a'], '2.0.0');
      mgr.removeAvailableUpdate('src_a');
      expect(mgr.availableUpdates.containsKey('src_a'), isFalse);
      expect(mgr.availableUpdates['src_b'], '3.0.0');
      mgr.removeAvailableUpdate('src_b');
    });

    test('Channel wakes waiting consumer when blocked producer pushes and allows repeated close', () async {
      final channel = Channel<int>(1);
      await channel.push(1);
      expect(channel.currentSize, 1);

      // Producer 2 blocks because channel is full.
      var p2Done = false;
      final p2 = channel.push(2).then((_) => p2Done = true);
      // Producer 3 also blocks.
      var p3Done = false;
      final p3 = channel.push(3).then((_) => p3Done = true);

      await Future<void>.delayed(Duration.zero);
      expect(p2Done, isFalse);
      expect(p3Done, isFalse);
      expect(channel.currentSize, 1);

      // Pop 1 -> wakes producer 2, while producer 3 must stay bounded to size=1.
      expect(await channel.pop(), 1);
      await p2;
      expect(p2Done, isTrue);
      expect(channel.currentSize, 1);

      // Pop remaining items.
      expect(await channel.pop(), 2);
      await p3;
      expect(p3Done, isTrue);
      expect(await channel.pop(), 3);

      // Consumer blocks on empty channel, then close() wakes it cleanly.
      final waitingPop = channel.pop();
      channel.close();
      // Calling close() again must not throw StateError.
      expect(() => channel.close(), returnsNormally);
      expect(await waitingPop, isNull);
    });
  });
}
