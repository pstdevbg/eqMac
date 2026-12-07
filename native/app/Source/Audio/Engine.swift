//
//  Engine.swift
//  eqMac
//
//  Created by Roman Kisil on 10/01/2018.
//  Copyright © 2018 Roman Kisil. All rights reserved.
//

import Cocoa
import AMCoreAudio
//import EventKit
import AVFoundation
import Foundation
import AudioToolbox
import EmitterKit
import Shared

final class EngineRenderContext {
  let buffer: CircularBuffer<Float>
  let lastSampleTime = AtomicDouble(-1)
  let isActive = AtomicBool(false)

  init (buffer: CircularBuffer<Float>) {
    self.buffer = buffer
  }
}

class Engine {

  let engine: AVAudioEngine
  let sources: Sources
  let equalizers: Equalizers
  private(set) var format: AVAudioFormat
  let renderContext: EngineRenderContext

  var buffer: CircularBuffer<Float> {
    return renderContext.buffer
  }

  var lastSampleTime: Double {
    get {
      return renderContext.lastSampleTime.load()
    }
    set {
      renderContext.lastSampleTime.store(newValue)
    }
  }

  private var renderNotifyUnit: AudioUnit?
  private var renderNotifyRefCon: UnsafeMutableRawPointer?
  private var configChangeObserver: NSObjectProtocol?
  private let isStopped = AtomicBool(false)

  init () {
    Console.log("Creating Engine")
    engine = AVAudioEngine()
    sources = Sources()
    equalizers = Equalizers()

    // Sink audio into void
    engine.mainMixerNode.outputVolume = 0

    // Setup Buffer with safe fallback and bounded memory footprint
    let rawFrames = Driver.device?.bufferFrameSize(direction: .playback) ?? 0
    let framesPerSample = rawFrames > 0 ? Int(rawFrames) : 512
    let bufferCapacity = max(framesPerSample * 64, 65_536)
    let circularBuffer = CircularBuffer<Float>(channelCount: 2, capacity: bufferCapacity)
    renderContext = EngineRenderContext(buffer: circularBuffer)

    // Attach Source
    engine.setInputDevice(sources.system.device)
    format = engine.inputNode.inputFormat(forBus: 0)
    Console.log("Set Input Engine format to: \(format.description)")

    guard let activeEQ = equalizers.active else {
      Console.log("Failed to create Engine: no active equalizer")
      return
    }
    activeEQ.sampleRate = format.sampleRate

    // Attach Effects
    engine.attach(activeEQ.eq)

    // Chain
    engine.connect(engine.inputNode, to: activeEQ.eq, format: format)
    engine.connect(activeEQ.eq, to: engine.mainMixerNode, format: format)

    // Render callback
    let audioUnit = (activeEQ.eq as AVAudioUnit).audioUnit
    guard installRenderNotify(for: audioUnit) else {
      return
    }

    configChangeObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: engine,
      queue: .main
    ) { [weak self] _ in
      self?.handleConfigurationChange()
    }

    // Start Engine
    engine.prepare()
    Console.log(engine)
    do {
      renderContext.isActive.store(true)
      try engine.start()
    } catch {
      renderContext.isActive.store(false)
      Console.log("Failed to start Input Engine: \(error)")
    }
  }

  @discardableResult
  private func installRenderNotify (for audioUnit: AudioUnit) -> Bool {
    removeRenderNotify()
    let refCon = Unmanaged.passRetained(renderContext).toOpaque()
    if let err = checkErr(AudioUnitAddRenderNotify(audioUnit,
                                                   Engine.renderCallback,
                                                   refCon)) {
      Unmanaged<EngineRenderContext>.fromOpaque(refCon).release()
      Console.log(err)
      return false
    }
    renderNotifyUnit = audioUnit
    renderNotifyRefCon = refCon
    return true
  }

  private func removeRenderNotify () {
    if let audioUnit = renderNotifyUnit, let refCon = renderNotifyRefCon {
      AudioUnitRemoveRenderNotify(audioUnit, Engine.renderCallback, refCon)
      Unmanaged<EngineRenderContext>.fromOpaque(refCon).release()
      renderNotifyUnit = nil
      renderNotifyRefCon = nil
    }
  }

  private func handleConfigurationChange () {
    guard !isStopped.load() else { return }
    Console.log("Input Engine configuration changed, reconfiguring and restarting")
    renderContext.isActive.store(false)

    if engine.isRunning {
      engine.stop()
    }
    removeRenderNotify()

    let newFormat = engine.inputNode.inputFormat(forBus: 0)
    if newFormat.sampleRate > 0 && newFormat.channelCount > 0 {
      format = newFormat
    }

    guard let activeEQ = equalizers.active else { return }
    activeEQ.sampleRate = format.sampleRate

    engine.disconnectNodeInput(activeEQ.eq)
    engine.disconnectNodeInput(engine.mainMixerNode)
    engine.connect(engine.inputNode, to: activeEQ.eq, format: format)
    engine.connect(activeEQ.eq, to: engine.mainMixerNode, format: format)

    let audioUnit = (activeEQ.eq as AVAudioUnit).audioUnit
    guard installRenderNotify(for: audioUnit) else { return }

    engine.prepare()
    do {
      renderContext.isActive.store(true)
      try engine.start()
    } catch {
      renderContext.isActive.store(false)
      Console.log("Failed to restart Input Engine after configuration change: \(error)")
    }
  }

  private static let renderCallback: AURenderCallback = {
    (inRefCon: UnsafeMutableRawPointer,
     ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
     inTimeStamp: UnsafePointer<AudioTimeStamp>,
     inBusNumber: UInt32,
     inNumberFrames: UInt32,
     ioData: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus in

    let flags = ioActionFlags.pointee
    guard flags.contains(.unitRenderAction_PostRender),
          !flags.contains(.unitRenderAction_PostRenderError),
          inTimeStamp.pointee.mFlags.contains(.sampleTimeValid),
          let ioData = ioData else {
      return noErr
    }

    let context = Unmanaged<EngineRenderContext>.fromOpaque(inRefCon).takeUnretainedValue()
    guard context.isActive.load() else { return noErr }

    let sampleTime = inTimeStamp.pointee.mSampleTime
    guard sampleTime.isFinite else { return noErr }

    let start = Int64(sampleTime)
    let end = start + Int64(inNumberFrames)
    if context.buffer.write(from: ioData, start: start, end: end) != .noError {
      return noErr
    }
    context.lastSampleTime.store(sampleTime)

    return noErr
  }

  func stop () {
    guard !isStopped.exchange(true) else { return }
    renderContext.isActive.store(false)

    if let observer = configChangeObserver {
      NotificationCenter.default.removeObserver(observer)
      configChangeObserver = nil
    }

    if engine.isRunning {
      engine.stop()
    }

    removeRenderNotify()
  }

  deinit {
    stop()
  }
}
