import 'package:flutter/material.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/pages/reader/reader.dart';
import 'package:venera/utils/library_filter.dart';
import 'package:venera/utils/translations.dart';

void resumeHistoryComic(BuildContext context, History item) {
  if (item.type == ComicType.local) {
    final localComic = LocalManager().find(item.id, ComicType.local);
    if (localComic == null) {
      if (context.mounted) {
        context.showMessage(message: "Local comic not found".tl);
      }
      return;
    }
    localComic.read();
    return;
  }
  final hasSource = ComicSource.find(item.sourceKey) != null;
  final hasLocalCopy = LocalManager().isDownloaded(item.id, item.type);
  if (!hasSource && !hasLocalCopy) {
    if (context.mounted) {
      context.showMessage(message: "Comic source not found".tl);
    }
    return;
  }
  App.rootContext.to(
    () => ReaderWithLoading(
      id: item.id,
      sourceKey: item.sourceKey,
      initialEp: item.ep > 0 ? item.ep : null,
      initialPage: item.page > 0 ? item.page : null,
    ),
  );
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  bool _dirty = false;
  bool _tickerEnabled = true;

  bool _searchMode = false;
  String _searchQuery = '';
  String? _sourceFilter;
  HistoryTimeRange _timeRange = HistoryTimeRange.all;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  @override
  void initState() {
    HistoryManager().addListener(onUpdate);
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    if (_dirty && _tickerEnabled) {
      _dirty = false;
      _refreshFromHistory();
    }
  }

  @override
  void dispose() {
    HistoryManager().removeListener(onUpdate);
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _refreshFromHistory() {
    comics = HistoryManager().getAll();
    if (_sourceFilter != null &&
        !comics.any((c) => c.sourceKey == _sourceFilter)) {
      _sourceFilter = null;
    }
    if (multiSelectMode) {
      selectedComics.removeWhere((comic, _) => !comics.contains(comic));
      if (selectedComics.isEmpty) {
        multiSelectMode = false;
      }
    }
  }

  void onUpdate() {
    if (!mounted) return;
    if (!_tickerEnabled) {
      _dirty = true;
      return;
    }
    setState(() {
      _dirty = false;
      _refreshFromHistory();
    });
  }

  var comics = HistoryManager().getAll();
  var controller = FlyoutController();

  bool multiSelectMode = false;
  Map<History, bool> selectedComics = {};

  List<History> get _filteredComics => filterHistoryItems(
        items: comics,
        query: _searchQuery,
        sourceFilter: _sourceFilter,
        timeRange: _timeRange,
        sourceNameResolver: _sourceDisplayName,
      );

  bool get _hasActiveFilters =>
      _searchQuery.trim().isNotEmpty ||
      (_sourceFilter != null && _sourceFilter!.isNotEmpty) ||
      _timeRange != HistoryTimeRange.all;

  String _sourceDisplayName(String sourceKey) {
    if (sourceKey == 'local') return 'Local'.tl;
    return ComicSource.find(sourceKey)?.name ?? sourceKey;
  }

  void _resumeReading(History comic) {
    resumeHistoryComic(context, comic);
  }

  void _resetFilters() {
    setState(() {
      _searchQuery = '';
      _searchController.clear();
      _sourceFilter = null;
      _timeRange = HistoryTimeRange.all;
    });
  }

  void selectAll() {
    final visible = _filteredComics;
    setState(() {
      selectedComics = visible.asMap().map((k, v) => MapEntry(v, true));
    });
  }

  void deSelect() {
    setState(() {
      selectedComics.clear();
    });
  }

  void invertSelection() {
    final visible = _filteredComics;
    setState(() {
      visible.asMap().forEach((k, v) {
        selectedComics[v] = !selectedComics.putIfAbsent(v, () => false);
      });
      selectedComics.removeWhere((k, v) => !v);
    });
  }

  void _removeHistory(History comic) {
    HistoryManager().remove(comic.id, comic.type);
  }

  void _refreshHistory(History comic) async {
    var result = await HistoryManager().refreshHistoryInfo(comic);
    if (result) {
      if (mounted) {
        App.rootContext.showMessage(message: "Refresh Success".tl);
      }
    } else {
      if (mounted) {
        App.rootContext.showMessage(message: "Refresh Failed".tl);
      }
    }
  }

  void _refreshAllHistories() async {
    bool isCanceled = false;
    void onCancel() {
      isCanceled = true;
    }

    var loadingController = showLoadingDialog(
      App.rootContext,
      withProgress: true,
      cancelButtonText: "Cancel".tl,
      onCancel: onCancel,
      message: "Refreshing Histories".tl,
    );

    int success = 0;
    int failed = 0;
    int skipped = 0;

    await for (var progress
        in HistoryManager().refreshAllHistoriesStream()) {
      if (isCanceled) {
        return;
      }
      if (progress.total > 0) {
        loadingController.setProgress(progress.current / progress.total);
      }
      success = progress.success;
      failed = progress.failed;
      skipped = progress.skipped;
    }

    loadingController.close();

    if (mounted) {
      App.rootContext.showMessage(
        message:
            "Refresh Completed: Success @success, Failed @failed, Skipped @skipped"
                .tlParams({
          'success': success,
          'failed': failed,
          'skipped': skipped,
        }),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    List<Widget> selectActions = [
      IconButton(
          icon: const Icon(Icons.select_all),
          tooltip: "Select All".tl,
          onPressed: selectAll
      ),
      IconButton(
          icon: const Icon(Icons.deselect),
          tooltip: "Deselect".tl,
          onPressed: deSelect
      ),
      IconButton(
          icon: const Icon(Icons.flip),
          tooltip: "Invert Selection".tl,
          onPressed: invertSelection
      ),
      IconButton(
        icon: const Icon(Icons.delete),
        tooltip: "Delete".tl,
        onPressed: selectedComics.isEmpty
            ? null
            : () {
                final comicsToDelete = List<History>.from(selectedComics.keys);
                setState(() {
                  multiSelectMode = false;
                  selectedComics.clear();
                });

                for (final comic in comicsToDelete) {
                  _removeHistory(comic);
                }
              },
      ),
    ];

    List<Widget> normalActions = [
      IconButton(
        icon: const Icon(Icons.search),
        tooltip: 'Search'.tl,
        onPressed: () {
          setState(() {
            _searchMode = true;
          });
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _searchFocusNode.requestFocus();
            }
          });
        },
      ),
      IconButton(
        icon: const Icon(Icons.refresh),
        tooltip: 'Refresh All Histories'.tl,
        onPressed: _refreshAllHistories,
      ),
      IconButton(
        icon: const Icon(Icons.checklist),
        tooltip: multiSelectMode ? "Exit Multi-Select".tl : "Multi-Select".tl,
        onPressed: () {
          setState(() {
            multiSelectMode = !multiSelectMode;
          });
        },
      ),
      Tooltip(
        message: 'Clear History'.tl,
        child: Flyout(
          controller: controller,
          flyoutBuilder: (context) {
            return FlyoutContent(
              title: 'Clear History'.tl,
              content: Text('Are you sure you want to clear your history?'.tl),
              actions: [
                Button.outlined(
                  onPressed: () {
                    HistoryManager().clearUnfavoritedHistory();
                    context.pop();
                  },
                  child: Text('Clear Unfavorited'.tl),
                ),
                const SizedBox(width: 4),
                Button.filled(
                  color: context.colorScheme.error,
                  onPressed: () {
                    HistoryManager().clearHistory();
                    context.pop();
                  },
                  child: Text('Clear'.tl),
                ),
              ],
            );
          },
          child: IconButton(
            icon: const Icon(Icons.clear_all),
            onPressed: () {
              controller.show();
            },
          ),
        ),
      ),
    ];

    final filteredComics = _filteredComics;
    final availableSources = collectHistorySources(comics);

    return PopScope(
      canPop: !multiSelectMode && !_searchMode,
      onPopInvokedWithResult: (didPop, result) {
        if (multiSelectMode) {
          setState(() {
            multiSelectMode = false;
            selectedComics.clear();
          });
        } else if (_searchMode) {
          setState(() {
            _searchMode = false;
            _searchQuery = '';
            _searchController.clear();
          });
        }
      },
      child: Scaffold(
        body: SmoothCustomScrollView(
          slivers: [
            SliverAppbar(
              leading: Tooltip(
                message: (multiSelectMode || _searchMode) ? "Cancel".tl : "Back".tl,
                child: IconButton(
                  onPressed: () {
                    if (multiSelectMode) {
                      setState(() {
                        multiSelectMode = false;
                        selectedComics.clear();
                      });
                    } else if (_searchMode) {
                      setState(() {
                        _searchMode = false;
                        _searchQuery = '';
                        _searchController.clear();
                      });
                    } else {
                      context.pop();
                    }
                  },
                  icon: (multiSelectMode || _searchMode)
                      ? const Icon(Icons.close)
                      : const Icon(Icons.arrow_back),
                ),
              ),
              title: multiSelectMode
                  ? Text(selectedComics.length.toString())
                  : _searchMode
                      ? TextField(
                          controller: _searchController,
                          focusNode: _searchFocusNode,
                          autofocus: true,
                          decoration: InputDecoration(
                            hintText: 'Search History'.tl,
                            border: InputBorder.none,
                            suffixIcon: _searchQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear, size: 18),
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() {
                                        _searchQuery = '';
                                      });
                                    },
                                  )
                                : null,
                          ),
                          onChanged: (v) {
                            setState(() {
                              _searchQuery = v;
                            });
                          },
                        )
                      : Text('History'.tl),
              actions: multiSelectMode
                  ? selectActions
                  : _searchMode
                      ? const []
                      : normalActions,
            ),
            if (!multiSelectMode && !_searchMode && filteredComics.isNotEmpty)
              SliverToBoxAdapter(
                child: _buildContinueReadingBanner(context, filteredComics.first),
              ),
            if (comics.isNotEmpty && !multiSelectMode)
              SliverToBoxAdapter(
                child: _buildFilterBar(
                  context,
                  availableSources: availableSources,
                  filteredCount: filteredComics.length,
                  totalCount: comics.length,
                ),
              ),
            if (filteredComics.isEmpty && _hasActiveFilters)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 24),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.history_toggle_off_rounded,
                          size: 40,
                          color: context.colorScheme.outline,
                        ),
                        const SizedBox(height: 12),
                        Text('No matching history'.tl),
                        const SizedBox(height: 12),
                        Button.outlined(
                          onPressed: _resetFilters,
                          child: Text('Reset Filters'.tl),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              SliverGridComics(
                comics: filteredComics,
                selections: selectedComics,
                onLongPressed: null,
                onTap: multiSelectMode
                    ? (c, heroID) {
                        setState(() {
                          if (selectedComics.containsKey(c as History)) {
                            selectedComics.remove(c);
                          } else {
                            selectedComics[c] = true;
                          }
                          if (selectedComics.isEmpty) {
                            multiSelectMode = false;
                          }
                        });
                      }
                    : null,
                badgeBuilder: (c) {
                  final h = c as History;
                  final sourceName = _sourceDisplayName(h.sourceKey);
                  final ratio = computeReadingProgressRatio(h.page, h.maxPage);
                  if (ratio != null) {
                    final pct = (ratio * 100).round();
                    return '$sourceName · $pct%';
                  }
                  return sourceName;
                },
                menuBuilder: (c) {
                  final h = c as History;
                  return [
                    MenuEntry(
                      icon: Icons.play_arrow_rounded,
                      text: 'Resume Reading'.tl,
                      onClick: () => _resumeReading(h),
                    ),
                    MenuEntry(
                      icon: Icons.refresh,
                      text: 'Refresh Info'.tl,
                      onClick: () {
                        _refreshHistory(h);
                      },
                    ),
                    MenuEntry(
                      icon: Icons.remove,
                      text: 'Remove'.tl,
                      color: context.colorScheme.error,
                      onClick: () {
                        _removeHistory(h);
                      },
                    ),
                  ];
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildContinueReadingBanner(BuildContext context, History latest) {
    final progressLabel = formatReadingProgressLabel(latest);
    final ratio = computeReadingProgressRatio(latest.page, latest.maxPage);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Material(
        color: context.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _resumeReading(latest),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.auto_stories_rounded,
                      size: 18,
                      color: context.colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            latest.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          if (progressLabel.isNotEmpty)
                            Text(
                              '${_sourceDisplayName(latest.sourceKey)} · $progressLabel',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: context.colorScheme.outline),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: () => _resumeReading(latest),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: Text('Resume'.tl),
                    ),
                  ],
                ),
                if (ratio != null) ...[
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: ratio,
                      minHeight: 4,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFilterBar(
    BuildContext context, {
    required List<String> availableSources,
    required int filteredCount,
    required int totalCount,
  }) {
    final effectiveSource =
        (_sourceFilter != null && availableSources.contains(_sourceFilter))
            ? _sourceFilter
            : null;
    final sourceKeys = <String?>[null, ...availableSources];
    final sourceLabels = sourceKeys
        .map((k) => k == null ? 'All Sources'.tl : _sourceDisplayName(k))
        .toList();
    final currentSourceLabel = effectiveSource == null
        ? 'All Sources'.tl
        : _sourceDisplayName(effectiveSource);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final range in HistoryTimeRange.values)
            ChoiceChip(
              label: Text(range.labelKey.tl),
              selected: _timeRange == range,
              onSelected: (selected) {
                if (selected) {
                  setState(() {
                    _timeRange = range;
                  });
                }
              },
            ),
          if (availableSources.length > 1)
            Select(
              current: currentSourceLabel,
              values: sourceLabels,
              minWidth: 96,
              onTap: (index) {
                setState(() {
                  _sourceFilter = sourceKeys[index];
                });
              },
            ),
          if (_hasActiveFilters)
            Text(
              '$filteredCount / $totalCount',
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: context.colorScheme.outline),
            ),
        ],
      ),
    );
  }

  String getDescription(History h) {
    var res = "";
    if (h.ep >= 1) {
      res += "Chapter @ep".tlParams({
        "ep": h.ep,
      });
    }
    if (h.page >= 1) {
      if (h.ep >= 1) {
        res += " - ";
      }
      res += "Page @page".tlParams({
        "page": h.page,
      });
    }
    return res;
  }
}
