import 'package:flutter/services.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/utils/opencc.dart';

/// Sort options for local favorites folders.
enum FavoritesSortType {
  defaultOrder('default', 'Default'),
  timeAddedDesc('timeAddedDesc', 'Time Added (Newest)'),
  timeAddedAsc('timeAddedAsc', 'Time Added (Oldest)'),
  titleAsc('titleAsc', 'Title (A-Z)'),
  authorAsc('authorAsc', 'Author (A-Z)'),
  recentlyRead('recentlyRead', 'Recently Read');

  const FavoritesSortType(this.value, this.labelKey);

  final String value;
  final String labelKey;

  static FavoritesSortType fromString(String? raw) {
    if (raw == null || raw.isEmpty) {
      return FavoritesSortType.defaultOrder;
    }
    for (final v in FavoritesSortType.values) {
      if (v.value == raw || v.name == raw) {
        return v;
      }
    }
    return FavoritesSortType.defaultOrder;
  }
}

/// Multi-facet reading status filter for local favorites.
///
/// Preserves legacy `"UnCompleted"` persistence value alongside `"All"`,
/// `"Unread"`, `"Reading"`, and `"Completed"`.
enum ReadingStatusFilter {
  all('All', 'All'),
  uncompleted('UnCompleted', 'UnCompleted'),
  unread('Unread', 'Unread'),
  reading('Reading', 'Reading'),
  completed('Completed', 'Completed');

  const ReadingStatusFilter(this.value, this.labelKey);

  final String value;
  final String labelKey;

  static ReadingStatusFilter fromString(String? raw) {
    if (raw == null || raw.isEmpty) {
      return ReadingStatusFilter.all;
    }
    final lower = raw.toLowerCase();
    for (final v in ReadingStatusFilter.values) {
      if (v.value == raw ||
          v.value.toLowerCase() == lower ||
          v.name.toLowerCase() == lower) {
        return v;
      }
    }
    return ReadingStatusFilter.all;
  }
}

/// Pure predicate matching a comic's `(page, maxPage)` reading progress against
/// [ReadingStatusFilter].
bool matchesReadingStatus(
  ReadingStatusFilter filter,
  (int, int?)? progress,
) {
  switch (filter) {
    case ReadingStatusFilter.all:
      return true;
    case ReadingStatusFilter.unread:
      return progress == null || progress.$1 <= 0;
    case ReadingStatusFilter.reading:
      return progress != null &&
          progress.$1 > 0 &&
          (progress.$2 == null || progress.$2! <= 0 || progress.$1 < progress.$2!);
    case ReadingStatusFilter.completed:
      return progress != null &&
          progress.$2 != null &&
          progress.$2! > 0 &&
          progress.$1 >= progress.$2!;
    case ReadingStatusFilter.uncompleted:
      return progress == null ||
          progress.$2 == null ||
          progress.$2! <= 0 ||
          progress.$1 < progress.$2!;
  }
}

/// Collects distinct source keys present in [items], placing `'local'` first
/// when present and sorting the rest alphabetically.
List<String> collectFavoriteSources(Iterable<FavoriteItem> items) {
  final set = <String>{};
  for (final item in items) {
    set.add(item.sourceKey);
  }
  final list = set.toList()
    ..sort((a, b) {
      if (a == 'local') return -1;
      if (b == 'local') return 1;
      return a.compareTo(b);
    });
  return list;
}

