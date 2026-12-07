//
// EQMObject.swift
// eqMac
//
// Created by Romans Kisils on 21/08/2021.
// Copyright © 2021 Bitgapp. All rights reserved.
//

import Foundation
import CoreAudio.AudioServerPlugIn
import Shared

struct EQMChannelLayout {
  let tag: AudioChannelLayoutTag
  let bitmap: AudioChannelBitmap
  let descriptions: [AudioChannelDescription]
}

protocol EQMObject: AnyObject {
  static func hasProperty (objectID: AudioObjectID?, address: AudioObjectPropertyAddress) -> Bool
  static func isPropertySettable (objectID: AudioObjectID?, address: AudioObjectPropertyAddress) -> Bool
  static func getPropertyDataSize (objectID: AudioObjectID?, address: AudioObjectPropertyAddress) -> UInt32?
  static func getPropertyData (objectID: AudioObjectID?, address: AudioObjectPropertyAddress, inDataSize: UInt32, inData: UnsafeRawPointer?) -> EQMObjectProperty?
  static func setPropertyData (client: EQMClient?, objectID: AudioObjectID?, address: AudioObjectPropertyAddress, dataSize: UInt32, data: UnsafeRawPointer, changedProperties: inout [AudioObjectPropertyAddress]) -> OSStatus
}

enum EQMObjectProperty {
  // Primitives
  case null (Void? = nil)
  case audioClassID(AudioClassID)
  case audioObjectID(AudioObjectID)
  case bool(CFBoolean)
  case string(CFString)
  case integer(UInt32)
  case float32(Float32)
  case float64(Float64)
  case url(CFURL)
  case scope(AudioObjectPropertyScope)
  case element(AudioObjectPropertyElement)
  case cfPropertyList(CFPropertyList)

  // Structs
  case streamDescription(AudioStreamBasicDescription)
  case channelLayout(EQMChannelLayout)
  case valueRange(AudioValueRange)

  // Arrays
  case objectIDList(ContiguousArray<AudioObjectID>)
  case customPropertyInfoList(ContiguousArray<AudioServerPlugInCustomPropertyInfo>)
  case streamDescriptionList(ContiguousArray<AudioStreamRangedDescription>)
  case valueRangeList(ContiguousArray<AudioValueRange>)
  case integerList(ContiguousArray<UInt32>)

  func write (to address: UnsafeMutableRawPointer, size: UnsafeMutablePointer<UInt32>, requestedSize: UInt32) -> OSStatus {
    switch self {
    case .null(_):
      size.pointee = 0
      return noErr
    case .bool(let data):
      return self.write(cfObject: data, address: address, size: size, requestedSize: requestedSize)
    case .string(let data):
      return self.write(cfObject: data, address: address, size: size, requestedSize: requestedSize)
    case .url(let data):
      return self.write(cfObject: data, address: address, size: size, requestedSize: requestedSize)
    case .cfPropertyList(let data):
      return self.write(cfObject: data, address: address, size: size, requestedSize: requestedSize)

    case .float32(let data):
      return self.write(element: data, address: address, size: size, requestedSize: requestedSize)
    case .float64(let data):
      return self.write(element: data, address: address, size: size, requestedSize: requestedSize)
    case .integer(let data),
         .scope(let data),
         .element(let data),
         .audioClassID(let data),
         .audioObjectID(let data):
      return self.write(element: data, address: address, size: size, requestedSize: requestedSize)

    case .streamDescription(let data):
      return self.write(element: data, address: address, size: size, requestedSize: requestedSize)
    case .channelLayout(let data):
      return self.write(channelLayout: data, address: address, size: size, requestedSize: requestedSize)
    case .valueRange(let data):
      return self.write(element: data, address: address, size: size, requestedSize: requestedSize)

    case .objectIDList(let data):
      return self.write(array: data, address: address, size: size, requestedSize: requestedSize)
    case .customPropertyInfoList(let data):
      return self.write(array: data, address: address, size: size, requestedSize: requestedSize)
    case .streamDescriptionList(let data):
      return self.write(array: data, address: address, size: size, requestedSize: requestedSize)
    case .valueRangeList(let data):
      return self.write(array: data, address: address, size: size, requestedSize: requestedSize)
    case .integerList(let data):
      return self.write(array: data, address: address, size: size, requestedSize: requestedSize)
    }
  }

