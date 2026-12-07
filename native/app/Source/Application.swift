//
//  Application.swift
//  eqMac
//
//  Created by Roman Kisil on 22/01/2018.
//  Copyright © 2018 Roman Kisil. All rights reserved.
//

import Foundation
import Cocoa
import AMCoreAudio
import Dispatch
import EmitterKit
import AVFoundation
import SwiftyUserDefaults
import SwiftyJSON
import ServiceManagement
import ReSwift
import Shared

enum VolumeChangeDirection: String {
  case UP = "UP"
  case DOWN = "DOWN"
}

class Application {
  static var bundleId: String {
    return Bundle.main.bundleIdentifier!
  }
  static var engine: Engine?
  static var output: Output?
  static var engineCreated = EmitterKit.Event<Void>()
  static var outputCreated = EmitterKit.Event<Void>()

  static var selectedDevice: AudioDevice?
  static var selectedDeviceIsAliveListener: EventListener<AudioDevice>?
  static var selectedDeviceVolumeChangedListener: EventListener<AudioDevice>?
  static var selectedDeviceSampleRateChangedListener: EventListener<AudioDevice>?
  static var justChangedSelectedDeviceVolume = false
  static var lastKnownDeviceStack: [AudioDevice] = []

  static let audioPipelineIsRunning = EmitterKit.Event<Void>()
  static var audioPipelineIsRunningListener: EmitterKit.EventListener<Void>?
  private static var ignoreEvents = false
  private static var ignoreVolumeEvents = false

  static var settings: Settings!
    
    
  static var ui: UI!
    
    

  static var dataBus: ApplicationDataBus!
  static let error = EmitterKit.Event<String>()
  
  static let store: Store = Store(
    reducer: ApplicationStateReducer,
    state: ApplicationState.load(),
    middleware: []
  )

  static let enabledChanged = EmitterKit.Event<Bool>()
  static var enabledChangedListener: EmitterKit.EventListener<Bool>?
  static var enabled = store.state.enabled {
    didSet {
      if (oldValue != enabled) {
        enabledChanged.emit(enabled)
      }
    }
  }
  
  static var equalizersTypeChangedListener: EventListener<EqualizerType>?

  static public func start () {
    self.settings = Settings()

    Driver.check {
      Sources.getInputPermission {
        AudioDevice.register = true

        if enabled {
          setupAudio()
        }

        setupListeners()

        self.setupUI {
          if (User.isFirstLaunch) {
            UI.show()
          } else {
            UI.close()
          }
        }
      }
    }
  }

  private static func setupListeners () {
    enabledChangedListener = enabledChanged.on { enabled in
      if (enabled) {
        setupAudio()
      } else {
        stopSave {
          // The volume control now drives the output device directly, so show its volume
          if let gain = Volume.bypassGain {
            Volume.gainChanged.emit(gain)
          }
        }
      }
    }
    
    equalizersTypeChangedListener = Equalizers.typeChanged.on { _ in
      if (enabled) {
        // The real device only plays for a moment while the pipeline is rebuilt, so don't lower its volume
        stopSave(compensateGain: false) {}
        Async.delay(100) {
          setupAudio()
        }
      }
      
    }
  }
  
  private static var settingUpAudio = false
  private static func setupAudio () {
    if (settingUpAudio) { return }
    settingUpAudio = true
    Console.log("Setting up Audio Engine")
    Driver.show {
      setupDeviceEvents()
      startPassthrough {
        settingUpAudio = false
      }
    }
  }
  
  static var ignoreNextVolumeEvent = false
  
