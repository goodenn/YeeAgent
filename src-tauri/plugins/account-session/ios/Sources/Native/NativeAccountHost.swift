import SwiftUI
import UIKit
import WebKit

/// One child of the existing Tauri controller, never a new window or a modal.
@MainActor
final class NativeAccountHost: NSObject, UIGestureRecognizerDelegate {
  private let model: NativeAccountListModel
  private weak var manager: WKWebView?
  private var controller: UIHostingController<NativeAccountList>?
  private var mounting: Task<Void, Never>?
  private var back: UILongPressGestureRecognizer?
  private var enabled = UserDefaults.standard.bool(forKey: "native_ui_enabled")
  private var background = false

  init(bridge: NativeAccountBridge) {
    model = NativeAccountListModel(bridge)
    super.init()
  }

  func attach(_ web: WKWebView) {
    guard enabled else { return }
    if manager !== web {
      unmount()
      manager = web
    }
    resume()
  }

  func resume() {
    guard enabled, UIApplication.shared.applicationState == .active else { return }
    let returning = background
    background = false
    if controller != nil {
      if returning { model.start() }
      return
    }
    guard mounting == nil, let manager else { return }
    // load(webview:) can precede attachment to the Tauri view hierarchy.
    mounting = Task { @MainActor [weak self, weak manager] in
      for _ in 0..<20 {
        guard let self, let manager, self.enabled, !Task.isCancelled else { return }
        if self.mountIfVisible(manager) { return }
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      }
      self?.mounting = nil
      self?.enabled = false // don't cover a manager the user has begun interacting with
    }
  }

  func connected() {
    if enabled && !background && controller != nil { model.start() }
  }

  func suspend() {
    background = true
    mounting?.cancel()
    mounting = nil
    model.stop()
  }

  private func mountIfVisible(_ web: WKWebView) -> Bool {
    guard controller == nil, manager === web, !background,
          let window = web.window, window.isKeyWindow, !window.isHidden,
          window.windowScene?.activationState == .foregroundActive,
          let parent = window.rootViewController, parent.presentedViewController == nil,
          let surface = parent.viewIfLoaded, surface.window === window,
          surface !== web, web.isDescendant(of: surface), !web.isHidden,
          !surface.bounds.isEmpty, !surface.isHidden else { return false }
    let root = NativeAccountList(model: model, manage: { [weak self] in self?.manageTemporarily() },
                                 leave: { [weak self] in self?.useManager(disablePreview: true) })
    let host = UIHostingController(rootView: root)
    parent.addChild(host)
    host.view.frame = surface.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    host.view.backgroundColor = .systemGroupedBackground
    web.endEditing(true)
    web.isHidden = true
    surface.addSubview(host.view)
    host.didMove(toParent: parent)
    controller = host
    mounting = nil
    model.start()
    return true
  }

  // This is a temporary change of visible surface, not an unsubscribe. A user
  // can reorder accounts in the manager and inspect the same live feed again.
  private func manageTemporarily() {
    guard let web = manager, let controller, back == nil else { return }
    let gesture = UILongPressGestureRecognizer(target: self, action: #selector(returnToList(_:)))
    gesture.numberOfTouchesRequired = 2
    gesture.minimumPressDuration = 1
    gesture.delegate = self
    web.addGestureRecognizer(gesture)
    back = gesture
    controller.view.isHidden = true
    web.isHidden = false
    UIAccessibility.post(notification: .screenChanged, argument: web)
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                         shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
    gestureRecognizer === back
  }

  @objc private func returnToList(_ gesture: UILongPressGestureRecognizer) {
    guard enabled, gesture === back, gesture.state == .began, let web = manager,
          let controller, controller.parent?.presentedViewController == nil else { return }
    removeGesture()
    web.endEditing(true)
    web.isHidden = true
    controller.view.isHidden = false
    UIAccessibility.post(notification: .screenChanged, argument: controller.view)
  }

  private func removeGesture() {
    if let back { back.view?.removeGestureRecognizer(back) }
    back = nil
  }

  func useManager(disablePreview: Bool = false) {
    // Notifications win even before the first attach/install or during resume.
    enabled = false
    if disablePreview { UserDefaults.standard.set(false, forKey: "native_ui_enabled") }
    unmount()
  }

  private func unmount() {
    mounting?.cancel()
    mounting = nil
    removeGesture()
    model.stop()
    guard let controller else { return }
    if let modal = controller.presentedViewController, modal.presentingViewController === controller {
      modal.dismiss(animated: false)
    }
    controller.willMove(toParent: nil)
    controller.view.removeFromSuperview()
    controller.removeFromParent()
    self.controller = nil
    manager?.isHidden = false
  }
}