  private func write (cfObject: AnyObject, address: UnsafeMutableRawPointer, size: UnsafeMutablePointer<UInt32>, requestedSize: UInt32) -> OSStatus {
    let outSize = Memory.sizeof(UnsafeMutableRawPointer.self)

    guard requestedSize >= outSize else {
      log("​🚫​ Requested Size: \(requestedSize) < Out Size: \(outSize) (\(type(of: cfObject)))")
      return kAudioHardwareBadPropertySizeError
    }

    size.pointee = outSize
    // CoreAudio HAL takes ownership (+1) of returned CF objects and CFReleases them.
    // Writing as a raw pointer avoids ARC attempting to release uninitialized memory in outData.
    address.assumingMemoryBound(to: UnsafeMutableRawPointer.self).pointee = Unmanaged.passRetained(cfObject).toOpaque()

    return noErr
  }

  private func write<T> (element: T, address: UnsafeMutableRawPointer, size: UnsafeMutablePointer<UInt32>, requestedSize: UInt32) -> OSStatus {
    let outSize = Memory.sizeof(T.self)

    guard requestedSize >= outSize else {
      log("​🚫​ Requested Size: \(requestedSize) < Out Size: \(outSize) (\(T.self))")
      return kAudioHardwareBadPropertySizeError
    }

    size.pointee = outSize
    address.assumingMemoryBound(to: T.self).pointee = element

    return noErr
  }

  private func write (channelLayout: EQMChannelLayout, address: UnsafeMutableRawPointer, size: UnsafeMutablePointer<UInt32>, requestedSize: UInt32) -> OSStatus {
    let headerSize = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions) ?? 12
    let descStride = MemoryLayout<AudioChannelDescription>.stride
    let outSize = UInt32(headerSize + channelLayout.descriptions.count * descStride)

    guard requestedSize >= outSize else {
      log("​🚫​ Requested Size: \(requestedSize) < Out Size: \(outSize) (AudioChannelLayout)")
      return kAudioHardwareBadPropertySizeError
    }

    size.pointee = outSize

    address.storeBytes(
      of: channelLayout.tag,
      toByteOffset: MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelLayoutTag) ?? 0,
      as: AudioChannelLayoutTag.self
    )
    address.storeBytes(
      of: channelLayout.bitmap,
      toByteOffset: MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelBitmap) ?? 4,
      as: AudioChannelBitmap.self
    )
    address.storeBytes(
      of: UInt32(channelLayout.descriptions.count),
      toByteOffset: MemoryLayout<AudioChannelLayout>.offset(of: \.mNumberChannelDescriptions) ?? 8,
      as: UInt32.self
    )

    for (index, description) in channelLayout.descriptions.enumerated() {
      address.storeBytes(
        of: description,
        toByteOffset: headerSize + index * descStride,
        as: AudioChannelDescription.self
      )
    }

    return noErr
  }

  private func write<T> (array arr: ContiguousArray<T>, address: UnsafeMutableRawPointer, size: UnsafeMutablePointer<UInt32>, requestedSize: UInt32) -> OSStatus {
    let elementSize = Memory.sizeof(T.self)
    let requestedCount = Int(requestedSize / elementSize)
    let count = min(requestedCount, arr.count)
    let totalSize = UInt32(count) * elementSize

    log("Data Count: \(arr.count) - Data Size: \(UInt32(arr.count) * elementSize) - Requested Size: \(requestedSize) - Resulting Count: \(count) - Resulting Size: \(totalSize)")

    // Write data size
    size.pointee = totalSize

    // Write data
    guard count > 0 else {
      return noErr
    }

    var currentAddress = address.assumingMemoryBound(to: T.self)
    for index in 0 ..< count {
      currentAddress.pointee = arr[index]
      currentAddress = currentAddress.advanced(by: 1)
    }

    return noErr
  }
}