  static func setupDeviceEvents () {
    AudioDeviceEvents.on(.outputChanged) { device in
      if device.id == Driver.device!.id { return }

      if Outputs.isDeviceAllowed(device) {
        if ignoreEvents {
          dataBus.send(to: "/outputs/selected", data: JSON([ "id": device.id ]))
          return
        }
        Console.log("outputChanged: ", device, " starting PlayThrough")
        startPassthrough()
      } else {
        // TODO: Tell the user eqMac doesn't support this device
      }
    }
    
    AudioDeviceEvents.onDeviceListChanged { list in
      if ignoreEvents { return }
      Console.log("listChanged", list)
      
      if list.added.count > 0 {
        for added in list.added {
          if Outputs.shouldAutoSelect(added) {
            selectOutput(device: added)
            break
          }
        }
      } else if (list.removed.count > 0) {
        
        let currentDeviceRemoved = list.removed.contains(where: { $0.id == selectedDevice?.id })
        
        if (currentDeviceRemoved) {
          ignoreEvents = true
          removeEngines()
          try! AudioDeviceEvents.recreateEventEmitters([.isAliveChanged, .volumeChanged, .nominalSampleRateChanged])
          self.setupDriverDeviceEvents()
          Async.delay(500) {
            selectOutput(device: getLastKnowDeviceFromStack())
          }
        }
      }
      
    }
    AudioDeviceEvents.on(.isJackConnectedChanged) { device in
      if ignoreEvents { return }
      let connected = device.isJackConnected(direction: .playback)
      Console.log("isJackConnectedChanged", device, connected)
      if (device.id != selectedDevice?.id) {
        if (connected == true) {
          selectOutput(device: device)
        }
      } else {
        stopRemoveEngines {
          Async.delay(1000) {
            // need a delay, because emitter should finish its work at first
            try! AudioDeviceEvents.recreateEventEmitters([.isAliveChanged, .volumeChanged, .nominalSampleRateChanged])
            setupDriverDeviceEvents()
            matchDriverSampleRateToOutput()
            createAudioPipeline()
          }
        }
      }
    }
    
    setupDriverDeviceEvents()
  }
  
  static var ignoreNextDriverMuteEvent = false
  static func setupDriverDeviceEvents () {
    AudioDeviceEvents.on(.volumeChanged, onDevice: Driver.device!) {
      if ignoreEvents || ignoreVolumeEvents {
        return
      }
      
      if ignoreNextVolumeEvent {
        ignoreNextVolumeEvent = false
        return
      }
      if (overrideNextVolumeEvent) {
        overrideNextVolumeEvent = false
        ignoreNextVolumeEvent = true
        Driver.device!.setVirtualMasterVolume(1, direction: .playback)
        return
      }
      let gain = Double(Driver.device!.virtualMasterVolume(direction: .playback)!)
      if (gain <= 1 && gain != Application.store.state.volume.gain) {
        Application.dispatchAction(VolumeAction.setGain(gain, false))
      }

    }
    
    AudioDeviceEvents.on(.muteChanged, onDevice: Driver.device!) {
      if ignoreEvents { return }
      if (ignoreNextDriverMuteEvent) {
        ignoreNextDriverMuteEvent = false
        return
      }
      Application.dispatchAction(VolumeAction.setMuted(Driver.device!.mute))
    }
  }
  
  static func selectOutput (device: AudioDevice) {
    ignoreEvents = true
    stopRemoveEngines {
      Async.delay(500) {
        ignoreEvents = false
        AudioDevice.currentOutputDevice = device
      }
    }
  }

