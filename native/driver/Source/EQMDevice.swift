//
// EQMDevice.swift
// eqMac
//
// Created by Nodeful on 12/08/2021.
// Copyright © 2021 Bitgapp. All rights reserved.
//

import Foundation
import CoreAudio.AudioServerPlugIn
import Atomics
import Shared

class EQMDevice: EQMObject {
  private static var _name = kEQMDeviceDefaultName
  private static var _sampleRate = kDefaultSampleRate
  private static var _shown = false
  private static var _latency: UInt32 = 0

  static var name: String {
    get {
      EQMDriver.mutex.lock()
      defer { EQMDriver.mutex.unlock() }
      return _name
    }
    set {
      EQMDriver.mutex.lock()
      _name = newValue
      EQMDriver.mutex.unlock()
    }
  }

  static var sampleRate: Float64 {
    get {
      EQMDriver.mutex.lock()
      defer { EQMDriver.mutex.unlock() }
      return _sampleRate
    }
    set {
      EQMDriver.mutex.lock()
      _sampleRate = newValue
      EQMDriver.mutex.unlock()
    }
  }

  /// Accessor for callers that already hold EQMDriver.mutex.
  static var sampleRateLocked: Float64 {
    get { return _sampleRate }
    set { _sampleRate = newValue }
  }

  static var running = ManagedAtomic<Bool>(false)

  static var shown: Bool {
    get {
      EQMDriver.mutex.lock()
      defer { EQMDriver.mutex.unlock() }
      return _shown
    }
    set {
      EQMDriver.mutex.lock()
      let changed = (_shown != newValue)
      _shown = newValue
      EQMDriver.mutex.unlock()

      if changed {
        EQMDriver.propertiesUpdated(
          objectId: kObjectID_Device,
          changedProperties: [
            AudioObjectPropertyAddress(
              mSelector: kAudioDevicePropertyIsHidden,
              mScope: kAudioObjectPropertyScopeGlobal,
              mElement: kAudioObjectPropertyElementMaster
            ),
            AudioObjectPropertyAddress(
              mSelector: EQMDeviceCustom.properties.shown,
              mScope: kAudioObjectPropertyScopeGlobal,
              mElement: kAudioObjectPropertyElementMaster
            )
          ]
        )
      }
    }
  }

  static var latency: UInt32 {
    get {
      EQMDriver.mutex.lock()
      defer { EQMDriver.mutex.unlock() }
      return _latency
    }
    set {
      EQMDriver.mutex.lock()
      _latency = newValue
      EQMDriver.mutex.unlock()
    }
  }

  private static var ioCount: UInt64 = 0
  private static var hostTicksPerFrame: Float64 = 0
  static var anchorHostTime: UInt64 = 0
  static var anchorSampleTime: UInt64 = 0
  static var timestampCount: UInt64 = 0
  static var clockSeed: UInt64 = 1
  static let ioMutex = Mutex()

  static let ringBufferSize: UInt32 = 16384
  static var ringBuffer: UnsafeMutablePointer<Float32>?
  private static var hasWrittenMix = false
  private static var validStartSampleTime: Int = 0
  private static var validEndSampleTime: Int = 0

  static func updateClock (hostTicksPerFrame newHostTicksPerFrame: Float64, incrementSeed: Bool) {
    ioMutex.lock()
    defer { ioMutex.unlock() }

    hostTicksPerFrame = newHostTicksPerFrame
    timestampCount = 0
    anchorSampleTime = 0
    anchorHostTime = mach_absolute_time()
    if incrementSeed {
      clockSeed &+= 1
      if clockSeed == 0 {
        clockSeed = 1
      }
    }
  }

  static func getDescription (for samplingRate: Float64) -> AudioStreamBasicDescription {
    return AudioStreamBasicDescription(
      mSampleRate: samplingRate,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked,
      mBytesPerPacket: kBytesPerFrame,
      mFramesPerPacket: 1,
      mBytesPerFrame: kBytesPerFrame,
      mChannelsPerFrame: kChannelCount,
      mBitsPerChannel: kBitsPerChannel,
      mReserved: 0
    )
  }

