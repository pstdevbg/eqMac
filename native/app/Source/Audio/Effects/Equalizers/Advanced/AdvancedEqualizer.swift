//
//  AdvancedEqualizer.swift
//  eqMac
//
//  Created by Roman Kisil on 06/01/2019.
//  Copyright © 2019 Roman Kisil. All rights reserved.
//

import Foundation
import ReSwift
import EmitterKit
import SwiftyUserDefaults
import Shared

class AdvancedEqualizer: Equalizer, StoreSubscriber {
  static let frequencies: [Double] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]

  static let defaultPresets: [AdvancedEqualizerPreset] = ADVANCED_EQUALIZER_DEFAULT_PRESETS.map { preset in
    let (name, bands) = preset
    return AdvancedEqualizerPreset(
      id: (name as String).camelCasedString,
      name: name,
      isDefault: true,
      gains: AdvancedEqualizerPresetGains(global: 0, bands: bands)
    )
  }

  static var userPresets: [AdvancedEqualizerPreset] {
    get {
      return Storage[.advancedEqualizerPresets] ?? []
    }
    set (newPresets) {
      Storage[.advancedEqualizerPresets] = newPresets
      presetsChanged.emit(presets)
    }
  }

  static var presets: [AdvancedEqualizerPreset] {
    get {
      var presets: [AdvancedEqualizerPreset] = self.userPresets
      let hasManual = presets.contains { $0.id == "manual" }
      if !hasManual {
        presets.append(AdvancedEqualizerPreset(
          id: "manual",
          name: "Manual",
          isDefault: true,
          gains: AdvancedEqualizerPresetGains(
            global: 0,
            bands: Array(repeating: 0, count: 10)
          )
        ))
      }
      if Application.store.state.effects.equalizers.advanced.showDefaultPresets {
        presets += self.defaultPresets
      } else {
        let flatPreset = self.defaultPresets.first { $0.id == "flat" }
        presets.append(flatPreset!)
      }

      return presets
    }
  }

  static func getPreset (id: String) -> AdvancedEqualizerPreset? {
    return self.presets.first(where: { $0.id == id })
  }

  static func createPreset (name: String, gains: AdvancedEqualizerPresetGains) -> AdvancedEqualizerPreset {
    let preset = AdvancedEqualizerPreset(
      id: UUID().uuidString,
      name: name,
      isDefault: false,
      gains: gains
    )
    self.userPresets.append(preset)
    return preset
  }

  static func updatePreset (id: String, gains: AdvancedEqualizerPresetGains) {
    var presets = self.userPresets
    if var preset = self.getPreset(id: id) {
      preset = AdvancedEqualizerPreset(id: id, name: preset.name, isDefault: id == "manual", gains: gains)
      presets.removeAll(where: { $0.id == preset.id })
      presets.append(preset)
      self.userPresets = presets
    }
  }

  static func deletePreset (_ preset: AdvancedEqualizerPreset) {
    self.userPresets.removeAll(where: { $0.id == preset.id })
  }

  static var presetsChanged = Event<[AdvancedEqualizerPreset]>()
  var selectedPresetChanged = Event<AdvancedEqualizerPreset>()

  var transition = false
  private var transitionTokens: [TransitionToken] = []

  private func cancelTransitions () {
    for token in transitionTokens {
      token.cancel()
    }
    transitionTokens.removeAll()
  }

  var selectedPreset: AdvancedEqualizerPreset = AdvancedEqualizer.getPreset(id: "flat")! {
    didSet {
      cancelTransitions()

      if transition {
        transitionTokens.append(
          Transition.perform(from: globalGain, to: selectedPreset.gains.global) { [weak self] gainStep in
            self?.globalGain = gainStep
          }
        )
        for (index, gain) in selectedPreset.gains.bands.prefix(eq.bands.count).enumerated() {
          transitionTokens.append(
            Transition.perform(from: getGain(index: index), to: gain) { [weak self] gainStep in
              self?.setGain(index: index, gain: gainStep)
            }
          )
        }
      } else {
        let loweringGlobal = selectedPreset.gains.global < globalGain
        if loweringGlobal {
          globalGain = selectedPreset.gains.global
        }
        for (index, gain) in selectedPreset.gains.bands.prefix(eq.bands.count).enumerated() {
          setGain(index: index, gain: gain)
        }
        if !loweringGlobal {
          globalGain = selectedPreset.gains.global
        }
      }
      selectedPresetChanged.emit(selectedPreset)
    }
  }

  private func applyFrequencies () {
    let nyquistLimit = sampleRate > 0 ? sampleRate * 0.49 : 21_000
    for (index, frequency) in AdvancedEqualizer.frequencies.enumerated() {
      setFrequency(index: index, frequency: min(frequency, nyquistLimit))
    }
  }

  override func sampleRateDidSet () {
    applyFrequencies()
  }

  var state: AdvancedEqualizerState {
    return Application.store.state.effects.equalizers.advanced
  }

  init () {
    Console.log("Creating Advanced Equalizer")

    super.init(numberOfBands: AdvancedEqualizer.frequencies.count)
    applyFrequencies()

    if let preset = AdvancedEqualizer.getPreset(id: self.state.selectedPresetId) {
      ({ self.selectedPreset = preset })()
    }
    setupStateListener()
  }

  func setupStateListener () {
    Application.store.subscribe(self) { subscription in
      subscription.select { state in state.effects.equalizers.advanced }
    }
  }

  func newState (state: AdvancedEqualizerState) {
    if let preset = AdvancedEqualizer.getPreset(id: state.selectedPresetId) {
      if selectedPreset.id != state.selectedPresetId || selectedPreset.gains != preset.gains {
        transition = state.transition
        selectedPreset = preset
      }
    }
  }
  typealias StoreSubscriberStateType = AdvancedEqualizerState

  deinit {
    cancelTransitions()
    Application.store.unsubscribe(self)
  }
}
