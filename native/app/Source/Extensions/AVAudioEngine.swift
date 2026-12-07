//
//  AVAudioEngine.swift
//  eqMac
//
//  Created by Romans Kisils on 29/12/2019.
//  Copyright © 2019 Romans Kisils. All rights reserved.
//

import Foundation
import AVFoundation
import AMCoreAudio
import AudioToolbox

extension AVAudioEngine {
  func setInputDevice (_ device: AudioDevice) {
    guard let audioUnit = inputNode.audioUnit else {
      Console.log("Failed to set input device: inputNode.audioUnit is nil")
      return
    }
    var id = device.id
    checkErr(
      AudioUnitSetProperty(
        audioUnit,
        kAudioOutputUnitProperty_CurrentDevice,
        kAudioUnitScope_Global,
        0,
        &id,
        UInt32(MemoryLayout<AudioDeviceID>.size)
      )
    )
  }

  func setOutputDevice (_ device: AudioDevice) {
    guard let audioUnit = outputNode.audioUnit else {
      Console.log("Failed to set output device: outputNode.audioUnit is nil")
      return
    }
    var id = device.id
    checkErr(
      AudioUnitSetProperty(
        audioUnit,
        kAudioOutputUnitProperty_CurrentDevice,
        kAudioUnitScope_Global,
        0,
        &id,
        UInt32(MemoryLayout<AudioDeviceID>.size)
      )
    )
  }
}
