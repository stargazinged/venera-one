import 'dart:convert';
import 'dart:io' as dart_io;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/image_provider/base_image_provider.dart';
import 'package:venera/network/cookie_jar.dart';
import 'package:venera/network/images.dart';
import 'package:venera/utils/image.dart' as img_util;
import 'package:venera/utils/sqlite.dart';
import 'package:venera/utils/tags_translation.dart';

void _testImageWorkerEntry(img_util.ImageWorkerInitMessage init) {
  final mainPort = init.mainPort;
  final workerPort = ReceivePort();
  final workerTag = Isolate.current.hashCode & 0xFF;
  var invocations = 0;

  mainPort.send(img_util.ImageWorkerReadyMessage(workerPort.sendPort));

  workerPort.listen((message) {
    if (message is img_util.ImageWorkerShutdownMessage) {
      workerPort.close();
      return;
    }
    if (message is img_util.ImageWorkerTaskMessage) {
      invocations++;
      try {
        if (message.script == 'THROW') {
          throw StateError('simulated script failure');
        }
        final image = img_util.Image.fromTransferableRgba(
          message.rgba,
          message.width,
          message.height,
        );
        final firstPixel = image.getPixel(0, 0).value;
        final payload = Uint8List.fromList([
          workerTag,
          invocations & 0xFF,
          image.width & 0xFF,
          image.height & 0xFF,
          firstPixel & 0xFF,
          (firstPixel >> 8) & 0xFF,
        ]);
        mainPort.send(
          img_util.ImageWorkerTaskResultMessage(
            message.taskId,
            png: img_util.packTransferableBytes(payload),
          ),
        );
      } catch (e) {
        mainPort.send(
          img_util.ImageWorkerTaskResultMessage(
            message.taskId,
            error: e.toString(),
          ),
        );
      }
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late dart_io.Directory tempRoot;
  late dart_io.Directory dataDir;
  late dart_io.Directory cacheDir;

  setUpAll(() async {
    tempRoot = await dart_io.Directory.systemTemp.createTemp('venera_perf_');
    dataDir = dart_io.Directory('${tempRoot.path}/data')
      ..createSync(recursive: true);
    cacheDir = dart_io.Directory('${tempRoot.path}/cache')
      ..createSync(recursive: true);
    App.dataPath = dataDir.path;
    App.cachePath = cacheDir.path;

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

  void expectWalPragmas(Database db) {
    expect(
      (db.select('PRAGMA journal_mode;').first[0] as String).toLowerCase(),
      'wal',
    );
    // 1 == NORMAL
    expect(db.select('PRAGMA synchronous;').first[0], 1);
    // 2 == MEMORY
    expect(db.select('PRAGMA temp_store;').first[0], 2);
    expect(db.select('PRAGMA cache_size;').first[0], -16000);
    expect(db.select('PRAGMA busy_timeout;').first[0], 5000);
  }

  group('1. SQLite WAL pragmas, batch transactions & CacheManager TTL skip', () {
    test('configureSqliteDatabase applies WAL pragmas and handles :memory:', () {
      final memDb = sqlite3.openInMemory();
      try {
        expect(() => configureSqliteDatabase(memDb), returnsNormally);
        expect(memDb.select('PRAGMA synchronous;').first[0], 1);
        expect(memDb.select('PRAGMA temp_store;').first[0], 2);
        expect(memDb.select('PRAGMA cache_size;').first[0], -16000);
        expect(memDb.select('PRAGMA busy_timeout;').first[0], 5000);
      } finally {
        memDb.dispose();
      }

      expectWalPragmas(CacheManager().database);
      expectWalPragmas(LocalFavoritesManager().database);
      expectWalPragmas(HistoryManager().database);

      final cookieJar = CookieJarSql('${dataDir.path}/test_cookie.db');
      try {
        expectWalPragmas(cookieJar.database);
      } finally {
        cookieJar.dispose();
      }
    });

    test('runInSqliteTransaction commits on success and rolls back on error', () {
      final db = sqlite3.openInMemory();
      try {
        db.execute('CREATE TABLE items (id INTEGER PRIMARY KEY);');
        runInSqliteTransaction(db, () {
          db.execute('INSERT INTO items VALUES (1);');
          db.execute('INSERT INTO items VALUES (2);');
        });
        expect(db.select('SELECT COUNT(*) FROM items;').first[0], 2);

        expect(
          () => runInSqliteTransaction(db, () {
            db.execute('INSERT INTO items VALUES (3);');
            throw StateError('boom');
          }),
          throwsStateError,
        );
        // Row 3 must have been rolled back.
        expect(db.select('SELECT COUNT(*) FROM items;').first[0], 2);
      } finally {
        db.dispose();
      }
    });

    test('CacheManager.findCache skips UPDATE when TTL >= 6 days and refreshes when < 6 days', () async {
      final cm = CacheManager();
      final payload = Uint8List.fromList([1, 2, 3, 4]);

      // Fresh entry (default 7 days TTL >= 6 days): expires must NOT change on hit.
      const freshKey = 'ttl_fresh_key';
      await cm.writeCache(freshKey, payload);
      final beforeFresh = cm.database
          .select('SELECT expires FROM cache WHERE key = ?', [freshKey])
          .first[0] as int;

      await Future<void>.delayed(const Duration(milliseconds: 25));
      final freshFile = await cm.findCache(freshKey);
      expect(freshFile, isNotNull);
      final afterFresh = cm.database
          .select('SELECT expires FROM cache WHERE key = ?', [freshKey])
          .first[0] as int;
      expect(afterFresh, beforeFresh);

      // Near-expiry entry (TTL = 2 days < 6 days): expires MUST be refreshed to ~7 days.
      const nearExpiryKey = 'ttl_near_expiry_key';
      const twoDaysMs = 2 * 24 * 60 * 60 * 1000;
      await cm.writeCache(nearExpiryKey, payload, twoDaysMs);
      final beforeNear = cm.database
          .select('SELECT expires FROM cache WHERE key = ?', [nearExpiryKey])
          .first[0] as int;

      final nearFile = await cm.findCache(nearExpiryKey);
      expect(nearFile, isNotNull);
      final afterNear = cm.database
          .select('SELECT expires FROM cache WHERE key = ?', [nearExpiryKey])
          .first[0] as int;
      expect(afterNear, greaterThan(beforeNear + 4 * 24 * 60 * 60 * 1000));
    });

    test('CookieJarSql queries subdomains in one IN query and batch-saves/prunes expired', () {
      final jar = CookieJarSql('${dataDir.path}/cookie_batch_test.db');
      try {
        final uri = Uri.parse('https://sub.example.com/manga/1');
        final future = DateTime.now().add(const Duration(hours: 2));
        final past = DateTime.now().subtract(const Duration(hours: 2));

        jar.saveFromResponse(uri, [
          dart_io.Cookie('c_root', 'v1')
            ..domain = '.example.com'
            ..path = '/'
            ..expires = future,
          dart_io.Cookie('c_sub', 'v2')
            ..domain = 'sub.example.com'
            ..path = '/manga'
            ..expires = future,
          dart_io.Cookie('c_expired', 'old')
            ..domain = '.sub.example.com'
            ..path = '/'
            ..expires = past,
          dart_io.Cookie('c_other', 'nope')
            ..domain = 'other.org'
            ..path = '/'
            ..expires = future,
        ]);

        final loaded = jar.loadForRequest(uri);
        final names = loaded.map((c) => c.name).toSet();
        expect(names, {'c_root', 'c_sub'});

        // Expired cookie should have been deleted from DB.
        final remaining = jar.database
            .select("SELECT name FROM cookies WHERE name = 'c_expired';");
        expect(remaining, isEmpty);

        // Empty list should be a fast no-op.
        expect(() => jar.saveFromResponse(uri, const []), returnsNormally);
      } finally {
        jar.dispose();
      }
    });

    test('LocalFavoritesManager caches folderNames cleanly and batch-imports fromJson', () {
      final mgr = LocalFavoritesManager();
      final fA = mgr.createFolder('perf_folder_a');
      final fB = mgr.createFolder('perf_folder_b');
      expect(mgr.folderNames, containsAll([fA, fB]));

      // Mutating returned list must not corrupt internal cache.
      final copy = mgr.folderNames;
      copy.clear();
      expect(mgr.folderNames, containsAll([fA, fB]));

      // Reorder updates cache.
      mgr.updateOrder([fB, fA]);
      final ordered = mgr.folderNames;
      expect(ordered.indexOf(fB), lessThan(ordered.indexOf(fA)));

      // Rename updates cache.
      mgr.rename(fA, 'perf_folder_a_renamed');
      expect(mgr.folderNames, isNot(contains(fA)));
      expect(mgr.folderNames, contains('perf_folder_a_renamed'));

      // Delete updates cache.
      mgr.deleteFolder('perf_folder_a_renamed');
      expect(mgr.folderNames, isNot(contains('perf_folder_a_renamed')));

      // fromJson batch import in one transaction.
      final payload = jsonEncode({
        'name': 'perf_import_folder',
        'comics': [
          for (var i = 0; i < 20; i++)
            {
              'id': 'imp_$i',
              'name': 'Comic $i',
              'author': 'Author $i',
              'coverPath': 'https://example.com/$i.jpg',
              'type': 1001,
              'tags': ['tag$i'],
            },
        ],
      });
      mgr.fromJson(payload);
      expect(mgr.existsFolder('perf_import_folder'), isTrue);
      expect(mgr.folderComics('perf_import_folder'), 20);
    });
  });

  group('2. BaseImageProvider webtoon strip width clamping', () {
    test('clamps tall webtoon strips wider than maxTallImageWidth while preserving ratio', () {
      final tallWide = BaseImageProvider.computeTargetSize(2400, 12000);
      expect(tallWide.width, BaseImageProvider.maxTallImageWidth);
      expect(tallWide.height, 7200);

      // Tall strip narrower than maxTallImageWidth is not upscaled.
      final tallNarrow = BaseImageProvider.computeTargetSize(800, 8000);
      expect(tallNarrow.width, 800);
      expect(tallNarrow.height, 8000);

      // Standard oversized page scales by maxImagePixel.
      final bigStandard = BaseImageProvider.computeTargetSize(3000, 4000);
      expect(bigStandard.width! * bigStandard.height!,
          lessThanOrEqualTo(BaseImageProvider.maxImagePixel + 5000));
      expect(bigStandard.width!, lessThan(3000));

      // Standard small page stays unchanged.
      final smallStandard = BaseImageProvider.computeTargetSize(1000, 1400);
      expect(smallStandard.width, 1000);
      expect(smallStandard.height, 1400);
    });
  });

  group('3. HistoryManager O(1) progress cache & read-through consistency', () {
    test('findProgress and find stay consistent across add, read-through, remove, clear', () async {
      final hm = HistoryManager();
      hm.clearHistory();

      History makeHistory(String id, int type, int page, int? maxPage) {
        return History.fromMap({
          'type': type,
          'time': DateTime.now().millisecondsSinceEpoch,
          'title': 'Title $id',
          'subtitle': '',
          'cover': '',
          'ep': 1,
          'page': page,
          'id': id,
          'readEpisode': ['1'],
          'max_page': maxPage,
        });
      }

      hm.addHistory(makeHistory('h1', 101, 5, 20));
      await hm.addHistoryAsync(makeHistory('h2', 102, 12, 12));

      expect(hm.findProgress('h1', const ComicType(101)), (5, 20));
      expect(hm.findProgress('h2', const ComicType(102)), (12, 12));
      expect(hm.findProgress('missing', const ComicType(101)), isNull);

      // Evict full History cache; find() should read from DB and repopulate cachedHistories.
      hm.cachedHistories.clear();
      expect(hm.cachedHistories.containsKey(('h1', 101)), isFalse);
      final found = hm.find('h1', const ComicType(101));
      expect(found?.page, 5);
      expect(hm.cachedHistories.containsKey(('h1', 101)), isTrue);

      // Updating progress updates both findProgress and cachedHistories.
      hm.addHistory(makeHistory('h1', 101, 20, 20));
      expect(hm.findProgress('h1', const ComicType(101)), (20, 20));

      // Remove removes from both progress cache and full cache.
      hm.remove('h1', const ComicType(101));
      expect(hm.findProgress('h1', const ComicType(101)), isNull);
      expect(hm.find('h1', const ComicType(101)), isNull);

      // Batch delete keeps cache consistent.
      hm.batchDeleteHistories([const ComicID(ComicType(102), 'h2')]);
      expect(hm.findProgress('h2', const ComicType(102)), isNull);
      expect(hm.find('h2', const ComicType(102)), isNull);
    });
  });

  group('4. ImageFavoriteManager O(1) key cache consistency', () {
    test('has() tracks add, update, deleteImageFavorite, and cold reload from SQLite', () {
      final mgr = ImageFavoriteManager();
      final fav1 = ImageFavorite(1, 'k1', true, 'eid_1', 'comic_fav', 1, 'src_x', 'Ep 1');
      final fav2 = ImageFavorite(7, 'k7', null, 'eid_1', 'comic_fav', 1, 'src_x', 'Ep 1');
      final comic = ImageFavoritesComic(
        'comic_fav',
        [ImageFavoritesEp('eid_1', 1, [fav1, fav2], 'Ep 1', 20)],
        'Fav Comic',
        'src_x',
        ['tag'],
        ['标签'],
        DateTime.now(),
        'Author',
        {},
        '',
        20,
      );

      expect(mgr.has('comic_fav', 'src_x', 'eid_1', 7, 1), isFalse);
      mgr.addOrUpdateOrDelete(comic);

      expect(mgr.has('comic_fav', 'src_x', 'eid_1', 1, 1), isTrue);
      expect(mgr.has('comic_fav', 'src_x', 'eid_1', 7, 1), isTrue);
      expect(mgr.has('comic_fav', 'src_x', 'eid_1', 8, 1), isFalse);

      // Clear in-memory cache and verify lazy reload from SQLite matches.
      mgr.clearCache();
      expect(mgr.has('comic_fav', 'src_x', 'eid_1', 7, 1), isTrue);
      expect(mgr.has('comic_fav', 'src_x', 'eid_1', 9, 1), isFalse);

      // Delete single page keeps cover but removes page 7.
      mgr.deleteImageFavorite([fav2]);
      expect(mgr.has('comic_fav', 'src_x', 'eid_1', 7, 1), isFalse);
      expect(mgr.has('comic_fav', 'src_x', 'eid_1', 1, 1), isTrue);

      // Delete remaining page removes comic completely.
      mgr.deleteImageFavorite([fav1]);
      expect(mgr.has('comic_fav', 'src_x', 'eid_1', 1, 1), isFalse);
      expect(mgr.find('comic_fav', 'src_x'), isNull);
    });
  });

  group('5. ImageDownloader BytesBuilder/shared AppDio & Image row-wise setRange', () {
    test('ImageDownloader reuses shared AppDio and collects stream chunks via BytesBuilder', () async {
      expect(
        identical(
          ImageDownloader.sharedDioForTesting,
          ImageDownloader.sharedDioForTesting,
        ),
        isTrue,
      );

      final progress = <int>[];
      final bytes = await ImageDownloader.collectStreamBytes(
        Stream.fromIterable([
          Uint8List.fromList([1, 2, 3]),
          Uint8List.fromList([4, 5]),
          Uint8List.fromList([6, 7, 8, 9]),
        ]),
        onProgress: progress.add,
      );
      expect(bytes, Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9]));
      expect(progress, [3, 5, 9]);

      final empty = await ImageDownloader.collectStreamBytes(const Stream.empty());
      expect(empty, isEmpty);
    });

    test('Image copyRange, fillImageAt, and fillImageRangeAt copy pixels identically', () {
      // Build a 6x5 image where pixel (x, y) has unique value (y * 100 + x).
      const w = 6;
      const h = 5;
      final srcPixels = Uint32List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          srcPixels[y * w + x] = y * 100 + x;
        }
      }
      final src = img_util.Image(srcPixels, w, h);

      // 1. Sub-rectangle copyRange (row-wise setRange path).
      final sub = src.copyRange(2, 1, 3, 3);
      expect(sub.width, 3);
      expect(sub.height, 3);
      for (var y = 0; y < 3; y++) {
        for (var x = 0; x < 3; x++) {
          expect(sub.getPixel(x, y).value, (y + 1) * 100 + (x + 2));
        }
      }

      // 2. Full-width strip copyRange (contiguous setRange fast path).
      final strip = src.copyRange(0, 2, w, 2);
      for (var y = 0; y < 2; y++) {
        for (var x = 0; x < w; x++) {
          expect(strip.getPixel(x, y).value, (y + 2) * 100 + x);
        }
      }

      // 3. fillImageAt (both sub-rect and full-width paths).
      final dst1 = img_util.Image.empty(w, h);
      dst1.fillImageAt(1, 2, sub);
      for (var y = 0; y < 3; y++) {
        for (var x = 0; x < 3; x++) {
          expect(dst1.getPixel(x + 1, y + 2).value, (y + 1) * 100 + (x + 2));
        }
      }
      expect(dst1.getPixel(0, 0).value, 0);

      final dstFull = img_util.Image.empty(w, h);
      dstFull.fillImageAt(0, 1, strip);
      for (var y = 0; y < 2; y++) {
        for (var x = 0; x < w; x++) {
          expect(dstFull.getPixel(x, y + 1).value, (y + 2) * 100 + x);
        }
      }

      // 4. fillImageRangeAt (sub-rect and full-width strip descrambling).
      final dstRange = img_util.Image.empty(w, h);
      dstRange.fillImageRangeAt(1, 1, src, 2, 2, 4, 2);
      for (var y = 0; y < 2; y++) {
        for (var x = 0; x < 4; x++) {
          expect(dstRange.getPixel(x + 1, y + 1).value, (y + 2) * 100 + (x + 2));
        }
      }

      final dstStrip = img_util.Image.empty(w, h);
      dstStrip.fillImageRangeAt(0, 0, src, 0, 3, w, 2);
      for (var y = 0; y < 2; y++) {
        for (var x = 0; x < w; x++) {
          expect(dstStrip.getPixel(x, y).value, (y + 3) * 100 + x);
        }
      }

      // Out-of-bounds checks remain intact.
      expect(() => src.copyRange(4, 0, 3, 1), throwsArgumentError);
      expect(() => dst1.fillImageAt(4, 0, sub), throwsArgumentError);
      expect(() => dstRange.fillImageRangeAt(0, 0, src, 4, 0, 3, 1), throwsArgumentError);
    });
  });

  group('6. Background TagsTranslation offload & parsing parity', () {
    test('returns graceful untranslated fallback before load and loads via background isolate', () async {
      TagsTranslation.resetForTesting();
      expect(TagsTranslation.isLoaded, isFalse);

      // Graceful untranslated fallbacks during background load window.
      expect('language:chinese'.translateTagsToCN, 'language:chinese');
      expect(TagsTranslation.translateTag('language:chinese'), 'chinese');
      expect(TagsTranslation.translationTagWithNamespace('manga', 'reclass'), 'manga');
      expect(TagsTranslation.maleTags, isEmpty);

      // Coalesce concurrent readData() calls and populate dictionary.
      appdata.settings['language'] = 'zh-CN';
      await Future.wait([
        TagsTranslation.readData(),
        TagsTranslation.readData(),
      ]);

      expect(TagsTranslation.isLoaded, isTrue);
      expect(TagsTranslation.translateTag('language:chinese'), '汉语');
      expect(TagsTranslation.translationTagWithNamespace('manga', 'reclass'), '漫画');
      expect('language:chinese'.translateTagsToCN, '汉语');
    });

    test('parseTagsJsonInBackground matches parseTagsJsonSync exactly for assets/tags*.json', () async {
      for (final assetPath in ['assets/tags.json', 'assets/tags_tw.json']) {
        final raw = await rootBundle.load(assetPath);
        final bytes = raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);

        final syncMap = TagsTranslation.parseTagsJsonSync(bytes);
        final bgMap = await TagsTranslation.parseTagsJsonInBackground(bytes);

        expect(bgMap.length, syncMap.length);
        expect(bgMap.keys.toSet(), syncMap.keys.toSet());
        for (final ns in syncMap.keys) {
          expect(bgMap[ns], equals(syncMap[ns]), reason: 'Mismatch in $assetPath namespace $ns');
        }
      }

      // Non-map or malformed entries are safely ignored.
      final malformed = Uint8List.fromList(utf8.encode('{"ok":{"a":"b","bad":123},"skip":"not_map"}'));
      final parsed = await TagsTranslation.parseTagsJsonInBackground(malformed);
      expect(parsed, {'ok': {'a': 'b'}});
    });
  });

  group('7. Image zero-copy transfer helpers, LRU cache & persistent worker pool', () {
    test('TransferableTypedData helpers preserve Image pixels across isolates losslessly', () async {
      const w = 4;
      const h = 3;
      final pixels = Uint32List.fromList(
        List<int>.generate(w * h, (i) => 0xFF000000 | (i * 0x010203)),
      );
      final original = img_util.Image(pixels, w, h);

      final transferable = original.toTransferableRgba();
      final roundTrippedBytes = await Isolate.run(() {
        final restored = img_util.Image.fromTransferableRgba(transferable, w, h);
        // Copy a 2x2 sub-region inside worker and return raw bytes via transferable.
        final sub = restored.copyRange(1, 1, 2, 2);
        return img_util.packTransferableBytes(
          Uint32List.fromList([
            sub.getPixel(0, 0).value,
            sub.getPixel(1, 0).value,
            sub.getPixel(0, 1).value,
            sub.getPixel(1, 1).value,
          ]),
        );
      });

      final unpacked = img_util.unpackTransferableBytes(roundTrippedBytes);
      final unpackedPixels = unpacked.buffer.asUint32List(
        unpacked.offsetInBytes,
        unpacked.lengthInBytes ~/ 4,
      );
      expect(unpackedPixels, [
        original.getPixel(1, 1).value,
        original.getPixel(2, 1).value,
        original.getPixel(1, 2).value,
        original.getPixel(2, 2).value,
      ]);

      // Byte-length mismatch throws ArgumentError.
      expect(
        () => img_util.Image.fromTransferableRgba(
          img_util.packTransferableBytes(Uint8List(8)),
          w,
          h,
        ),
        throwsArgumentError,
      );
    });

    test('LruCache evicts least-recently-used entries and wrapModifyImageScript isolates scope', () {
      final evicted = <String>[];
      final cache = img_util.LruCache<String, String>(
        maxEntries: 2,
        onEvict: evicted.add,
      );

      cache.put('s1', 'fn1');
      cache.put('s2', 'fn2');
      // Touch s1 so s2 becomes LRU.
      expect(cache.get('s1'), 'fn1');
      cache.put('s3', 'fn3');
      expect(evicted, ['fn2']);
      expect(cache.length, 2);

      cache.clear();
      expect(evicted, ['fn2', 'fn1', 'fn3']);
      expect(cache.length, 0);

      final wrapped = img_util.wrapModifyImageScript(
        'const n = 10; function modifyImage(img) { return img; } // trailing comment',
      );
      expect(wrapped, contains('(() => {'));
      expect(wrapped, contains('// trailing comment\n;'));
      expect(wrapped, contains("typeof __fn !== 'function'"));
    });

    test('ImageModifyWorkerPool reuses workers, recovers from errors, and shuts down on idle', () async {
      final pool = img_util.ImageModifyWorkerPool(
        maxWorkers: 2,
        idleTimeout: const Duration(milliseconds: 120),
        workerEntryPoint: _testImageWorkerEntry,
      );
      addTearDown(pool.dispose);

      img_util.Image makeTinyImage(int seed) {
        return img_util.Image(Uint32List.fromList([seed, seed + 1, seed + 2, seed + 3]), 2, 2);
      }

      // 1. Run 6 concurrent tasks across at most 2 persistent workers.
      final results = await Future.wait([
        for (var i = 0; i < 6; i++)
          pool.runWithDecoder(
            initJs: '// init',
            script: 'script_${i % 2}',
            decodeImage: () async => makeTinyImage(0x0500 + i),
          ),
      ]);

      expect(results.length, 6);
      expect(pool.activeWorkerCount, inInclusiveRange(1, 2));
      final maxInvocationSeen = results.map((r) => r[1]).reduce((a, b) => a > b ? a : b);
      // 6 tasks across <= 2 workers proves at least one worker handled >= 3 tasks.
      expect(maxInvocationSeen, greaterThanOrEqualTo(3));
      for (var i = 0; i < 6; i++) {
        expect(results[i][2], 2);
        expect(results[i][3], 2);
        expect(results[i][4], i);
        expect(results[i][5], 5);
      }

      // 2. Worker script error fails caller cleanly and recycles worker without breaking future tasks.
      await expectLater(
        pool.runWithDecoder(
          initJs: '// init',
          script: 'THROW',
          decodeImage: () async => makeTinyImage(0x0101),
        ),
        throwsException,
      );

      final afterError = await pool.runWithDecoder(
        initJs: '// init',
        script: 'ok',
        decodeImage: () async => makeTinyImage(0x0709),
      );
      expect(afterError[4], 9);
      expect(afterError[5], 7);

      // 3. Decode error releases worker slot cleanly.
      await expectLater(
        pool.runWithDecoder(
          initJs: '// init',
          script: 'ok',
          decodeImage: () async => throw StateError('bad image'),
        ),
        throwsStateError,
      );

      // 4. Idle timeout automatically shuts down all idle workers, then next task respawns cleanly.
      await Future<void>.delayed(const Duration(milliseconds: 260));
      expect(pool.activeWorkerCount, 0);

      final afterIdle = await pool.runWithDecoder(
        initJs: '// init',
        script: 'respawn',
        decodeImage: () async => makeTinyImage(0x0304),
      );
      expect(afterIdle[4], 4);
      expect(afterIdle[5], 3);
      expect(pool.activeWorkerCount, 1);
    });
  });
}
