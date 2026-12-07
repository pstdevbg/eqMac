//
//  Output.swift
//  eqMac
//
//  Created by Roman Kisil on 05/11/2018.
//  Copyright © 2018 Roman Kisil. All rights reserved.
//

import Foundation
import AMCoreAudio
import SwiftyUserDefaults
import EmitterKit
import AVFoundation
import AudioToolbox
import Shared

final class OutputRenderContext {
  let engineContext: EngineRenderContext?
  let engineContextPtr: UnsafeMutableRawPointer?
  let isActive = AtomicBool(false)
  let outputLastSampleTime = AtomicDouble(-1)
  let sampleOffset = AtomicDouble(0)
  let safetyOffset = AtomicDouble(0)
  let needsOffsetReset = AtomicBool(true)
  let resetCount = AtomicInt64(0)

  init (engineContext: EngineRenderContext?) {
    self.engineContext = engineContext
    self.engineContextPtr = engineContext.map { Unmanaged.passUnretained($0).toOpaque() }
  }
}

class Output {
  var device: AudioDevice
  let volume: Volume
  var outputEngine = AVAudioEngine()
  var player = AVAudioPlayerNode()
  var varispeed = AVAudioUnitVarispeed()
  let deviceChanged = EmitterKit.Event<AudioDevice>()

  let renderContext: OutputRenderContext

  var lastSampleTime: Double {
    get { return renderContext.outputLastSampleTime.load() }
    set { renderContext.outputLastSampleTime.store(newValue) }
  }

  var safetyOffset: Double {
    get { return renderContext.safetyOffset.load() }
    set { renderContext.safetyOffset.store(newValue) }
  }

  var sampleOffset: Double {
    get { return renderContext.sampleOffset.load() }
    set { renderContext.sampleOffset.store(newValue) }
  }

  var integral: Double = 0
  var initialVarispeedRate: Float = 1.0
  var lowestVarispeedRate: Float = 0.998
  var highestVarispeedRate: Float = 1.002

  private var callbackRefCon: UnsafeMutableRawPointer?
  private var startWorkItem: DispatchWorkItem?
  private var configChangeObserver: NSObjectProtocol?
  private var computeVarispeedRateTimer: DispatchSourceTimer?
  private var safetyOffsetsHistory: [Double] = []
  private var lastObservedResetCount: Int64 = 0
  private let isStopped = AtomicBool(false)

  init (device: AudioDevice, engine: Engine? = Application.engine) {
    Console.log("Creating Output for Device: " + device.name)
    self.device = device
    self.volume = Volume()
    self.renderContext = OutputRenderContext(engineContext: engine?.renderContext)

    outputEngine.setOutputDevice(device)

    let nominalSampleRate = device.nominalSampleRate() ?? device.actualSampleRate() ?? 48_000
    let safeSampleRate = nominalSampleRate > 0 ? nominalSampleRate : 48_000

    updateVarispeedRates(fallbackSampleRate: safeSampleRate)

    let computedSafetyOffset = Output.computeSafetyOffset(for: device)
    renderContext.safetyOffset.store(computedSafetyOffset)
    Console.log("Safety Offset: \(computedSafetyOffset)")

    guard let format = AVAudioFormat(
      standardFormatWithSampleRate: safeSampleRate,
      channels: 2
    ) else {
      Console.log("Failed to create AVAudioFormat for Output device at sample rate \(safeSampleRate)")
      return
    }

    outputEngine.attach(player)
    outputEngine.attach(varispeed)
    outputEngine.attach(volume.mixer)

    outputEngine.connect(player, to: varispeed, format: format)
    outputEngine.connect(varispeed, to: volume.mixer, format: format)
    outputEngine.connect(volume.mixer, to: outputEngine.mainMixerNode, format: format)

    self.setupCallback()

    configChangeObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: outputEngine,
      queue: .main
    ) { [weak self] _ in
      self?.handleConfigurationChange()
    }

