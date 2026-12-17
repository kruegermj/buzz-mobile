import 'package:buzz/shared/widgets/reduce_motion.dart';
import 'dart:async';
import 'dart:math' as math;

import '../../shared/widgets/agent_navigation_icon.dart';
import '../../shared/widgets/buzz_navigation_metrics.dart';
import '../../shared/widgets/mobile_tab_footer_backdrop.dart';
import '../../shared/widgets/navigation_button_surface.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../shared/theme/theme.dart';
import '../../shared/theme/buzz_icons.dart';

enum MobileTab { messages, home, activity, agents, search }

/// The capsule's left-to-right tab order.
const _capsuleOrder = [
  MobileTab.activity,
  MobileTab.messages,
  MobileTab.agents,
];

// Three 56-point items keep the selection fill snug around each icon.
const _nativeTabWidth = 208.0;

// A Material tab inside the capsule's inset: the bar height less its padding.
const _tabWidth = 56.0;
const _tabHeight = mobileTabBarHeight - Grid.half * 2;
// UIKit insets the glass capsule by 20 points on each side.
const _navigationWidth = _nativeTabWidth - 40;

/// Activity, Messages and Agents tabs for the bottom bar or Duo rail.
class MessagesNavigationBar extends HookWidget {
  /// The narrowest a stretched bar gets while each of its three tabs keeps a
  /// full touch target.
  static const minStretchedWidth = kMinInteractiveDimension * 3 + Grid.half * 2;

  /// The height of the vertical tabs on the iOS Duo rail.
  static const railHeight = 170.0;

  const MessagesNavigationBar({
    super.key,
    required this.selectedTab,
    required this.selectTab,
    this.axis = Axis.horizontal,
    this.activityUnread = false,
    this.stretch = false,
    this.activityDestination = MobileTab.home,
    this.showSearch = false,
  });
  final bool showSearch;
  final MobileTab selectedTab;
  final MobileTab activityDestination;

  /// Fills the available width, spreading the tabs across it.
  final bool stretch;

  /// Marks the Activity tab while anything in it is unread.
  final bool activityUnread;
  final ValueChanged<MobileTab> selectTab;
  final Axis axis;

