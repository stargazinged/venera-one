import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/pages/categories_page.dart';
import 'package:venera/pages/search_page.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/library_filter.dart';
import 'package:venera/utils/translations.dart';

import '../components/components.dart';
import '../foundation/app.dart';
import 'explore_page.dart';
import 'favorites/favorites_page.dart';
import 'home_page.dart';

class MainPage extends StatefulWidget {
  const MainPage({super.key});

  @override
  State<MainPage> createState() => _MainPageState();
}

class _MainPageState extends State<MainPage> {
  late final NaviObserver _observer;

  GlobalKey<NavigatorState>? _navigatorKey;

  final GlobalKey<NaviPaneState> _naviPaneKey = GlobalKey<NaviPaneState>();

  void to(Widget Function() widget, {bool preventDuplicate = false}) async {
    if (preventDuplicate) {
      var page = widget();
      if (_observer.routes.isNotEmpty &&
          "/${page.runtimeType}" == _observer.routes.last.toString()) {
        return;
      }
    }
    _navigatorKey?.currentContext?.to(widget);
  }

  void back() {
    _navigatorKey?.currentContext?.pop();
  }

  bool _handleDesktopKeyEvent(KeyEvent event) {
    if (!mounted || !App.isDesktop || event is! KeyDownEvent) {
      return false;
    }
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus?.context?.widget is EditableText) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      return false;
    }
    if (App.rootContext.mounted &&
        (Navigator.maybeOf(App.rootContext)?.canPop() ?? false)) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    final action = resolveDesktopMainShortcut(
      key: event.logicalKey,
      isMacOS: App.isMacOS,
      isMetaPressed: keyboard.isMetaPressed,
      isControlPressed: keyboard.isControlPressed,
      isAltPressed: keyboard.isAltPressed,
      isShiftPressed: keyboard.isShiftPressed,
    );
    if (action == null) {
      return false;
    }
    switch (action) {
      case DesktopMainShortcutAction.openSearch:
        to(() => const SearchPage(), preventDuplicate: true);
        return true;
      case DesktopMainShortcutAction.openSettings:
        to(() => const SettingsPage(), preventDuplicate: true);
        return true;
      case DesktopMainShortcutAction.tab0:
        _naviPaneKey.currentState?.updatePage(0);
        return true;
      case DesktopMainShortcutAction.tab1:
        _naviPaneKey.currentState?.updatePage(1);
        return true;
      case DesktopMainShortcutAction.tab2:
        _naviPaneKey.currentState?.updatePage(2);
        return true;
      case DesktopMainShortcutAction.tab3:
        _naviPaneKey.currentState?.updatePage(3);
        return true;
    }
  }

  @override
  void initState() {
    _observer = NaviObserver();
    _navigatorKey = GlobalKey();
    App.mainNavigatorKey = _navigatorKey;
    index = int.tryParse(appdata.settings['initialPage'].toString()) ?? 0;
    if (App.isDesktop) {
      HardwareKeyboard.instance.addHandler(_handleDesktopKeyEvent);
    }
    super.initState();
  }

  @override
  void dispose() {
    if (App.isDesktop) {
      HardwareKeyboard.instance.removeHandler(_handleDesktopKeyEvent);
    }
    super.dispose();
  }

  final _pages = [
    const HomePage(),
    const FavoritesPage(
      key: PageStorageKey('favorites'),
    ),
    const ExplorePage(
      key: PageStorageKey('explore'),
    ),
    const CategoriesPage(
      key: PageStorageKey('categories'),
    ),
  ];

  var index = 0;

  @override
  Widget build(BuildContext context) {
    return NaviPane(
      key: _naviPaneKey,
      initialPage: index,
      observer: _observer,
      navigatorKey: _navigatorKey!,
      paneItems: [
        PaneItemEntry(
          label: 'Home'.tl,
          icon: Icons.home_outlined,
          activeIcon: Icons.home,
        ),
        PaneItemEntry(
          label: 'Favorites'.tl,
          icon: Icons.local_activity_outlined,
          activeIcon: Icons.local_activity,
        ),
        PaneItemEntry(
          label: 'Explore'.tl,
          icon: Icons.explore_outlined,
          activeIcon: Icons.explore,
        ),
        PaneItemEntry(
          label: 'Categories'.tl,
          icon: Icons.category_outlined,
          activeIcon: Icons.category,
        ),
      ],
      onPageChanged: (i) {
        setState(() {
          index = i;
        });
      },
      paneActions: [
        if(index != 0)
          PaneActionEntry(
            icon: Icons.search,
            label: "Search".tl,
            onTap: () {
              to(() => const SearchPage(), preventDuplicate: true);
            },
          ),
        PaneActionEntry(
          icon: Icons.settings,
          label: "Settings".tl,
          onTap: () {
            to(() => const SettingsPage(), preventDuplicate: true);
          },
        )
      ],
      pageBuilder: (index) {
        return _pages[index];
      },
    );
  }
}
