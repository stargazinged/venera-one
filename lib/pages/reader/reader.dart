library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_memory_info/flutter_memory_info.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:venera/components/components.dart';
import 'package:venera/components/custom_slider.dart';
import 'package:venera/components/rich_comment_content.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/consts.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/global_state.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/image_provider/cached_image.dart';
import 'package:venera/foundation/image_provider/reader_image.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/network/images.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/clipboard_image.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/file_type.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/library_filter.dart';
import 'package:venera/utils/tags_translation.dart';
import 'package:venera/utils/translations.dart';
import 'package:venera/utils/volume.dart';
import 'package:window_manager/window_manager.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';

part 'scaffold.dart';

part 'images.dart';

part 'gesture.dart';

part 'comic_image.dart';

part 'loading.dart';

part 'chapters.dart';

part 'chapter_comments.dart';

extension _ReaderContext on BuildContext {
  _ReaderState get reader => findAncestorStateOfType<_ReaderState>()!;

  _ReaderScaffoldState get readerScaffold =>
      findAncestorStateOfType<_ReaderScaffoldState>()!;
}

class Reader extends StatefulWidget {
  const Reader({
    super.key,
    required this.type,
    required this.cid,
    required this.name,
    required this.chapters,
    required this.history,
    this.initialPage,
    this.initialChapter,
    this.initialChapterGroup,
    required this.author,
    required this.tags,
  });

  final ComicType type;

  final String author;

  final List<String> tags;

  final String cid;

  final String name;

  final ComicChapters? chapters;

  /// Starts from 1, invalid values equal to 1
  final int? initialPage;

  /// Starts from 1, invalid values equal to 1
  final int? initialChapter;

  /// Starts from 1, invalid values equal to 1
  final int? initialChapterGroup;

  final History history;

  @override
  State<Reader> createState() => _ReaderState();
}