    let workItem = DispatchWorkItem { [weak self] in
      guard let self = self, !self.isStopped.load() else { return }
      self.start()
      self.startComputeVarispeedRate()
    }
    startWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200), execute: workItem)
  }

  private func updateVarispeedRates (fallbackSampleRate: Double) {
    let driverActualRate = Driver.device?.actualSampleRate() ?? Driver.device?.nominalSampleRate() ?? fallbackSampleRate
    let deviceActualRate = device.actualSampleRate() ?? device.nominalSampleRate() ?? fallbackSampleRate
    let computedRate: Float
    if driverActualRate > 0, deviceActualRate > 0 {
      let ratio = Float(driverActualRate / deviceActualRate)
      computedRate = ratio.isFinite && ratio > 0 ? ratio : 1.0
    } else {
      computedRate = 1.0
    }

    varispeed.rate = computedRate
    initialVarispeedRate = computedRate
    // Clamp new rate to not exceed 0.2% in either direction
    let bounds = 0.002
    lowestVarispeedRate = initialVarispeedRate * Float(1.0 - bounds)
    highestVarispeedRate = initialVarispeedRate * Float(1.0 + bounds)
    Console.log("Varispeed Rate: \(varispeed.rate), Lowest: \(lowestVarispeedRate), Highest: \(highestVarispeedRate)")
  }

  private func handleConfigurationChange () {
    guard !isStopped.load() else { return }
    Console.log("Output Engine configuration changed, reconfiguring and restarting")
    renderContext.isActive.store(false)

    if outputEngine.isRunning {
      outputEngine.stop()
    }
    removeCallback()

    let nominalSampleRate = device.nominalSampleRate() ?? device.actualSampleRate() ?? 48_000
    let safeSampleRate = nominalSampleRate > 0 ? nominalSampleRate : 48_000

    updateVarispeedRates(fallbackSampleRate: safeSampleRate)
    renderContext.safetyOffset.store(Output.computeSafetyOffset(for: device))
    renderContext.needsOffsetReset.store(true)
    safetyOffsetsHistory.removeAll()
    integral = 0

    if let format = AVAudioFormat(standardFormatWithSampleRate: safeSampleRate, channels: 2) {
      outputEngine.disconnectNodeInput(varispeed)
      outputEngine.disconnectNodeInput(volume.mixer)
      outputEngine.disconnectNodeInput(outputEngine.mainMixerNode)
      outputEngine.connect(player, to: varispeed, format: format)
      outputEngine.connect(varispeed, to: volume.mixer, format: format)
      outputEngine.connect(volume.mixer, to: outputEngine.mainMixerNode, format: format)
    }

    setupCallback()
    start()
  }

  private static func computeSafetyOffset (for outputDevice: AudioDevice) -> Double {
    let inputDevice = Driver.device
    let inputOffset = Double(inputDevice?.safetyOffset(direction: .recording) ?? 0)
    let rawInputBuffer = inputDevice?.bufferFrameSize(direction: .recording) ?? 0
    let inputBuffer = rawInputBuffer > 0 ? Double(rawInputBuffer) : 512.0
    let outputOffset = Double(outputDevice.safetyOffset(direction: .playback) ?? 0)
    let rawOutputBuffer = outputDevice.bufferFrameSize(direction: .playback)
    let outputBuffer = rawOutputBuffer > 0 ? Double(rawOutputBuffer) : 512.0

    let driverRate = inputDevice?.actualSampleRate() ?? inputDevice?.nominalSampleRate() ?? 48_000
    let outputRate = outputDevice.actualSampleRate() ?? outputDevice.nominalSampleRate() ?? driverRate
    let rateRatio = (driverRate > 0 && outputRate > 0) ? (driverRate / outputRate) : 1.0

    // Convert output-device frames into input (driver) frame domain to match varispeed input sampleTime
    let computed = (inputOffset + inputBuffer) + (outputOffset + outputBuffer) * rateRatio
    return max(computed, 256.0)
  }

  private func setupCallback () {
    removeCallback()
    let refCon = Unmanaged.passRetained(renderContext).toOpaque()
    var callbackStruct = AURenderCallbackStruct(
      inputProc: Output.callback,
      inputProcRefCon: refCon
    )

    if let err = checkErr(
      AudioUnitSetProperty(
        varispeed.audioUnit,
        kAudioUnitProperty_SetRenderCallback,
        kAudioUnitScope_Input,
        0,
        &callbackStruct,
        UInt32(MemoryLayout<AURenderCallbackStruct>.size)
      )
    ) {
      Unmanaged<OutputRenderContext>.fromOpaque(refCon).release()
      Console.log("Failed to set Output render callback: \(err)")
      return
    }
    callbackRefCon = refCon
  }

  private func removeCallback () {
    var emptyCallback = AURenderCallbackStruct(inputProc: nil, inputProcRefCon: nil)
    AudioUnitSetProperty(
      varispeed.audioUnit,
      kAudioUnitProperty_SetRenderCallback,
      kAudioUnitScope_Input,
      0,
      &emptyCallback,
      UInt32(MemoryLayout<AURenderCallbackStruct>.size)
    )

    if let refCon = callbackRefCon {
      Unmanaged<OutputRenderContext>.fromOpaque(refCon).release()
      callbackRefCon = nil
    }
  }

  private static let callback: AURenderCallback = {
    (inRefCon: UnsafeMutableRawPointer,
     ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
     inTimeStamp: UnsafePointer<AudioTimeStamp>,
     inBusNumber: UInt32,
     inNumberFrames: UInt32,
     ioData: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus in

    guard let ioData = ioData else { return noErr }
    let abl = UnsafeMutableAudioBufferListPointer(ioData)

    let context = Unmanaged<OutputRenderContext>.fromOpaque(inRefCon).takeUnretainedValue()
    guard context.isActive.load(),
          let enginePtr = context.engineContextPtr,
          inTimeStamp.pointee.mFlags.contains(.sampleTimeValid) else {
      makeBufferSilent(abl)
      return noErr
    }

    let engineContext = Unmanaged<EngineRenderContext>.fromOpaque(enginePtr).takeUnretainedValue()
    guard engineContext.isActive.load() else {
      makeBufferSilent(abl)
      return noErr
    }

    let inputLastTime = engineContext.lastSampleTime.load()
    let sampleTime = inTimeStamp.pointee.mSampleTime
    guard inputLastTime >= 0, inputLastTime.isFinite, sampleTime.isFinite else {
      makeBufferSilent(abl)
      return noErr
    }

    let prevOutputTime = context.outputLastSampleTime.load()
    if prevOutputTime < 0 || context.needsOffsetReset.exchange(false) {
      context.sampleOffset.store(inputLastTime - sampleTime)
      context.outputLastSampleTime.store(sampleTime)
      context.resetCount.wrappingIncrement()
      makeBufferSilent(abl)
      return noErr
    }

    context.outputLastSampleTime.store(sampleTime)

    let sampleOffset = context.sampleOffset.load()
    let safetyOffset = context.safetyOffset.load()
    let fromDouble = sampleTime + sampleOffset - safetyOffset
    guard fromDouble.isFinite else {
      makeBufferSilent(abl)
      context.needsOffsetReset.store(true)
      return noErr
    }

    let from = Int64(fromDouble)
    let to = from + Int64(inNumberFrames)
    let err = engineContext.buffer.read(into: ioData, from: from, to: to)

    if err != .noError {
      makeBufferSilent(abl)
      context.needsOffsetReset.store(true)
      return noErr
    }

    return noErr
  }

  private func start () {
    guard !isStopped.load() else { return }
    outputEngine.prepare()
    Console.log("Starting Output Engine")
    Console.log(outputEngine)
    do {
      renderContext.isActive.store(true)
      try outputEngine.start()
      Console.log("Output Engine started")
    } catch {
      renderContext.isActive.store(false)
      Console.log("Failed to start Output Engine: \(error)")
    }
  }

  // PI Controller to adjust Varispeed rate around initialVarispeedRate to keep buffer fill near safetyOffset
  private let computeVarispeedCyclesPerSecond = 10
  private func startComputeVarispeedRate () {
    stopComputeVarispeedRate()
    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
    timer.setEventHandler { [weak self] in
      self?.computeVarispeedRate()
    }
    timer.schedule(deadline: .now(), repeating: .milliseconds(1000 / computeVarispeedCyclesPerSecond))
    computeVarispeedRateTimer = timer
    timer.resume()
  }

  private func stopComputeVarispeedRate () {
    computeVarispeedRateTimer?.cancel()
    computeVarispeedRateTimer = nil
  }

  private func computeVarispeedRate () {
    guard !isStopped.load(),
          renderContext.isActive.load(),
          let engineContext = renderContext.engineContext,
          engineContext.isActive.load() else { return }

    let currentResetCount = renderContext.resetCount.load()
    if currentResetCount != lastObservedResetCount {
      lastObservedResetCount = currentResetCount
      safetyOffsetsHistory.removeAll()
      integral = 0
      varispeed.rate = initialVarispeedRate
      return
    }

    let inputLastTime = engineContext.lastSampleTime.load()
    let outputLastTime = renderContext.outputLastSampleTime.load()
    if inputLastTime < 0 || outputLastTime < 0 { return }

    let currentSampleOffset = renderContext.sampleOffset.load()
    let targetSafetyOffset = renderContext.safetyOffset.load()
    guard targetSafetyOffset > 0 else { return }

    // Current ring buffer fill (distance from read head to write head, in frames).
    let currentBufferFill = inputLastTime - (outputLastTime + currentSampleOffset - targetSafetyOffset)
    guard currentBufferFill.isFinite else { return }

    safetyOffsetsHistory.insert(currentBufferFill, at: 0)
    let historyMaxLength = computeVarispeedCyclesPerSecond
    if safetyOffsetsHistory.count > historyMaxLength {
      safetyOffsetsHistory.removeLast(safetyOffsetsHistory.count - historyMaxLength)
    }
    let averageBufferFill = safetyOffsetsHistory.reduce(0, +) / Double(safetyOffsetsHistory.count)

    // Positive fillError => buffer fuller than target => speed up slightly.
    // Negative fillError => buffer emptier than target => slow down slightly.
    let fillError = averageBufferFill - targetSafetyOffset
    let normalizedError = (fillError / max(targetSafetyOffset, 1.0)).clamp(min: -1.0, max: 1.0)

    // Well-damped PI controller applied directly around initialVarispeedRate (no double integration).
    let kp = 0.0008
    let ki = 0.00001
    let dt = 1.0 / Double(computeVarispeedCyclesPerSecond)
    let maxIntegral = 100.0 // ki * maxIntegral = 0.001 (±0.1% steady-state clock offset correction)

    integral = (integral + normalizedError * dt).clamp(min: -maxIntegral, max: maxIntegral)
    let adjustment = kp * normalizedError + ki * integral
    let candidateRate = initialVarispeedRate * Float(1.0 + adjustment)
    guard candidateRate.isFinite else { return }

    let newRate = candidateRate.clamp(min: lowestVarispeedRate, max: highestVarispeedRate)
    varispeed.rate = newRate
  }

  func resetOffsets () {
    renderContext.safetyOffset.store(Output.computeSafetyOffset(for: device))
    renderContext.needsOffsetReset.store(true)
  }

  func stop () {
    guard !isStopped.exchange(true) else { return }
    renderContext.isActive.store(false)

    startWorkItem?.cancel()
    startWorkItem = nil
    stopComputeVarispeedRate()

    if let observer = configChangeObserver {
      NotificationCenter.default.removeObserver(observer)
      configChangeObserver = nil
    }

    if outputEngine.isRunning {
      outputEngine.stop()
    }

    removeCallback()
  }

  deinit {
    stop()
  }
}
