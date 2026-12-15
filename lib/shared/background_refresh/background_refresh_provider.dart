import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../features/age_gate/age_signal_provider.dart';
import '../../features/channels/channels_provider.dart';
import '../auth/auth.dart';
import '../channels/channel_list_snapshot.dart';
import '../relay/relay.dart';
import 'background_refresh.dart';

/// Lets iOS refresh the app in the background. Listen to it from app start:
/// iOS may launch the app in the background just for a refresh, and no later
/// frame may come to rebuild the widget that listens.
///
/// Runs the refresh the app already does when its session connects, in an app
/// with a saved channel list that iOS resumed or launched in the background.
/// On a launch it joins the connect and list read the app's own startup
/// makes. It only reads: what the app queued to send goes out as it does on
/// any connect.
final backgroundRefreshProvider = Provider<void>((ref) {
  if (defaultTargetPlatform != TargetPlatform.iOS) return;
  final refresh = ref.read(backgroundRefreshRunProvider);
  ref.onDispose(detachBackgroundRefresh);
  unawaited(attachBackgroundRefresh(refresh));
});

/// The refresh [backgroundRefreshProvider] hands iOS's tasks to, wired to the
/// app's session and channel list.
final backgroundRefreshRunProvider = Provider<BackgroundRefresh>((ref) {
  final run = BackgroundRefresh(
    holdSession: (maxHold) {
      final session = ref.read(relaySessionProvider.notifier);
      final release = session.holdForBackgroundWork(maxHold, keepSocket: false);
      return ({disconnect = false}) {
        // What a cut-off run's own list read, or the launch's that its hold
        // kept going, would still send has no one waiting for it, so it stops
        // with the run, unless another hold still keeps the socket.
        if (ref.exists(channelsProvider)) {
          ref
              .read(channelsProvider.notifier)
              .endBackgroundRun(
                retire: disconnect && session.backgrounded,
                lastHold: session.backgroundWorkHolds == 1,
              );
        }
        release(disconnect: disconnect);
      };
    },
    prepare: () async {
      // The session is rebuilt when either finishes loading, which forgets
      // that it is in the background, so wait for both first. A launch in the
      // background can find them failing or locked, and they then retry until
      // the run's deadline, so a run gives up on them sooner.
      Future<AuthState> signIn() async {
        final auth = await ref.read(authProvider.future);
        await ref.read(activeCommunityProvider.future);
        return auth;
      }

      final AuthState auth;
      try {
        auth = await signIn().timeout(_signInWait);
      } on TimeoutException {
        return false;
      }
      if (auth.status != AuthStatus.authenticated) return false;
      // The app never connects an age-restricted session.
      if (ref.read(ageSignalProvider) == AgeSignalState.restricted) {
        return false;
      }
      // A first list load is left for the app's first open: one that a grant
      // ended unfinished would hold that open up.
      return _hasList(ref);
    },
    connect: (timeout) {
      final channels = ref.read(channelsProvider.notifier);
      channels.beginBackgroundRun();
      return ref
          .read(relaySessionProvider.notifier)
          .connectForBackgroundWork(
            timeout: timeout,
            onConnect: channels.noteBackgroundRunConnecting,
          );
    },
    refresh: (stopped) => _refreshList(ref, stopped),
  );
  // Opening the app ends a run: the refresh the app does on open takes over.
  ref.listen(appForegroundProvider, (_, foreground) {
    if (foreground) run.appOpened();
  });
  return run;
});

/// How long a run waits for sign-in state, which a locked keychain holds up.
const _signInWait = Duration(seconds: 5);

/// Whether a channel list is loaded or saved for the current identity and
/// relay. Reads the saved copy directly when the list was never built, so a
/// run that skips builds nothing.
bool _hasList(Ref ref) {
  if (ref.exists(channelsProvider)) {
    return ref.read(channelsProvider.notifier).hasList;
  }
  final pubkey = ref.read(myPubkeyProvider)?.toLowerCase();
  if (pubkey == null) return false;
  final storage = ref.read(channelListSnapshotStorageProvider);
  return storage?.read(pubkey, ref.read(relayConfigProvider).baseUrl) != null;
}

/// Waits for the background list reads and their unread catch-up, and
/// returns whether both succeeded. The cached list and the last connection's
/// settled unread history are already there.
Future<bool> _refreshList(Ref ref, bool Function() stopped) async {
  await ref.read(channelsProvider.future);
  if (stopped()) return false;
  final channels = ref.read(channelsProvider.notifier);
  final listed = await channels.settleListForBackgroundWork(stopped: stopped);
  if (!listed || stopped()) return false;
  await channels.waitForUnreadCatchUp();
  return !ref.read(unreadHistoryIncompleteProvider);
}
