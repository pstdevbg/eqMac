//
//  VolumeDataBus.swift
//  eqMac
//
//  Created by Romans Kisils on 25/04/2019.
//  Copyright © 2019 Romans Kisils. All rights reserved.
//

import Foundation
import EmitterKit
import SwiftyJSON

class VolumeDataBus: DataBus {
  var state: VolumeState {
    return Application.store.state.volume
  }

  var outputCreatedListener: EventListener<Void>?
  var gainChangedListener: EventListener<Double>?
  var balanceChangedListener: EventListener<Double>?
  var mutedChangedListener: EventListener<Bool>?
  var boostEnabledChangedListener: EventListener<Bool>?
  
  required init (route: String, bridge: Bridge) {
    super.init(route: route, bridge: bridge)
    
    self.on(.GET, "/gain") { _, _ in
      if !Application.enabled, let gain = Volume.bypassGain {
        return [ "gain": gain ]
      }
      return [ "gain": self.state.gain ]
    }
    
    self.on(.POST, "/gain") { data, _ in
      guard let rawGain = data["gain"] as? Double, rawGain.isFinite, rawGain >= 0.0 else {
        throw "Invalid 'gain' value, must be a positive number"
      }
      let gain = min(rawGain, 2.0)
      if !Application.enabled {
        let bypassGain = min(gain, 1.0)
        Volume.setBypassGain(bypassGain)
        Application.dispatchAction(VolumeAction.setGain(bypassGain, false))
        return "Volume Gain has been set"
      }
      let transition = data["transition"] as? Bool ?? false
      Application.suppressVolumeEvents()
      Application.suppressDriverMuteEvents()
      Application.dispatchAction(VolumeAction.setGain(gain, transition))
      return "Volume Gain has been set"
    }

    self.on(.GET, "/gain/boost/enabled") { _, _ in
      return [ "enabled": self.state.boostEnabled ]
    }

    self.on(.POST, "/gain/boost/enabled") { data, _ in
      guard let boostEnabled = data["enabled"] as? Bool else {
        throw "Invalid 'enabled' value, must be a boolean"
      }

      Application.dispatchAction(VolumeAction.setBoostEnabled(boostEnabled))
      return "Set"
    }
    
    self.on(.GET, "/balance") { _, _ in
      if !Application.enabled, let balance = Volume.bypassBalance {
        return [ "balance": balance ]
      }
      return [ "balance": self.state.balance ]
    }
    
    self.on(.POST, "/balance") { data, _ in
      guard let balance = data["balance"] as? Float64, balance.isFinite, balance >= -1.0, balance <= 1.0 else {
        throw "Invalid 'balance' value, must be a floating point number"
      }
      if !Application.enabled {
        Volume.setBypassBalance(balance)
        Application.dispatchAction(VolumeAction.setBalance(balance, false))
        return "Volume Balance has been set"
      }
      let transition = data["transition"] as? Bool ?? false
      Application.dispatchAction(VolumeAction.setBalance(balance, transition))
      return "Volume Balance has been set"
    }
    
    self.on(.GET, "/muted") { _, _ in
      if !Application.enabled, let muted = Volume.bypassMuted {
        return [ "muted": muted ]
      }
      return [ "muted": self.state.muted ]
    }
    
    self.on(.POST, "/muted") { data, _ in
      guard let muted = data["muted"] as? Bool else {
        throw "Invalid 'muted' value, must be a boolean"
      }
      if !Application.enabled {
        Volume.setBypassMuted(muted)
        Application.dispatchAction(VolumeAction.setMuted(muted))
        return "Volume mute has been set"
      }
      Application.suppressDriverMuteEvents()
      Application.dispatchAction(VolumeAction.setMuted(muted))
      return "Volume mute has been set"
    }


    gainChangedListener = Volume.gainChanged.on { [weak self] gain in
      self?.send(to: "/gain", data: JSON([ "gain": gain ]))
    }

    balanceChangedListener = Volume.balanceChanged.on { [weak self] balance in
      self?.send(to: "/balance", data: JSON([ "balance": balance ]))
    }

    mutedChangedListener = Volume.mutedChanged.on { [weak self] muted in
      self?.send(to: "/muted", data: JSON([ "muted": muted ]))
    }

    boostEnabledChangedListener = Volume.boostEnabledChanged.on { [weak self] enabled in
      self?.send(to: "/gain/boost/enabled", data: JSON([ "enabled": enabled ]))
    }
  }
}
