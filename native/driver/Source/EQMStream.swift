//
// EQMStream.swift
// eqMac
//
// Created by Nodeful on 15/08/2021.
// Copyright © 2021 Bitgapp. All rights reserved.
//

import Foundation
import CoreAudio.AudioServerPlugIn
import Shared

class EQMStream: EQMObject {
  private static var _inputActive = true
  private static var _outputActive = true

  static var inputActive: Bool {
    get {
      EQMDriver.mutex.lock()
      defer { EQMDriver.mutex.unlock() }
      return _inputActive
    }
    set {
      EQMDriver.mutex.lock()
      _inputActive = newValue
      EQMDriver.mutex.unlock()
    }
  }

  static var outputActive: Bool {
    get {
      EQMDriver.mutex.lock()
      defer { EQMDriver.mutex.unlock() }
      return _outputActive
    }
    set {
      EQMDriver.mutex.lock()
      _outputActive = newValue
      EQMDriver.mutex.unlock()
    }
  }
  
  static func hasProperty (objectID: AudioObjectID? = nil, address: AudioObjectPropertyAddress) -> Bool {
    switch address.mSelector {
    case kAudioObjectPropertyBaseClass,
         kAudioObjectPropertyClass,
         kAudioObjectPropertyOwner,
         kAudioObjectPropertyOwnedObjects,
         kAudioStreamPropertyIsActive,
         kAudioStreamPropertyDirection,
         kAudioStreamPropertyTerminalType,
         kAudioStreamPropertyStartingChannel,
         kAudioStreamPropertyLatency,
         kAudioStreamPropertyVirtualFormat,
         kAudioStreamPropertyPhysicalFormat,
         kAudioStreamPropertyAvailableVirtualFormats,
         kAudioStreamPropertyAvailablePhysicalFormats:
      return true
    default:
      return false
    }
  }
  
  static func isPropertySettable (objectID: AudioObjectID? = nil, address: AudioObjectPropertyAddress) -> Bool {
    switch address.mSelector {
    case kAudioStreamPropertyIsActive,
         kAudioStreamPropertyVirtualFormat,
         kAudioStreamPropertyPhysicalFormat:
      return true
    default:
      return false
    }
  }
  
  static func getPropertyDataSize (objectID: AudioObjectID? = nil, address: AudioObjectPropertyAddress) -> UInt32? {
    switch address.mSelector {
    case kAudioObjectPropertyBaseClass: return Memory.sizeof(AudioClassID.self)
    case kAudioObjectPropertyClass: return Memory.sizeof(AudioClassID.self)
    case kAudioObjectPropertyOwner: return Memory.sizeof(AudioObjectID.self)
    case kAudioObjectPropertyOwnedObjects: return 0 * Memory.sizeof(AudioObjectID.self)
    case kAudioStreamPropertyIsActive: return Memory.sizeof(UInt32.self)
    case kAudioStreamPropertyDirection: return Memory.sizeof(UInt32.self)
    case kAudioStreamPropertyTerminalType: return Memory.sizeof(UInt32.self)
    case kAudioStreamPropertyStartingChannel: return Memory.sizeof(UInt32.self)
    case kAudioStreamPropertyLatency: return Memory.sizeof(UInt32.self)
    case kAudioStreamPropertyVirtualFormat,
         kAudioStreamPropertyPhysicalFormat: return Memory.sizeof(AudioStreamBasicDescription.self)
    case kAudioStreamPropertyAvailableVirtualFormats,
         kAudioStreamPropertyAvailablePhysicalFormats: return UInt32(kEQMDeviceSupportedSampleRates.count) * Memory.sizeof(AudioStreamRangedDescription.self)
    default:
      return nil
    }
  }
  
