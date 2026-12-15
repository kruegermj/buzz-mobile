---
status: proposed
---

# Background work runs in the app's own Flutter engine

When iOS wakes the mobile app in the background, for example for a [quick send](../../CONTEXT.md#quick-send), the work runs in the app's normal Dart code, in the same Flutter engine the window uses. The app starts its engine when the process launches, so a cold background launch, with or without a window, runs `main()` before the intent's `perform()` asks Dart for anything. The engine stops when the window's scene disconnects, and work that arrives after that, before a new scene, starts a fresh one the same way. A quick send at a launch with no window still can't be answered there, because the quick send host doesn't mount while the app is detached, so it fails at its 20 s deadline, as on main.

A cold launch for a `BGAppRefreshTask`, where iOS launches a terminated app in the background for a pending refresh, reaches Dart the same way, and the refresh adopts that launch rather than adding to it. Once sign-in settles, startup connects the relay session and reads the channel list once, and the grace period would close the socket. The refresh holds the session so the socket stays open, waits for that connect and that read (and the unread catch-up the read starts), reports whether they succeeded, and then releases the session. A run that ends short of that, at its deadline, when iOS ends the task or when the app opens, disconnects at once, and an open replaces the refresh's socket as after any long absence. It opens no second socket, starts no second list read and publishes nothing itself, so the launch costs what it cost before; what the app queued to send still goes out as on any connect. The refresh needs a saved channel list: a cold launch with none skips, and startup is as it was, because a first list load that the task's deadline cut off would hold up the first open. A refresh waits only a few seconds for sign-in state, so a locked keychain ends it after those seconds rather than at its deadline. The same refresh also runs in an app iOS resumed from suspension, where it connects the session itself. A task that arrives after the scene's engine stopped completes as failed at once rather than start a new engine.

## Considered options

- **A second, lightweight engine for background work.** Rejected because it runs in its own isolate. While the app is also open, both would hold their own relay session and caches for the same community, for example its channel list and local pending messages, and could race, and avoiding that needs cross-engine coordination.
- **Reimplementing the background work natively.** Rejected because even a quick send needs the community's authenticated relay session, finding or opening the Bestie DM, and the same message tags the app writes. Duplicating that in Swift would have to stay wire-compatible with the Dart implementation.

## Consequences

A background launch still builds the widget tree, so background work can live in a widget that Home always builds and act through providers. It must not assume the app is in the foreground: once the app has been in the background past its grace period, the relay session has closed its socket, so background work reopens the session for its duration and then lets the background pause start over. A background wake pays the cost of starting the app's Dart code.
