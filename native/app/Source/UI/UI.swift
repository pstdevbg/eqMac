//
//  UI.swift
//  eqMac
//
//  Created by Roman Kisil on 24/12/2018.
//  Copyright © 2018 Roman Kisil. All rights reserved.
//

import Foundation
import ReSwift
import Cocoa
import EmitterKit
import SwiftyUserDefaults
import WebKit
import Zip
import Shared

enum UIMode: String, Codable {
  case window = "window"
  case popover = "popover"
}

extension UIMode {
  static let allValues = [
    window.rawValue,
    popover.rawValue
  ]
}

class UI: StoreSubscriber {
  static var state: UIState {
    return Application.store.state.ui
  }

  static var minHeight: Double {
    return state.minHeight * scale
  }
  
  static var minWidth: Double {
    return state.minWidth * scale
  }
  
  static var maxHeight: Double {
    var maxHeight = (state.maxHeight ?? 4000) * scale
    if (maxHeight < minHeight) {
      maxHeight = minHeight
    }
    return maxHeight
  }
  
  static var maxWidth: Double {
    var maxWidth = (state.maxWidth ?? 4000) * scale
    if (maxWidth < minWidth) {
      maxWidth = minWidth
    }
    return maxWidth
  }

  static var height: Double {
    get {
      return window.height
    }
    set {
      window.height = newValue
    }
  }

  static var width: Double {
    get {
      return window.width
    }
    set {
      window.width = newValue
    }
  }

  static var scale: Double {
    return state.scale
  }

  static var minSize: NSSize {
    return NSSize(
      width: minWidth,
      height: minHeight
    )
  }

  static var maxSize: NSSize {
    if isResizable {
      return NSSize(
        width: maxWidth,
        height: maxHeight
      )
    } else {
      return minSize
    }
  }

  static var isResizable: Bool {
    return state.resizable
  }
  
  static func unarchiveZip () {
    // Unpack Archive
    let fs = FileManager.default
    let supportPath = Application.supportPath

    // Always use the UI bundled with this build
    guard let bundleUIZipPath = Bundle.main.url(forResource: "ui", withExtension: "zip", subdirectory: "Embedded") else {
      Console.log("Failed to locate bundled ui.zip")
      return
    }

    let stagingPath = supportPath.appendingPathComponent("ui-staging", isDirectory: true)
    defer {
      try? fs.removeItem(at: localZipPath)
      if fs.fileExists(atPath: stagingPath.path) {
        try? fs.removeItem(at: stagingPath)
      }
    }

    do {
      try fs.createDirectory(at: supportPath, withIntermediateDirectories: true, attributes: nil)

      // Clean up stale ui-*.zip archives left in Application Support
      if let items = try? fs.contentsOfDirectory(at: supportPath, includingPropertiesForKeys: nil) {
        for item in items where item.lastPathComponent.hasPrefix("ui-") && item.pathExtension == "zip" {
          try? fs.removeItem(at: item)
        }
      }

      if fs.fileExists(atPath: stagingPath.path) {
        try fs.removeItem(at: stagingPath)
      }
      try fs.createDirectory(at: stagingPath, withIntermediateDirectories: true, attributes: nil)

      try? fs.removeItem(at: localZipPath)
      try fs.copyItem(at: bundleUIZipPath, to: localZipPath)
      try Zip.unzipFile(localZipPath, destination: stagingPath, overwrite: true, password: nil)

      // Atomically replace localPath so stale hashed bundles don't accumulate and localPath is never left missing
      if fs.fileExists(atPath: localPath.path) {
        _ = try fs.replaceItemAt(localPath, withItemAt: stagingPath)
      } else {
        try fs.moveItem(at: stagingPath, to: localPath)
      }
    } catch {
      Console.log("Failed to unarchive UI: \(error.localizedDescription)")
    }
  }
  
  static var localZipPath: URL {
    return Application.supportPath.appendingPathComponent(
      "ui-\(Application.version) (Local).zip",
      isDirectory: false
    )
  }
  
  static var localPath: URL {
    return Application.supportPath.appendingPathComponent("ui")
  }
  
  static let statusItem = StatusItem()

  static let storyboard = NSStoryboard(name: "Main", bundle: Bundle.main)

  static var windowController: NSWindowController = (
    storyboard.instantiateController(
      withIdentifier: "EQMWindowController"
    ) as! NSWindowController)
  static var window: Window = (windowController.window! as! Window)

  static var viewController = (
    storyboard.instantiateController(
      withIdentifier: "EQMViewController"
    ) as! ViewController)


  static var cachedIsShown: Bool = false
  static var isShownChanged = Event<Bool>()

  static var isShown: Bool {
    return window.isShown
  }

  static func updateIsShown (_ shown: Bool? = nil) {
    let current = shown ?? UI.isShown
    if UI.cachedIsShown != current {
      UI.cachedIsShown = current
      UI.isShownChanged.emit(current)
    }
  }
  
  static var mode: UIMode = .window {
    willSet {
      DispatchQueue.main.async {
        window.becomeFirstResponder()
        if (!duringInit) {
          show()
        }
      }
    }
  }

  static var alwaysOnTop = false {
    didSet {
      DispatchQueue.main.async {
        if alwaysOnTop {
          window.level = .floating
        } else {
          window.level = .normal
        }
      }
    }
  }
  
  static var canHide: Bool {
    get {
      return window.canHide
    }
    set {
      window.canHide = newValue
    }
  }
  
  static func toggle () {
    DispatchQueue.main.async {
      if isShown {
        close()
      } else {
        show()
      }
    }
  }
  