  static func hasProperty (objectID: AudioObjectID? = nil, address: AudioObjectPropertyAddress) -> Bool {
    switch address.mSelector {
    case kAudioObjectPropertyBaseClass,
         kAudioObjectPropertyClass,
         kAudioObjectPropertyOwner,
         kAudioObjectPropertyName,
         kAudioObjectPropertyManufacturer,
         kAudioObjectPropertyOwnedObjects,
         kAudioDevicePropertyDeviceUID,
         kAudioDevicePropertyModelUID,
         kAudioDevicePropertyTransportType,
         kAudioDevicePropertyRelatedDevices,
         kAudioDevicePropertyClockDomain,
         kAudioDevicePropertyDeviceIsAlive,
         kAudioDevicePropertyDeviceIsRunning,
         kAudioObjectPropertyControlList,
         kAudioDevicePropertyNominalSampleRate,
         kAudioDevicePropertyAvailableNominalSampleRates,
         kAudioDevicePropertyIsHidden,
         kAudioDevicePropertyZeroTimeStampPeriod,
         kAudioDevicePropertyIcon,
         kAudioDevicePropertyStreams,
         kAudioObjectPropertyCustomPropertyInfoList,
         kAudioDevicePropertyDeviceCanBeDefaultSystemDevice,
         EQMDeviceCustom.properties.shown,
         EQMDeviceCustom.properties.version,
         EQMDeviceCustom.properties.latency,
         EQMDeviceCustom.properties.name:
      return true

    case kAudioDevicePropertyDeviceCanBeDefaultDevice,
         kAudioDevicePropertyLatency,
         kAudioDevicePropertySafetyOffset,
         kAudioDevicePropertyPreferredChannelsForStereo,
         kAudioDevicePropertyPreferredChannelLayout:
      return address.mScope == kAudioObjectPropertyScopeInput || address.mScope == kAudioObjectPropertyScopeOutput

    default:
      return false
    }
  }

