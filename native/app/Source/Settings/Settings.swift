//
//  Settings.swift
//  eqMac
//
//  Created by Romans Kisils on 24/04/2019.
//  Copyright © 2019 Romans Kisils. All rights reserved.
//

import Foundation
import Cocoa
import ServiceManagement
import LaunchAtLogin
import SwiftyUserDefaults
import ReSwift

enum IconMode: String, Codable {
  case dock = "dock"
  case statusBar = "statusBar"
  case both = "both"
  case neither = "neither"
}

extension IconMode {
  static let allValues = [
    dock.rawValue,
    statusBar.rawValue,
    both.rawValue,
    neither.rawValue
  ]
}

class Settings: StoreSubscriber {
  static var iconMode: IconMode = .both {
    didSet {
      let previousMode = oldValue
      let currentMode = self.iconMode
      let apply = {
        let showDockIcon = currentMode == .both || currentMode == .dock
        NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
        let showStatusBarIcon = currentMode == .both || currentMode == .statusBar
        UI.statusItem.item.isVisible = showStatusBarIcon

        let beforeWasInDock = previousMode == .both || previousMode == .dock
        if (beforeWasInDock && !showDockIcon && Application.ui != nil) {
          // Means the dock icon has disappeared and window would close
          UI.show()
        }

        if (!showStatusBarIcon && Application.store.state.ui.mode == .popover) {
          // Popover has nothing to attach to so need to go into Window mode
          Application.dispatchAction(UIAction.setMode(.window))
        }
      }

      if Thread.isMainThread {
        apply()
      } else {
        DispatchQueue.main.async(execute: apply)
      }
    }
  }

  init() {
    self.setupStateListener()
    ({
      Settings.iconMode = Application.store.state.settings.iconMode
    })()
  }

  typealias StoreSubscriberStateType = SettingsState
  private func setupStateListener () {
    Application.store.subscribe(self) { subscription in
      subscription.select { state in state.settings }
    }
  }

  func newState(state: SettingsState) {
    if (state.iconMode != Settings.iconMode) {
      Settings.iconMode = state.iconMode
    }
  }

  static var launchOnStartup: Bool {
    get {
      return LaunchAtLogin.isEnabled
    }
    set {
      LaunchAtLogin.isEnabled = newValue
    }
  }

  var launchOnStartup: Bool {
    get {
      return LaunchAtLogin.isEnabled
    }
    set {
      LaunchAtLogin.isEnabled = newValue
    }
  }
  
  deinit {
    Application.store.unsubscribe(self)
  }

}