  static var startingPassthrough = false
  static func startPassthrough (_ completion: (() -> Void)? = nil) {
    if (startingPassthrough) {
      completion?()
      return
    }

    startingPassthrough = true
    selectedDevice = AudioDevice.currentOutputDevice

    if (selectedDevice!.id == Driver.device!.id) {
      selectedDevice = getLastKnowDeviceFromStack()
    }

    lastKnownDeviceStack.append(selectedDevice!)

    ignoreEvents = true
    restoreVolumeLoweredForPreamp(on: selectedDevice!)
    var volume: Double = Application.store.state.volume.gain
    var muted = store.state.volume.muted
    var balance = store.state.volume.balance

    if (selectedDevice!.outputVolumeSupported) {
      volume = Double(selectedDevice!.virtualMasterVolume(direction: .playback)!)
      muted = selectedDevice!.mute
    }

    if (selectedDevice!.outputBalanceSupported) {
      balance = Double(selectedDevice!.virtualMasterBalance(direction: .playback)!).remap(
        inMin: 0,
        inMax: 1,
        outMin: -1,
        outMax: 1
      )
    }

    Application.dispatchAction(VolumeAction.setBalance(balance, false))
    Application.dispatchAction(VolumeAction.setGain(volume, false))
    Application.dispatchAction(VolumeAction.setMuted(muted))
    
    Driver.device!.setVirtualMasterVolume(volume > 1 ? 1 : Float32(volume), direction: .playback)
    Driver.latency = selectedDevice!.latency(direction: .playback) ?? 0 // Set driver latency to mimic device
    Driver.name = "\(selectedDevice!.sourceName ?? selectedDevice!.name) (eqMac)"
    self.matchDriverSampleRateToOutput()
    
    Console.log("Driver new Latency: \(Driver.latency)")
    Console.log("Driver new Sample Rate: \(Driver.device!.actualSampleRate())")
    Console.log("Driver new name: \(Driver.name)")

    AudioDevice.currentOutputDevice = Driver.device!
    AudioDevice.currentSystemDevice = Driver.device!

    // TODO: Figure out a better way
    Async.delay(1000) {
      ignoreEvents = false
      createAudioPipeline()
      startingPassthrough = false
      completion?()
    }
  }

  private static func getLastKnowDeviceFromStack () -> AudioDevice {
    var device: AudioDevice?
    if (lastKnownDeviceStack.count > 0) {
      device = lastKnownDeviceStack.removeLast()
    } else {
      device = selectedDevice ?? AudioDevice.builtInOutputDevice
    }
    guard device != nil, device!.id != Driver.device!.id else {
      selectedDevice = nil
      return getLastKnowDeviceFromStack()
    }

    Console.log("Last known device: \(device!.id) - \(device!.name)")
    guard let newDevice = Outputs.allowedDevices.first(where: { $0.id == device!.id || $0.name == device!.name }) else {
      Console.log("Last known device is not currently available, trying next")
      return getLastKnowDeviceFromStack()
    }

    return newDevice
  }

  private static func matchDriverSampleRateToOutput () {
    let outputSampleRate = selectedDevice!.actualSampleRate()!
    let closestSampleRate = kEQMDeviceSupportedSampleRates.min( by: { abs($0 - outputSampleRate) < abs($1 - outputSampleRate) } )!
    Driver.device!.setNominalSampleRate(closestSampleRate)
  }
  
  private static func createAudioPipeline () {
    engine = nil
    engine = Engine()
    engineCreated.emit()
    output = nil
    output = Output(device: selectedDevice!)
    outputCreated.emit()

    selectedDeviceSampleRateChangedListener = AudioDeviceEvents.on(
      .nominalSampleRateChanged,
      onDevice: selectedDevice!,
      retain: false
    ) {
      if ignoreEvents { return }
      ignoreEvents = true
      stopRemoveEngines {
        Async.delay(1000) {
          // need a delay, because emitter should finish its work at first
          try! AudioDeviceEvents.recreateEventEmitters([.isAliveChanged, .volumeChanged, .nominalSampleRateChanged])
          setupDriverDeviceEvents()
          matchDriverSampleRateToOutput()
          createAudioPipeline()
          ignoreEvents = false
        }
      }
    }

    selectedDeviceVolumeChangedListener = AudioDeviceEvents.on(
      .volumeChanged,
      onDevice: selectedDevice!,
      retain: false
    ) {
      if ignoreEvents || ignoreVolumeEvents {
        return
      }
      if ignoreNextVolumeEvent {
        ignoreNextVolumeEvent = false
        return
      }
      let deviceVolume = selectedDevice!.virtualMasterVolume(direction: .playback)!
      let driverVolume = Driver.device!.virtualMasterVolume(direction: .playback)!
      if (deviceVolume != driverVolume) {
        ignoreVolumeEvents = true
        Driver.device!.setVirtualMasterVolume(deviceVolume, direction: .playback)
        Volume.gainChanged.emit(Double(deviceVolume))
        Async.delay (50) {
          ignoreVolumeEvents = false
        }
      }
    }
    audioPipelineIsRunning.emit()
  }
  