class _ReaderState extends State<Reader>
    with _ReaderLocation, _ReaderWindow, _VolumeListener, _ImagePerPageHandler {
  @override
  void update() {
    if (mounted) {
      setState(() {});
    }
  }

  /// The maximum page number for images only (excluding chapter comments page).
  /// This is used for display purposes and history recording.
  @override
  int get maxPage {
    if (images == null) return 1;
    return !showSingleImageOnFirstPage()
        ? (images!.length / imagesPerPage).ceil()
        : 1 + ((images!.length - 1) / imagesPerPage).ceil();
  }

  /// Total pages including chapter comments page (used for internal page control).
  @override
  int get totalPages {
    var pages = maxPage;
    if (_shouldShowChapterCommentsAtEnd) pages++;
    return pages;
  }

  /// Whether the current page is the chapter comments page.
  @override
  bool get isOnChapterCommentsPage {
    return _shouldShowChapterCommentsAtEnd && _page > maxPage;
  }

  bool get _shouldShowChapterCommentsAtEnd {
    if (mode != ReaderMode.galleryLeftToRight &&
        mode != ReaderMode.galleryRightToLeft) {
      return false;
    }
    if (widget.chapters == null) return false;
    var source = ComicSource.find(type.sourceKey);
    if (source?.chapterCommentsLoader == null) return false;
    return appdata.settings.getReaderSetting(
              cid,
              type.sourceKey,
              'showChapterComments',
            ) ==
            true &&
        appdata.settings.getReaderSetting(
              cid,
              type.sourceKey,
              'showChapterCommentsAtEnd',
            ) ==
            true;
  }

  @override
  ComicType get type => widget.type;

  @override
  String get cid => widget.cid;

  String get eid => widget.chapters?.ids.elementAtOrNull(chapter - 1) ?? '0';

  @override
  List<String>? images;

  @override
  late ReaderMode mode;

  @override
  bool get isPortrait =>
      MediaQuery.of(context).orientation == Orientation.portrait;

  History? history;

  @override
  bool isLoading = false;

  var focusNode = FocusNode();

  @override
  void initState() {
    page = widget.initialPage ?? 1;
    if (page < 1) {
      page = 1;
    }
    chapter = widget.initialChapter ?? 1;
    if (chapter < 1) {
      chapter = 1;
    }
    if (widget.initialChapterGroup != null) {
      for (int i = 0; i < (widget.initialChapterGroup! - 1); i++) {
        chapter += widget.chapters!.getGroupByIndex(i).length;
      }
    }
    if (widget.initialPage != null) {
      page = widget.initialPage!;
      if (page < 1) {
        page = 1;
      }
    }
    // mode = ReaderMode.fromKey(appdata.settings['readerMode']);
    mode = ReaderMode.fromKey(
      appdata.settings.getReaderSetting(cid, type.sourceKey, 'readerMode'),
    );
    history = widget.history;
    if (!appdata.settings.getReaderSetting(
      cid,
      type.sourceKey,
      'showSystemStatusBar',
    )) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersive);
    }
    if (appdata.settings.getReaderSetting(
      cid,
      type.sourceKey,
      'enableTurnPageByVolumeKey',
    )) {
      handleVolumeEvent();
    }
    setImageCacheSize();
    Future.delayed(const Duration(milliseconds: 200), () {
      LocalFavoritesManager().onRead(cid, type);
    });
    super.initState();
  }

  bool _isInitialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_isInitialized) {
      initImagesPerPage(widget.initialPage ?? 1);
      _isInitialized = true;
    } else {
      // For orientation changed
      _checkImagesPerPageChange();
    }
    initReaderWindow();
  }

  void setImageCacheSize() async {
    var availableRAM = await MemoryInfo.getFreePhysicalMemorySize();
    if (availableRAM == null) return;
    int maxImageCacheSize;
    if (availableRAM < 1 << 30) {
      maxImageCacheSize = 100 << 20;
    } else if (availableRAM < 2 << 30) {
      maxImageCacheSize = 200 << 20;
    } else if (availableRAM < 4 << 30) {
      maxImageCacheSize = 300 << 20;
    } else {
      maxImageCacheSize = 500 << 20;
    }
    Log.info(
      "Reader",
      "Detect available RAM: $availableRAM, set image cache size to $maxImageCacheSize",
    );
    PaintingBinding.instance.imageCache.maximumSizeBytes = maxImageCacheSize;
  }

  @override
  void dispose() {
    if (isFullscreen) {
      fullscreen();
    }
    autoPageTurningTimer?.cancel();
    autoPageTurningTimer = null;
    if (_updateHistoryTimer != null) {
      _updateHistoryTimer!.cancel();
      _updateHistoryTimer = null;
      if (history != null) {
        HistoryManager().addHistoryAsync(history!);
      }
    }
    focusNode.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    stopVolumeEvent();
    Future.microtask(() {
      DataSync().onDataChanged();
    });
    PaintingBinding.instance.imageCache.maximumSizeBytes = 100 << 20;
    disposeReaderWindow();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _checkImagesPerPageChange();
    return KeyboardListener(
      focusNode: focusNode,
      autofocus: true,
      onKeyEvent: onKeyEvent,
      child: Overlay(
        initialEntries: [
          OverlayEntry(
            builder: (context) {
              return _ReaderScaffold(
                child: _ReaderGestureDetector(
                  child: _ReaderImages(key: Key(chapter.toString())),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  _ReaderScaffoldState? _scaffoldState;

  bool _isModalDialogOpen = false;

  int _currentPrimaryImageIndex({bool? singleFirstOverride, int? perPageOverride}) {
    final singleFirst = singleFirstOverride ?? showSingleImageOnFirstPage();
    final perPage = perPageOverride ?? imagesPerPage;
    if (!singleFirst || perPage == 1) {
      return (page - 1) * perPage + 1;
    } else {
      if (page <= 1) {
        return 1;
      } else {
        return (page - 2) * perPage + 2;
      }
    }
  }

  int _pageForImageIndex(int imageIndex, {required bool singleFirst, required int perPage}) {
    if (perPage == 1) return imageIndex;
    if (singleFirst) {
      if (imageIndex <= 1) return 1;
      return ((imageIndex - 1) / perPage).ceil() + 1;
    } else {
      return (imageIndex / perPage).ceil();
    }
  }

  void toggleDoublePageMode() {
    final wasContinuous = mode.isContinuous;
    final oldPerPage = imagesPerPage;
    final imgIdx = _currentPrimaryImageIndex(perPageOverride: oldPerPage);
    if (wasContinuous) {
      mode = ReaderMode.galleryLeftToRight;
      appdata.settings.updateReaderSetting(cid, type.sourceKey, 'readerMode', mode.key);
    }
    final settingKey = isPortrait
        ? 'readerScreenPicNumberForPortrait'
        : 'readerScreenPicNumberForLandscape';
    final newPerPage = wasContinuous ? 2 : (oldPerPage == 2 ? 1 : 2);
    appdata.settings.updateReaderSetting(cid, type.sourceKey, settingKey, newPerPage);
    _lastImagesPerPage = newPerPage;
    page = _pageForImageIndex(
      imgIdx,
      singleFirst: showSingleImageOnFirstPage(),
      perPage: newPerPage,
    ).clamp(1, math.max(1, maxPage));
    update();
    _scaffoldState?.update();
    showToast(
      message: newPerPage == 2 ? "已切换为双页跨页模式 (2P)" : "已切换为单页模式 (1P)",
      context: context,
      seconds: 1,
    );
  }

  void toggleFirstPageSingleImage() {
    final oldSingleFirst = showSingleImageOnFirstPage();
    final newSingleFirst = !oldSingleFirst;
    final currentPerPage = imagesPerPage;
    final imgIdx = _currentPrimaryImageIndex(
      singleFirstOverride: oldSingleFirst,
      perPageOverride: currentPerPage,
    );
    appdata.settings.updateReaderSetting(
      cid,
      type.sourceKey,
      'showSingleImageOnFirstPage',
      newSingleFirst,
    );
    page = _pageForImageIndex(
      imgIdx,
      singleFirst: newSingleFirst,
      perPage: currentPerPage,
    ).clamp(1, math.max(1, maxPage));
    update();
    _scaffoldState?.update();
    showToast(
      message: newSingleFirst
          ? "跨页对齐：已开启首页单页 (跨页配对顺延1页)"
          : "跨页对齐：已关闭首页单页 (从第1页起双页配对)",
      context: context,
      seconds: 1,
    );
  }

  void toggleReadingDirection() {
    final nextMode = switch (mode) {
      ReaderMode.galleryLeftToRight => ReaderMode.galleryRightToLeft,
      ReaderMode.galleryRightToLeft => ReaderMode.galleryLeftToRight,
      ReaderMode.continuousLeftToRight => ReaderMode.continuousRightToLeft,
      ReaderMode.continuousRightToLeft => ReaderMode.continuousLeftToRight,
      _ => ReaderMode.galleryRightToLeft,
    };
    mode = nextMode;
    appdata.settings.updateReaderSetting(cid, type.sourceKey, 'readerMode', nextMode.key);
    update();
    _scaffoldState?.update();
    final label = (nextMode == ReaderMode.galleryRightToLeft ||
            nextMode == ReaderMode.continuousRightToLeft)
        ? "阅读方向：日漫模式 (右←左)"
        : "阅读方向：标准模式 (左→右)";
    showToast(message: label, context: context, seconds: 1);
  }

  void cycleReaderMode() {
    const cycle = [
      ReaderMode.galleryLeftToRight,
      ReaderMode.galleryRightToLeft,
      ReaderMode.continuousTopToBottom,
    ];
    final idx = cycle.indexOf(mode);
    final nextMode = cycle[(idx + 1) % cycle.length];
    final imgIdx = _currentPrimaryImageIndex();
    mode = nextMode;
    appdata.settings.updateReaderSetting(cid, type.sourceKey, 'readerMode', nextMode.key);
    _lastImagesPerPage = imagesPerPage;
    page = _pageForImageIndex(
      imgIdx,
      singleFirst: showSingleImageOnFirstPage(),
      perPage: imagesPerPage,
    ).clamp(1, math.max(1, maxPage));
    update();
    _scaffoldState?.update();
    final label = switch (nextMode) {
      ReaderMode.galleryLeftToRight => "画廊翻页 (左→右)",
      ReaderMode.galleryRightToLeft => "日漫翻页 (右←左)",
      ReaderMode.continuousTopToBottom => "条漫连续滚动 (上↓下)",
      _ => nextMode.key,
    };
    showToast(message: "阅读模式：$label", context: context, seconds: 1);
  }

  void showJumpToPageDialog() {
    if (_isModalDialogOpen ||
        !mounted ||
        images == null ||
        images!.isEmpty ||
        maxPage <= 0) {
      return;
    }
    final total = maxPage;
    final current = page.clamp(1, total);
    _isModalDialogOpen = true;
    showDialog<int>(
      context: App.rootContext,
      builder: (ctx) => JumpToPageDialog(
        currentPage: current,
        maxPage: total,
      ),
    ).then((targetPage) {
      if (!mounted || targetPage == null) return;
      toPage(targetPage);
      _scaffoldState?.update();
    }).whenComplete(() {
      _isModalDialogOpen = false;
      if (mounted) {
        focusNode.requestFocus();
      }
    });
  }

  void showShortcutsHelpDialog() {
    if (_isModalDialogOpen || !mounted) return;
    _isModalDialogOpen = true;
    showDialog(
      context: App.rootContext,
      builder: (ctx) {
        const shortcuts = <(String, String)>[
          ("← / → 或 A / D", "左右翻页（自动适配左→右 / 日漫右←左方向）"),
          ("Space / Shift+Space", "下一页 / 上一页（章末自动进下一章）"),
          ("PageDown / PageUp", "下一页 / 上一页"),
          ("Home / End", "跳至本章第一页 / 最后一页"),
          ("G", "跳转至指定页码"),
          ("[ / ] 或 Shift+←/→", "上一章 / 下一章"),
          ("V 或 2", "一键切换 单页 (1P) / 双页跨页 (2P) 模式"),
          ("S 或 O", "跨页对齐纠偏（切换首页单张，解决双页跨页错位）"),
          ("R", "切换翻页方向（左→右 / 日漫右←左）"),
          ("M", "循环切换阅读模式（左→右 / 日漫右←左 / 条漫滚动）"),
          ("+ / - / 0", "放大画面 / 缩小画面 / 重置缩放 (100%)"),
          ("Ctrl/⌘ + 触控板滚动", "无级缩放当前漫画页面"),
          ("F / F11 / F12", "切换全屏沉浸模式"),
          ("C", "打开章节目录抽屉"),
          ("T / Enter", "显示 / 隐藏顶栏与底栏控制条"),
          ("Esc", "退出全屏 / 收起工具栏 / 返回上一级"),
          ("? 或 H", "显示此 macOS 快捷键指南"),
        ];
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.keyboard_alt_outlined),
              SizedBox(width: 8),
              Text("macOS 阅读器快捷键指南"),
            ],
          ),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (keyLabel, desc) in shortcuts)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Container(
                            constraints: const BoxConstraints(minWidth: 165),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Theme.of(ctx).colorScheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              keyLabel,
                              style: TextStyle(
                                fontFamily: 'Menlo',
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Theme.of(ctx).colorScheme.onSecondaryContainer,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              desc,
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text("知道了"),
            ),
          ],
        );
      },
    ).whenComplete(() {
      _isModalDialogOpen = false;
      if (mounted) {
        focusNode.requestFocus();
      }
    });
  }

  void onKeyEvent(KeyEvent event) {
    if (_isModalDialogOpen) {
      return;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      return;
    }
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus != null &&
        primaryFocus != focusNode &&
        primaryFocus.context?.widget is EditableText) {
      return;
    }

    final key = event.logicalKey;
    final isShift = HardwareKeyboard.instance.isShiftPressed;

    if (event is KeyDownEvent) {
      if (key == LogicalKeyboardKey.f12 ||
          key == LogicalKeyboardKey.f11 ||
          key == LogicalKeyboardKey.keyF) {
        fullscreen();
        return;
      }
      if (key == LogicalKeyboardKey.escape) {
        if (isFullscreen) {
          fullscreen();
        } else if (_scaffoldState != null && _scaffoldState!.isOpen) {
          _scaffoldState!.openOrClose();
        } else if (Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
        return;
      }
      if (key == LogicalKeyboardKey.keyV || key == LogicalKeyboardKey.digit2) {
        toggleDoublePageMode();
        return;
      }
      if (key == LogicalKeyboardKey.keyS || key == LogicalKeyboardKey.keyO) {
        toggleFirstPageSingleImage();
        return;
      }
      if (key == LogicalKeyboardKey.keyR) {
        toggleReadingDirection();
        return;
      }
      if (key == LogicalKeyboardKey.keyM) {
        cycleReaderMode();
        return;
      }
      if (key == LogicalKeyboardKey.keyT || key == LogicalKeyboardKey.enter) {
        _scaffoldState?.openOrClose();
        return;
      }
      if (key == LogicalKeyboardKey.keyG &&
          !HardwareKeyboard.instance.isControlPressed &&
          !HardwareKeyboard.instance.isMetaPressed &&
          !HardwareKeyboard.instance.isAltPressed) {
        showJumpToPageDialog();
        return;
      }
      if (key == LogicalKeyboardKey.keyC) {
        if (widget.chapters != null) {
          _scaffoldState?.openChapterDrawer();
        }
        return;
      }
      if (key == LogicalKeyboardKey.slash || key == LogicalKeyboardKey.keyH) {
        showShortcutsHelpDialog();
        return;
      }
      if (key == LogicalKeyboardKey.equal || key == LogicalKeyboardKey.numpadAdd) {
        _imageViewController?.zoomBy(1.25);
        return;
      }
      if (key == LogicalKeyboardKey.minus || key == LogicalKeyboardKey.numpadSubtract) {
        _imageViewController?.zoomBy(0.8);
        return;
      }
      if (key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0) {
        _imageViewController?.resetZoom();
        return;
      }
      if (key == LogicalKeyboardKey.home) {
        toPage(1);
        _scaffoldState?.update();
        return;
      }
      if (key == LogicalKeyboardKey.end) {
        toPage(maxPage);
        _scaffoldState?.update();
        return;
      }
      if (key == LogicalKeyboardKey.bracketLeft ||
          (isShift && key == LogicalKeyboardKey.arrowLeft)) {
        toPrevChapter();
        return;
      }
      if (key == LogicalKeyboardKey.bracketRight ||
          (isShift && key == LogicalKeyboardKey.arrowRight)) {
        toNextChapter();
        return;
      }
      if (key == LogicalKeyboardKey.space ||
          key == LogicalKeyboardKey.pageDown ||
          key == LogicalKeyboardKey.pageUp) {
        final backward = key == LogicalKeyboardKey.pageUp ||
            (key == LogicalKeyboardKey.space && isShift);
        if (mode.isGallery) {
          if (backward) {
            if (!toPrevPage() && !isFirstChapterOfGroup) {
              toPrevChapter(toLastPage: true);
            }
          } else {
            if (!toNextPage() && !isLastChapterOfGroup) {
              toNextChapter();
            }
          }
          _scaffoldState?.update();
          return;
        }
      }
    }
    _imageViewController?.handleKeyEvent(event);
  }

  @override
  int get maxChapter => widget.chapters?.length ?? 1;

  @override
  void onPageChanged() {
    updateHistory();
  }

  /// Prevent multiple history updates in a short time.
  /// `HistoryManager().addHistoryAsync` is a high-cost operation because it creates a new isolate.
  Timer? _updateHistoryTimer;

  void updateHistory() {
    if (history != null) {
      // page >= maxPage handles both last image page and chapter comments page
      if (page >= maxPage) {
        /// Record the last image of chapter
        history!.page = images?.length ?? 1;
      } else {
        /// Record the first image of the page
        if (!showSingleImageOnFirstPage() || imagesPerPage == 1) {
          history!.page = (page - 1) * imagesPerPage + 1;
        } else {
          if (page == 1) {
            history!.page = 1;
          } else {
            history!.page = (page - 2) * imagesPerPage + 2;
          }
        }
      }
      history!.maxPage = images?.length ?? 1;
      if (widget.chapters?.isGrouped ?? false) {
        int g = 0;
        int c = chapter;
        while (c > widget.chapters!.getGroupByIndex(g).length) {
          c -= widget.chapters!.getGroupByIndex(g).length;
          g++;
        }
        history!.readEpisode.add('${g + 1}-$c');
        history!.ep = c;
        history!.group = g + 1;
      } else {
        history!.readEpisode.add(chapter.toString());
        history!.ep = chapter;
      }
      history!.time = DateTime.now();
      _updateHistoryTimer?.cancel();
      _updateHistoryTimer = Timer(const Duration(seconds: 1), () {
        HistoryManager().addHistoryAsync(history!);
        _updateHistoryTimer = null;
      });
    }
  }

  bool get isFirstChapterOfGroup {
    if (widget.chapters?.isGrouped ?? false) {
      int c = chapter - 1;
      int g = 1;
      while (c > 0) {
        c -= widget.chapters!.getGroupByIndex(g - 1).length;
        g++;
      }
      if (c == 0) {
        return true;
      } else {
        return false;
      }
    }
    return chapter == 1;
  }

  bool get isLastChapterOfGroup {
    if (widget.chapters?.isGrouped ?? false) {
      int c = chapter;
      int g = 1;
      while (c > 0) {
        c -= widget.chapters!.getGroupByIndex(g - 1).length;
        g++;
      }
      if (c == 0) {
        return true;
      } else {
        return false;
      }
    }
    return chapter == maxChapter;
  }

  /// Get the size of the reader.
  /// The size is not always the same as the size of the screen.
  Size get size {
    var renderBox = context.findRenderObject() as RenderBox;
    return renderBox.size;
  }
}

abstract mixin class _ImagePerPageHandler {
  late int _lastImagesPerPage;

  late bool _lastOrientation;
  
  /// Track if we were on the chapter comments page before orientation change
  bool _wasOnCommentsPage = false;

  bool get isPortrait;

  int get page;

  set page(int value);

  ReaderMode get mode;

  String get cid;

  ComicType get type;
  
  /// Whether the current page is the chapter comments page
  bool get isOnChapterCommentsPage;
  
  /// Get the max page (excluding comments page)
  int get maxPage;
  
  /// Get images list for calculating maxPage
  List<String>? get images;

  void initImagesPerPage(int initialPage) {
    _lastImagesPerPage = imagesPerPage;
    _lastOrientation = isPortrait;
    _wasOnCommentsPage = false;
    if (imagesPerPage != 1) {
      if (showSingleImageOnFirstPage()) {
        page = ((initialPage - 1) / imagesPerPage).ceil() + 1;
      } else {
        page = (initialPage / imagesPerPage).ceil();
      }
    }
  }

  bool showSingleImageOnFirstPage() => appdata.settings.getReaderSetting(
    cid,
    type.sourceKey,
    'showSingleImageOnFirstPage',
  );

  /// The number of images displayed on one screen
  int get imagesPerPage {
    if (mode.isContinuous) return 1;
    if (isPortrait) {
      return appdata.settings.getReaderSetting(
            cid,
            type.sourceKey,
            'readerScreenPicNumberForPortrait',
          ) ??
          1;
    } else {
      return appdata.settings.getReaderSetting(
            cid,
            type.sourceKey,
            'readerScreenPicNumberForLandscape',
          ) ??
          1;
    }
  }
  
  /// Calculate maxPage with a specific imagesPerPage value
  int _calcMaxPage(int imagesPerPageValue) {
    if (images == null) return 1;
    return !showSingleImageOnFirstPage()
        ? (images!.length / imagesPerPageValue).ceil()
        : 1 + ((images!.length - 1) / imagesPerPageValue).ceil();
  }

  /// Check if the number of images per page has changed
  void _checkImagesPerPageChange() {
    int currentImagesPerPage = imagesPerPage;
    bool currentOrientation = isPortrait;

    if (_lastImagesPerPage != currentImagesPerPage ||
        _lastOrientation != currentOrientation) {
      // Calculate old maxPage using old imagesPerPage to correctly determine
      // if we were on the comments page before the orientation change
      int oldMaxPage = _calcMaxPage(_lastImagesPerPage);
      _wasOnCommentsPage = page > oldMaxPage;
      
      _adjustPageForImagesPerPageChange(
        _lastImagesPerPage,
        currentImagesPerPage,
      );
      _lastImagesPerPage = currentImagesPerPage;
      _lastOrientation = currentOrientation;
    }
  }

  /// Adjust the page number when the number of images per page changes
  void _adjustPageForImagesPerPageChange(
    int oldImagesPerPage,
    int newImagesPerPage,
  ) {
    int previousImageIndex = 1;
    if (!showSingleImageOnFirstPage() || oldImagesPerPage == 1) {
      previousImageIndex = (page - 1) * oldImagesPerPage + 1;
    } else {
      if (page == 1) {
        previousImageIndex = 1;
      } else {
        previousImageIndex = (page - 2) * oldImagesPerPage + 2;
      }
    }

    int newPage;
    if (newImagesPerPage != 1) {
      if (showSingleImageOnFirstPage()) {
        newPage = ((previousImageIndex - 1) / newImagesPerPage).ceil() + 1;
      } else {
        newPage = (previousImageIndex / newImagesPerPage).ceil();
      }
    } else {
      newPage = previousImageIndex;
    }

    // Clamp to valid range (1 to maxPage)
    newPage = newPage.clamp(1, maxPage);
    
    // If we were on the comments page, stay on the comments page
    if (_wasOnCommentsPage) {
      page = maxPage + 1;
    } else {
      page = newPage;
    }
  }
}

abstract mixin class _VolumeListener {
  bool toNextPage();

  bool toPrevPage();

  bool toNextChapter();

  bool toPrevChapter({bool toLastPage = false});

  VolumeListener? volumeListener;

  void onDown() {
    if (!toNextPage()) {
      toNextChapter();
    }
  }

  void onUp() {
    if (!toPrevPage()) {
      toPrevChapter(toLastPage: true);
    }
  }

  void handleVolumeEvent() {
    if (!App.isAndroid) {
      // Currently only support Android
      return;
    }
    if (volumeListener != null) {
      volumeListener?.cancel();
    }
    volumeListener = VolumeListener(onDown: onDown, onUp: onUp)..listen();
  }

  void stopVolumeEvent() {
    if (volumeListener != null) {
      volumeListener?.cancel();
      volumeListener = null;
    }
  }
}

abstract mixin class _ReaderLocation {
  int _page = 1;
  int? _pendingPage;

  /// Flag to indicate that the page should jump to the last page after images are loaded.
  bool _jumpToLastPageOnLoad = false;

  int get page => _page;

  set page(int value) {
    _page = value;
    onPageChanged();
  }

  int chapter = 1;

  int get maxPage;

  /// Total pages including chapter comments page (for internal page control).
  int get totalPages;

  int get maxChapter;

  bool get isLoading;

  String get cid;

  ComicType get type;

  void update();

  bool enablePageAnimation(String cid, ComicType type) => appdata.settings
      .getReaderSetting(cid, type.sourceKey, 'enablePageAnimation');

  _ImageViewController? _imageViewController;

  void onPageChanged();

  void setPage(int page) {
    // Prevent page change during animation
    if (_animationCount > 0 && _pendingPage != null && page != _pendingPage) {
      return;
    }
    this.page = page;
  }

  bool _validatePage(int page) {
    return page >= 1 && page <= totalPages;
  }

  /// Returns true if the page is changed
  bool toNextPage() {
    return toPage(page + 1);
  }

  /// Returns true if the page is changed
  bool toPrevPage() {
    return toPage(page - 1);
  }

  int _animationCount = 0;

  bool toPage(int page) {
    if (_validatePage(page)) {
      if (page == this.page && page != 1 && page != totalPages) {
        return false;
      }
      final controller = _imageViewController;
      if (controller == null) {
        return false;
      }
      final hasAnimation = enablePageAnimation(cid, type);
      if (hasAnimation) {
        _pendingPage = page;
        _animationCount++;
        update();
        controller.animateToPage(page).whenComplete(() {
          if (_animationCount > 0) {
            _animationCount--;
          }
          if (_pendingPage == page) {
            _pendingPage = null;
          }
          update();
        });
      } else {
        this.page = page;
        update();
        controller.toPage(page);
      }
      return true;
    }
    return false;
  }

  bool get isPageAnimating => _animationCount > 0;

  bool _validateChapter(int chapter) {
    return chapter >= 1 && chapter <= maxChapter;
  }

  /// Returns true if the chapter is changed
  bool toNextChapter() {
    return toChapter(chapter + 1);
  }

  /// Returns true if the chapter is changed
  /// If [toLastPage] is true, the page will be set to the last page of the previous chapter.
  bool toPrevChapter({bool toLastPage = false}) {
    return toChapter(chapter - 1, toLastPage: toLastPage);
  }

  bool toChapter(int c, {bool toLastPage = false}) {
    if (_validateChapter(c) && !isLoading) {
      chapter = c;
      page = 1;
      _jumpToLastPageOnLoad = toLastPage;
      update();
      return true;
    }
    return false;
  }

  Timer? autoPageTurningTimer;

  void autoPageTurning(String cid, ComicType type) {
    if (autoPageTurningTimer != null) {
      autoPageTurningTimer!.cancel();
      autoPageTurningTimer = null;
    } else {
      int interval = appdata.settings.getReaderSetting(
        cid,
        type.sourceKey,
        'autoPageTurningInterval',
      );
      autoPageTurningTimer = Timer.periodic(Duration(seconds: interval), (_) {
        if (page >= maxPage) {
          autoPageTurningTimer?.cancel();
          autoPageTurningTimer = null;
          update();
          return;
        }
        toNextPage();
      });
    }
  }
}

mixin class _ReaderWindow {
  bool isFullscreen = false;

  late WindowFrameController windowFrame;

  bool _isInit = false;

  void initReaderWindow() {
    if (!App.isDesktop || _isInit) return;
    windowFrame = WindowFrame.of(App.rootContext);
    windowFrame.addCloseListener(onWindowClose);
    _isInit = true;
  }

  void fullscreen() async {
    if (!App.isDesktop) return;
    await windowManager.hide();
    await windowManager.setFullScreen(!isFullscreen);
    await windowManager.show();
    isFullscreen = !isFullscreen;
    WindowFrame.of(App.rootContext).setWindowFrame(!isFullscreen);
  }

  bool onWindowClose() {
    if (Navigator.of(App.rootContext).canPop()) {
      Navigator.of(App.rootContext).pop();
      return false;
    } else {
      return true;
    }
  }

  void disposeReaderWindow() {
    if (!App.isDesktop) return;
    windowFrame.removeCloseListener(onWindowClose);
  }
}

enum ReaderMode {
  galleryLeftToRight('galleryLeftToRight'),
  galleryRightToLeft('galleryRightToLeft'),
  galleryTopToBottom('galleryTopToBottom'),
  continuousTopToBottom('continuousTopToBottom'),
  continuousLeftToRight('continuousLeftToRight'),
  continuousRightToLeft('continuousRightToLeft');

  final String key;

  bool get isGallery => key.startsWith('gallery');

  bool get isContinuous => key.startsWith('continuous');

  const ReaderMode(this.key);

  static ReaderMode fromKey(String key) {
    for (var mode in values) {
      if (mode.key == key) {
        return mode;
      }
    }
    return galleryLeftToRight;
  }
}

abstract interface class _ImageViewController {
  void toPage(int page);

  Future<void> animateToPage(int page);

  void handleDoubleTap(Offset location);

  void handleLongPressDown(Offset location);

  void handleLongPressUp(Offset location);

  void handleKeyEvent(KeyEvent event);

  void zoomBy(double factor);

  void resetZoom();

  /// Returns true if the event is handled.
  bool handleOnTap(Offset location);

  Future<Uint8List?> getImageByOffset(Offset offset);

  String? getImageKeyByOffset(Offset offset);
}
