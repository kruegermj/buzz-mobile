import Flutter
import UIKit

final class NativeHomeTabsFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  init(messenger: FlutterBinaryMessenger) { self.messenger = messenger }
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
  func create(withFrame frame: CGRect, viewIdentifier id: Int64, arguments args: Any?) -> FlutterPlatformView {
    if (args as? [String: Any])?["vertical"] as? Bool == true {
      return NativeRailTabs(frame: frame, id: id, arguments: args, messenger: messenger)
    }
    return NativeHomeTabs(frame: frame, id: id, arguments: args, messenger: messenger)
  }
}

private final class NativeHomeTabs: NSObject, FlutterPlatformView, UITabBarControllerDelegate {
  let host: HomeTabHost
  let channel: FlutterMethodChannel
  private var tabImages: [(item: UITabBarItem, outline: UIImage, filled: UIImage)] = []
  private let names: [String]

  init(frame: CGRect, id: Int64, arguments: Any?, messenger: FlutterBinaryMessenger) {
    let search = (arguments as? [String: Any])?["search"] as? Bool == true
    names = ["activity", "messages", search ? "search" : "agents"]
    host = HomeTabHost(frame: frame)
    channel = FlutterMethodChannel(name: "buzz/home_tabs/\(id)", binaryMessenger: messenger)
    super.init()
    let controller = host.tabs
    controller.mode = .tabBar
    controller.traitOverrides.horizontalSizeClass = .compact
    controller.viewControllers = zip(names, ["tray", "message.circle", search ? "magnifyingglass" : "agent"]).map { name, symbol in
      let page = UIViewController()
      page.view.backgroundColor = .clear
      let icon = NativeTabler.image(symbol, size: 24)
      let filled = homeTabFilledImage(name) ?? icon
      page.tabBarItem = UITabBarItem(title: nil, image: icon, selectedImage: filled?.withRenderingMode(.alwaysTemplate))
      if let icon, let filled { tabImages.append((page.tabBarItem, icon, filled)) }
      page.tabBarItem.accessibilityLabel = name.capitalized
      return page
    }
    controller.delegate = self
    update(arguments)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "update" else { result(FlutterMethodNotImplemented); return }
      self?.update(call.arguments)
      result(nil)
    }
  }

  private func update(_ arguments: Any?) {
    guard let values = arguments as? [String: Any] else { return }
    host.tabs.overrideUserInterfaceStyle = interfaceStyle(values)
    applyTabColors(values, to: host.tabs.tabBar, images: tabImages)
    let name = values["selected"] as? String
    if let name, let index = names.firstIndex(of: name), host.tabs.selectedIndex != index {
      host.tabs.selectedIndex = index
    }
    applyActivityDot(values, to: host.tabs.viewControllers?.map(\.tabBarItem) ?? [])
  }

  func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
    channel.invokeMethod("selected", arguments: names[tabBarController.selectedIndex])
  }

  func view() -> UIView { host }
  deinit { channel.setMethodCallHandler(nil) }
}

/// Matches the bar's glass to Flutter's theme, which can differ from the system's.
private func interfaceStyle(_ values: [String: Any]) -> UIUserInterfaceStyle {
  values["dark"] as? Bool == true ? .dark : .light
}

/// Colors the bar from Flutter's theme, which can differ from the system's.
private func applyTabColors(
  _ values: [String: Any], to bar: UITabBar,
  images: [(item: UITabBarItem, outline: UIImage, filled: UIImage)]
) {
  func color(_ key: String) -> UIColor? {
    guard let bits = (values[key] as? NSNumber)?.uint32Value else { return nil }
    return UIColor(red: CGFloat((bits >> 16) & 255) / 255, green: CGFloat((bits >> 8) & 255) / 255,
                   blue: CGFloat(bits & 255) / 255, alpha: CGFloat(bits >> 24) / 255)
  }
  guard let active = color("active"), let inactive = color("inactive") else { return }
  bar.tintColor = active
  bar.unselectedItemTintColor = inactive
  // The floating bar can override template tint for inactive items.
  for (item, outline, filled) in images {
    item.image = outline.withTintColor(inactive, renderingMode: .alwaysOriginal)
    item.selectedImage = filled.withTintColor(active, renderingMode: .alwaysOriginal)
  }
}