  static func isPropertySettable (objectID: AudioObjectID? = nil, address: AudioObjectPropertyAddress) -> Bool {
    switch address.mSelector {
    case kAudioDevicePropertyNominalSampleRate,
         EQMDeviceCustom.properties.shown,
         EQMDeviceCustom.properties.latency,
         EQMDeviceCustom.properties.name:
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
    case kAudioObjectPropertyName: return Memory.sizeof(CFString.self)
    case kAudioObjectPropertyManufacturer: return Memory.sizeof(CFString.self)
    case kAudioObjectPropertyOwnedObjects:
      switch (address.mScope) {
      case kAudioObjectPropertyScopeGlobal: return 5 * Memory.sizeof(AudioObjectID.self)
      case kAudioObjectPropertyScopeInput: return 1 * Memory.sizeof(AudioObjectID.self)
      case kAudioObjectPropertyScopeOutput: return 4 * Memory.sizeof(AudioObjectID.self)
      default:
        return nil
      }
    case kAudioDevicePropertyDeviceUID: return Memory.sizeof(CFString.self)
    case kAudioDevicePropertyModelUID: return Memory.sizeof(CFString.self)
    case kAudioDevicePropertyTransportType: return Memory.sizeof(UInt32.self)
    case kAudioDevicePropertyRelatedDevices: return Memory.sizeof(AudioObjectID.self)
    case kAudioDevicePropertyClockDomain: return Memory.sizeof(UInt32.self)
    case kAudioDevicePropertyDeviceIsAlive: return Memory.sizeof(AudioClassID.self)
    case kAudioDevicePropertyDeviceIsRunning: return Memory.sizeof(UInt32.self)
    case kAudioDevicePropertyDeviceCanBeDefaultDevice: return Memory.sizeof(UInt32.self)
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: return Memory.sizeof(UInt32.self)
    case kAudioDevicePropertyLatency: return Memory.sizeof(UInt32.self)
    case kAudioDevicePropertyStreams:
      switch(address.mScope) {
      case kAudioObjectPropertyScopeGlobal: return 2 * Memory.sizeof(AudioObjectID.self)
      case kAudioObjectPropertyScopeInput: return Memory.sizeof(AudioObjectID.self)
      case kAudioObjectPropertyScopeOutput: return Memory.sizeof(AudioObjectID.self)
      default:
        return nil
      }
    case kAudioObjectPropertyControlList: return 3 * Memory.sizeof(AudioObjectID.self)
    case kAudioDevicePropertySafetyOffset: return Memory.sizeof(UInt32.self)
    case kAudioDevicePropertyNominalSampleRate: return Memory.sizeof(Float64.self)
    case kAudioDevicePropertyAvailableNominalSampleRates: return UInt32(kEQMDeviceSupportedSampleRates.count) * Memory.sizeof(AudioValueRange.self)
    case kAudioDevicePropertyIsHidden: return Memory.sizeof(UInt32.self)
    case kAudioDevicePropertyPreferredChannelsForStereo: return 2 * Memory.sizeof(UInt32.self)
    case kAudioDevicePropertyPreferredChannelLayout:
      let headerSize = UInt32(MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions) ?? 12)
      return headerSize + kChannelCount * Memory.sizeof(AudioChannelDescription.self)

    case kAudioDevicePropertyZeroTimeStampPeriod: return Memory.sizeof(UInt32.self)
    case kAudioDevicePropertyIcon: return Memory.sizeof(CFURL.self)

    case kAudioObjectPropertyCustomPropertyInfoList:
      return Memory.sizeof(AudioServerPlugInCustomPropertyInfo.self) * EQMDeviceCustom.properties.count
    case EQMDeviceCustom.properties.latency: return Memory.sizeof(CFNumber.self)
    case EQMDeviceCustom.properties.shown: return Memory.sizeof(CFBoolean.self)
    case EQMDeviceCustom.properties.version: return Memory.sizeof(CFString.self)
    case EQMDeviceCustom.properties.name: return Memory.sizeof(CFString.self)

    default:
      return nil
    }
  }

  static func getPropertyData (objectID: AudioObjectID? = nil, address: AudioObjectPropertyAddress, inDataSize: UInt32, inData: UnsafeRawPointer?) -> EQMObjectProperty? {
    switch address.mSelector {
    case kAudioObjectPropertyBaseClass:
      // The base class for kAudioDeviceClassID is kAudioObjectClassID
      return .audioClassID(kAudioObjectClassID)
    case kAudioObjectPropertyClass:
      // The class is always kAudioDeviceClassID for devices created by drivers
      return .audioClassID(kAudioDeviceClassID)
    case kAudioObjectPropertyOwner:
      // The device's owner is the plug-in object
      return .audioObjectID(kObjectID_PlugIn)
    case kAudioObjectPropertyName:
      // This is the human readable name of the device.
      return .string(name as CFString)
    case kAudioObjectPropertyManufacturer:
      // This is the human readable name of the maker of the plug-in.
      return .string(kDeviceManufacturer as CFString)
    case kAudioObjectPropertyOwnedObjects:
      // Calculate the number of items that have been requested. Note that this
      // number is allowed to be smaller than the actual size of the list. In such
      // case, only that number of items will be returned

      // The device owns its streams and controls. Note that what is returned here
      // depends on the scope requested.
      switch address.mScope {
      case kAudioObjectPropertyScopeGlobal:
        return .objectIDList([
          kObjectID_Stream_Input,

          kObjectID_Stream_Output,
          kObjectID_Volume_Output_Master,
          kObjectID_Mute_Output_Master,
          kObjectID_DataSource_Output_Master,
        ])
      case kAudioObjectPropertyScopeInput:
        return .objectIDList([
          kObjectID_Stream_Input,
        ])
      case kAudioObjectPropertyScopeOutput:
        return .objectIDList([
          kObjectID_Stream_Output,
          kObjectID_Volume_Output_Master,
          kObjectID_Mute_Output_Master,
          kObjectID_DataSource_Output_Master,
        ])
      default: return .null()
      }
    case kAudioDevicePropertyDeviceUID:
      // This is a CFString that is a persistent token that can identify the same
      // audio device across boot sessions. Note that two instances of the same
      // device must have different values for this property.
      return .string(kDeviceUID as CFString)
    case kAudioDevicePropertyModelUID:
      // This is a CFString that is a persistent token that can identify audio
      // devices that are the same kind of device. Note that two instances of the
      // save device must have the same value for this property.
      return .string(kDeviceModelUID as CFString)
    case kAudioDevicePropertyTransportType:
      // This value represents how the device is attached to the system. This can be
      // any 32 bit integer, but common values for this property are defined in
      // <CoreAudio/AudioHardwareBase.h>
      return .integer(kAudioDeviceTransportTypeVirtual)
    case kAudioDevicePropertyRelatedDevices:
      // The related devices property identifys device objects that are very closely
      // related. Generally, this is for relating devices that are packaged together
      // in the hardware such as when the input side and the output side of a piece
      // of hardware can be clocked separately and therefore need to be represented
      // as separate AudioDevice objects. In such case, both devices would report
      // that they are related to each other. Note that at minimum, a device is
      // related to itself, so this list will always be at least one item long.

      // Calculate the number of items that have been requested. Note that this
      // number is allowed to be smaller than the actual size of the list. In such
      // case, only that number of items will be returned
      return .objectIDList([ kObjectID_Device ])
    case kAudioDevicePropertyClockDomain:
      // This property allows the device to declare what other devices it is
      // synchronized with in hardware. The way it works is that if two devices have
      // the same value for this property and the value is not zero, then the two
      // devices are synchronized in hardware. Note that a device that either can't
      // be synchronized with others or doesn't know should return 0 for this
      // property.
      return .integer(0)
    case kAudioDevicePropertyDeviceIsAlive:
      // This property returns whether or not the device is alive. Note that it is
      // note uncommon for a device to be dead but still momentarily availble in the
      // device list. In the case of this device, it will always be alive.
      return .integer(1)
    case kAudioDevicePropertyDeviceIsRunning:
      // This property returns whether or not IO is running for the device.
      return .integer(running.load(ordering: .acquiring) ? 1 : 0)
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
      // This property returns whether or not the device wants to be able to be the
      // default device for content. This is the device that iTunes and QuickTime
      // will use to play their content on and FaceTime will use as its microphone.
      // Nearly all devices should allow for this.
      if address.mScope == kAudioObjectPropertyScopeInput {
        return .integer(0)
      } else {
        return .integer(1)
      }
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
      // This property returns whether or not the device wants to be the system
      // default device. This is the device that is used to play interface sounds and
      // other incidental or UI-related sounds on. Most devices should allow this
      // although devices with lots of latency may not want to.
      return .integer(1)
    case kAudioDevicePropertyLatency:
      // This property returns the presentation latency of the device. For this,
      // device, the value is 0 due to the fact that it always vends silence.
      if address.mScope == kAudioObjectPropertyScopeInput {
        return .integer(0)
      } else {
        return .integer(latency)
      }
    case kAudioDevicePropertyStreams:
      // Calculate the number of items that have been requested. Note that this
      // number is allowed to be smaller than the actual size of the list. In such
      // case, only that number of items will be returned

      // Note that what is returned here depends on the scope requested.
      switch address.mScope {
      case kAudioObjectPropertyScopeGlobal:
        // global scope means return all streams
        return .objectIDList([ kObjectID_Stream_Input, kObjectID_Stream_Output ])
      case kAudioObjectPropertyScopeInput:
        // input scope means just the objects on the input side
        return .objectIDList([ kObjectID_Stream_Input ])
      case kAudioObjectPropertyScopeOutput:
        // output scope means just the objects on the output side
        return .objectIDList([ kObjectID_Stream_Output ])
      default:
        return .null()
      }

    case kAudioObjectPropertyControlList:
      // Calculate the number of items that have been requested. Note that this
      // number is allowed to be smaller than the actual size of the list. In such
      // case, only that number of items will be returned
      return .objectIDList([
        kObjectID_Volume_Output_Master,
        kObjectID_Mute_Output_Master,
        kObjectID_DataSource_Output_Master
      ])
    case kAudioDevicePropertySafetyOffset:
      // This property returns the how close to now the HAL can read and write. For
      // this, device, the value is 0 due to the fact that it always vends silence.
      return .integer(0)

    case kAudioDevicePropertyNominalSampleRate:
      // This property returns the nominal sample rate of the device. Note that we
      // only need to take the state lock to get this value.
      return .float64(sampleRate)

    case kAudioDevicePropertyAvailableNominalSampleRates:
      // This returns all nominal sample rates the device supports as an array of
      // AudioValueRangeStructs. Note that for discrete sampler rates, the range
      // will have the minimum value equal to the maximum value.

      return .valueRangeList(
        ContiguousArray(kEQMDeviceSupportedSampleRates.map { freq -> AudioValueRange in
          let frequency = Float64(freq)
          let range = AudioValueRange(mMinimum: frequency, mMaximum: frequency)
          return range
        })
      )

    case kAudioDevicePropertyIsHidden:
      // This returns whether or not the device is visible to clients.
      return .integer(shown ? 0 : 1)

    case kAudioDevicePropertyPreferredChannelsForStereo:
      // This property returns which two channesl to use as left/right for stereo
      // data by default. Note that the channel numbers are 1-based.xz
      return .integerList([ 1, 2 ])

    case kAudioDevicePropertyPreferredChannelLayout:
      // This property returns the default AudioChannelLayout to use for the device
      // by default. For this device, we return a stereo ACL (Left=1, Right=2).
      let descriptions = (0 ..< Int(kChannelCount)).map { channelIndex in
        AudioChannelDescription(
          mChannelLabel: AudioChannelLabel(channelIndex + 1),
          mChannelFlags: AudioChannelFlags(rawValue: 0),
          mCoordinates: (0, 0, 0)
        )
      }

      return .channelLayout(
        EQMChannelLayout(
          tag: kAudioChannelLayoutTag_UseChannelDescriptions,
          bitmap: AudioChannelBitmap(rawValue: 0),
          descriptions: descriptions
        )
      )
    case kAudioDevicePropertyZeroTimeStampPeriod:
      // This property returns how many frames the HAL should expect to see between
      // successive sample times in the zero time stamps this device provides.
      return .integer(ringBufferSize)
    case kAudioDevicePropertyIcon:
      // This is a CFURL that points to the device's Icon in the plug-in's resource bundle.
      guard
        let bundle = CFBundleGetBundleWithIdentifier(DRIVER_BUNDLE_ID as CFString),
        let url = CFBundleCopyResourceURL(bundle, "icon.icns" as CFString, nil, nil)
      else {
        return nil
      }
      return .url(url)
    case kAudioObjectPropertyCustomPropertyInfoList:
      // This property returns an array of AudioServerPlugInCustomPropertyInfo's that
      // describe the type of data used by any custom properties.
      let customProperties = ContiguousArray([
        AudioServerPlugInCustomPropertyInfo(
          mSelector: EQMDeviceCustom.properties.version,
          mPropertyDataType: kAudioServerPlugInCustomPropertyDataTypeCFString,
          mQualifierDataType: kAudioServerPlugInCustomPropertyDataTypeNone
        ),
        AudioServerPlugInCustomPropertyInfo(
          mSelector: EQMDeviceCustom.properties.shown,
          mPropertyDataType: kAudioServerPlugInCustomPropertyDataTypeCFPropertyList,
          mQualifierDataType: kAudioServerPlugInCustomPropertyDataTypeNone
        ),
        AudioServerPlugInCustomPropertyInfo(
          mSelector: EQMDeviceCustom.properties.latency,
          mPropertyDataType: kAudioServerPlugInCustomPropertyDataTypeCFPropertyList,
          mQualifierDataType: kAudioServerPlugInCustomPropertyDataTypeNone
        ),
        AudioServerPlugInCustomPropertyInfo(
          mSelector: EQMDeviceCustom.properties.name,
          mPropertyDataType: kAudioServerPlugInCustomPropertyDataTypeCFString,
          mQualifierDataType: kAudioServerPlugInCustomPropertyDataTypeNone
        )
      ])

      return .customPropertyInfoList(customProperties)
    case EQMDeviceCustom.properties.version:
      guard
        let bundle = CFBundleGetBundleWithIdentifier(DRIVER_BUNDLE_ID as CFString),
        let rawVersion = CFBundleGetValueForInfoDictionaryKey(bundle, kCFBundleVersionKey)
      else {
        return nil
      }
      if CFGetTypeID(rawVersion) == CFStringGetTypeID() {
        return .string(rawVersion as! CFString)
      }
      guard let version = CFCopyDescription(rawVersion) else {
        return nil
      }
      return .string(version)
    case EQMDeviceCustom.properties.shown:
      return .bool(shown ? kCFBooleanTrue : kCFBooleanFalse)
    case EQMDeviceCustom.properties.latency:
      return .cfPropertyList(NSNumber(value: latency))
    case EQMDeviceCustom.properties.name:
      return .string(name as CFString)
    default: return nil
    }
  }

  static func setPropertyData (client: EQMClient?, objectID: AudioObjectID? = nil, address: AudioObjectPropertyAddress, dataSize: UInt32, data: UnsafeRawPointer, changedProperties: inout [AudioObjectPropertyAddress]) -> OSStatus {
    switch address.mSelector {

    case kAudioDevicePropertyNominalSampleRate:
      // Changing the sample rate needs to be handled via the
      // RequestConfigChange/PerformConfigChange machinery.
      guard dataSize >= Memory.sizeof(Float64.self) else {
        return kAudioHardwareBadPropertySizeError
      }

      let newSampleRate = data.load(as: Float64.self)

      if !kEQMDeviceSupportedSampleRates.contains(newSampleRate) {
        return kAudioHardwareIllegalOperationError
      }

      // make sure that the new value is different than the old value
      if (sampleRate != newSampleRate) {
        // we dispatch this so that the change can happen asynchronously
        DispatchQueue.global(qos: .default).async {
          guard let host = EQMDriver.host else { return }
          _ = host.pointee.RequestDeviceConfigurationChange(
            host,
            kObjectID_Device,
            UInt64(newSampleRate),
            nil
          )
        }
      }
      return noErr

    // Custom Properties
    case EQMDeviceCustom.properties.shown:
      // Only allow eqMac app to set this property
      guard client?.bundleId == APP_BUNDLE_ID else { return noErr }
      guard dataSize >= Memory.sizeof(CFBoolean.self) else {
        return kAudioHardwareBadPropertySizeError
      }
      guard let rawRef = data.assumingMemoryBound(to: UnsafeRawPointer?.self).pointee else {
        return kAudioHardwareIllegalOperationError
      }
      let cfRef: CFTypeRef = Unmanaged<AnyObject>.fromOpaque(rawRef).takeUnretainedValue()
      guard CFGetTypeID(cfRef) == CFBooleanGetTypeID() else {
        return kAudioHardwareIllegalOperationError
      }

      let shownRef = cfRef as! CFBoolean
      let newShown = CFBooleanGetValue(shownRef)

      EQMDriver.mutex.lock()
      let changed = (_shown != newShown)
      if changed {
        _shown = newShown
      }
      EQMDriver.mutex.unlock()

      if changed {
        changedProperties.append(
          AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIsHidden,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMaster
          )
        )
        changedProperties.append(
          AudioObjectPropertyAddress(
            mSelector: EQMDeviceCustom.properties.shown,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMaster
          )
        )
      }

      return noErr

    case EQMDeviceCustom.properties.latency:
      // Only allow eqMac app to set this property
      guard client?.bundleId == APP_BUNDLE_ID else { return noErr }
      guard dataSize >= Memory.sizeof(CFNumber.self) else {
        return kAudioHardwareBadPropertySizeError
      }
      guard let rawRef = data.assumingMemoryBound(to: UnsafeRawPointer?.self).pointee else {
        return kAudioHardwareIllegalOperationError
      }
      let cfRef: CFTypeRef = Unmanaged<AnyObject>.fromOpaque(rawRef).takeUnretainedValue()
      guard CFGetTypeID(cfRef) == CFNumberGetTypeID() else {
        return kAudioHardwareIllegalOperationError
      }

      let newLatencyRef = cfRef as! CFNumber
      var newLatency: Int32 = 0
      guard CFNumberGetValue(newLatencyRef, .sInt32Type, &newLatency) else {
        return kAudioHardwareIllegalOperationError
      }
      guard newLatency >= 0 else {
        return kAudioHardwareIllegalOperationError
      }

      let validLatency = UInt32(newLatency)

      EQMDriver.mutex.lock()
      let changed = (_latency != validLatency)
      if changed {
        _latency = validLatency
      }
      EQMDriver.mutex.unlock()

      if changed {
        changedProperties.append(
          AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyLatency,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMaster
          )
        )
        changedProperties.append(
          AudioObjectPropertyAddress(
            mSelector: EQMDeviceCustom.properties.latency,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMaster
          )
        )
      }
      return noErr

    case EQMDeviceCustom.properties.name:
      // Only allow eqMac app to set this property
      guard client?.bundleId == APP_BUNDLE_ID else { return noErr }
      guard dataSize >= Memory.sizeof(CFString.self) else {
        return kAudioHardwareBadPropertySizeError
      }
      guard let rawRef = data.assumingMemoryBound(to: UnsafeRawPointer?.self).pointee else {
        return kAudioHardwareIllegalOperationError
      }
      let cfRef: CFTypeRef = Unmanaged<AnyObject>.fromOpaque(rawRef).takeUnretainedValue()
      guard CFGetTypeID(cfRef) == CFStringGetTypeID() else {
        return kAudioHardwareIllegalOperationError
      }

      var newName = (cfRef as! CFString) as String
      if newName.isEmpty {
        newName = kEQMDeviceDefaultName
      }

      EQMDriver.mutex.lock()
      let changed = (_name != newName)
      if changed {
        _name = newName
      }
      EQMDriver.mutex.unlock()

      if changed {
        changedProperties.append(
          .init(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMaster
          )
        )
        changedProperties.append(
          .init(
            mSelector: EQMDeviceCustom.properties.name,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMaster
          )
        )
      }

      return noErr
    default: return kAudioHardwareUnknownPropertyError
    }
  }

  static func startIO () -> OSStatus {
    ioMutex.lock()
    defer { ioMutex.unlock() }

    // Reached max amount of possible IOs
    if ioCount == UInt64.max {
      return kAudioHardwareIllegalOperationError
    }

    // If IO is not running we need to start it and init all the important vars
    if ioCount == 0 {
      running.store(true, ordering: .releasing)
      timestampCount = 0
      anchorSampleTime = 0
      anchorHostTime = mach_absolute_time()
      clockSeed &+= 1
      if clockSeed == 0 {
        clockSeed = 1
      }
      hasWrittenMix = false
      validStartSampleTime = 0
      validEndSampleTime = 0

      let capacity = Int(ringBufferSize * kChannelCount)
      if let existing = ringBuffer {
        existing.deinitialize(count: capacity)
        existing.deallocate()
      }
      let newBuffer = UnsafeMutablePointer<Float32>.allocate(capacity: capacity)
      newBuffer.initialize(repeating: 0, count: capacity)
      ringBuffer = newBuffer
    }

    ioCount += 1

    return noErr
  }

  static func stopIO () -> OSStatus {
    ioMutex.lock()
    defer { ioMutex.unlock() }

    // If IO is not running it's an invalid call
    if ioCount == 0 {
      return kAudioHardwareIllegalOperationError
    }

    ioCount -= 1

    // If IO reached zero deinit
    if ioCount == 0 {
      running.store(false, ordering: .releasing)
      hasWrittenMix = false
      validStartSampleTime = 0
      validEndSampleTime = 0
      if let existing = ringBuffer {
        let capacity = Int(ringBufferSize * kChannelCount)
        existing.deinitialize(count: capacity)
        existing.deallocate()
        ringBuffer = nil
      }
    }

    return noErr
  }

  static func getZeroTimeStamp (outSampleTime: UnsafeMutablePointer<Float64>, outHostTime: UnsafeMutablePointer<UInt64>, outSeed: UnsafeMutablePointer<UInt64>) -> OSStatus {
    ioMutex.lock()
    defer { ioMutex.unlock() }

    // get the current host time
    let currentHostTime = mach_absolute_time()

    // calculate the next host time
    let hostTicksPerRingBuffer = hostTicksPerFrame * Float64(ringBufferSize)

    if hostTicksPerRingBuffer > 0 && currentHostTime > anchorHostTime {
      let elapsedPeriods = UInt64(Float64(currentHostTime - anchorHostTime) / hostTicksPerRingBuffer)
      if elapsedPeriods > timestampCount {
        timestampCount = elapsedPeriods
      }
    }

    outSampleTime.pointee = Float64(timestampCount) * Float64(ringBufferSize)
    outHostTime.pointee = anchorHostTime + UInt64(Float64(timestampCount) * hostTicksPerRingBuffer)
    outSeed.pointee = clockSeed

    return noErr
  }

  static func doIO (client: EQMClient?, operationID: UInt32, sample: UnsafeMutablePointer<Float32>, cycleInfo: AudioServerPlugInIOCycleInfo, frameSize: UInt32) -> OSStatus {
    let frameCount = Int(frameSize)
    guard frameCount > 0 else {
      return noErr
    }

    ioMutex.lock()
    defer { ioMutex.unlock() }

    guard let buffer = ringBuffer else {
      return noErr
    }

    let size = Int(ringBufferSize)
    let channels = Int(kChannelCount)
    let isMuted = EQMControl.muted

    switch operationID {
    // Store
    case AudioServerPlugInIOOperation.writeMix.rawValue:
      let writeStart = Int(cycleInfo.mOutputTime.mSampleTime)
      let writeEnd = writeStart + frameCount

      if !hasWrittenMix {
        hasWrittenMix = true
        validStartSampleTime = writeStart
        validEndSampleTime = writeEnd
      } else {
        if writeStart > validEndSampleTime {
          let gap = writeStart - validEndSampleTime
          if gap >= size {
            validStartSampleTime = writeStart
          } else {
            for gapPos in validEndSampleTime ..< writeStart {
              let rem = ((gapPos % size) + size) % size
              let base = rem * channels
              for channel in 0 ..< channels {
                buffer[base + channel] = 0
              }
            }
          }
        } else if writeStart < validStartSampleTime {
          if validEndSampleTime - writeStart > size {
            validStartSampleTime = writeStart
            validEndSampleTime = writeEnd
          } else {
            if writeEnd < validStartSampleTime {
              for gapPos in writeEnd ..< validStartSampleTime {
                let rem = ((gapPos % size) + size) % size
                let base = rem * channels
                for channel in 0 ..< channels {
                  buffer[base + channel] = 0
                }
              }
            }
            validStartSampleTime = writeStart
          }
        }

        if writeEnd > validEndSampleTime {
          validEndSampleTime = writeEnd
        }
        if validEndSampleTime - validStartSampleTime > size {
          validStartSampleTime = validEndSampleTime - size
        }
      }

      for frame in 0 ..< frameCount {
        let pos = writeStart + frame
        let rem = ((pos % size) + size) % size
        let bufBase = rem * channels
        let sampleBase = frame * channels

        if isMuted {
          for channel in 0 ..< channels {
            buffer[bufBase + channel] = 0
          }
        } else {
          for channel in 0 ..< channels {
            buffer[bufBase + channel] = sample[sampleBase + channel]
          }
        }
      }

      // Make output buffer silent
      sample.update(repeating: 0, count: frameCount * channels)

    // Read
    case AudioServerPlugInIOOperation.readInput.rawValue:
      if isMuted || !hasWrittenMix {
        sample.update(repeating: 0, count: frameCount * channels)
      } else {
        let readStart = Int(cycleInfo.mInputTime.mSampleTime)
        for frame in 0 ..< frameCount {
          let pos = readStart + frame
          let sampleBase = frame * channels

          if pos >= validStartSampleTime && pos < validEndSampleTime {
            let rem = ((pos % size) + size) % size
            let bufBase = rem * channels
            for channel in 0 ..< channels {
              sample[sampleBase + channel] = buffer[bufBase + channel]
            }
          } else {
            for channel in 0 ..< channels {
              sample[sampleBase + channel] = 0
            }
          }
        }
      }

    default: break
    }

    return noErr
  }
}