  @override
  Widget build(BuildContext context) {
    final visibleTab = selectedTab == MobileTab.home
        ? MobileTab.activity
        : selectedTab;
    final showDot = activityUnread && visibleTab != MobileTab.activity;
    final reduced = reduceMotionOf(context);
    final dotController = useAnimationController(
      initialValue: showDot ? 1 : 0,
      duration: BuzzMotion.selection,
    );
    useEffect(() {
      final target = showDot ? 1.0 : 0.0;
      if (reduced || defaultTargetPlatform == TargetPlatform.iOS) {
        dotController.value = target;
      } else {
        dotController.animateTo(target, curve: BuzzMotion.selectionCurve);
      }
      return null;
    }, [showDot, reduced]);
    final dotScale = useAnimation(dotController);
    void selectDestination(MobileTab tab) =>
        selectTab(tab == MobileTab.activity ? activityDestination : tab);
    final vertical = axis == Axis.vertical;
    Widget tab(
      String label,
      Widget icon,
      MobileTab destination, {
      bool badge = false,
    }) {
      final selected = visibleTab == destination;
      // Tapping the selected tab again returns it to its root.
      void select() {
        selectDestination(destination);
      }

      // The selected tab sits on a quiet neutral fill.
      final filled = switch (destination) {
        MobileTab.activity => 'inbox',
        MobileTab.messages => 'message-circle',
        _ => null,
      };
      final glyph = IconTheme.merge(
        data: IconThemeData(
          color: selected
              ? context.colors.onSurface
              : context.buzz.textNavigation,
        ),
        child: selected && filled != null
            ? SvgPicture.asset(
                'ios/Runner/Assets.xcassets/tabler-$filled-filled.imageset/icon.svg',
                width: buzzNavigationIconSize,
                height: buzzNavigationIconSize,
                colorFilter: ColorFilter.mode(
                  context.colors.onSurface,
                  BlendMode.srcIn,
                ),
              )
            : icon,
      );
      final item = _PressSpring(
        enabled: !reduceMotionOf(context),
        child: Semantics(
          label: label,
          selected: selected,
          button: true,
          onTap: select,
          child: InkWell(
            excludeFromSemantics: true,
            customBorder: const StadiumBorder(),
            // The sliding fill is the tap's feedback; a ripple under it would
            // be a second effect fighting the first.
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            onTap: select,
            // A rail turns each tab on its side: as tall as a bar tab is wide.
            child: SizedBox(
              width: vertical ? _tabHeight : (stretch ? null : _tabWidth),
              height: vertical ? _tabWidth : _tabHeight,
              child: Center(
                child: badge
                    ? Badge(
                        smallSize: Grid.xxs * dotScale,
                        backgroundColor: context.colors.primary,
                        child: glyph,
                      )
                    : glyph,
              ),
            ),
          ),
        ),
      );
      return stretch ? Expanded(child: item) : item;
    }

    if (vertical && defaultTargetPlatform == TargetPlatform.iOS) {
      return SizedBox(
        width: 50,
        height: railHeight,
        child: _IosHomeTabs(
          selected: visibleTab,
          onSelect: selectDestination,
          showSearch: showSearch,
          activityUnread: activityUnread,
          dotScale: dotScale,
          vertical: true,
        ),
      );
    }
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      if (stretch) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final width = math.min(constraints.maxWidth, iosTabBarMaxWidth);
            return SizedBox(
              width: width,
              height: 56,
              child: OverflowBox(
                alignment: Alignment.center,
                // UIKit insets the glass capsule by 20 points on each side.
                minWidth: width + 40,
                maxWidth: width + 40,
                child: _IosHomeTabs(
                  selected: visibleTab,
                  onSelect: selectDestination,
                  showSearch: showSearch,
                  dotScale: dotScale,
                  activityUnread: activityUnread,
                ),
              ),
            );
          },
        );
      }
      return SizedBox(
        width: _navigationWidth,
        height: 56,
        child: OverflowBox(
          alignment: Alignment.center,
          minWidth: _nativeTabWidth,
          maxWidth: _nativeTabWidth,
          child: _IosHomeTabs(
            selected: visibleTab,
            onSelect: selectDestination,
            showSearch: showSearch,
            activityUnread: activityUnread,
            dotScale: dotScale,
          ),
        ),
      );
    }
    final index = _capsuleOrder.indexOf(
      visibleTab == MobileTab.search ? MobileTab.agents : visibleTab,
    );
    return NavigationButtonSurface(
      capsule: true,
      floating: true,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.all(Grid.half),
          child: Stack(
            children: [
              Positioned.fill(
                child: AnimatedAlign(
                  alignment: vertical
                      ? AlignmentDirectional(
                          0,
                          -1 + 2 * index / (_capsuleOrder.length - 1),
                        )
                      : AlignmentDirectional(
                          -1 + 2 * index / (_capsuleOrder.length - 1),
                          0,
                        ),
                  duration: reduceMotionOf(context)
                      ? Duration.zero
                      : BuzzMotion.selection,
                  curve: BuzzMotion.selectionCurve,
                  child: FractionallySizedBox(
                    widthFactor: vertical ? 1 : 1 / _capsuleOrder.length,
                    heightFactor: vertical ? 1 / _capsuleOrder.length : 1,
                    child: Center(
                      child: SizedBox(
                        // Keep the old pill width inside the full tab target.
                        width: vertical ? double.infinity : Grid.xxl,
                        height: double.infinity,
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            shape: const StadiumBorder(),
                            color: context.buzz.affordanceFloatingSelected,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Flex(
                direction: axis,
                mainAxisSize: stretch ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  tab(
                    activityUnread ? 'Activity, unread items' : 'Activity',
                    const Icon(BuzzIcons.inbox300),
                    MobileTab.activity,
                    badge: dotScale > 0,
                  ),
                  tab(
                    'Messages',
                    const Icon(BuzzIcons.messageCircle),
                    MobileTab.messages,
                  ),
                  if (showSearch)
                    tab(
                      'Search',
                      const Icon(BuzzIcons.search),
                      MobileTab.search,
                    )
                  else
                    tab(
                      'Agents',
                      const AgentNavigationIcon(size: buzzNavigationIconSize),
                      MobileTab.agents,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _IosHomeTabs extends HookWidget {
  const _IosHomeTabs({
    required this.selected,
    required this.dotScale,
    required this.onSelect,
    required this.showSearch,
    this.vertical = false,
    this.activityUnread = false,
  });
  final bool showSearch;
  final double dotScale;
  final bool vertical;
  final bool activityUnread;
  final MobileTab selected;
  final ValueChanged<MobileTab> onSelect;

  @override
  Widget build(BuildContext context) {
    final bridge = useState<MethodChannel?>(null);
    final active = navigationPrimaryForeground(context).toARGB32();
    final inactive = navigationSecondaryForeground(context).toARGB32();
    final dot = context.colors.primary.toARGB32();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final appearance = {
      'selected': selected.name,
      'dark': dark,
      'vertical': vertical,
      'search': showSearch,
      'active': active,
      'inactive': inactive,
      'activityUnread': activityUnread,
      'dot': dot,
      'dotScale': dotScale,
    };

    final callback = useRef(onSelect)..value = onSelect;
    final latest = useRef(appearance)..value = appearance;
    useEffect(() {
      final channel = bridge.value;
      if (channel == null) return null;
      channel.setMethodCallHandler((call) async {
        if (call.method == 'selected') {
          switch (call.arguments) {
            case 'messages':
              callback.value(MobileTab.messages);
            case 'activity':
              callback.value(MobileTab.activity);
            case 'search':
              callback.value(MobileTab.search);
            case 'agents':
              callback.value(MobileTab.agents);
          }
          // UIKit highlights a tapped tab before Flutter decides, so a
          // refused switch has to move the highlight back.
          unawaited(
            WidgetsBinding.instance.endOfFrame.then((_) {
              if (context.mounted) {
                return channel.invokeMethod<void>('update', latest.value);
              }
            }),
          );
        }
      });
      return () => channel.setMethodCallHandler(null);
    }, [bridge.value]);
    useEffect(
      () {
        bridge.value?.invokeMethod<void>('update', appearance);
        return null;
      },
      [
        bridge.value,
        selected,
        active,
        inactive,
        dot,
        dark,
        activityUnread,
        dotScale,
      ],
    );
    return UiKitView(
      key: ValueKey(showSearch),
      viewType: 'buzz/home_tabs',
      creationParamsCodec: const StandardMessageCodec(),
      creationParams: appearance,
      onPlatformViewCreated: (id) =>
          bridge.value = MethodChannel('buzz/home_tabs/$id'),
    );
  }
}

/// Squeezes a tab slightly while pressed and springs it back on release, the
/// pill's press response in place of a ripple.
///
/// The squeeze is paint only: the tab's hit region keeps its full size, so a
/// tap near its edge still lands while it springs back. Only the primary
/// button squeezes, since a secondary press never activates the tab.
class _PressSpring extends HookWidget {
  const _PressSpring({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final pressed = useState(false);
    if (!enabled) return child;
    return Listener(
      onPointerDown: (event) =>
          pressed.value = event.buttons & kPrimaryButton != 0,
      onPointerUp: (_) => pressed.value = false,
      onPointerCancel: (_) => pressed.value = false,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: pressed.value ? 0.88 : 1),
        duration: BuzzMotion.selection,
        curve: BuzzMotion.pressCurve,
        builder: (context, scale, child) => Transform.scale(
          scale: scale,
          transformHitTests: false,
          child: child,
        ),
        child: child,
      ),
    );
  }
}
