import 'package:flutter/material.dart';

import 'package:pictoiq_mobile/core/config/app_colors.dart';
import 'package:pictoiq_mobile/shared/app_menu_button.dart';

/// Keeps the stack of page routes so a back button can tell whether going
/// back lands on the home screen. Register [instance] in
/// `MaterialApp.navigatorObservers`; without it every back button stays an
/// arrow.
class AppRouteTracker extends NavigatorObserver {
  AppRouteTracker();

  static final instance = AppRouteTracker();

  final List<Route<dynamic>> _stack = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    // The first route of a new app starts a fresh stack.
    if (previousRoute == null) _stack.clear();
    _stack.add(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (index >= 0 && newRoute != null) {
      _stack[index] = newRoute;
    } else if (newRoute != null) {
      _stack.add(newRoute);
    }
  }

  /// True when the page this [context] belongs to sits directly on top of the
  /// home screen (the first page route), so going back shows Home.
  bool isDirectlyAboveHome(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route == null) return false;
    final pages = [
      for (final candidate in _stack)
        if (candidate is PageRoute<dynamic>) candidate,
    ];
    return pages.length >= 2 && identical(pages[1], route);
  }
}

/// The back arrow every page uses: a white round button that stands out on
/// the green app bar. Pass `enabled: false` while work is running. On a page
/// that goes straight back to the home screen it shows a home icon instead.
class AppBackButton extends StatelessWidget {
  const AppBackButton({
    super.key,
    this.enabled = true,
    this.onPressed,
    this.arrowOnly = false,
  });

  final bool enabled;

  /// Keep the arrow even when the previous screen is Home. Used on pages that
  /// already have a home button at the right.
  final bool arrowOnly;

  bool _showsHome(BuildContext context) =>
      !arrowOnly && AppRouteTracker.instance.isDirectlyAboveHome(context);

  /// Defaults to going back one screen.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Center(
    child: IconButton.filled(
      tooltip: _showsHome(context) ? 'Home' : 'Back',
      onPressed: enabled
          ? (onPressed ?? () => Navigator.of(context).maybePop())
          : null,
      icon: Icon(
        _showsHome(context) ? Icons.home_outlined : Icons.arrow_back,
        size: 22,
      ),
      style: IconButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: AppColors.ink,
        disabledBackgroundColor: Colors.white70,
        fixedSize: const Size(40, 40),
        padding: EdgeInsets.zero,
      ),
    ),
  );
}

/// The home icon shown at the right of the Share, Create reel and review
/// screens. It returns to the home screen, or runs [onPressed] when the screen
/// is not its own route.
class AppHomeButton extends StatelessWidget {
  const AppHomeButton({super.key, this.enabled = true, this.onPressed});

  final bool enabled;
  final VoidCallback? onPressed;

  /// The icon sits in a slot as wide as the back button's, so it is the same
  /// distance from the right edge on every screen as the back arrow is from
  /// the left edge (the results header and the app bars all use it).
  @override
  Widget build(BuildContext context) => SizedBox(
    width: appBackButtonWidth,
    child: Center(
      child: IconButton.filled(
      tooltip: 'Home',
      onPressed: enabled
          ? (onPressed ??
                () {
                  final goHome = AppMenuActions.goHome;
                  if (goHome != null) {
                    goHome();
                  } else {
                    Navigator.of(context).popUntil((route) => route.isFirst);
                  }
                })
          : null,
      icon: const Icon(Icons.home_outlined, size: 22),
      style: IconButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: AppColors.ink,
        disabledBackgroundColor: Colors.white70,
        fixedSize: const Size(40, 40),
        padding: EdgeInsets.zero,
      ),
    ),
    ),
  );
}

/// Pass to `AppBar.leadingWidth` together with [AppBackButton].
const double appBackButtonWidth = 60;