  static func show () {
    DispatchQueue.main.async {
      if mode == .popover {
        // If mode is Popover move the window below the status item, clamped to the active screen's visible frame
        if let buttonWindow = statusItem.item.button?.window {
          let frame = buttonWindow.frame
          var point = frame.origin
          point.x = point.x - window.frame.width / 2 + frame.width / 2
          point.y = frame.origin.y - window.frame.height - 10

          let screen = buttonWindow.screen
            ?? NSScreen.screens.first(where: { $0.frame.intersects(frame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
          if let visibleFrame = screen?.visibleFrame {
            if window.frame.width <= visibleFrame.width {
              point.x = min(max(point.x, visibleFrame.minX), visibleFrame.maxX - window.frame.width)
            } else {
              point.x = visibleFrame.minX
            }
            if window.frame.height <= visibleFrame.height {
              point.y = min(max(point.y, visibleFrame.minY), visibleFrame.maxY - window.frame.height)
            } else {
              point.y = visibleFrame.maxY - window.frame.height
            }
          }

          window.setFrameOrigin(point)
        }
      }

      window.show()
      NSApp.activate(ignoringOtherApps: true)
      UI.updateIsShown(true)
    }
  }
  
  static func close () {
    DispatchQueue.main.async {
      window.close()
      NSApp.hide(self)
      UI.updateIsShown(false)
    }
  }

  static func hide () {
    DispatchQueue.main.async {
      if mode == .popover {
        close()
      } else {
        window.performMiniaturize(nil)
      }
    }
  }
  
  // Instance
  static var statusItemClickedListener: EventListener<Void>!
  static var bridge: Bridge!

  static var duringInit = true
  init (_ completion: @escaping () -> Void) {
    DispatchQueue.main.async {
      func setup () {
        ({
          UI.mode = Application.store.state.ui.mode
          UI.alwaysOnTop = Application.store.state.ui.alwaysOnTop
          UI.width = Application.store.state.ui.width
          UI.height = Application.store.state.ui.height
          UI.statusItem.iconType = Application.store.state.ui.statusItemIconType
        })()

        UI.window.contentViewController = UI.viewController

        // Set window position to where it was last time, in case that position is not available anymore - reset.
        if var windowPosition = Application.store.state.ui.windowPosition {
          var withinBounds = false
          for screen in NSScreen.screens {
            if NSPointInRect(windowPosition, screen.frame) {
              withinBounds = true
              break
            }
          }
          if (!withinBounds) {
            if let mainScreen = NSScreen.screens.first {
              let screenSize = mainScreen.frame.size
              windowPosition.x = screenSize.width / 2 - CGFloat(UI.width / 2)
              windowPosition.y = screenSize.height / 2 - CGFloat(UI.height / 2)
            } else {
              windowPosition.x = 0
              windowPosition.y = 0
            }
          }
          UI.window.position = windowPosition
          Application.dispatchAction(UIAction.setWindowPosition(windowPosition))
        }

        UI.close()
        
        self.setupStateListener()
        UI.setupBridge()
        UI.setupListeners()
        UI.load()

        UI.updateIsShown()
        completion()
        Async.delay(1000) {
          UI.duringInit = false
        }
      }

      if (!UI.viewController.isViewLoaded) {
        UI.viewController.loaded.once {
          setup()
        }
        let _ = UI.viewController.view
      } else {
        setup()
      }


    }

  }
  
  static func reload () {
    viewController.webView.reload()
  }
  
  static func setupBridge () {
    bridge = Bridge(webView: viewController.webView)
  }
  
  // MARK: - State
  public typealias StoreSubscriberStateType = UIState
  
  private func setupStateListener () {
    Application.store.subscribe(self) { subscription in
      subscription.select { state in state.ui }
    }
  }
  
  func newState(state: UIState) {
    DispatchQueue.main.async {
      if (state.mode != UI.mode) {
        UI.mode = state.mode
      }
      if (state.alwaysOnTop != UI.alwaysOnTop) {
        UI.alwaysOnTop = state.alwaysOnTop
      }
      if (state.statusItemIconType != UI.statusItem.iconType) {
        UI.statusItem.iconType = state.statusItemIconType
      }

      if (state.height != UI.height && state.fromUI) {
        UI.height = state.height
      }

      if (state.width != UI.width && state.fromUI) {
        UI.width = state.width
      }

      UI.checkFixWindowSize()

    }
  }

  private static func checkFixWindowSize () {
    if (UI.height < Double(UI.minSize.height)) {
      UI.height = Double(UI.minSize.height)
    }

    if (UI.height > Double(UI.maxSize.height)) {
      UI.height = Double(UI.maxSize.height)
    }

    if (UI.width < Double(UI.minSize.width)) {
      UI.width = Double(UI.minSize.width)
    }

    if (UI.width > Double(UI.maxSize.width)) {
      UI.width = Double(UI.maxSize.width)
    }
  }
  
  private static func setupListeners () {
    statusItemClickedListener = statusItem.clicked.on {_ in
      toggle()
    }
  }
  
  static var hasLoaded = false
  static var loaded = Event<Void>()
  
  static func whenLoaded (_ completion: @escaping () -> Void) {
    if hasLoaded { return completion() }
    loaded.once {
      completion()
    }
  }
  
  private static func load () {
    hasLoaded = false
    
    func startUILoad (_ url: URL) {
      DispatchQueue.main.async {
        viewController.load(url)
      }
    }

    func loadLocal () {
      Console.log("Loading Local UI")
      unarchiveZip()
      let url = URL(string: "\(localPath)/index.html")!
      startUILoad(url)
    }

    loadLocal()
  }

  deinit {
    Application.store.unsubscribe(self)
  }
}
