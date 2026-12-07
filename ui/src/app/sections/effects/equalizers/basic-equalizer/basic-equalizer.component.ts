import { Component, OnInit, OnDestroy, Input, Output, EventEmitter, ChangeDetectorRef, HostBinding } from '@angular/core'
import { Subscription } from 'rxjs'
import {
  BasicEqualizerService,
  BasicEqualizerPreset,
  BasicEqualizerBand,
  BasicEqualizerPresetGains,
  BasicEqualizerPresetsChangedEventCallback,
  BasicEqualizerSelectedPresetChangedEventCallback
} from './basic-equalizer.service'
import { EqualizerComponent } from '../equalizer.component'
import { KnobValueChangedEvent } from '@eqmac/components'
import { TransitionService } from '../../../../services/transitions.service'
import { ApplicationService } from '../../../../services/app.service'
import { UIService } from '../../../../services/ui.service'

@Component({
  selector: 'eqm-basic-equalizer',
  templateUrl: './basic-equalizer.component.html',
  styleUrls: [ './basic-equalizer.component.scss' ]
})
export class BasicEqualizerComponent extends EqualizerComponent implements OnInit, OnDestroy {
  @Input() enabled = true

  @HostBinding('style.height.px') get height () {
    return this.replaceKnobsWithSliders ? 180 : 164
  }

  gains: BasicEqualizerPresetGains = {
    bass: 0,
    mid: 0,
    treble: 0
  }

  peakLimiter = false

  replaceKnobsWithSliders = false

  public _presets: BasicEqualizerPreset[]
  @Output() presetsChange = new EventEmitter<BasicEqualizerPreset[]>()
  set presets (newPresets: BasicEqualizerPreset[]) {
    this._presets =
    [
      newPresets.find(p => p.id === 'manual'),
      newPresets.find(p => p.id === 'flat'),
      ...newPresets.filter(p => ![ 'manual', 'flat' ].includes(p.id)).sort((a, b) => a.name > b.name ? 1 : -1)
    ]
    this.presetsChange.emit(this.presets)
  }

  get presets () { return this._presets }

  public _selectedPreset: BasicEqualizerPreset
  @Output() selectedPresetChange = new EventEmitter<BasicEqualizerPreset>()
  set selectedPreset (newSelectedPreset: BasicEqualizerPreset) {
    this._selectedPreset = newSelectedPreset
    this.selectedPresetChange.emit(this.selectedPreset)
  }

  get selectedPreset () { return this._selectedPreset }

  settings = []

  constructor (
    public service: BasicEqualizerService,
    public app: ApplicationService,
    public ui: UIService,
    public change: ChangeDetectorRef,
    public transition: TransitionService
  ) {
    super()
  }

  private destroyed = false
  private cancelTransitions: Array<() => void> = []
  private onPresetsChangedEventCallback?: BasicEqualizerPresetsChangedEventCallback
  private onSelectedPresetChangedEventCallback?: BasicEqualizerSelectedPresetChangedEventCallback
  private uiSettingsSubscription?: Subscription

  async ngOnInit () {
    await this.sync()
    if (!this.destroyed) {
      this.setupEvents()
    }
  }

  protected setupEvents () {
    this.onPresetsChangedEventCallback = presets => {
      this.presets = presets
    }
    this.service.onPresetsChanged(this.onPresetsChangedEventCallback)

    this.onSelectedPresetChangedEventCallback = preset => {
      this.selectedPreset = preset
      this.setSelectedPresetsGains()
    }
    this.service.onSelectedPresetChanged(this.onSelectedPresetChangedEventCallback)

    this.uiSettingsSubscription = this.ui.settingsChanged.subscribe(uiSettings => {
      this.replaceKnobsWithSliders = uiSettings.replaceKnobsWithSliders
    })
  }

  private cancelInFlightTransitions () {
    for (const cancel of this.cancelTransitions) {
      cancel()
    }
    this.cancelTransitions = []
  }

