//
//  Driver.swift
//  eqMac
//
//  Created by Roman Kisil on 30/10/2018.
//  Copyright © 2018 Roman Kisil. All rights reserved.
//

import Foundation
import AMCoreAudio
import CoreFoundation
import Version
import EmitterKit
import Shared

class Driver {
  static func check (_ completion: @escaping() -> Void) {
    if !Driver.isInstalled || !Driver.isCompatible {
      let isIncompatable = Driver.isInstalled && !Driver.isCompatible
      let message = isIncompatable ?
        "For unknown reason the version of Audio Driver needed for eqMac to work currently is not compatable. Try restarting your computer and run eqMac again. In that doesn't work, try re-installing eqMac from our website."
        : "For unknown reason the Audio Driver needed for eqMac to work currently is not installed. Try restarting your computer and run eqMac again. In that doesn't work, try re-installing eqMac from our website."
      let title = isIncompatable ? "The eqMac Audio Driver is Incompatable" : "The eqMac Audio Driver is not installed"
      Alert.withButtons(
        title: title,
        message: message,
        buttons: ["Restart Mac", "Re-install eqMac", "Quit"]
      ) { buttonPressed in
        switch NSApplication.ModalResponse(buttonPressed) {
          case .alertFirstButtonReturn:
            Application.restartMac()
            break
          case .alertSecondButtonReturn:
            NSWorkspace.shared.open(Constants.WEBSITE_URL)
          default: break
        }
        return Application.quit()
      }
    } else {
      completion()
    }
  }

  private static var showChecks: Int = 0
  private static let showCheckQueue = DispatchQueue(label: "check-driver-shown", qos: .userInteractive)

  static func show (_ completion: @escaping() -> Void, onFailure: (() -> Void)? = nil) {
    if (hidden) {
      shown = true
      showCheckQueue.async {
        showChecks = 0
        showCheckQueue.asyncAfter(deadline: .now() + .milliseconds(500)) {
          waitAndCheckForShown(completion, onFailure: onFailure)
        }
      }
    } else {
      DispatchQueue.main.async {
        completion()
      }
    }
  }

  private static func waitAndCheckForShown (_ completion: @escaping() -> Void, onFailure: (() -> Void)? = nil) {
    showChecks += 1
    if (device == nil) {
      if (showChecks > 5) {
        DispatchQueue.main.async {
          onFailure?()
          failedToShowPrompt()
        }
        return
      }
      showCheckQueue.asyncAfter(deadline: .now() + .milliseconds(500)) {
        waitAndCheckForShown(completion, onFailure: onFailure)
      }
      return
    }
    DispatchQueue.main.async {
      completion()
    }
  }

  private static func failedToShowPrompt () {
    DispatchQueue.main.async {
      Alert.confirm(
        title: "Driver failed to activate", message: "Unfortunately the audio driver has failed to active. You can restart eqMac and try again or quit.", okText: "Try again", cancelText: "Quit") { restart in
        if restart {
          return Application.restart()
        } else {
          return Application.quit()
        }
      }
    }
  }

  static var pluginId: AudioObjectID? {
    return AudioDevice.lookupIDByPluginBundleID(by: DRIVER_BUNDLE_ID)
  }
  
  static var isInstalled: Bool {
    get {
      return self.device != nil || self.pluginId != nil
    }
  }

  static var name: String {
    get {
      return device?.name ?? ""
    }
    set {
      guard let device = Driver.device else { return }
      let size = Memory.sizeof(CFString.self)
      var name = newValue as CFString
      var address = EQMDeviceCustom.addresses.name
      checkErr(AudioObjectSetPropertyData(device.id, &address, 0, nil, size, &name))
    }
  }

  static var latency: UInt32 {
    get {
      return Driver.device?.latency(direction: .playback) ?? 0
    }
    set {
      guard let device = Driver.device else { return }
      let size = Memory.sizeof(CFNumber.self)

      var newLatency = Int32(clamping: newValue)
      var latency: CFNumber = CFNumberCreate(kCFAllocatorDefault, CFNumberType.sInt32Type, &newLatency)
      var address = EQMDeviceCustom.addresses.latency

      checkErr(AudioObjectSetPropertyData(device.id, &address, 0, nil, size, &latency))
    }
  }

  static var shown: Bool {
    get {
      guard let device = Driver.device else { return false }
      var size: UInt32 = UInt32(MemoryLayout<CFBoolean>.size)
      var shownBool = kCFBooleanFalse
      var address = EQMDeviceCustom.addresses.shown

      let err = AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &shownBool)
      if err == noErr, let value = shownBool {
        return CFBooleanGetValue(value)
      }

      // Workaround around a bug in the Driver where it wasn't aware of address
      return device.canBeDefaultDevice(direction: .playback)
    }
    set {
      guard let device = Driver.device else { return }

      let size: UInt32 = UInt32(MemoryLayout<CFBoolean>.size)
      var shownBool: CFBoolean = newValue.cfBooleanValue
      var address = EQMDeviceCustom.addresses.shown

      checkErr(AudioObjectSetPropertyData(device.id, &address, 0, nil, size, &shownBool))
    }
  }
  
  static var installedVersion: Version {
    guard let device = Driver.device else { return .null }
    var size: UInt32 = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var versionRef: Unmanaged<CFString>? = nil
    var address = EQMDeviceCustom.addresses.version

    let err = AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &versionRef)
    checkErr(err)

    guard err == noErr, let verCF = versionRef?.takeRetainedValue() else { return .null }
    let verStr = verCF as String
    return Version(tolerant: verStr) ?? .null
  }
  
  static var isCompatible: Bool {
    let compatibleRange = Constants.DRIVER_MINIMUM_VERSION ..< Version(2, 0, 0)
    return compatibleRange.contains(installedVersion)
  }
  
  static var hidden: Bool {
    get { return !shown }
    set { shown = !newValue }
  }
  
  static var device: AudioDevice? {
    return AudioDevice.lookup(by: Constants.DRIVER_DEVICE_UID)
  }
  
}