// UIKit owns the complete tab bar, including its glass, item hit targets and
// selection indicator. Flutter supplies the content for the selected tab.
private final class HomeTabHost: UIView {
  let tabs = UITabBarController()
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      tabs.willMove(toParent: nil)
      tabs.view.removeFromSuperview()
      tabs.removeFromParent()
      return
    }
    var responder: UIResponder? = self
    while let current = responder {
      if let parent = current as? UIViewController {
        parent.addChild(tabs)
        addSubview(tabs.view)
        tabs.view.backgroundColor = .clear
        tabs.didMove(toParent: parent)
        setNeedsLayout()
        break
      }
      responder = current.next
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard tabs.view.superview === self else { return }
    // Give the controller room for its normal bottom layout, then align the
    // system bar with this platform view's safe-area-adjusted slot.
    let height: CGFloat = 240
    tabs.view.frame = CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
    tabs.view.layoutIfNeeded()
    let bar = tabs.tabBar.convert(tabs.tabBar.bounds, to: self)
    // The system reserves a bottom inset inside the tab bar's own bounds.
    let frame = tabs.tabBar.items?.first?.accessibilityFrame ?? .zero
    let itemCenter = frame.isEmpty ? bar.midY - 10 : convert(frame, from: nil).midY
    tabs.view.frame.origin.y += bounds.midY - itemCenter
  }
}

// Rotate only the UIKit control. Its Flutter host and hit-test frame stay vertical.
private final class RailTabBarHost: UIView {
  let bar = UITabBar()

  override init(frame: CGRect) {
    super.init(frame: frame)
    bar.transform = CGAffineTransform(rotationAngle: .pi / 2)
    bar.tintColor = .label
    bar.unselectedItemTintColor = .secondaryLabel
    // The open display is regular width, where items would center at a fixed width.
    bar.traitOverrides.horizontalSizeClass = .compact
    addSubview(bar)
  }

  required init?(coder: NSCoder) { nil }

  // Centering below needs the window's screen for the item's hit frame.
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil { setNeedsLayout() }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // The floating tab bar includes a 20-point margin at each end.
    // UIKit also reserves a bottom inset, which rotates onto the side of the rail.
    let bottomInset: CGFloat = 22
    bar.bounds = CGRect(x: 0, y: 0, width: bounds.height + 40, height: bounds.width + bottomInset)
    bar.center = CGPoint(x: bounds.midX - bottomInset / 2, y: bounds.midY)
    bar.layoutIfNeeded()
    // The accessibility frame is in screen space, which is offset from the
    // window when Split View places the app on the right.
    if let window, let item = bar.items?.first, !item.accessibilityFrame.isEmpty {
      let hitFrame = convert(item.accessibilityFrame, from: window.screen.coordinateSpace)
      bar.center.x += bounds.midX - hitFrame.midX
    }
  }
}

private final class NativeRailTabs: NSObject, FlutterPlatformView, UITabBarDelegate {
  private let host: RailTabBarHost
  private let channel: FlutterMethodChannel
  private let names = ["activity", "messages", "agents"]
  private var tabImages: [(item: UITabBarItem, outline: UIImage, filled: UIImage)] = []