  ngOnDestroy () {
    this.destroyed = true
    this.cancelInFlightTransitions()
    if (this.onPresetsChangedEventCallback) {
      this.service.offPresetsChanged(this.onPresetsChangedEventCallback)
    }
    if (this.onSelectedPresetChangedEventCallback) {
      this.service.offSelectedPresetChanged(this.onSelectedPresetChangedEventCallback)
    }
    this.uiSettingsSubscription?.unsubscribe()
  }

  async sync () {
    await Promise.all([
      this.syncPresets(),
      this.syncUISettings()
    ])
  }

  async syncPresets () {
    const [ presets, selectedPreset ] = await Promise.all([
      this.service.getPresets(),
      this.service.getSelectedPreset()
    ])
    this.presets = presets
    this.selectedPreset = this.getPreset(selectedPreset.id)
    this.setSelectedPresetsGains()
  }

  async syncUISettings () {
    const uiSettings = await this.ui.getSettings()
    this.replaceKnobsWithSliders = uiSettings.replaceKnobsWithSliders
  }

  async selectPreset (preset: BasicEqualizerPreset) {
    this.selectedPreset = preset
    this.setSelectedPresetsGains()
    await this.service.selectPreset(preset)
  }

  stickSlidersToMiddle = true
  setSelectedPresetsGains () {
    if (!this.selectedPreset) return
    this.cancelInFlightTransitions()
    this.peakLimiter = this.selectedPreset.peakLimiter || false

    let pendingTransitions = 0
    for (const [ type, gain ] of Object.entries(this.selectedPreset.gains)) {
      const currentGain = this.gains[type] as number
      if (currentGain !== gain) {
        pendingTransitions++
        this.stickSlidersToMiddle = false
        if (!this.destroyed) this.change.detectChanges()
        const cancel = this.transition.perform(currentGain, gain, value => {
          if (this.destroyed) return
          this.gains[type] = value
          if (value === gain) {
            pendingTransitions--
            if (pendingTransitions <= 0) {
              this.stickSlidersToMiddle = true
            }
          }
          if (!this.destroyed) this.change.detectChanges()
        })
        this.cancelTransitions.push(cancel)
      }
    }
    if (pendingTransitions === 0) {
      this.stickSlidersToMiddle = true
    }
  }

  selectFlatPreset () {
    return this.selectPreset(this.getPreset('flat'))
  }

  getPreset (id: string) {
    return this.presets.find(p => p.id === id)
  }

  async savePreset (name: string) {
    const { gains, peakLimiter } = this.selectedPreset
    const existingUserPreset = this.presets.filter(p => !p.isDefault).find(p => p.name === name)
    if (existingUserPreset) {
      // Overwrite
      await this.service.updatePreset({ id: existingUserPreset.id, name, gains, peakLimiter }, {
        select: true
      })
    } else {
      // Create
      await this.service.createPreset({ name, gains, peakLimiter }, true)
    }
    await this.syncPresets()
  }

  async deletePreset () {
    if (!this.selectedPreset.isDefault) {
      await this.service.deletePreset(this.selectedPreset)
      await this.syncPresets()
      await this.selectFlatPreset()
    }
  }

  async setGain (band: BasicEqualizerBand, event: KnobValueChangedEvent) {
    const manualPreset = this.presets.find(p => p.id === 'manual')
    if (this.selectedPreset.id !== manualPreset.id) {
      manualPreset.gains = { ...this.selectedPreset.gains }
    }
    manualPreset.gains[band] = event.value
    manualPreset.peakLimiter = !!this.selectedPreset.peakLimiter
    this.selectedPreset = manualPreset

    if (!event.transition) {
      this.setSelectedPresetsGains()
    }
    if (!this.destroyed) this.change.detectChanges()
    await this.service.updatePreset(manualPreset, {
      select: true,
      transition: event.transition
    })
  }

  async setPeakLimiter (enabled: boolean) {
    this.peakLimiter = enabled
    this.selectedPreset.peakLimiter = this.peakLimiter
    await this.service.updatePreset(this.selectedPreset, {
      select: true
    })
  }

  screenValue (gain: number) {
    return `${gain > 0 ? '+' : ''}${(gain.toFixed(1))}dB`
  }

  performHapticFeedback (animating) {
    if (!animating) {
      this.app.haptic()
    }
  }
}
