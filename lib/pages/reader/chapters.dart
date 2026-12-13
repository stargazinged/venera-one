part of 'reader.dart';

class ChapterSearchDrawerPanel extends StatefulWidget {
  const ChapterSearchDrawerPanel({
    super.key,
    required this.titles,
    required this.ids,
    required this.currentIndex,
    required this.readEpisodes,
    required this.downloadedIds,
    required this.onSelectChapter,
  });

  final List<String> titles;
  final List<String> ids;
  final int currentIndex;
  final Set<String> readEpisodes;
  final Set<String> downloadedIds;
  final ValueChanged<int> onSelectChapter;

  @override
  State<ChapterSearchDrawerPanel> createState() =>
      _ChapterSearchDrawerPanelState();
}

class _ChapterSearchDrawerPanelState extends State<ChapterSearchDrawerPanel> {
  bool desc = false;

  late final ScrollController _scrollController;
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    final epIndex = widget.currentIndex;
    _scrollController = ScrollController(
      initialScrollOffset: (epIndex * 48.0).clamp(0, double.infinity),
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _jumpToCurrent() {
    final total = widget.titles.length;
    if (total <= 0) return;
    final current = widget.currentIndex.clamp(0, total - 1);
    if (_query.isNotEmpty || _searchController.text.isNotEmpty) {
      _searchController.clear();
      setState(() {
        _query = '';
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final rowIndex = desc ? (total - 1 - current) : current;
      final targetOffset = (rowIndex * 48.0).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final titles = widget.titles;
    final ids = widget.ids;
    final readEpisodes = widget.readEpisodes;
    final current = widget.currentIndex;
    final filteredIndices = filterChapterIndices(
      titles: titles,
      query: _query,
      descending: desc,
    );

    return Scaffold(
      body: Column(
        children: [
          Appbar(
            title: Text(
              _query.trim().isEmpty
                  ? "Chapters".tl
                  : "${"Chapters".tl} (${filteredIndices.length}/${titles.length})",
            ),
            actions: [
              Tooltip(
                message: "Jump to Current".tl,
                child: IconButton(
                  icon: const Icon(Icons.my_location_rounded, size: 20),
                  onPressed: _jumpToCurrent,
                ),
              ),
              Tooltip(
                message: "Click to change the order".tl,
                child: TextButton.icon(
                  icon: Icon(
                    !desc ? Icons.arrow_upward : Icons.arrow_downward,
                    size: 18,
                  ),
                  label: Text(!desc ? "Ascending".tl : "Descending".tl),
                  onPressed: () {
                    setState(() {
                      desc = !desc;
                    });
                  },
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: "Search Chapters".tl,
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          setState(() {
                            _query = '';
                          });
                        },
                      )
                    : null,
                isDense: true,
                border: const OutlineInputBorder(),
              ),
              onChanged: (value) {
                setState(() {
                  _query = value;
                });
              },
            ),
          ),
          Expanded(
            child: filteredIndices.isEmpty
                ? Center(
                    child: Text(
                      "No matching chapters".tl,
                      style: ts.withColor(context.colorScheme.outline),
                    ),
                  )
                : SmoothCustomScrollView(
                    controller: _scrollController,
                    slivers: [
                      SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, listIndex) {
                            final index = filteredIndices[listIndex];
                            final chapter = titles[index];
                            final read = isChapterRead(
                              readEpisodes: readEpisodes,
                              oneBasedChapter: index + 1,
                            );
                            return _ChapterListTile(
                              onTap: () => widget.onSelectChapter(index + 1),
                              title: chapter,
                              isActive: current == index,
                              isRead: read,
                              isDownloaded: index < ids.length &&
                                  widget.downloadedIds.contains(ids[index]),
                            );
                          },
                          childCount: filteredIndices.length,
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _ChaptersView extends StatelessWidget {
  const _ChaptersView(this.reader);

  final _ReaderState reader;

  @override
  Widget build(BuildContext context) {
    final chapters = reader.widget.chapters!;
    final titles = chapters.titles.toList(growable: false);
    final ids = chapters.ids.toList(growable: false);
    final readEpisodes = reader.history?.readEpisode ?? const <String>{};
    final local = LocalManager().find(reader.cid, reader.type);
    final downloadedIds =
        local != null ? local.downloadedChapters.toSet() : const <String>{};

    return ChapterSearchDrawerPanel(
      titles: titles,
      ids: ids,
      currentIndex: reader.chapter - 1,
      readEpisodes: readEpisodes,
      downloadedIds: downloadedIds,
      onSelectChapter: (oneBasedChapter) {
        reader.toChapter(oneBasedChapter);
        Navigator.of(context).pop();
      },
    );
  }
}

class _GroupedChaptersView extends StatefulWidget {
  const _GroupedChaptersView(this.reader);

  final _ReaderState reader;

  @override
  State<_GroupedChaptersView> createState() => _GroupedChaptersViewState();
}

class _GroupedChaptersViewState extends State<_GroupedChaptersView>
    with SingleTickerProviderStateMixin {
  ComicChapters get chapters => widget.reader.widget.chapters!;

  late final TabController tabController;

  late final List<ScrollController> _groupScrollControllers;

  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  bool desc = false;

  var downloaded = <String>[];

  (int, int, int) _locateCurrentChapter() {
    final groupCount = chapters.groups.length;
    if (groupCount == 0) return (0, 0, 0);
    final total = chapters.length;
    if (total <= 0) return (0, 0, 0);
    var remaining = (widget.reader.chapter - 1).clamp(0, total - 1);
    for (var i = 0; i < groupCount; i++) {
      final len = chapters.getGroupByIndex(i).length;
      if (remaining < len || i == groupCount - 1) {
        return (i, remaining.clamp(0, len > 0 ? len - 1 : 0), len);
      }
      remaining -= len;
    }
    return (0, 0, 0);
  }

  @override
  void initState() {
    super.initState();
    final (initialGroupIdx, epIndexAtGroup, _) = _locateCurrentChapter();
    final groupCount = chapters.groups.length;
    tabController = TabController(
      length: groupCount,
      vsync: this,
      initialIndex: initialGroupIdx.clamp(0, groupCount > 0 ? groupCount - 1 : 0),
    );
    _groupScrollControllers = List<ScrollController>.generate(
      groupCount,
      (i) => ScrollController(
        initialScrollOffset: i == initialGroupIdx
            ? (epIndexAtGroup * 48.0).clamp(0, double.infinity)
            : 0.0,
      ),
      growable: false,
    );
    var local = LocalManager().find(widget.reader.cid, widget.reader.type);
    if (local != null) {
      downloaded = local.downloadedChapters;
    }
  }

  @override
  void dispose() {
    tabController.dispose();
    for (final c in _groupScrollControllers) {
      c.dispose();
    }
    _searchController.dispose();
    super.dispose();
  }

  void _jumpToCurrent() {
    final (groupIdx, epInGroup, groupLen) = _locateCurrentChapter();
    if (groupLen <= 0 || groupIdx >= _groupScrollControllers.length) return;
    if (_query.isNotEmpty || _searchController.text.isNotEmpty) {
      _searchController.clear();
      setState(() {
        _query = '';
      });
    }
    if (tabController.index != groupIdx) {
      tabController.animateTo(groupIdx);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final controller = _groupScrollControllers[groupIdx];
      if (!controller.hasClients) return;
      final rowIndex = desc ? (groupLen - 1 - epInGroup) : epInGroup;
      final targetOffset = (rowIndex * 48.0).clamp(
        0.0,
        controller.position.maxScrollExtent,
      );
      controller.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final groupList = chapters.groups.toList(growable: false);
    return Column(
      children: [
        Appbar(
          title: Text("Chapters".tl),
          actions: [
            Tooltip(
              message: "Jump to Current".tl,
              child: IconButton(
                icon: const Icon(Icons.my_location_rounded, size: 20),
                onPressed: _jumpToCurrent,
              ),
            ),
            Tooltip(
              message: "Click to change the order".tl,
              child: TextButton.icon(
                icon: Icon(
                  !desc ? Icons.arrow_upward : Icons.arrow_downward,
                  size: 18,
                ),
                label: Text(!desc ? "Ascending".tl : "Descending".tl),
                onPressed: () {
                  setState(() {
                    desc = !desc;
                  });
                },
              ),
            ),
          ],
        ),
        AppTabBar(
          controller: tabController,
          tabs: groupList.map((e) => Tab(text: e)).toList(),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: "Search Chapters".tl,
              prefixIcon: const Icon(Icons.search, size: 18),
              suffixIcon: _query.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () {
                        _searchController.clear();
                        setState(() {
                          _query = '';
                        });
                      },
                    )
                  : null,
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            onChanged: (value) {
              setState(() {
                _query = value;
              });
            },
          ),
        ),
        Expanded(
          child: TabViewBody(
            controller: tabController,
            children: [
              for (var gIdx = 0; gIdx < groupList.length; gIdx++)
                buildGroup(groupList[gIdx], gIdx),
            ],
          ),
        ),
      ],
    );
  }

  Widget buildGroup(String groupName, int groupIndex) {
    var group = chapters.getGroup(groupName);
    final keys = group.keys.toList(growable: false);
    final titles = group.values.toList(growable: false);
    final readEpisodes = widget.reader.history?.readEpisode ?? const <String>{};
    final filteredIndices = filterChapterIndices(
      titles: titles,
      query: _query,
      descending: desc,
    );
    var groupBaseOffset = 0;
    for (var g in chapters.groups) {
      if (g == groupName) {
        break;
      }
      groupBaseOffset += chapters.getGroup(g).length;
    }

    if (filteredIndices.isEmpty) {
      return Center(
        child: Text(
          "No matching chapters".tl,
          style: ts.withColor(context.colorScheme.outline),
        ),
      );
    }

    return SmoothCustomScrollView(
      controller: _groupScrollControllers[groupIndex],
      slivers: [
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, listIndex) {
              final index = filteredIndices[listIndex];
              final name = titles[index];
              final globalOneBased = groupBaseOffset + index + 1;
              final read = isChapterRead(
                readEpisodes: readEpisodes,
                oneBasedChapter: globalOneBased,
                oneBasedGroup: groupIndex + 1,
                oneBasedChapterInGroup: index + 1,
              );
              return _ChapterListTile(
                onTap: () {
                  widget.reader.toChapter(globalOneBased);
                  context.pop();
                },
                title: name,
                isActive: widget.reader.chapter == globalOneBased,
                isRead: read,
                isDownloaded: downloaded.contains(keys[index]),
              );
            },
            childCount: filteredIndices.length,
          ),
        ),
      ],
    );
  }
}

class _ChapterListTile extends StatelessWidget {
  const _ChapterListTile({
    required this.title,
    required this.isActive,
    required this.isDownloaded,
    required this.onTap,
    this.isRead = false,
  });

  final String title;

  final bool isActive;

  final bool isRead;

  final bool isDownloaded;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textStyle = isActive
        ? ts.withColor(context.colorScheme.primary).bold.s16
        : isRead
            ? ts.withColor(context.colorScheme.outline).s16
            : ts.s16;

    return InkWell(
      onTap: onTap,
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              color:
                  isActive ? context.colorScheme.primary : Colors.transparent,
              width: 4,
            ),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textStyle,
              ),
            ),
            if (isRead && !isActive) ...[
              const SizedBox(width: 8),
              Icon(
                Icons.check_circle_outline,
                size: 16,
                color: context.colorScheme.outline,
              ),
            ],
            if (isDownloaded) ...[
              const SizedBox(width: 8),
              Icon(
                Icons.download_done_rounded,
                size: 18,
                color: context.colorScheme.secondary,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class JumpToPageDialog extends StatefulWidget {
  const JumpToPageDialog({
    super.key,
    required this.currentPage,
    required this.maxPage,
  });

  final int currentPage;
  final int maxPage;

  @override
  State<JumpToPageDialog> createState() => _JumpToPageDialogState();
}

class _JumpToPageDialogState extends State<JumpToPageDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.currentPage.toString())
      ..selection = TextSelection(
        baseOffset: 0,
        extentOffset: widget.currentPage.toString().length,
      );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final target = parseAndClampPageNumber(_controller.text, widget.maxPage);
    if (target == null) {
      setState(() {
        _errorText = "Please enter a valid page number".tl;
      });
      return;
    }
    Navigator.of(context).pop(target);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text("Jump to Page".tl),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(
          labelText: "Page (1 - @max)".tlParams({"max": widget.maxPage}),
          errorText: _errorText,
          border: const OutlineInputBorder(),
        ),
        onChanged: (_) {
          if (_errorText != null) {
            setState(() {
              _errorText = null;
            });
          }
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text("Cancel".tl),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text("Jump".tl),
        ),
      ],
    );
  }
}
