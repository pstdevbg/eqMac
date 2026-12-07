//
// EQMDriver.swift
// eqMac
//
// Created by Nodeful on 12/08/2021.
// Copyright © 2021 Bitgapp. All rights reserved.
//

import Foundation
import CoreAudio.AudioServerPlugIn
import Atomics
import Shared

@objc class EQMDriver: NSObject {
  static var host: AudioServerPlugInHostRef?
  
  static private var _interfacePtr: UnsafeMutablePointer<AudioServerPlugInDriverInterface>?
  
  static var refCounter = ManagedAtomic<UInt32>(0)
  @objc public static var ref: AudioServerPlugInDriverRef?

  static var mutex = Mutex()
  
  @objc
  public static func create (allocator: CFAllocator!, requestedTypeUUID: CFUUID!) -> UnsafeMutableRawPointer? {
    // This is the CFPlugIn factory function. Its job is to create the implementation for the given
    // type provided that the type is supported. Because this driver is simple and all its
    // initialization is handled via static iniitalization when the bundle is loaded, all that
    // needs to be done is to return the AudioServerPlugInDriverRef that points to the driver's
    // interface. A more complicated driver would create any base line objects it needs to satisfy
    // the IUnknown methods that are used to discover that actual interface to talk to the driver.
    // The majority of the driver's initilization should be handled in the Initialize() method of
    // the driver's AudioServerPlugInDriverInterface.
    
    if !CFEqual(requestedTypeUUID, kAudioServerPluginTypeUUID) {
      return nil
    }
    
    return UnsafeMutableRawPointer(createRef())
  }
  
  private static func createRef () -> AudioServerPlugInDriverRef {
    mutex.lock()
    defer { mutex.unlock() }

    if let existingRef = ref {
      return existingRef
    }

    let interface = AudioServerPlugInDriverInterface(
      _reserved: nil,
      QueryInterface: EQM_QueryInterface,
      AddRef: EQM_AddRef,
      Release: EQM_Release,
      Initialize: EQM_Initialize,
      CreateDevice: EQM_CreateDevice,
      DestroyDevice: EQM_DestroyDevice,
      AddDeviceClient: EQM_AddDeviceClient,
      RemoveDeviceClient: EQM_RemoveDeviceClient,
      PerformDeviceConfigurationChange: EQM_PerformDeviceConfigurationChange,
      AbortDeviceConfigurationChange: EQM_AbortDeviceConfigurationChange,
      HasProperty: EQM_HasProperty,
      IsPropertySettable: EQM_IsPropertySettable,
      GetPropertyDataSize: EQM_GetPropertyDataSize,
      GetPropertyData: EQM_GetPropertyData,
      SetPropertyData: EQM_SetPropertyData,
      StartIO: EQM_StartIO,
      StopIO: EQM_StopIO,
      GetZeroTimeStamp: EQM_GetZeroTimeStamp,
      WillDoIOOperation: EQM_WillDoIOOperation,
      BeginIOOperation: EQM_BeginIOOperation,
      DoIOOperation: EQM_DoIOOperation,
      EndIOOperation: EQM_EndIOOperation
    )

    let interfacePtr = UnsafeMutablePointer<AudioServerPlugInDriverInterface>.allocate(capacity: 1)
    interfacePtr.initialize(to: interface)
    _interfacePtr = interfacePtr

    let refPtr = UnsafeMutablePointer<UnsafeMutablePointer<AudioServerPlugInDriverInterface>?>.allocate(capacity: 1)
    refPtr.initialize(to: interfacePtr)
    ref = refPtr

    return refPtr
  }

  static func validateDriver (_ driverPointer: UnsafeMutableRawPointer?, reference: AudioServerPlugInDriverRef? = EQMDriver.ref) -> Bool {
    guard let driverPointer = driverPointer, let reference = reference else { return false }
    let driver = driverPointer.assumingMemoryBound(to: (UnsafeMutablePointer<AudioServerPlugInDriverInterface>?).self)
    return reference == driver
  }

  static func validateObject (_ objectID: AudioObjectID) -> Bool {
    if getEQMObject(from: objectID) != nil {
      return true
    }
    log("Invalid object for ID: \(objectID)")
    return false
  }

  static func getEQMObject(from objectID: AudioObjectID) -> EQMObject.Type? {
    switch objectID {
    case kObjectID_PlugIn: return EQMPlugIn.self
    case kObjectID_Device: return EQMDevice.self
    case kObjectID_Stream_Input,
         kObjectID_Stream_Output: return EQMStream.self
    case kObjectID_Volume_Output_Master,
         kObjectID_Mute_Output_Master,
         kObjectID_DataSource_Output_Master: return EQMControl.self
    default: return nil
    }
  }
  
  static func getEQMObjectClassName (from objectID: AudioObjectID) -> String {
    switch objectID {
    case kObjectID_PlugIn: return "🟢 PlugIn"
    case kObjectID_Device: return "​🔴​​ Device"
    case kObjectID_Stream_Input,
         kObjectID_Stream_Output: return "🟠 Stream"
    case kObjectID_Volume_Output_Master,
         kObjectID_Mute_Output_Master,
         kObjectID_DataSource_Output_Master: return "🔵​ Control"
    default: return "⚫️ Unknown"
    }
  }
  
  static func calculateHostTicksPerFrame (for sampleRate: Float64) -> Float64 {
    // calculate the host ticks per frame
    var theTimeBaseInfo = mach_timebase_info()
    mach_timebase_info(&theTimeBaseInfo)
    var theHostClockFrequency = Float64(theTimeBaseInfo.denom) / Float64(theTimeBaseInfo.numer)
    theHostClockFrequency *= 1000000000.0
    return theHostClockFrequency / sampleRate
  }

  static func propertiesUpdated (objectId: AudioObjectID, changedProperties: [AudioObjectPropertyAddress]) {
    guard let host = host, !changedProperties.isEmpty else {
      return
    }
    let properties = changedProperties
    DispatchQueue.global(qos: .default).async {
      properties.withUnsafeBufferPointer { buffer in
        guard let baseAddress = buffer.baseAddress else { return }
        _ = host.pointee.PropertiesChanged(
          host,
          objectId,
          UInt32(buffer.count),
          baseAddress
        )
      }
    }
  }
}