/// Filters and sorts a list of [FavoriteItem]s using precomputed progress and
/// last-read timestamp maps (zero SQLite calls inside comparator).
List<FavoriteItem> applyFavoritesFilterAndSort({
  required List<FavoriteItem> items,
  ReadingStatusFilter statusFilter = ReadingStatusFilter.all,
  String? sourceFilter,
  FavoritesSortType sortType = FavoritesSortType.defaultOrder,
  Map<(String, int), (int, int?)> progressMap = const {},
  Map<(String, int), int> lastReadMsMap = const {},
}) {
  final normalizedSource =
      (sourceFilter != null && sourceFilter.isNotEmpty) ? sourceFilter : null;

  final result = <FavoriteItem>[];
  for (final item in items) {
    if (normalizedSource != null && item.sourceKey != normalizedSource) {
      continue;
    }
    if (statusFilter != ReadingStatusFilter.all) {
      final progress = progressMap[(item.id, item.type.value)];
      if (!matchesReadingStatus(statusFilter, progress)) {
        continue;
      }
    }
    result.add(item);
  }

  switch (sortType) {
    case FavoritesSortType.defaultOrder:
      break;
    case FavoritesSortType.timeAddedDesc:
      result.sort((a, b) {
        final cmp = b.time.compareTo(a.time);
        return cmp != 0 ? cmp : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    case FavoritesSortType.timeAddedAsc:
      result.sort((a, b) {
        final cmp = a.time.compareTo(b.time);
        return cmp != 0 ? cmp : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    case FavoritesSortType.titleAsc:
      result.sort((a, b) {
        final cmp = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return cmp != 0 ? cmp : a.id.compareTo(b.id);
      });
    case FavoritesSortType.authorAsc:
      result.sort((a, b) {
        final authorA = a.author.trim().toLowerCase();
        final authorB = b.author.trim().toLowerCase();
        if (authorA.isEmpty && authorB.isNotEmpty) return 1;
        if (authorB.isEmpty && authorA.isNotEmpty) return -1;
        final cmp = authorA.compareTo(authorB);
        if (cmp != 0) return cmp;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    case FavoritesSortType.recentlyRead:
      result.sort((a, b) {
        final timeA = lastReadMsMap[(a.id, a.type.value)] ?? -1;
        final timeB = lastReadMsMap[(b.id, b.type.value)] ?? -1;
        final cmp = timeB.compareTo(timeA);
        if (cmp != 0) return cmp;
        return b.time.compareTo(a.time);
      });
  }

  return result;
}

/// Time range filter for History page.
enum HistoryTimeRange {
  all('all', 'All'),
  today('today', 'Today'),
  last7Days('last7Days', 'Last 7 Days'),
  last30Days('last30Days', 'Last 30 Days');

  const HistoryTimeRange(this.value, this.labelKey);

  final String value;
  final String labelKey;

  static HistoryTimeRange fromString(String? raw) {
    if (raw == null || raw.isEmpty) {
      return HistoryTimeRange.all;
    }
    for (final v in HistoryTimeRange.values) {
      if (v.value == raw || v.name == raw) {
        return v;
      }
    }
    return HistoryTimeRange.all;
  }
}

/// Collects distinct source keys present in [items], placing `'local'` first.
List<String> collectHistorySources(Iterable<History> items) {
  final set = <String>{};
  for (final item in items) {
    set.add(item.sourceKey);
  }
  final list = set.toList()
    ..sort((a, b) {
      if (a == 'local') return -1;
      if (b == 'local') return 1;
      return a.compareTo(b);
    });
  return list;
}

List<String> _expandTokenVariants(String token) {
  final variants = <String>[token];
  try {
    final trad = OpenCC.simplifiedToTraditional(token).toLowerCase();
    if (trad != token && !variants.contains(trad)) {
      variants.add(trad);
    }
    final simp = OpenCC.traditionalToSimplified(token).toLowerCase();
    if (simp != token && !variants.contains(simp)) {
      variants.add(simp);
    }
  } catch (_) {
    // OpenCC lookup tables may be uninitialized in isolated unit tests.
  }
  return variants;
}

/// Filters [History] records by multi-token keyword query (with OpenCC S<->T
/// Chinese variant matching), source, and time range.
List<History> filterHistoryItems({
  required List<History> items,
  String query = '',
  String? sourceFilter,
  HistoryTimeRange timeRange = HistoryTimeRange.all,
  DateTime? now,
  String? Function(String sourceKey)? sourceNameResolver,
}) {
  final normalizedSource =
      (sourceFilter != null && sourceFilter.isNotEmpty) ? sourceFilter : null;
  final tokenGroups = query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .map(_expandTokenVariants)
      .toList(growable: false);

  DateTime? cutoff;
  if (timeRange != HistoryTimeRange.all) {
    final ref = now ?? DateTime.now();
    switch (timeRange) {
      case HistoryTimeRange.all:
        cutoff = null;
      case HistoryTimeRange.today:
        cutoff = DateTime(ref.year, ref.month, ref.day);
      case HistoryTimeRange.last7Days:
        cutoff = ref.subtract(const Duration(days: 7));
      case HistoryTimeRange.last30Days:
        cutoff = ref.subtract(const Duration(days: 30));
    }
  }

  return items.where((item) {
    if (normalizedSource != null && item.sourceKey != normalizedSource) {
      return false;
    }
    if (cutoff != null && item.time.isBefore(cutoff)) {
      return false;
    }
    if (tokenGroups.isNotEmpty) {
      final titleLower = item.title.toLowerCase();
      final subtitleLower = item.subtitle.toLowerCase();
      final sourceKeyLower = item.sourceKey.toLowerCase();
      final sourceNameLower =
          sourceNameResolver?.call(item.sourceKey)?.toLowerCase() ?? '';
      for (final variants in tokenGroups) {
        final matched = variants.any((token) =>
            titleLower.contains(token) ||
            subtitleLower.contains(token) ||
            sourceKeyLower.contains(token) ||
            sourceNameLower.contains(token));
        if (!matched) return false;
      }
    }
    return true;
  }).toList();
}

/// Computes normalized reading progress ratio in `[0.0, 1.0]`, or `null` when
/// [maxPage] is unknown or non-positive.
double? computeReadingProgressRatio(int page, int? maxPage) {
  if (maxPage == null || maxPage <= 0) {
    return null;
  }
  final clampedPage = page.clamp(0, maxPage);
  return (clampedPage / maxPage).clamp(0.0, 1.0);
}

/// Formats a compact, human-readable progress string for a [History] item.
String formatReadingProgressLabel(History item) {
  final parts = <String>[];
  if (item.group != null && item.group! >= 1) {
    parts.add('G${item.group}');
  }
  if (item.ep >= 1) {
    parts.add('E${item.ep}');
  }
  if (item.page >= 1) {
    if (item.maxPage != null && item.maxPage! > 0) {
      final pct =
          ((computeReadingProgressRatio(item.page, item.maxPage) ?? 0) * 100)
              .round();
      parts.add('P${item.page}/${item.maxPage} ($pct%)');
    } else {
      parts.add('P${item.page}');
    }
  }
  return parts.join(' · ');
}

/// Parses a user-entered page string and clamps it into `[1, maxPage]`.
/// Returns `null` if input is empty, non-numeric, or [maxPage] < 1.
int? parseAndClampPageNumber(String raw, int maxPage) {
  if (maxPage < 1) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final parsed = int.tryParse(trimmed);
  if (parsed == null) return null;
  return parsed.clamp(1, maxPage);
}

/// Checks whether a chapter has been read according to [History.readEpisode].
///
/// For flat chapters, [readEpisodes] stores `"<oneBasedChapter>"`.
/// For grouped chapters, [readEpisodes] stores `"<oneBasedGroup>-<oneBasedChapterInGroup>"`.
bool isChapterRead({
  required Set<String> readEpisodes,
  required int oneBasedChapter,
  int? oneBasedGroup,
  int? oneBasedChapterInGroup,
}) {
  if (readEpisodes.isEmpty) return false;
  if (oneBasedGroup != null && oneBasedChapterInGroup != null) {
    return readEpisodes.contains('$oneBasedGroup-$oneBasedChapterInGroup') ||
        readEpisodes.contains('$oneBasedChapter');
  }
  return readEpisodes.contains('$oneBasedChapter');
}

/// Filters 0-based chapter indices by case-insensitive [query] (matching title
/// or 1-based chapter number) and returns them in ascending or descending order.
List<int> filterChapterIndices({
  required List<String> titles,
  String query = '',
  bool descending = false,
}) {
  final normalized = query.trim().toLowerCase();
  final indices = <int>[];
  for (var i = 0; i < titles.length; i++) {
    if (normalized.isEmpty ||
        titles[i].toLowerCase().contains(normalized) ||
        '${i + 1}'.contains(normalized)) {
      indices.add(i);
    }
  }
  if (descending) {
    return indices.reversed.toList();
  }
  return indices;
}

/// Supported desktop global shortcuts on [MainPage].
enum DesktopMainShortcutAction {
  openSearch,
  openSettings,
  tab0,
  tab1,
  tab2,
  tab3,
}

/// Resolves platform-appropriate desktop shortcuts (`⌘` on macOS, `Ctrl` on
/// Windows/Linux) for [MainPage]. Returns `null` when modifiers or key do not match.
DesktopMainShortcutAction? resolveDesktopMainShortcut({
  required LogicalKeyboardKey key,
  required bool isMacOS,
  required bool isMetaPressed,
  required bool isControlPressed,
  required bool isAltPressed,
  required bool isShiftPressed,
}) {
  if (isAltPressed || isShiftPressed) return null;
  final primaryPressed = isMacOS
      ? (isMetaPressed && !isControlPressed)
      : (isControlPressed && !isMetaPressed);
  if (!primaryPressed) return null;

  if (key == LogicalKeyboardKey.keyK) {
    return DesktopMainShortcutAction.openSearch;
  }
  if (key == LogicalKeyboardKey.comma) {
    return DesktopMainShortcutAction.openSettings;
  }
  if (key == LogicalKeyboardKey.digit1) {
    return DesktopMainShortcutAction.tab0;
  }
  if (key == LogicalKeyboardKey.digit2) {
    return DesktopMainShortcutAction.tab1;
  }
  if (key == LogicalKeyboardKey.digit3) {
    return DesktopMainShortcutAction.tab2;
  }
  if (key == LogicalKeyboardKey.digit4) {
    return DesktopMainShortcutAction.tab3;
  }
  return null;
}
