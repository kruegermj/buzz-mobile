import 'package:buzz/app.dart';
import 'package:buzz/features/age_gate/age_signal_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:buzz/shared/theme/theme_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_relay.dart';

/// The whole app, from `App()` down, signed in to an in-memory relay.
///
/// Nothing between the root widget and the relay session is replaced: tabs,
/// routes, providers, read state and the outbox are the shipped ones. Only
/// the process boundary is fake (websocket, HTTP, preferences, age signal).
/// A journey says what a teammate does on the relay and what the person
/// holding the phone taps, then reads the screen the way a screen reader
/// would.
class AppJourney {
  AppJourney._(this.tester, this._prefs, this.relay);

  final WidgetTester tester;
  final SharedPreferences _prefs;
  FakeRelay relay;
  SemanticsHandle? _semantics;

  /// The phone's own preferences, for saving state only this phone holds.
  SharedPreferences get prefs => _prefs;

  /// A signed-in phone whose community has [channels] (id to name), all
  /// joined and all read. Channels in [private] are private, the rest public.
  /// [beforeLaunch] runs once the channels exist and before the first launch,
  /// to set up what the relay already holds.
  static Future<AppJourney> start(
    WidgetTester tester, {
    required Map<String, String> channels,
    Set<String> private = const {},
    void Function(AppJourney app)? beforeLaunch,
    bool useSavedCommunities = false,
  }) async {
    SharedPreferences.setMockInitialValues({'inbox.optionsTip.v2': true});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final journey = AppJourney._(
      tester,
      await SharedPreferences.getInstance(),
      FakeRelay(),
    );
    for (final MapEntry(key: id, value: name) in channels.entries) {
      journey.relay.seed([
        journey.relay.sign(
          kind: 39002,
          tags: [
            ['d', id],
            ['p', journey.relay.pubkey],
          ],
        ),
        journey.relay.sign(
          kind: 39000,
          tags: [
            ['d', id],
            ['name', name],
            ['t', 'stream'],
            [private.contains(id) ? 'private' : 'public'],
          ],
        ),
      ]);
    }
    beforeLaunch?.call(journey);
    await journey.launch(useSavedCommunities: useSavedCommunities);
    return journey;
  }

  /// Cold-starts the app.
  Future<void> launch({bool useSavedCommunities = false}) async {
    _semantics ??= tester.ensureSemantics();
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          if (useSavedCommunities) ...[
            relaySessionProvider.overrideWith(() => relay.session),
            // Each saved community's relay signs its member lists with its
            // own key, as NIP-11 `self` would say.
            relaySignerProvider.overrideWith((ref) async {
              final host = Uri.parse(
                ref.watch(relayConfigProvider.select((c) => c.baseUrl)),
              ).host;
              return (relay.otherHosts[host] ?? relay).relayKeys.public;
            }),
          ] else
            ...relay.overrides,
          savedPrefsProvider.overrideWithValue(_prefs),
          ageSignalProvider.overrideWith(_AllowedAge.new),
        ],
        child: const App(),
      ),
    );
    await settle();
  }

  /// Kills the app. The relay keeps everything it stored and the phone keeps
  /// its preferences, as after a real force quit; [launch] starts it again.
  Future<void> quit() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await settle();
    _semantics?.dispose();
    _semantics = null;
    final next = FakeRelay(keys: relay.keys, relayKeys: relay.relayKeys)
      ..seed(relay.stored);
    relay = next;
  }

  /// Lets the app finish what it is doing, in fake time.
  Future<void> settle([Duration time = const Duration(seconds: 3)]) async {
    const step = Duration(milliseconds: 100);
    for (var spent = Duration.zero; spent < time; spent += step) {
      await tester.pump(step);
    }
  }

  int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// A teammate posts [text] in [channel]. With [replyTo] it is a thread
  /// reply; with [mentionsMe] it mentions the person holding the phone.
  /// While [offline], the relay stores it but the phone cannot hear it.
  NostrEvent teammatePosts(
    String channel,
    String text, {
    NostrEvent? replyTo,
    bool mentionsMe = false,
    bool offline = false,
  }) {
    _clock += 1;
    final event = relay.sign(
      kind: EventKind.streamMessage,
      content: text,
      createdAt: _now + _clock,
      tags: [
        ['h', channel],
        if (mentionsMe) ['p', relay.pubkey],
        if (replyTo != null) ...[
          ['e', replyTo.id, '', 'root'],
          ['e', replyTo.id, '', 'reply'],
        ],
      ],
    );
    offline ? relay.seed([event]) : relay.deliver(event);
    return event;
  }

  var _clock = 0;

  /// Taps the bottom tab named [name], whatever badge its label carries.
  Future<void> openTab(String name) async {
    await tester.tap(find.bySemanticsLabel(RegExp('^$name(,|\$)')).last);
    await settle();
  }

  Future<void> tapText(String text) async {
    await tester.tap(find.text(text).first);
    await settle();
  }

  Future<void> back() async {
    await tester.pageBack();
    await settle();
  }

  /// Types [text] into the open conversation and sends it.
  Future<void> send(String text) async {
    if (find.byType(TextField).evaluate().isEmpty) {
      await tester.tap(find.text('Message'));
      await settle(const Duration(seconds: 1));
    }
    await tester.enterText(find.byType(TextField), text);
    await settle(const Duration(seconds: 1));
    await tester.tap(find.byIcon(BuzzIcons.arrowUp));
    await tester.pump();
  }

  /// Everything a screen reader could read on the current screen.
  List<String> get screen {
    final out = <String>[];
    void visit(SemanticsNode node) {
      if (!node.isInvisible) {
        final data = node.getSemanticsData();
        if (data.label.isNotEmpty) {
          out.add(
            data.value.isEmpty ? data.label : '${data.label}: ${data.value}',
          );
        }
      }
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(
      tester
          .binding
          .renderViews
          .single
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!,
    );
    return out;
  }

  /// Whether a screen reader would read [text] somewhere on this screen.
  bool sees(String text) => screen.any((label) => label.contains(text));

  /// Fails unless a screen reader would read every one of [texts].
  void expectSees(List<String> texts) {
    for (final text in texts) {
      expect(sees(text), isTrue, reason: '"$text" is not on $screen');
    }
  }

  /// What the list announces beside each conversation that wants attention,
  /// for example `{'general': 'Unread'}`. Read conversations are absent.
  Map<String, String> get badges => {
    for (final label in screen)
      if (label.split(': ') case [final name, final state]) name: state,
  };

  /// What the app user published to the relay, by kind.
  Iterable<NostrEvent> sent(int kind) =>
      relay.published.where((event) => event.kind == kind);
}

class _AllowedAge extends AgeSignalNotifier {
  @override
  AgeSignalState build() => AgeSignalState.allowed;

  @override
  Future<void> request() async {}
}
