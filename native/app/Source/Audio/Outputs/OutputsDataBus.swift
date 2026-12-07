//
//  OutputsDataBus.swift
//  eqMac
//
//  Created by Romans Kisils on 25/04/2019.
//  Copyright © 2019 Romans Kisils. All rights reserved.
//

import Foundation
import SwiftyJSON
import AMCoreAudio
import EmitterKit

class OutputsDataBus: DataBus {
  var outputCreatedListener: EventListener<Void>?

  required init(route: String, bridge: Bridge) {
    super.init(route: route, bridge: bridge)
    
    self.on(.GET, "/devices") { _, _ in
      return JSON(Outputs.allowedDevices.map({ $0.json }))
    }
    
    self.on(.GET, "/selected") { _, _ in
      return [
        "id": Outputs.current
      ]
    }
    
    self.on(.POST, "/selected") { data, _ in
      if let id = data["id"] as? AudioDeviceID {
        if let device = AudioDevice.lookup(by: id) {
          Application.selectOutput(device: device)
          return "Output Selected"
        }
        throw "Device with such ID doesn't exist"
      }
      throw "Invalid Device ID specified"
    }
    
    AudioDeviceEvents.on(.isJackConnectedChanged, persistent: true) { [weak self] device in
      self?.sendOutputDevices(args: device)
    }
    AudioDeviceEvents.on(.listChanged, persistent: true) { [weak self] device in
      self?.sendOutputDevices(args: device)
    }
    AudioDeviceEvents.onDeviceListChanged(persistent: true) { [weak self] devices in
      self?.sendOutputDevices(args: devices)
    }

    outputCreatedListener = Application.outputCreated.on { [weak self] in
      guard let self = self, let output = Application.output else { return }
      self.send(to: "/selected", data: [ "id": output.device.id ])
    }
  }
  
  func sendOutputDevices (args: Any) {
    self.send(to: "/devices", data: JSON(Outputs.allowedDevices.map({ $0.json })))
  }
}