  static func getPropertyData (objectID: AudioObjectID?, address: AudioObjectPropertyAddress, inDataSize: UInt32, inData: UnsafeRawPointer?) -> EQMObjectProperty? {
    
    switch address.mSelector {
    case kAudioObjectPropertyBaseClass:
      // The base class for kAudioStreamClassID is kAudioObjectClassID
      return .audioClassID(kAudioObjectClassID)
    case kAudioObjectPropertyClass:
      // The class is always kAudioStreamClassID for streams created by drivers
      return .audioClassID(kAudioStreamClassID)
    case kAudioObjectPropertyOwner:
      // The stream's owner is the device object
      return .audioObjectID(kObjectID_Device)
    case kAudioObjectPropertyOwnedObjects:
      // Streams do not own any objects
      return .objectIDList([])
    case kAudioStreamPropertyIsActive:
      // This property tells the device whether or not the given stream is going to
      // be used for IO. Note that we need to take the state lock to examine this
      // value.
      let active = objectID == kObjectID_Stream_Input ? inputActive : outputActive
      return .integer(active ? 1 : 0)
    case kAudioStreamPropertyDirection:
      // This returns whether the stream is an input stream or an output stream.
      return .integer(objectID == kObjectID_Stream_Input ? 1 : 0)
    case kAudioStreamPropertyTerminalType:
      // This returns a value that indicates what is at the other end of the stream
      // such as a speaker or headphones, or a microphone. Values for this property
      // are defined in <CoreAudio/AudioHardwareBase.h>
      switch objectID {
      case kObjectID_Stream_Input: return .integer(kAudioStreamTerminalTypeMicrophone)
      case kObjectID_Stream_Output: return .integer(kAudioStreamTerminalTypeSpeaker)
      default: return .integer(kAudioStreamTerminalTypeUnknown)
      }
    case kAudioStreamPropertyStartingChannel:
      // This property returns the absolute channel number for the first channel in
      // the stream. For exmaple, if a device has two output streams with two
      // channels each, then the starting channel number for the first stream is 1
      // and ths starting channel number fo the second stream is 3.
      return .integer(1)
    case kAudioStreamPropertyLatency:
      // This property returns any additonal presentation latency the stream has.
      return .integer(0)
    case kAudioStreamPropertyVirtualFormat,
         kAudioStreamPropertyPhysicalFormat:
      // This returns the current format of the stream in an
      // AudioStreamBasicDescription. Note that we need to hold the state lock to get
      // this value.
      // Note that for devices that don't override the mix operation, the virtual
      // format has to be the same as the physical format.
      
      return .streamDescription(
        EQMDevice.getDescription(for: EQMDevice.sampleRate)
      )
    case kAudioStreamPropertyAvailableVirtualFormats,
         kAudioStreamPropertyAvailablePhysicalFormats:
      // This returns an array of AudioStreamRangedDescriptions that describe what
      // formats are supported.
      
      // Calculate the number of items that have been requested. Note that this
      // number is allowed to be smaller than the actual size of the list. In such
      // case, only that number of items will be returned
      
      // fill out the return array
      
      let formats = ContiguousArray(kEQMDeviceSupportedSampleRates.map { sampleRate in
        return AudioStreamRangedDescription(
          mFormat: EQMDevice.getDescription(for: sampleRate),
          mSampleRateRange: AudioValueRange(
            mMinimum: sampleRate,
            mMaximum: sampleRate
          )
        )
      })
      
      return .streamDescriptionList(formats)
    default: return nil
    }
  }
  
  static func setPropertyData (client: EQMClient?, objectID: AudioObjectID?, address: AudioObjectPropertyAddress, dataSize: UInt32, data: UnsafeRawPointer, changedProperties: inout [AudioObjectPropertyAddress]) -> OSStatus {
    switch address.mSelector {
    case kAudioStreamPropertyIsActive:
      // Changing the active state of a stream doesn't affect IO or change the structure
      // so we can just save the state and send the notification.
      guard dataSize >= Memory.sizeof(UInt32.self) else {
        return kAudioHardwareBadPropertySizeError
      }

      let activeInt = data.load(as: UInt32.self)
      let active = activeInt != 0
      
      switch objectID {
      case kObjectID_Stream_Input:
        inputActive = active
        changedProperties.append(
          .init(
            mSelector: kAudioStreamPropertyIsActive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMaster
          )
        )
        break
      case kObjectID_Stream_Output:
        outputActive = active
        changedProperties.append(
          .init(
            mSelector: kAudioStreamPropertyIsActive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMaster
          )
        )
        break
      default: return kAudioHardwareBadObjectError
      }
      
      return noErr
    case kAudioStreamPropertyVirtualFormat,
         kAudioStreamPropertyPhysicalFormat:
      // Changing the stream format needs to be handled via the
      // RequestConfigChange/PerformConfigChange machinery. Note that because this
      // device only supports 2 channel 32 bit float data, the only thing that can
      // change is the sample rate.
      guard dataSize >= Memory.sizeof(AudioStreamBasicDescription.self) else {
        return kAudioHardwareBadPropertySizeError
      }

      let newDescription = data.load(as: AudioStreamBasicDescription.self)
      let expectedFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked

      if !kEQMDeviceSupportedSampleRates.contains(newDescription.mSampleRate)
        || newDescription.mFormatID != kAudioFormatLinearPCM
        || newDescription.mFormatFlags != expectedFlags
        || newDescription.mBytesPerPacket != kBytesPerFrame
        || newDescription.mFramesPerPacket != 1
        || newDescription.mBytesPerFrame != kBytesPerFrame
        || newDescription.mChannelsPerFrame != kChannelCount
        || newDescription.mBitsPerChannel != kBitsPerChannel
      {
        return kAudioDeviceUnsupportedFormatError
      }
      
      // If we made it this far, the requested format is something we support, so make sure the sample rate is actually different
      if EQMDevice.sampleRate != newDescription.mSampleRate {
        // we dispatch this so that the change can happen asynchronously
        DispatchQueue.global(qos: .default).async {
          guard let host = EQMDriver.host else { return }
          _ = host.pointee.RequestDeviceConfigurationChange(
            host,
            kObjectID_Device,
            UInt64(newDescription.mSampleRate),
            nil
          )
        }
      }
      return noErr
    default: return kAudioHardwareUnknownPropertyError
    }
  }
}
