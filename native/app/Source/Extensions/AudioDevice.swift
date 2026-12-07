import Foundation
import AMCoreAudio
import SwiftyUserDefaults
import CoreFoundation
import EmitterKit

extension AudioDevice {
  func canBeDefaultDevice (direction: AMCoreAudio.Direction) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyDeviceCanBeDefaultDevice,
      mScope: AudioDevice.scope(direction: direction),
      mElement: kAudioObjectPropertyElementMaster
    )
    var size: UInt32 = UInt32(MemoryLayout<UInt32>.size)
    
    var result: UInt32 = 0
    
    checkErr(AudioObjectGetPropertyData(self.id, &address, 0, nil, &size, &result))
    return result == 1
  }
  var stashedVolume: Double {
    get {
      return Storage.double(forKey: "stashedVolume:\(self.id)")
    }
    set {
      Storage.set(newValue, forKey: "stashedVolume:\(self.id)")
    }
  }
  var json: [String: AnyObject] {
    return AudioDevice.toJSON(self)
  }
  
  var outputVolumeSupported: Bool {
    return self.virtualMasterVolume(direction: .playback) != nil
  }
  
  var outputBalanceSupported: Bool {
    return self.virtualMasterBalance(direction: .playback) != nil
  }
  
  var isActiveSettable: Bool {
    return false //AudioObjectHasProperty(self.id, kAudioPlugInCustomPropertyDeviceActive)
  }
  
  var isDriver: Bool {
    get {
      return self.id == Driver.device?.id
    }
  }
  
  var isCAAggregate: Bool {
    get {
      return self.name.contains("CADefaultDeviceAggregate")
    }
  }
  
  var isHardware: Bool {
    get {
      return !self.isDriver && !self.isCAAggregate
    }
  }
  
  var mute: Bool {
    get {
      if (self.canMuteVirtualMasterChannel(direction: .playback)) {
        if let masterMuted = self.isMuted(channel: 0, direction: .playback) {
          return masterMuted
        }
      }
      let channelCount = self.channels(direction: .playback).intValue
      guard channelCount >= 1 else { return false }
      return (1...channelCount).allSatisfy { self.isMuted(channel: UInt32($0), direction: .playback) ?? false }
    }
    set {
      if (self.canMuteVirtualMasterChannel(direction: .playback)) {
        if self.setMute(newValue, channel: 0, direction: .playback) {
          return
        }
      }
      let channelCount = self.channels(direction: .playback).intValue
      guard channelCount >= 1 else { return }
      for channel in 1...channelCount {
        self.setMute(newValue, channel: UInt32(channel), direction: .playback)
      }
    }
  }
  
  var decibelRange: ClosedRange<Double> {
    var propertyAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeRangeDecibels,
                                                     mScope: kAudioDevicePropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMaster)
    var value = AudioValueRange(mMinimum: 0, mMaximum: 0)
    // Try master first
    
    if checkErr(AudioDevice.getPropertyData(self.id, address: propertyAddress, andValue: &value)) != nil {
      propertyAddress.mElement = 1
      // Try single channel
      checkErr(AudioDevice.getPropertyData(self.id, address: propertyAddress, andValue: &value))
    }
    
    return Double(value.mMinimum)...Double(value.mMaximum)
  }
  
  var sourceName: String? {
    let scope = isInputOnlyDevice() ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
    var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: scope, mElement: kAudioObjectPropertyElementMaster)
    
    var sourceCode: UInt32 = 0
    var propSize = UInt32(MemoryLayout<UInt32>.size)
    
    let err = AudioObjectGetPropertyData(id, &address, 0, nil, &propSize, &sourceCode)
    if err != noErr {
      return nil
    }
    
    var nameRef: Unmanaged<CFString>? = nil
    
    address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyDataSourceNameForIDCFString,
      mScope: scope,
      mElement: kAudioObjectPropertyElementMaster
    )
    
    let nameErr: OSStatus = withUnsafeMutablePointer(to: &sourceCode) { sourceCodePtr in
      withUnsafeMutablePointer(to: &nameRef) { namePtr in
        var translation = AudioValueTranslation(
          mInputData: sourceCodePtr,
          mInputDataSize: UInt32(MemoryLayout<UInt32>.size),
          mOutputData: namePtr,
          mOutputDataSize: UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        )
        var translationSize = UInt32(MemoryLayout<AudioValueTranslation>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &translationSize, &translation)
      }
    }
    
    guard nameErr == noErr, let cfName = nameRef?.takeRetainedValue() else {
      return nil
    }
    let stringName = cfName as String
    return stringName.isEmpty ? nil : stringName
  }
  
  public func bufferFrameSize(direction: Direction) -> UInt32 {
    let propertyAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSize,
                                                     mScope: AudioDevice.scope(direction: direction), mElement: 0)
    var value: UInt32 = 0
    if let err = checkErr(AudioDevice.getPropertyData(self.id, address: propertyAddress, andValue: &value)) {
      Console.log(err)
      return 0
    }
    return value
  }
  
  static func lookupIDByPluginBundleID (by pluginBundleID: String) -> AudioDeviceID? {
    var deviceId: AudioDeviceID = kAudioObjectUnknown
    var cfBundleId = (pluginBundleID as CFString)
    
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyPlugInForBundleID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMaster
    )
    
    let err: OSStatus = withUnsafeMutablePointer(to: &cfBundleId) { cfBundleIdPtr in
      withUnsafeMutablePointer(to: &deviceId) { deviceIdPtr in
        var translation = AudioValueTranslation(
          mInputData: cfBundleIdPtr,
          mInputDataSize: UInt32(MemoryLayout<CFString>.size),
          mOutputData: deviceIdPtr,
          mOutputDataSize: UInt32(MemoryLayout<AudioObjectID>.size)
        )
        var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &translation)
      }
    }
    
    guard err == noErr, deviceId != kAudioObjectUnknown else { return nil }
    return deviceId
  }
  
  static public func getOutputDeviceFromUID (UID: String) -> AudioDevice? {
    let device: AudioDevice? = AudioDevice.allOutputDevices().first( where: { (device) -> Bool in
      let uid = device.uid
      return uid == UID
    })
    
    return device
  }
  
  static public func getInputDeviceFromUID (UID: String) -> AudioDevice? {
    let device: AudioDevice? = AudioDevice.allInputDevices().first( where: { (device) -> Bool in
      return device.uid == UID
    })
    return device
  }
  
  static public var currentOutputDevice: AudioDevice? {
    get { return AudioDevice.defaultOutputDevice() }
    set {
      newValue?.setAsDefaultOutputDevice()
    }
  }

  static public var currentSystemDevice: AudioDevice? {
    get { return AudioDevice.defaultSystemOutputDevice() }
    set { newValue?.setAsDefaultSystemDevice() }
  }
  
  static public var currentInputDevice: AudioDevice? {
    get { return AudioDevice.defaultInputDevice() }
    set {
      newValue?.setAsDefaultInputDevice()
    }
  }
  
  static public var builtInOutputDevice: AudioDevice? {
    get {
      let outputDevices = AudioDevice.allOutputDevices()
      return outputDevices.first(where: { $0.transportType == TransportType.builtIn })
    }
  }
  
  static public var builtInInputDevice: AudioDevice? {
    get {
      return AudioDevice.allInputDevices().first(where: { $0.transportType == TransportType.builtIn })
    }
  }
  
  static func toJSON (_ device: AudioDevice) -> [String: AnyObject] {
    return [
      "id": device.id as AnyObject,
      "name": (device.sourceName ?? device.name) as AnyObject,
      "transportType": device.transportType?.rawValue as AnyObject
    ]
  }
  
  public static func scope(direction: Direction) -> AudioObjectPropertyScope {
    return .playback == direction ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
  }
  
  public static func getPropertyData<T>(_ objectID: AudioObjectID, address: AudioObjectPropertyAddress, andValue value: inout T) -> OSStatus {

    var theAddress = address
    var size = UInt32(MemoryLayout<T>.size)
    let status = AudioObjectGetPropertyData(objectID, &theAddress, UInt32(0), nil, &size, &value)

    return status
  }

  public static func getPropertyDataSize(_ objectID: AudioObjectID, address: AudioObjectPropertyAddress, size: inout UInt32) -> (OSStatus) {
      var theAddress = address

      return AudioObjectGetPropertyDataSize(objectID, &theAddress, 0, nil, &size)
  }
}

