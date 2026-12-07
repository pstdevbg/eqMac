//
//  Volume.swift
//  eqMac
//
//  Created by Roman Kisil on 14/05/2018.
//  Copyright © 2018 Roman Kisil. All rights reserved.
//

import Foundation
import ReSwift
import EmitterKit
import AMCoreAudio
import AVFoundation

class Volume: StoreSubscriber {
  var state: VolumeState {
    return Application.store.state.volume
  }

  // MARK: - Events
  static var gainChanged = EmitterKit.Event<Double>()
  static var balanceChanged = EmitterKit.Event<Double>()
  static var mutedChanged = EmitterKit.Event<Bool>()
  static let boostEnabledChanged = EmitterKit.Event<Bool>()

  var mixer = AVAudioMixerNode()

  // MARK: - Properties
  var gain: Double = 1 {
    didSet {
      applyGain(syncMuteState: true)
    }
  }
  
  var muted: Bool = false {
    didSet {
      applyMuted()
    }
  }
  
  var balance: Double = 0 {
    didSet {
      if (balance > 1) {
        balance = 1
        return
      }
      if (balance < -1) {
        balance = -1
        return
      }
      applyBalance()
    }
  }

  var boostEnabled: Bool = true {
    didSet {
      if (boostEnabled != oldValue) {
        Volume.boostEnabledChanged.emit(boostEnabled)
        applyGain(syncMuteState: false)
      }
    }
  }

  private func computeVirtualVolume (for gain: Double, volumeSupported: Bool) -> Double {
    if (gain <= 1) {
      return volumeSupported ? 1 : gain
    }
    return gain.remap(inMin: 1, inMax: 2, outMin: 1, outMax: 6)
  }

  private func applyGain (syncMuteState: Bool) {
    guard let device = Application.selectedDevice, let driverDevice = Driver.device else { return }
    let clampedGain = min(max(gain.isFinite ? gain : 1, 0), 2)
    if (clampedGain > 1 && !boostEnabled) {
      Application.dispatchAction(VolumeAction.setGain(1, false))
      return
    }

    let volumeSupported = device.outputVolumeSupported
    let targetHardwareVolume = Float32(min(clampedGain, 1.0))

    if (volumeSupported) {
      let currentDeviceVol = device.virtualMasterVolume(direction: .playback)
      if currentDeviceVol == nil || abs(currentDeviceVol! - targetHardwareVolume) > 0.0001 {
        Application.suppressDeviceVolumeEvents()
        device.setVirtualMasterVolume(targetHardwareVolume, direction: .playback)
      }
    }

    let currentDriverVol = driverDevice.virtualMasterVolume(direction: .playback)
    if currentDriverVol == nil || abs(currentDriverVol! - targetHardwareVolume) > 0.0001 {
      Application.clearDriverVolumeOverrideToMax()
      Application.suppressDriverVolumeEvents()
      driverDevice.setVirtualMasterVolume(targetHardwareVolume, direction: .playback)
    } else if clampedGain <= 1 {
      Application.clearDriverVolumeOverrideToMax()
    }

    let virtualVolume = computeVirtualVolume(for: clampedGain, volumeSupported: volumeSupported)
    mixer.outputVolume = muted ? 0 : Float(virtualVolume)
    Volume.gainChanged.emit(clampedGain)

    if syncMuteState {
      if (clampedGain == 0 && !muted) {
        Application.dispatchAction(VolumeAction.setMuted(true))
      } else if (clampedGain > 0 && muted) {
        Application.dispatchAction(VolumeAction.setMuted(false))
      }
    }
  }

  private func applyBalance () {
    guard let device = Application.selectedDevice else { return }
    let clampedBalance = min(max(balance.isFinite ? balance : 0, -1), 1)
    if (device.outputBalanceSupported) {
      device.setVirtualMasterBalance(Float32(clampedBalance.remap(inMin: -1, inMax: 1, outMin: 0, outMax: 1)), direction: .playback)
      mixer.pan = 0
    } else {
      mixer.pan = Float(clampedBalance)
    }
    Volume.balanceChanged.emit(clampedBalance)
  }

