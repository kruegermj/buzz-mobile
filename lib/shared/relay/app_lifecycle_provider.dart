import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'relay_session.dart';

/// Tracks the app lifecycle state and drives websocket connect/disconnect
/// behavior for mobile battery efficiency.
class AppLifecycleNotifier extends Notifier<AppLifecycleState> {
  AppLifecycleListener? _listener;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  @override
  AppLifecycleState build() {
    _listener = AppLifecycleListener(onStateChange: _onStateChange);

    // A session that started in the background (a launch with no scene)
    // hears of its first foreground here when nothing built this provider
    // until the app was already in front, as after a reply that never sent.
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        ref.exists(relaySessionProvider)) {
      final session = ref.read(relaySessionProvider.notifier);
      if (session.backgrounded) {
        Future.microtask(() {
          if (ref.mounted) session.onAppResumed();
        });
      }
    }

    // A network change can strand an open socket on the old network, and a
    // restored network should not wait out the reconnect backoff. Toggling
    // Wi-Fi in Control Center leaves the app `inactive` but in the foreground.
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final hasNetwork = results.any((r) => r != ConnectivityResult.none);
      if (hasNetwork &&
          (state == AppLifecycleState.resumed ||
              state == AppLifecycleState.inactive)) {
        ref.read(relaySessionProvider.notifier).onNetworkChanged();
      }
    });

    ref.onDispose(() {
      _listener?.dispose();
      _connectivitySub?.cancel();
    });

    // A launch in the background (iOS wakes the app for a background refresh)
    // starts in a background state, and no later event reports it. The
    // platform tells the binding its initial state; it is null only before
    // the platform has reported one, as in tests.
    return WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
  }

  void _onStateChange(AppLifecycleState newState) {
    if (newState == AppLifecycleState.resumed) {
      // From `detached`, the binding turns iOS's `inactive` into `resumed`
      // then `inactive` in one dispatch. Act on a resume only once the
      // dispatch has settled on it. Publish it first: foreground listeners,
      // such as the channel directory's refresh, rely on hearing the resume
      // before the session does.
      Future.microtask(() {
        if (!ref.mounted || !isSettledResume()) return;
        state = AppLifecycleState.resumed;
        ref.read(relaySessionProvider.notifier).onAppResumed();
      });
      return;
    }
    state = newState;

    final session = ref.read(relaySessionProvider.notifier);
    switch (newState) {
      case AppLifecycleState.resumed:
        break; // Handled above, once settled.
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        session.onAppPaused();
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
        break; // Brief transition states — no action.
    }
  }
}

/// Whether the binding still reports `resumed`, after a `resumed` it
/// dispatched. From `detached`, a `resumed` can be a step on the way to
/// `inactive`, with the app not yet in front.
bool isSettledResume() =>
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

final appLifecycleProvider =
    NotifierProvider<AppLifecycleNotifier, AppLifecycleState>(
      AppLifecycleNotifier.new,
    );

/// Whether the app is in the foreground. Unlike [appLifecycleProvider], it
/// ignores `inactive`: pulling down Control Center or Notification Center, a
/// system alert or a glance at the app switcher passes through `inactive` and
/// back to `resumed` without leaving the foreground, and is not a resume.
class AppForegroundNotifier extends Notifier<bool> {
  @override
  bool build() {
    ref.listen(appLifecycleProvider, (_, next) {
      if (next != AppLifecycleState.inactive) {
        state = next == AppLifecycleState.resumed;
      }
    });
    return switch (ref.read(appLifecycleProvider)) {
      AppLifecycleState.resumed || AppLifecycleState.inactive => true,
      _ => false,
    };
  }
}

final appForegroundProvider = NotifierProvider<AppForegroundNotifier, bool>(
  AppForegroundNotifier.new,
);