  init(frame: CGRect, id: Int64, arguments: Any?, messenger: FlutterBinaryMessenger) {
    host = RailTabBarHost(frame: frame)
    channel = FlutterMethodChannel(name: "buzz/home_tabs/\(id)", binaryMessenger: messenger)
    super.init()
    host.bar.items = names.enumerated().map { index, name in
      let outline = NativeTabler.image(["tray", "message.circle", "agent"][index], size: 24)
      let filled = homeTabFilledImage(name) ?? outline
      let item = UITabBarItem(title: nil, image: upright(outline), selectedImage: upright(filled))
      item.tag = index
      item.accessibilityLabel = name.capitalized
      // The Large Content Viewer shows the item outside the rotated bar.
      item.largeContentSizeImage = outline
      if let outline = upright(outline), let filled = upright(filled) {
        tabImages.append((item, outline, filled))
      }
      return item
    }
    host.bar.delegate = self
    update(arguments)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "update" else { result(FlutterMethodNotImplemented); return }
      self?.update(call.arguments)
      result(nil)
    }
  }

  private func upright(_ icon: UIImage?) -> UIImage? {
    guard let icon else { return nil }
    return UIGraphicsImageRenderer(size: icon.size).image { renderer in
      let ctx = renderer.cgContext
      ctx.translateBy(x: icon.size.width / 2, y: icon.size.height / 2)
      ctx.rotate(by: -.pi / 2)
      icon.draw(at: CGPoint(x: -icon.size.width / 2, y: -icon.size.height / 2))
    }.withRenderingMode(.alwaysTemplate)
  }

  private func update(_ arguments: Any?) {
    guard let values = arguments as? [String: Any] else { return }
    host.bar.overrideUserInterfaceStyle = interfaceStyle(values)
    applyTabColors(values, to: host.bar, images: tabImages)
    if let name = values["selected"] as? String, let index = names.firstIndex(of: name) {
      if index != host.bar.selectedItem?.tag { host.bar.selectedItem = host.bar.items?[index] }
    }
    applyActivityDot(values, to: host.bar.items ?? [], rotated: true)
  }

  func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
    channel.invokeMethod("selected", arguments: names[item.tag])
  }

  func view() -> UIView { host }
  deinit { channel.setMethodCallHandler(nil) }
}

/// Marks the Activity tab with a small dot, like the header bell had, while
/// anything in it is unread. Runs after the tab colors reset its images.
private func applyActivityDot(_ values: [String: Any], to items: [UITabBarItem], rotated: Bool = false) {
  guard let item = items.first else { return }
  let unread = values["activityUnread"] as? Bool == true
  item.accessibilityValue = unread ? "Unread items" : nil
  let scale = CGFloat((values["dotScale"] as? NSNumber)?.doubleValue ?? 0)
  guard scale > 0, let bits = (values["dot"] as? NSNumber)?.uint32Value else { return }
  let dot = UIColor(red: CGFloat((bits >> 16) & 255) / 255, green: CGFloat((bits >> 8) & 255) / 255,
                    blue: CGFloat(bits & 255) / 255, alpha: CGFloat(bits >> 24) / 255)
  item.image = item.image.map { dotted($0, color: dot, scale: scale, rotated: rotated) }
  item.selectedImage = item.selectedImage.map { dotted($0, color: dot, scale: scale, rotated: rotated) }
}

/// [rotated] icons are pre-turned for the rail's rotated bar, so the corner
/// that reads as top right on screen is the bitmap's top left.
private func dotted(_ icon: UIImage, color: UIColor, scale: CGFloat, rotated: Bool = false) -> UIImage {
  let radius = 4 * scale
  let ring = 2 * scale
  let centerX = rotated ? 4 : icon.size.width - 4
  let rect = CGRect(x: centerX - radius, y: 4 - radius, width: 2 * radius, height: 2 * radius)
  return UIGraphicsImageRenderer(size: icon.size).image { context in
    icon.draw(at: .zero)
    // Clear a ring so the dot reads apart from the inbox outline.
    context.cgContext.setBlendMode(.clear)
    context.cgContext.fillEllipse(in: rect.insetBy(dx: -ring, dy: -ring))
    context.cgContext.setBlendMode(.normal)
    color.setFill()
    context.cgContext.fillEllipse(in: rect)
  }.withRenderingMode(.alwaysOriginal)
}

/// Search and Agents keep their outlines when selected.
private func homeTabFilledImage(_ name: String) -> UIImage? {
  switch name {
  case "activity": return UIImage(named: "tabler-inbox-filled")
  case "messages": return UIImage(named: "tabler-message-circle-filled")
  default: return nil
  }
}
