import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/pages/history_page.dart';
import 'package:venera/pages/reader/reader.dart';
import 'package:venera/utils/library_filter.dart';
import 'package:venera/utils/opencc.dart';
import 'package:venera/utils/translations.dart';

FavoriteItem _makeFav({
  required String id,
  required String name,
  String author = '',
  ComicType type = ComicType.local,
  DateTime? favoriteTime,
}) {
  return FavoriteItem(
    id: id,
    name: name,
    coverPath: '',
    author: author,
    type: type,
    tags: const [],
    favoriteTime: favoriteTime ?? DateTime(2026, 1, 1),
  );
}

History _makeHistory({
  required String id,
  required String title,
  String subtitle = '',
  ComicType type = ComicType.local,
  int ep = 1,
  int page = 1,
  int? maxPage,
  int? group,
  DateTime? time,
  List<String> readEpisode = const [],
}) {
  final h = History.fromMap({
    'id': id,
    'title': title,
    'subtitle': subtitle,
    'cover': '',
    'type': type.value,
    'ep': ep,
    'page': page,
    'max_page': maxPage,
    'time': (time ?? DateTime(2026, 12, 10, 12, 0)).millisecondsSinceEpoch,
    'readEpisode': readEpisode,
  });
  h.group = group;
  return h;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late Directory dataDir;
  late Directory cacheDir;

  setUpAll(() async {
    tempRoot = await Directory.systemTemp.createTemp('venera_stage2_test_');
    dataDir = Directory('${tempRoot.path}/data')..createSync(recursive: true);
    cacheDir = Directory('${tempRoot.path}/cache')..createSync(recursive: true);
    App.dataPath = dataDir.path;
    App.cachePath = cacheDir.path;

    const pathProviderChannel =
        MethodChannel('plugins.flutter.io/path_provider');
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
        return const StandardMessageCodec()
            .encodeMessage(<Object?>[dataDir.path]);
      },
    );

    await AppTranslation.init();
    await OpenCC.init();
    await appdata.init();
    await LocalFavoritesManager().init();
    await HistoryManager().init();
  });

  tearDownAll(() async {
    try {
      LocalFavoritesManager().close();
    } catch (_) {}
    try {
      HistoryManager().close();
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 50));
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  group('V1: ComicType.local resolution & Favorites sort/filter', () {
    test('ComicType.fromKey handles local, Unknown:<int>, and source keys', () {
      expect(ComicType.fromKey('local'), ComicType.local);
      expect(ComicType.fromKey('local').value, 0);
      expect(ComicType.fromKey('local'), isNot(ComicType('local'.hashCode)));

      expect(ComicType.fromKey('Unknown:424242'), const ComicType(424242));
      expect(ComicType.fromKey('Unknown:-99'), const ComicType(-99));
      expect(ComicType.fromKey('picacg'), ComicType('picacg'.hashCode));
    });

    test('HistoryManager O(1) snapshots track ComicType.local accurately', () {
      final hm = HistoryManager();
      hm.clearHistory();
      final t1 = DateTime(2026, 12, 12, 10, 0);
      final localItem = _makeHistory(
        id: 'local_001',
        title: 'Local Volume 1',
        type: ComicType.local,
        ep: 2,
        page: 12,
        maxPage: 24,
        time: t1,
      );
      hm.addHistory(localItem);

      expect(hm.findProgress('local_001', ComicType.local), (12, 24));
      expect(
        hm.findProgress('local_001', ComicType('local'.hashCode)),
        isNull,
      );
      expect(
        hm.progressSnapshot[('local_001', ComicType.local.value)],
        (12, 24),
      );
      expect(
        hm.lastReadMsSnapshot[('local_001', ComicType.local.value)],
        t1.millisecondsSinceEpoch,
      );

      hm.remove('local_001', ComicType.local);
      expect(hm.findProgress('local_001', ComicType.local), isNull);
      expect(
        hm.lastReadMsSnapshot.containsKey(('local_001', ComicType.local.value)),
        isFalse,
      );
    });

    test('ReadingStatusFilter preserves legacy UnCompleted & matches all states',
        () {
      expect(
        ReadingStatusFilter.fromString('UnCompleted'),
        ReadingStatusFilter.uncompleted,
      );
      expect(ReadingStatusFilter.uncompleted.value, 'UnCompleted');
      expect(ReadingStatusFilter.fromString('unread'), ReadingStatusFilter.unread);
      expect(ReadingStatusFilter.fromString('unknown'), ReadingStatusFilter.all);

      // Unread: null or page <= 0
      expect(matchesReadingStatus(ReadingStatusFilter.unread, null), isTrue);
      expect(matchesReadingStatus(ReadingStatusFilter.unread, (0, 20)), isTrue);
      expect(matchesReadingStatus(ReadingStatusFilter.unread, (1, 20)), isFalse);

      // Reading: page > 0 and not yet at maxPage (or maxPage unknown)
      expect(matchesReadingStatus(ReadingStatusFilter.reading, null), isFalse);
      expect(matchesReadingStatus(ReadingStatusFilter.reading, (0, 20)), isFalse);
      expect(matchesReadingStatus(ReadingStatusFilter.reading, (5, 20)), isTrue);
      expect(matchesReadingStatus(ReadingStatusFilter.reading, (5, null)), isTrue);
      expect(matchesReadingStatus(ReadingStatusFilter.reading, (20, 20)), isFalse);

      // Completed: maxPage > 0 and page >= maxPage
      expect(matchesReadingStatus(ReadingStatusFilter.completed, null), isFalse);
      expect(matchesReadingStatus(ReadingStatusFilter.completed, (19, 20)), isFalse);
      expect(matchesReadingStatus(ReadingStatusFilter.completed, (20, 20)), isTrue);
      expect(matchesReadingStatus(ReadingStatusFilter.completed, (21, 20)), isTrue);
      expect(matchesReadingStatus(ReadingStatusFilter.completed, (5, null)), isFalse);

      // UnCompleted: null, unknown maxPage, or page < maxPage
      expect(matchesReadingStatus(ReadingStatusFilter.uncompleted, null), isTrue);
      expect(matchesReadingStatus(ReadingStatusFilter.uncompleted, (5, 20)), isTrue);
      expect(
        matchesReadingStatus(ReadingStatusFilter.uncompleted, (20, 20)),
        isFalse,
      );
    });

    test('applyFavoritesFilterAndSort supports all sort modes and multi-facet filters',
        () {
      final remoteType = ComicType('demo_source'.hashCode);
      final a = _makeFav(
        id: '1',
        name: 'Zeta',
        author: 'Bob',
        type: ComicType.local,
        favoriteTime: DateTime(2026, 1, 10),
      );
      final b = _makeFav(
        id: '2',
        name: 'Alpha',
        author: '',
        type: remoteType,
        favoriteTime: DateTime(2026, 1, 30),
      );
      final c = _makeFav(
        id: '3',
        name: 'Mid',
        author: 'Alice',
        type: ComicType.local,
        favoriteTime: DateTime(2026, 1, 20),
      );
      final items = [a, b, c];

      final progressMap = <(String, int), (int, int?)>{
        ('1', ComicType.local.value): (20, 20), // completed
        ('3', ComicType.local.value): (5, 20), // reading
      };
      final lastReadMsMap = <(String, int), int>{
        ('1', ComicType.local.value): 1000,
        ('3', ComicType.local.value): 5000,
      };

      // Status filters
      expect(
        applyFavoritesFilterAndSort(
          items: items,
          statusFilter: ReadingStatusFilter.completed,
          progressMap: progressMap,
        ).map((e) => e.id),
        ['1'],
      );
      expect(
        applyFavoritesFilterAndSort(
          items: items,
          statusFilter: ReadingStatusFilter.reading,
          progressMap: progressMap,
        ).map((e) => e.id),
        ['3'],
      );
      expect(
        applyFavoritesFilterAndSort(
          items: items,
          statusFilter: ReadingStatusFilter.unread,
          progressMap: progressMap,
        ).map((e) => e.id),
        ['2'],
      );

      // Source filter
      expect(
        applyFavoritesFilterAndSort(
          items: items,
          sourceFilter: 'local',
        ).map((e) => e.id),
        ['1', '3'],
      );

      // All sort modes (without mutating input list)
      expect(
        applyFavoritesFilterAndSort(
          items: items,
          sortType: FavoritesSortType.timeAddedDesc,
        ).map((e) => e.id),
        ['2', '3', '1'],
      );
      expect(
        applyFavoritesFilterAndSort(
          items: items,
          sortType: FavoritesSortType.timeAddedAsc,
        ).map((e) => e.id),
        ['1', '3', '2'],
      );
      expect(
        applyFavoritesFilterAndSort(
          items: items,
          sortType: FavoritesSortType.titleAsc,
        ).map((e) => e.id),
        ['2', '3', '1'],
      );
      expect(
        applyFavoritesFilterAndSort(
          items: items,
          sortType: FavoritesSortType.authorAsc,
        ).map((e) => e.id),
        ['3', '1', '2'], // empty author placed last
      );
      expect(
        applyFavoritesFilterAndSort(
          items: items,
          sortType: FavoritesSortType.recentlyRead,
          lastReadMsMap: lastReadMsMap,
        ).map((e) => e.id),
        ['3', '1', '2'],
      );
      expect(items.map((e) => e.id), ['1', '2', '3']);
    });
  });

  group('V2: History search, time/source filter & progress formatting', () {
    test('filterHistoryItems filters by multi-token query, source, and time range',
        () {
      final now = DateTime(2026, 12, 13, 15, 0);
      final hToday = _makeHistory(
        id: '1',
        title: 'Hyouka Anthology',
        subtitle: 'KyoAni',
        type: ComicType.local,
        ep: 2,
        page: 10,
        maxPage: 20,
        time: DateTime(2026, 12, 13, 9, 0),
      );
      final hWeek = _makeHistory(
        id: '2',
        title: 'Silent Voice',
        subtitle: 'Oima',
        type: ComicType('src_a'.hashCode),
        ep: 1,
        page: 5,
        maxPage: 50,
        time: DateTime(2026, 12, 10, 10, 0),
      );
      final hOld = _makeHistory(
        id: '3',
        title: 'Classic Archive',
        subtitle: 'Old',
        type: ComicType.local,
        ep: 4,
        page: 40,
        maxPage: 40,
        time: DateTime(2026, 10, 1, 10, 0),
      );
      final list = [hToday, hWeek, hOld];

      expect(
        filterHistoryItems(
          items: list,
          query: 'hyouka kyoani',
          now: now,
        ).map((e) => e.id),
        ['1'],
      );
      expect(
        filterHistoryItems(
          items: list,
          timeRange: HistoryTimeRange.today,
          now: now,
        ).map((e) => e.id),
        ['1'],
      );
      expect(
        filterHistoryItems(
          items: list,
          timeRange: HistoryTimeRange.last7Days,
          now: now,
        ).map((e) => e.id),
        ['1', '2'],
      );
      expect(
        filterHistoryItems(
          items: list,
          sourceFilter: 'local',
          now: now,
        ).map((e) => e.id),
        ['1', '3'],
      );
      expect(collectHistorySources(list).first, 'local');
    });

    test('filterHistoryItems matches Simplified <-> Traditional via OpenCC', () {
      final hTrad = _makeHistory(
        id: 't1',
        title: '進擊的漫畫世界',
        subtitle: '繁體作者',
        type: ComicType.local,
      );
      final hSimp = _makeHistory(
        id: 's1',
        title: '进击的漫画世界',
        subtitle: '简体作者',
        type: ComicType.local,
      );
      final list = [hTrad, hSimp];

      // Simplified query matches both traditional and simplified titles
      expect(
        filterHistoryItems(items: list, query: '漫画').map((e) => e.id).toSet(),
        {'t1', 's1'},
      );
      // Traditional query matches both simplified and traditional titles
      expect(
        filterHistoryItems(items: list, query: '漫畫').map((e) => e.id).toSet(),
        {'t1', 's1'},
      );
    });

    testWidgets(
        'HistoryPage search filters, resets, and exits search before popping',
        (tester) async {
      final hm = HistoryManager();
      hm.clearHistory();
      hm.addHistory(_makeHistory(
        id: 'hist_1',
        title: 'Hyouka Anthology',
        subtitle: 'KyoAni',
        type: ComicType.local,
        ep: 2,
        page: 10,
        maxPage: 20,
        time: DateTime.now().subtract(const Duration(minutes: 5)),
      ));
      hm.addHistory(_makeHistory(
        id: 'hist_2',
        title: 'Silent Voice',
        subtitle: 'Oima',
        type: ComicType.local,
        ep: 1,
        page: 5,
        maxPage: 40,
        time: DateTime.now().subtract(const Duration(hours: 2)),
      ));

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () {
                  Navigator.of(ctx).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const HistoryPage(),
                    ),
                  );
                },
                child: const Text('OpenHistory'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OpenHistory'));
      await tester.pumpAndSettle();

      expect(find.byType(HistoryPage), findsOneWidget);
      expect(find.textContaining('Hyouka Anthology'), findsWidgets);
      expect(find.textContaining('Silent Voice'), findsWidgets);

      // Enter search mode and filter
      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Hyouka');
      await tester.pumpAndSettle();

      expect(find.textContaining('Hyouka Anthology'), findsWidgets);
      expect(find.textContaining('Silent Voice'), findsNothing);

      // Non-matching query shows empty state + Reset Filters button
      await tester.enterText(find.byType(TextField), 'NonexistentComic');
      await tester.pumpAndSettle();
      expect(find.text('No matching history'), findsOneWidget);

      await tester.tap(find.text('Reset Filters'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Hyouka Anthology'), findsWidgets);
      expect(find.textContaining('Silent Voice'), findsWidgets);

      // Pop while in search mode should close search mode first without popping HistoryPage
      await tester.enterText(find.byType(TextField), 'Silent');
      await tester.pumpAndSettle();
      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();

      expect(find.byType(HistoryPage), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('Hyouka Anthology'), findsWidgets);
      expect(find.textContaining('Silent Voice'), findsWidgets);

      // Second pop exits HistoryPage cleanly and disposes controllers without error
      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(find.byType(HistoryPage), findsNothing);
      // Drain BaseImageProvider retry backoff timers for empty test cover paths
      await tester.pump(const Duration(seconds: 15));
    });

    test('computeReadingProgressRatio and formatReadingProgressLabel', () {
      expect(computeReadingProgressRatio(5, null), isNull);
      expect(computeReadingProgressRatio(5, 0), isNull);
      expect(computeReadingProgressRatio(10, 20), 0.5);
      expect(computeReadingProgressRatio(25, 20), 1.0);

      final h = _makeHistory(
        id: '1',
        title: 'Demo',
        ep: 3,
        page: 12,
        maxPage: 24,
        group: 2,
      );
      expect(formatReadingProgressLabel(h), 'G2 · E3 · P12/24 (50%)');
    });
  });

  group('V3: Reader jump-to-page, chapter search & read-status helpers', () {
    test('parseAndClampPageNumber handles valid, out-of-range, and invalid input',
        () {
      expect(parseAndClampPageNumber('12', 30), 12);
      expect(parseAndClampPageNumber('  0 ', 30), 1);
      expect(parseAndClampPageNumber('-5', 30), 1);
      expect(parseAndClampPageNumber('999', 30), 30);
      expect(parseAndClampPageNumber('', 30), isNull);
      expect(parseAndClampPageNumber('abc', 30), isNull);
      expect(parseAndClampPageNumber('5', 0), isNull);
    });

    test('isChapterRead supports flat and grouped chapters', () {
      expect(
        isChapterRead(readEpisodes: {'1', '3'}, oneBasedChapter: 3),
        isTrue,
      );
      expect(
        isChapterRead(readEpisodes: {'1', '3'}, oneBasedChapter: 2),
        isFalse,
      );
      expect(
        isChapterRead(
          readEpisodes: {'2-4'},
          oneBasedChapter: 14,
          oneBasedGroup: 2,
          oneBasedChapterInGroup: 4,
        ),
        isTrue,
      );
      expect(
        isChapterRead(
          readEpisodes: {'2-4'},
          oneBasedChapter: 15,
          oneBasedGroup: 2,
          oneBasedChapterInGroup: 5,
        ),
        isFalse,
      );
    });

    test('filterChapterIndices matches titles and numbers in asc/desc order', () {
      const titles = ['Prologue', 'Chapter 1: Dawn', 'Chapter 2: Dusk', 'Extra'];
      expect(
        filterChapterIndices(titles: titles, query: 'chapter'),
        [1, 2],
      );
      expect(
        filterChapterIndices(titles: titles, query: 'chapter', descending: true),
        [2, 1],
      );
      expect(
        filterChapterIndices(titles: titles, query: '4'),
        [3], // matches 1-based chapter #4
      );
      expect(
        filterChapterIndices(titles: titles, query: 'nonexistent'),
        isEmpty,
      );
    });

    testWidgets('JumpToPageDialog validates, clamps, and returns target page',
        (tester) async {
      int? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await showDialog<int>(
                    context: context,
                    builder: (_) => const JumpToPageDialog(
                      currentPage: 5,
                      maxPage: 20,
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.byType(JumpToPageDialog), findsOneWidget);

      // Empty input shows validation error and stays open
      await tester.enterText(find.byType(TextField), '');
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(find.byType(JumpToPageDialog), findsOneWidget);

      // Out-of-range page clamps to maxPage (20) and closes cleanly
      await tester.enterText(find.byType(TextField), '99');
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(find.byType(JumpToPageDialog), findsNothing);
      expect(result, 20);
    });

    testWidgets(
        'ChapterSearchDrawerPanel filters, jumps to current, selects, and disposes cleanly',
        (tester) async {
      final titles = List<String>.generate(30, (i) => 'Chapter ${i + 1}');
      final ids = List<String>.generate(30, (i) => 'cid_${i + 1}');
      int? selectedChapter;

      await tester.pumpWidget(
        MaterialApp(
          home: ChapterSearchDrawerPanel(
            titles: titles,
            ids: ids,
            currentIndex: 15, // Chapter 16
            readEpisodes: const {'1', '2', '16'},
            downloadedIds: const {'cid_16'},
            onSelectChapter: (ep) => selectedChapter = ep,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Search filters list and updates title count
      await tester.enterText(find.byType(TextField), 'Chapter 25');
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SliverList),
          matching: find.text('Chapter 25'),
        ),
        findsOneWidget,
      );
      expect(find.text('Chapter 1'), findsNothing);
      expect(find.text('Chapters (1/30)'), findsOneWidget);

      // Jump to Current clears filter and scrolls back to Chapter 16
      await tester.tap(find.byIcon(Icons.my_location_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Chapters'), findsOneWidget);
      expect(find.text('Chapter 16'), findsOneWidget);

      // Tapping chapter invokes callback with 1-based chapter index
      await tester.tap(find.text('Chapter 16'));
      await tester.pumpAndSettle();
      expect(selectedChapter, 16);

      // Unmount verifies TextEditingController & ScrollController dispose cleanly
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpAndSettle();
    });

    test('resolveDesktopMainShortcut handles macOS Cmd and Win/Linux Ctrl cleanly',
        () {
      expect(
        resolveDesktopMainShortcut(
          key: LogicalKeyboardKey.keyK,
          isMacOS: true,
          isMetaPressed: true,
          isControlPressed: false,
          isAltPressed: false,
          isShiftPressed: false,
        ),
        DesktopMainShortcutAction.openSearch,
      );
      expect(
        resolveDesktopMainShortcut(
          key: LogicalKeyboardKey.comma,
          isMacOS: true,
          isMetaPressed: true,
          isControlPressed: false,
          isAltPressed: false,
          isShiftPressed: false,
        ),
        DesktopMainShortcutAction.openSettings,
      );
      expect(
        resolveDesktopMainShortcut(
          key: LogicalKeyboardKey.digit2,
          isMacOS: false,
          isMetaPressed: false,
          isControlPressed: true,
          isAltPressed: false,
          isShiftPressed: false,
        ),
        DesktopMainShortcutAction.tab1,
      );
      // Reject wrong platform modifier or extra Shift/Alt modifiers
      expect(
        resolveDesktopMainShortcut(
          key: LogicalKeyboardKey.keyK,
          isMacOS: true,
          isMetaPressed: false,
          isControlPressed: true,
          isAltPressed: false,
          isShiftPressed: false,
        ),
        isNull,
      );
      expect(
        resolveDesktopMainShortcut(
          key: LogicalKeyboardKey.digit1,
          isMacOS: true,
          isMetaPressed: true,
          isControlPressed: false,
          isAltPressed: false,
          isShiftPressed: true,
        ),
        isNull,
      );
    });
  });
}
