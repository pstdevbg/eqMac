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
  static var driverVolumeChangedListener: EventListener<AudioDevice>?
  static var driverMuteChangedListener: EventListener<AudioDevice>?
  static var justChangedSelectedDeviceVolume = false
  static var lastKnownDeviceStack: [AudioDevice] = []
  private static let maxLastKnownDeviceStackSize = 20
  private static var deviceBeforeSleep: AudioDevice?
  private static var wakeUpGeneration: UInt64 = 0
  private static var wakeUpWorkItem: DispatchWorkItem?
  private static var pipelineGeneration: UInt64 = 0
  private static var pendingPipelineWorkItems: [DispatchWorkItem] = []
  private static var pendingStateSaveWorkItem: DispatchWorkItem?

  static let audioPipelineIsRunning = EmitterKit.Event<Void>()
  static var audioPipelineIsRunningListener: EmitterKit.EventListener<Void>?
  private static var ignoreEvents = false
  private static var ignoreVolumeEvents = false
  private static var suppressDeviceVolumeEventsUntil: TimeInterval = 0
  private static var suppressDriverVolumeEventsUntil: TimeInterval = 0
  private static var suppressDriverMuteEventsUntil: TimeInterval = 0
  private static var overrideDriverVolumeToMaxUntil: TimeInterval = 0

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
          ignoreEvents = false
          // The volume control now drives the output device directly, so show its volume
          if let gain = Volume.bypassGain {
            Volume.gainChanged.emit(gain)
          }
          if let balance = Volume.bypassBalance {
            Volume.balanceChanged.emit(balance)
          }
          if let muted = Volume.bypassMuted {
            Volume.mutedChanged.emit(muted)
          }
        }
      }
    }
    
    equalizersTypeChangedListener = Equalizers.typeChanged.on { _ in
      if (enabled) {
        // The real device only plays for a moment while the pipeline is rebuilt, so don't lower its volume
        stopSave(compensateGain: false) {
          let generation = pipelineGeneration
          schedulePipelineWork(afterMilliseconds: 100, generation: generation) {
            setupAudio()
          }
        }
      }
    }
  }

  private static func invalidatePendingPipelineWork () {
    pipelineGeneration &+= 1
    for item in pendingPipelineWorkItems {
      item.cancel()
    }
    pendingPipelineWorkItems.removeAll()
    settingUpAudio = false
    startingPassthrough = false
  }

  private static func schedulePipelineWork (afterMilliseconds ms: Int, generation: UInt64, _ block: @escaping () -> Void) {
    weak var weakWorkItem: DispatchWorkItem?
    let workItem = DispatchWorkItem {
      if let item = weakWorkItem {
        pendingPipelineWorkItems.removeAll(where: { $0 === item })
      }
      guard generation == pipelineGeneration, enabled else { return }
      block()
    }
    weakWorkItem = workItem
    pendingPipelineWorkItems.append(workItem)
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms), execute: workItem)
  }
  
  private static var settingUpAudio = false
  private static func setupAudio () {
    if (settingUpAudio) { return }
    settingUpAudio = true
    let generation = pipelineGeneration
    Console.log("Setting up Audio Engine")
    Driver.show({
      guard generation == pipelineGeneration, enabled else {
        if generation == pipelineGeneration {
          settingUpAudio = false
        }
        return
      }
      setupDeviceEvents()
      startPassthrough {
        if generation == pipelineGeneration {
          settingUpAudio = false
        }
      }
    }, onFailure: {
      if generation == pipelineGeneration {
        settingUpAudio = false
      }
    })
  }
  
  static func suppressDeviceVolumeEvents (duration: TimeInterval = 0.15) {
    let deadline = ProcessInfo.processInfo.systemUptime + duration
    if deadline > suppressDeviceVolumeEventsUntil {
      suppressDeviceVolumeEventsUntil = deadline
    }
  }

  static func suppressDriverVolumeEvents (duration: TimeInterval = 0.15) {
    let deadline = ProcessInfo.processInfo.systemUptime + duration
    if deadline > suppressDriverVolumeEventsUntil {
      suppressDriverVolumeEventsUntil = deadline
    }
  }

  static func suppressVolumeEvents (duration: TimeInterval = 0.15) {
    suppressDeviceVolumeEvents(duration: duration)
    suppressDriverVolumeEvents(duration: duration)
  }

  static func suppressDriverMuteEvents (duration: TimeInterval = 0.15) {
    let deadline = ProcessInfo.processInfo.systemUptime + duration
    if deadline > suppressDriverMuteEventsUntil {
      suppressDriverMuteEventsUntil = deadline
    }
  }

  static func clearDriverMuteSuppression () {
    suppressDriverMuteEventsUntil = 0
  }

  static var shouldIgnoreDeviceVolumeEvents: Bool {
    return ProcessInfo.processInfo.systemUptime < suppressDeviceVolumeEventsUntil
  }

  static var shouldIgnoreDriverVolumeEvents: Bool {
    return ProcessInfo.processInfo.systemUptime < suppressDriverVolumeEventsUntil
  }

  static var shouldIgnoreDriverMuteEvents: Bool {
    return ProcessInfo.processInfo.systemUptime < suppressDriverMuteEventsUntil
  }

  static func armDriverVolumeOverrideToMax (duration: TimeInterval = 0.15) {
    let deadline = ProcessInfo.processInfo.systemUptime + duration
    if deadline > overrideDriverVolumeToMaxUntil {
      overrideDriverVolumeToMaxUntil = deadline
    }
  }

  static func clearDriverVolumeOverrideToMax () {
    overrideDriverVolumeToMaxUntil = 0
  }

  static var shouldOverrideDriverVolumeToMax: Bool {
    return ProcessInfo.processInfo.systemUptime < overrideDriverVolumeToMaxUntil
  }
  
  static func setupDeviceEvents () {
    AudioDeviceEvents.stopPipelineListeners()

    AudioDeviceEvents.on(.outputChanged) { device in
      if let driverId = Driver.device?.id, device.id == driverId { return }

      if Outputs.isDeviceAllowed(device) {
        if ignoreEvents {
          dataBus?.send(to: "/outputs/selected", data: JSON([ "id": device.id ]))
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

      var didSelectNewOutput = false
      let currentDeviceRemoved = list.removed.contains(where: { $0.id == selectedDevice?.id })
      if currentDeviceRemoved {
        selectedDevice = nil
      }

      if list.added.count > 0 {
        for added in list.added {
          if Outputs.shouldAutoSelect(added) {
            didSelectNewOutput = true
            selectOutput(device: added)
            break
          }
        }
      }

      if (currentDeviceRemoved && !didSelectNewOutput) {
        let generation = pipelineGeneration
        ignoreEvents = true
        clearSelectedDeviceListeners()
        stopRemoveEngines {
          guard generation == pipelineGeneration, enabled else { return }
          schedulePipelineWork(afterMilliseconds: 500, generation: generation) {
            if let fallback = getLastKnownDeviceFromStack() {
              selectOutput(device: fallback)
            } else {
              ignoreEvents = false
            }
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
        let generation = pipelineGeneration
        ignoreEvents = true
        clearSelectedDeviceListeners()
        stopRemoveEngines {
          guard generation == pipelineGeneration, enabled else { return }
          schedulePipelineWork(afterMilliseconds: 1000, generation: generation) {
            if let current = selectedDevice {
              Driver.name = "\(current.sourceName ?? current.name) (eqMac)"
            }
            matchDriverSampleRateToOutput()
            createAudioPipeline()
            ignoreEvents = false
          }
        }
      }
    }
    
    setupDriverDeviceEvents()
  }
  
  static func setupDriverDeviceEvents () {
    driverVolumeChangedListener?.isListening = false
    driverVolumeChangedListener = nil
    driverMuteChangedListener?.isListening = false
    driverMuteChangedListener = nil

    guard let driverDevice = Driver.device else { return }

    driverVolumeChangedListener = AudioDeviceEvents.on(.volumeChanged, onDevice: driverDevice, retain: false) {
      if ignoreEvents || ignoreVolumeEvents {
        return
      }
      
      if shouldIgnoreDriverVolumeEvents {
        return
      }
      if shouldOverrideDriverVolumeToMax {
        clearDriverVolumeOverrideToMax()
        suppressDriverVolumeEvents()
        Driver.device?.setVirtualMasterVolume(1, direction: .playback)
        return
      }
      guard let rawGain = Driver.device?.virtualMasterVolume(direction: .playback) else { return }
      let gain = Double(rawGain)
      if (gain <= 1 && gain != Application.store.state.volume.gain) {
        Application.dispatchAction(VolumeAction.setGain(gain, false))
      }
    }
    
    driverMuteChangedListener = AudioDeviceEvents.on(.muteChanged, onDevice: driverDevice, retain: false) {
      if ignoreEvents { return }
      if shouldIgnoreDriverMuteEvents {
        return
      }
      guard let driver = Driver.device else { return }
      Application.dispatchAction(VolumeAction.setMuted(driver.mute))
    }
  }
  
  static func selectOutput (device: AudioDevice) {
    let generation = pipelineGeneration
    ignoreEvents = true
    stopRemoveEngines {
      guard generation == pipelineGeneration, enabled else { return }
      schedulePipelineWork(afterMilliseconds: 500, generation: generation) {
        ignoreEvents = false
        AudioDevice.currentOutputDevice = device
      }
    }
  }

  private static func pushLastKnownDevice (_ device: AudioDevice) {
    if let driverId = Driver.device?.id, device.id == driverId { return }
    lastKnownDeviceStack.removeAll(where: { $0.id == device.id })
    lastKnownDeviceStack.append(device)
    if lastKnownDeviceStack.count > maxLastKnownDeviceStackSize {
      lastKnownDeviceStack.removeFirst(lastKnownDeviceStack.count - maxLastKnownDeviceStackSize)
    }
  }

  static var startingPassthrough = false
  static func startPassthrough (_ completion: (() -> Void)? = nil) {
    if (startingPassthrough) {
      completion?()
      return
    }

    guard let driverDevice = Driver.device else {
      Console.log("Driver device unavailable, cannot start passthrough")
      completion?()
      return
    }

    startingPassthrough = true
    let generation = pipelineGeneration
    var targetDevice = AudioDevice.currentOutputDevice

    if targetDevice == nil || targetDevice?.id == driverDevice.id || (targetDevice != nil && !Outputs.isDeviceAllowed(targetDevice!)) {
      targetDevice = getLastKnownDeviceFromStack()
    }

    guard let device = targetDevice else {
      Console.log("No available output device for passthrough")
      selectedDevice = nil
      startingPassthrough = false
      completion?()
      return
    }

    selectedDevice = device
    pushLastKnownDevice(device)

    ignoreEvents = true
    restoreVolumeLoweredForPreamp(on: device)
    var volume: Double = Application.store.state.volume.gain
    var muted = store.state.volume.muted
    var balance = store.state.volume.balance

    if device.outputVolumeSupported, let deviceVol = device.virtualMasterVolume(direction: .playback) {
      volume = Double(deviceVol)
      muted = device.mute
    }

    if device.outputBalanceSupported, let deviceBalance = device.virtualMasterBalance(direction: .playback) {
      balance = Double(deviceBalance).remap(
        inMin: 0,
        inMax: 1,
        outMin: -1,
        outMax: 1
      )
    }

    Application.dispatchAction(VolumeAction.setBalance(balance, false))
    Application.dispatchAction(VolumeAction.setGain(volume, false))
    Application.dispatchAction(VolumeAction.setMuted(muted))
    
    suppressDriverVolumeEvents()
    driverDevice.setVirtualMasterVolume(volume > 1 ? 1 : Float32(volume), direction: .playback)
    Driver.latency = device.latency(direction: .playback) ?? 0 // Set driver latency to mimic device
    Driver.name = "\(device.sourceName ?? device.name) (eqMac)"
    self.matchDriverSampleRateToOutput()
    
    Console.log("Driver new Latency: \(Driver.latency)")
    Console.log("Driver new Sample Rate: \(String(describing: driverDevice.actualSampleRate()))")
    Console.log("Driver new name: \(Driver.name)")

    AudioDevice.currentOutputDevice = driverDevice
    AudioDevice.currentSystemDevice = driverDevice

    // TODO: Figure out a better way
    schedulePipelineWork(afterMilliseconds: 1000, generation: generation) {
      ignoreEvents = false
      createAudioPipeline()
      startingPassthrough = false
      completion?()
    }
  }

  private static func getLastKnownDeviceFromStack () -> AudioDevice? {
    let allowed = Outputs.allowedDevices
    let driverId = Driver.device?.id

    while !lastKnownDeviceStack.isEmpty {
      let candidate = lastKnownDeviceStack.removeLast()
      if let driverId = driverId, candidate.id == driverId {
        continue
      }
      Console.log("Last known device: \(candidate.id) - \(candidate.name)")
      if let match = allowed.first(where: { $0.id == candidate.id || $0.name == candidate.name }) {
        return match
      }
      Console.log("Last known device is not currently available, trying next")
    }

    if let current = selectedDevice, current.id != driverId {
      if let match = allowed.first(where: { $0.id == current.id || $0.name == current.name }) {
        return match
      }
      selectedDevice = nil
    }

    if let builtIn = AudioDevice.builtInOutputDevice,
       builtIn.id != driverId,
       let match = allowed.first(where: { $0.id == builtIn.id }) {
      return match
    }

    return allowed.first
  }

  private static func matchDriverSampleRateToOutput () {
    guard let selected = selectedDevice,
          let driverDevice = Driver.device,
          let outputSampleRate = selected.actualSampleRate() ?? selected.nominalSampleRate(),
          let closestSampleRate = kEQMDeviceSupportedSampleRates.min(by: { abs($0 - outputSampleRate) < abs($1 - outputSampleRate) }) else {
      return
    }
    driverDevice.setNominalSampleRate(closestSampleRate)
  }

  private static func clearSelectedDeviceListeners () {
    selectedDeviceIsAliveListener?.isListening = false
    selectedDeviceIsAliveListener = nil

    selectedDeviceVolumeChangedListener?.isListening = false
    selectedDeviceVolumeChangedListener = nil

    selectedDeviceSampleRateChangedListener?.isListening = false
    selectedDeviceSampleRateChangedListener = nil
  }
  
  private static func createAudioPipeline () {
    guard let device = selectedDevice else {
      Console.log("Cannot create audio pipeline: no selected output device")
      return
    }

    clearSelectedDeviceListeners()
    output?.stop()
    engine?.stop()
    engine = nil
    engine = Engine()
    engineCreated.emit()
    output = nil
    output = Output(device: device)
    outputCreated.emit()

    selectedDeviceSampleRateChangedListener = AudioDeviceEvents.on(
      .nominalSampleRateChanged,
      onDevice: device,
      retain: false
    ) {
      if ignoreEvents { return }
      let generation = pipelineGeneration
      ignoreEvents = true
      clearSelectedDeviceListeners()
      stopRemoveEngines {
        guard generation == pipelineGeneration, enabled else { return }
        schedulePipelineWork(afterMilliseconds: 1000, generation: generation) {
          matchDriverSampleRateToOutput()
          createAudioPipeline()
          ignoreEvents = false
        }
      }
    }

    selectedDeviceVolumeChangedListener = AudioDeviceEvents.on(
      .volumeChanged,
      onDevice: device,
      retain: false
    ) {
      if ignoreEvents || ignoreVolumeEvents {
        return
      }
      if shouldIgnoreDeviceVolumeEvents {
        return
      }
      guard let selected = selectedDevice,
            let driver = Driver.device,
            let deviceVolume = selected.virtualMasterVolume(direction: .playback),
            let driverVolume = driver.virtualMasterVolume(direction: .playback) else {
        return
      }
      if (abs(deviceVolume - driverVolume) > 0.0001) {
        ignoreVolumeEvents = true
        suppressDriverVolumeEvents()
        driver.setVirtualMasterVolume(deviceVolume, direction: .playback)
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
  
  static func volumeChangeButtonPressed (direction: VolumeChangeDirection, quarterStep: Bool = false) {
    if ignoreEvents || engine == nil || output == nil {
      return
    }
    if direction == .UP {
      suppressDriverMuteEvents(duration: 0.1)
    }
    guard let currentOutput = output else { return }
    let gain = currentOutput.volume.gain
    if (gain >= 1) {
      let steps = quarterStep ? Constants.QUARTER_VOLUME_STEPS : Constants.FULL_VOLUME_STEPS
      
      var stepIndex: Int
      
      if direction == .UP {
        stepIndex = steps.firstIndex(where: { $0 > gain }) ?? steps.count - 1
      } else {
        stepIndex = steps.firstIndex(where: { $0 >= gain }) ?? 0
        stepIndex -= 1
        if (stepIndex < 0) {
          stepIndex = 0
        }
      }
      
      var newGain = steps[stepIndex]
      if (newGain > 1 && !Application.store.state.volume.boostEnabled) {
        newGain = 1
      }
      
      if (newGain <= 1) {
        clearDriverVolumeOverrideToMax()
        let generation = pipelineGeneration
        schedulePipelineWork(afterMilliseconds: 100, generation: generation) {
          suppressDriverVolumeEvents()
          Driver.device?.setVirtualMasterVolume(Float(newGain), direction: .playback)
        }
      } else if direction == .DOWN {
        armDriverVolumeOverrideToMax()
      }
      Application.dispatchAction(VolumeAction.setGain(newGain, false))
    }
  }
  
  static func muteButtonPressed () {
    clearDriverMuteSuppression()
  }
  
  private static func switchBackToLastKnownDevice (compensateGain: Bool) {
    // If the active equalizer global gain has been lowered we need to equalize the volume to avoid blowing people ears out
    guard let device = getLastKnownDeviceFromStack() else {
      Driver.name = ""
      return
    }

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
            let maxGain = [ gains.bass, gains.mid, gains.treble ].max() ?? 0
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
        let channelCount = device.channels(direction: .playback)
        if channelCount >= 1, var decibels = device.volumeInDecibels(channel: 1, direction: .playback) {
          let channels = Array(1...channelCount)
          let originalVolumes = readVolumes(of: device, channels: channels)
          decibels = decibels + Float(globalGain)
          for channel in channels {
            if let scalar = device.decibelsToScalar(volume: decibels, channel: channel, direction: .playback) {
              device.setVolume(scalar, channel: channel, direction: .playback)
            }
          }
          rememberVolumeLoweredForPreamp(on: device, channels: channels, originalVolumes: originalVolumes)
        }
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
    let work = {
      var completed = false
      let finish = {
        guard !completed else { return }
        completed = true
        completion()
      }
      output?.stop()
      engine?.stop()
      finish()
    }
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async(execute: work)
    }
  }

  static func removeEngines () {
    output = nil
    engine = nil
  }

  static func stopRemoveEngines (_ completion: @escaping () -> Void) {
    stopEngines {
      removeEngines()
      completion()
    }
  }

  static func stopSave (compensateGain: Bool = true, _ completion: @escaping () -> Void) {
    invalidatePendingPipelineWork()
    stopListeners()
    stopRemoveEngines {
      if Driver.device != nil {
        switchBackToLastKnownDevice(compensateGain: compensateGain)
      }
      flushStateSave()
      completion()
    }
  }

  static func handleSleep () {
    wakeUpGeneration &+= 1
    wakeUpWorkItem?.cancel()
    wakeUpWorkItem = nil
    invalidatePendingPipelineWork()
    ignoreEvents = true
    if enabled {
      deviceBeforeSleep = selectedDevice ?? lastKnownDeviceStack.last
      stopSave {}
    } else {
      deviceBeforeSleep = nil
    }
  }

  static func handleWakeUp () {
    wakeUpGeneration &+= 1
    wakeUpWorkItem?.cancel()
    wakeUpWorkItem = nil
    let generation = wakeUpGeneration

    // Wait for devices to initialize, not sure what delay is appropriate
    let initialWork = DispatchWorkItem {
      guard generation == wakeUpGeneration else { return }
      if !enabled {
        ignoreEvents = false
        deviceBeforeSleep = nil
        return
      }
      guard let lastDevice = deviceBeforeSleep ?? lastKnownDeviceStack.last else {
        deviceBeforeSleep = nil
        ignoreEvents = false
        setupAudio()
        return
      }
      var tries = 0
      let maxTries = 5

      func checkLastKnownDeviceActive () {
        guard generation == wakeUpGeneration else { return }
        if !enabled {
          ignoreEvents = false
          deviceBeforeSleep = nil
          return
        }
        tries += 1
        if tries <= maxTries {
          let newDevice = Outputs.allowedDevices.first(where: { $0.id == lastDevice.id || $0.name == lastDevice.name })
          if let newDevice = newDevice, newDevice.isAlive(), newDevice.nominalSampleRate() != nil {
            pushLastKnownDevice(newDevice)
            deviceBeforeSleep = nil
            ignoreEvents = false
            setupAudio()
          } else {
            let retryWork = DispatchWorkItem {
              checkLastKnownDeviceActive()
            }
            wakeUpWorkItem = retryWork
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1000), execute: retryWork)
          }
        } else {
          // Tried as much as we could, continue with something else
          deviceBeforeSleep = nil
          ignoreEvents = false
          setupAudio()
        }
      }

      checkLastKnownDeviceActive()
    }
    wakeUpWorkItem = initialWork
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1000), execute: initialWork)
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
    let appPath = Bundle.main.bundleURL.path
    let task = Process()
    task.launchPath = "/usr/bin/open"
    task.arguments = ["-n", appPath]
    do {
      try task.run()
    } catch {
      Console.log("Failed to relaunch eqMac: \(error)")
    }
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
    AudioDeviceEvents.stopPipelineListeners()
    clearSelectedDeviceListeners()

    driverVolumeChangedListener?.isListening = false
    driverVolumeChangedListener = nil

    driverMuteChangedListener?.isListening = false
    driverMuteChangedListener = nil
    
    audioPipelineIsRunningListener?.isListening = false
    audioPipelineIsRunningListener = nil
  }
  
  static var version: String {
    return Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0.0.0"
  }
  
  static func newState (_ state: ApplicationState) {
    if state.enabled != enabled {
      enabled = state.enabled
    }
  }

  static func scheduleStateSave (_ state: ApplicationState) {
    pendingStateSaveWorkItem?.cancel()
    let workItem = DispatchWorkItem {
      Storage[.state] = state
      pendingStateSaveWorkItem = nil
    }
    pendingStateSaveWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: workItem)
  }

  static func flushStateSave () {
    pendingStateSaveWorkItem?.cancel()
    pendingStateSaveWorkItem = nil
    Storage[.state] = store.state
    Storage.synchronize()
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
  
  // Custom dispatch function. Always dispatches asynchronously on the main queue
  // because ReSwift Store is not thread-safe and rejects re-entrant dispatches.
  static func dispatchAction (_ action: Action, onMainThread: Bool = true) {
    DispatchQueue.main.async {
      store.dispatch(action)
    }
  }
}

