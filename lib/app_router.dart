import 'package:flutter/material.dart';

import 'screens/auth_page.dart';
import 'screens/home_page.dart';
import 'screens/broadcaster_page.dart';
import 'screens/live_list_page.dart';
import 'screens/viewer_page.dart';

/// Route name constants (use these everywhere)
abstract class AppRoute {
  static const auth = '/auth';
  static const home = '/home';
  static const startLive = '/start-live';
  static const watchLives = '/watch-lives';
  static const viewer = '/viewer';
}

/// Type-safe args for the Viewer page
class ViewerArgs {
  final String liveId;
  final String? title;
  const ViewerArgs({required this.liveId, this.title});
}

/// Centralized router
class AppRouter {
  static Route<dynamic>? onGenerateRoute(RouteSettings settings) {
    switch (settings.name) {
      case AppRoute.auth:
        return _page(const AuthPage(), settings);
      case AppRoute.home:
        return _page(const HomePage(), settings);
      case AppRoute.startLive:
        return _page(const BroadcasterPage(), settings);
      case AppRoute.watchLives:
        return _page(const LiveListPage(), settings);
      case AppRoute.viewer: {
        // Accept either ViewerArgs or a Map<String, dynamic>
        final args = settings.arguments;
        if (args is ViewerArgs) {
          return _page(
            ViewerPage(liveId: args.liveId, title: args.title ?? 'Live'),
            settings,
          );
        } else if (args is Map) {
          final liveId = args['liveId'] as String?;
          final title = args['title'] as String?;
          if (liveId != null) {
            return _page(ViewerPage(liveId: liveId, title: title ?? 'Live'), settings);
          }
        }
        // Bad or missing arguments
        return _page(const _NotFoundPage(reason: 'Invalid viewer arguments'), settings);
      }
    }
    // Unknown route
    return _page(const _NotFoundPage(), settings);
  }

  static MaterialPageRoute _page(Widget child, RouteSettings settings) =>
      MaterialPageRoute(builder: (_) => child, settings: settings);

  static Route<dynamic> onUnknownRoute(RouteSettings settings) =>
      MaterialPageRoute(builder: (_) => const _NotFoundPage());
}

/// Simple fallback page for unknown/malformed routes
class _NotFoundPage extends StatelessWidget {
  final String? reason;
  const _NotFoundPage({this.reason});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Route not found')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            reason ?? 'The page you requested does not exist.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}