  private static func setupUI (_ completion: @escaping () -> Void) {
    Console.log("Setting up UI")
    ui = UI {
      setupDataBus()
      completion()
    }
  }
  
  private static func setupDataBus () {
    Console.log("Setting up Data Bus")
    dataBus = ApplicationDataBus(bridge: UI.bridge)
  }
  
  static var overrideNextVolumeEvent = false
  static func volumeChangeButtonPressed (direction: VolumeChangeDirection, quarterStep: Bool = false) {
    if ignoreEvents || engine == nil || output == nil {
      return
    }
    if direction == .UP {
      ignoreNextDriverMuteEvent = true
      Async.delay(100) {
        ignoreNextDriverMuteEvent = false
      }
    }
    let gain = output!.volume.gain
    if (gain >= 1) {
      if direction == .DOWN {
        overrideNextVolumeEvent = true
      }
      
      let steps = quarterStep ? Constants.QUARTER_VOLUME_STEPS : Constants.FULL_VOLUME_STEPS
      
      var stepIndex: Int
      
      if direction == .UP {
        stepIndex = steps.index(where: { $0 > gain }) ?? steps.count - 1
      } else {
        stepIndex = steps.index(where: { $0 >= gain }) ?? 0
        stepIndex -= 1
        if (stepIndex < 0) {
          stepIndex = 0
        }
      }
      
      var newGain = steps[stepIndex]
      
      if (newGain <= 1) {
        Async.delay(100) {
          Driver.device!.setVirtualMasterVolume(Float(newGain), direction: .playback)
        }
      } else {
        if (!Application.store.state.volume.boostEnabled) {
          newGain = 1
        }
      }
      Application.dispatchAction(VolumeAction.setGain(newGain, false))
    }
  }
  
  static func muteButtonPressed () {
    ignoreNextDriverMuteEvent = false
  }
  
  private static func switchBackToLastKnownDevice (compensateGain: Bool) {
    // If the active equalizer global gain hass been lowered we need to equalize the volume to avoid blowing people ears out
    let device = getLastKnowDeviceFromStack()

    let globalGain = ({ () -> Double in
      let equalizersState = store.state.effects.equalizers
      // A bypassed equalizer doesn't apply its preamp, so there's nothing to make up for
      guard compensateGain, equalizersState.enabled else { return 0 }
      let eqType = equalizersState.type

      switch eqType {
      case .basic:
        if let preset = BasicEqualizer.getPreset(id: equalizersState.basic.selectedPresetId) {
          if preset.peakLimiter {
            let gains = preset.gains
            let maxGain = [ gains.bass, gains.mid, gains.treble ].max()!
            return -maxGain
          }
        }
      case .advanced:
        if let preset = AdvancedEqualizer.getPreset(id: equalizersState.advanced.selectedPresetId) {
          return preset.gains.global
        }
      case .parametric:
        if let preset = ParametricEqualizer.getPreset(id: equalizersState.parametric.selectedPresetId) {
          return preset.preamp
        }
      }
      return 0
    })()


    // Only the latest hand-back is remembered; it's cleared when this one doesn't lower the volume
    Storage[.loweredDeviceVolume] = nil

    if (globalGain < 0) {
      if (device.canSetVirtualMasterVolume(direction: .playback)) {
        let originalVolumes = readVolumes(of: device, channels: [])
        var decibels =
          device.volumeInDecibels(channel: 0, direction: .playback)
          ?? device.volumeInDecibels(channel: 1, direction: .playback)
          ?? 0.5
        decibels = decibels + Float(globalGain)
        let newVolume = device.decibelsToScalar(volume: decibels, channel: 0, direction: .playback) ?? device.decibelsToScalar(volume: decibels, channel: 1, direction: .playback) ?? 0.1
        device.setVirtualMasterVolume(newVolume, direction: .playback)
        rememberVolumeLoweredForPreamp(on: device, channels: [], originalVolumes: originalVolumes)
      } else if (device.canSetVolume(channel: 1, direction: .playback)) {
        let channels = Array(1...device.channels(direction: .playback))
        let originalVolumes = readVolumes(of: device, channels: channels)
        var decibels = device.volumeInDecibels(channel: 1, direction: .playback)!
        decibels = decibels + Float(globalGain)
        for channel in channels {
          device.setVolume(device.decibelsToScalar(volume: decibels, channel: channel, direction: .playback)!, channel: channel, direction: .playback)
        }
        rememberVolumeLoweredForPreamp(on: device, channels: channels, originalVolumes: originalVolumes)
      }
    }

    Driver.name = ""
    AudioDevice.currentOutputDevice = device
    AudioDevice.currentSystemDevice = device
  }