  private func applyMuted () {
    guard let device = Application.selectedDevice, let driverDevice = Driver.device else { return }
    Application.suppressDriverMuteEvents()
    driverDevice.mute = muted
    device.mute = muted
    if (muted) {
      mixer.outputVolume = 0
    } else {
      let clampedGain = min(max(gain.isFinite ? gain : 1, 0), boostEnabled ? 2 : 1)
      let virtualVolume = computeVirtualVolume(for: clampedGain, volumeSupported: device.outputVolumeSupported)
      mixer.outputVolume = Float(virtualVolume)
    }
    Volume.mutedChanged.emit(muted)
  }

  // MARK: - State
  typealias StoreSubscriberStateType = VolumeState

  private var gainTransitionToken: TransitionToken?
  private var balanceTransitionToken: TransitionToken?

  func newState(state: VolumeState) {
    if (state.boostEnabled != boostEnabled) {
      self.boostEnabled = state.boostEnabled
    }

    if (state.balance != balance) {
      balanceTransitionToken?.cancel()
      balanceTransitionToken = nil
      if (state.transition) {
        balanceTransitionToken = Transition.perform(from: self.balance, to: state.balance) { [weak self] balance in
          self?.balance = balance
        }
      } else {
        self.balance = state.balance
      }
    }
    
    if (state.gain != gain) {
      gainTransitionToken?.cancel()
      gainTransitionToken = nil
      if (state.transition) {
        gainTransitionToken = Transition.perform(from: self.gain, to: state.gain) { [weak self] gain in
          self?.gain = gain
        }
      } else {
        self.gain = state.gain
      }
    }
    
    if (state.muted != muted) {
      self.muted = state.muted
    }
  }
  
  // MARK: - Initialization
  init () {
    Console.log("Creating Volume")
    self.boostEnabled = state.boostEnabled
    self.balance = min(max(state.balance.isFinite ? state.balance : 0, -1), 1)
    self.gain = min(max(state.gain.isFinite ? state.gain : 1, 0), state.boostEnabled ? 2 : 1)
    self.muted = state.muted
    applyBalance()
    applyGain(syncMuteState: false)
    applyMuted()
    setupStateListener()
  }
  
  func setupStateListener () {
    Application.store.subscribe(self) { subscription in
      subscription.select { state in state.volume }
    }
  }

  func postSetup () {
    applyBalance()
    applyGain(syncMuteState: false)
  }

  deinit {
    gainTransitionToken?.cancel()
    balanceTransitionToken?.cancel()
    Application.store.unsubscribe(self)
  }
}

// MARK: - Bypass
// While eqMac is disabled there's no audio pipeline and no Volume instance, so the
// volume and balance controls act on the output device itself. When eqMac is enabled
// again, startPassthrough reads the device's volume and balance back into the state.
extension Volume {
  static var bypassDevice: AudioDevice? {
    guard let device = AudioDevice.defaultOutputDevice(), !device.isDriver else { return nil }
    return device
  }

  static var bypassGain: Double? {
    guard let volume = bypassDevice?.virtualMasterVolume(direction: .playback) else { return nil }
    return Double(volume)
  }

  static var bypassBalance: Double? {
    guard let balance = bypassDevice?.virtualMasterBalance(direction: .playback) else { return nil }
    return Double(balance).remap(inMin: 0, inMax: 1, outMin: -1, outMax: 1)
  }

  static var bypassMuted: Bool? {
    return bypassDevice?.mute
  }

  static func setBypassGain (_ gain: Double) {
    guard let device = bypassDevice, device.outputVolumeSupported else { return }
    // Boost needs eqMac's mixer, so without it the device tops out at 100%
    let volume = Float32(min(max(gain, 0), 1))
    device.setVirtualMasterVolume(volume, direction: .playback)
    if (volume == 0) {
      device.mute = true
    } else if (device.mute) {
      device.mute = false
    }
  }

  static func setBypassBalance (_ balance: Double) {
    guard let device = bypassDevice, device.outputBalanceSupported else { return }
    device.setVirtualMasterBalance(Float32(balance.remap(inMin: -1, inMax: 1, outMin: 0, outMax: 1)), direction: .playback)
  }

  static func setBypassMuted (_ muted: Bool) {
    guard let device = bypassDevice else { return }
    device.mute = muted
  }
}
