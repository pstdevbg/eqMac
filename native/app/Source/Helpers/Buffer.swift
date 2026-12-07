//
//  Buffer.swift
//  eqMac
//
//  Created by Roman Kisil on 24/06/2018.
//  Copyright © 2018 Roman Kisil. All rights reserved.
//

import Foundation
import CoreAudio

func makeBufferSilent (_ ioData: UnsafeMutableAudioBufferListPointer) {
  for buf in ioData {
    guard let data = buf.mData, buf.mDataByteSize > 0 else { continue }
    memset(data, 0, Int(buf.mDataByteSize))
  }
}

func bufferSilencePercent (_ ioData: UnsafeMutablePointer<AudioBufferList>) -> Double {
  let bufferList = UnsafeMutableAudioBufferListPointer(ioData)
  let sampleStride = MemoryLayout<Float>.stride
  var totalSamples = 0
  var silentSamples = 0

  for buf in bufferList {
    guard let data = buf.mData, buf.mDataByteSize > 0 else { continue }
    let count = Int(buf.mDataByteSize) / sampleStride
    guard count > 0 else { continue }
    let samples = data.assumingMemoryBound(to: Float.self)
    for i in 0 ..< count {
      if samples[i] == 0 {
        silentSamples += 1
      }
    }
    totalSamples += count
  }

  guard totalSamples > 0 else { return 100.0 }
  return (Double(silentSamples) / Double(totalSamples)) * 100.0
}