  // The output device's volume before switchBackToLastKnownDevice lowered it to make up for the EQ preamp.
  // startPassthrough puts it back. Otherwise the lowered volume would become eqMac's volume, and every
  // off/on, sleep/wake or quit/relaunch would lower it a little more.
  struct LoweredDeviceVolume: Codable, DefaultsSerializable {
    let deviceUID: String
    // Empty when the virtual main volume was lowered, otherwise the channels that were
    let channels: [UInt32]
    let originalVolumes: [Float32]
    let loweredVolumes: [Float32]
  }

  private static func readVolumes (of device: AudioDevice, channels: [UInt32]) -> [Float32]? {
    if channels.isEmpty {
      return device.virtualMasterVolume(direction: .playback).map { [ $0 ] }
    }
    let volumes = channels.compactMap { device.volume(channel: $0, direction: .playback) }
    return volumes.count == channels.count ? volumes : nil
  }

  private static func rememberVolumeLoweredForPreamp (on device: AudioDevice, channels: [UInt32], originalVolumes: [Float32]?) {
    // Read back rather than keep the requested value: devices round it to their own volume steps
    guard let uid = device.uid,
          let originalVolumes = originalVolumes,
          let loweredVolumes = readVolumes(of: device, channels: channels),
          loweredVolumes != originalVolumes else { return }
    Storage[.loweredDeviceVolume] = LoweredDeviceVolume(
      deviceUID: uid,
      channels: channels,
      originalVolumes: originalVolumes,
      loweredVolumes: loweredVolumes
    )
  }

  private static func restoreVolumeLoweredForPreamp (on device: AudioDevice) {
    guard let lowered = Storage[.loweredDeviceVolume], lowered.deviceUID == device.uid else { return }
    Storage[.loweredDeviceVolume] = nil

    // If the volume was changed since, e.g. with the volume keys, the user's choice wins
    guard let currentVolumes = readVolumes(of: device, channels: lowered.channels),
          currentVolumes.count == lowered.loweredVolumes.count,
          zip(currentVolumes, lowered.loweredVolumes).allSatisfy({ abs($0 - $1) < 0.005 }) else { return }

    if lowered.channels.isEmpty {
      device.setVirtualMasterVolume(lowered.originalVolumes[0], direction: .playback)
    } else {
      for (channel, volume) in zip(lowered.channels, lowered.originalVolumes) {
        device.setVolume(volume, channel: channel, direction: .playback)
      }
    }
    Console.log("Restored the volume lowered for the EQ preamp: \(lowered.loweredVolumes) -> \(lowered.originalVolumes)")
  }

  static func stopEngines (_ completion: @escaping () -> Void) {
    DispatchQueue.main.async {
      var returned = false
      Async.delay(2000) {
        if (!returned) {
          completion()
        }
      }
      output?.stop()
      engine?.stop()
      returned = true
      completion()
    }
  }

  static func removeEngines () {
    output = nil
    engine = nil
  }

  static func stopRemoveEngines (_ completion: @escaping () -> Void) {
//    stopEngines {
      removeEngines()
      completion()
//    }
  }

  static func stopSave (compensateGain: Bool = true, _ completion: @escaping () -> Void) {
    stopListeners()
    stopRemoveEngines {
      if Driver.device != nil {
        switchBackToLastKnownDevice(compensateGain: compensateGain)
      }
      Storage.synchronize()
      completion()
    }
  }

  static func handleSleep () {
    ignoreEvents = true
    if enabled {
      stopSave {}
    }
  }

  static func handleWakeUp () {
    // Wait for devices to initialize, not sure what delay is appropriate
    Async.delay(1000) {
      if !enabled { return }
      if lastKnownDeviceStack.count == 0 { return setupAudio() }
      let lastDevice = lastKnownDeviceStack.last
      var tries = 0
      let maxTries = 5

      func checkLastKnownDeviceActive () {
        tries += 1
        if tries <= maxTries {
          let newDevice = Outputs.allowedDevices.first(where: { $0.id == lastDevice!.id || $0.name == lastDevice!.name })
          if newDevice != nil && newDevice!.isAlive() && newDevice!.nominalSampleRate() != nil {
            setupAudio()
          } else {
            Async.delay(1000) {
              checkLastKnownDeviceActive()
            }
          }
        } else {
          // Tried as much as we could, continue with something else
          setupAudio()
        }
      }

      checkLastKnownDeviceActive()
    }
  }
  
  static func quit () {
    NSApp.terminate(nil)
  }
  
  static func handleTermination (_ completion: (() -> Void)? = nil) {
    stopSave {
      Driver.hidden = true
      if completion != nil {
        completion!()
      }
    }
  }
  
  static func restart () {
    let url = URL(fileURLWithPath: Bundle.main.resourcePath!)
    let path = url.deletingLastPathComponent().deletingLastPathComponent().absoluteString
    let task = Process()
    task.launchPath = "/usr/bin/open"
    task.arguments = [path]
    task.launch()
    quit()
  }
  
  static func restartMac () {
    Script.apple("restart_mac")
  }
  
  static func uninstall () {
    // TODO: Implement uninstaller
    Console.log("// TODO: Download Uninstaller")
  }
  
  static func stopListeners () {
    AudioDeviceEvents.stop()
    selectedDeviceIsAliveListener?.isListening = false
    selectedDeviceIsAliveListener = nil
    
    audioPipelineIsRunningListener?.isListening = false
    audioPipelineIsRunningListener = nil
    
    selectedDeviceVolumeChangedListener?.isListening = false
    selectedDeviceVolumeChangedListener = nil
    
    selectedDeviceSampleRateChangedListener?.isListening = false
    selectedDeviceSampleRateChangedListener = nil
  }
  
  static var version: String {
    return Bundle.main.infoDictionary!["CFBundleVersion"] as! String
  }
  
  static func newState (_ state: ApplicationState) {
    if state.enabled != enabled {
      enabled = state.enabled
    }
  }
  
  static var supportPath: URL {
    //Create App directory if not exists:
    let fileManager = FileManager()
    let urlPaths = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)
    
    let appDirectory = urlPaths.first!.appendingPathComponent(Bundle.main.bundleIdentifier! ,isDirectory: true)
    var objCTrue: ObjCBool = true
    let path = appDirectory.path
    if !fileManager.fileExists(atPath: path, isDirectory: &objCTrue) {
      try! fileManager.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: nil)
    }
    return appDirectory
  }
  
  static private let dispatchActionQueue = DispatchQueue(label: "dispatchActionQueue", qos: .userInitiated)
  // Custom dispatch function. Need to execute some dispatches on the main thread
  static func dispatchAction(_ action: Action, onMainThread: Bool = true) {
    if (onMainThread) {
      DispatchQueue.main.async {
        store.dispatch(action)
      }
    } else {
      dispatchActionQueue.async {
        store.dispatch(action)
      }
    }
  }
}

