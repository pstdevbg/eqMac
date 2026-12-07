import { Component, OnInit, OnDestroy, EventEmitter, Output } from '@angular/core'
import { Subscription } from 'rxjs'
import { UIService } from '../../../services/ui.service'

@Component({
  selector: 'eqm-volume-booster-balance',
  templateUrl: './volume-booster-balance.component.html',
  styleUrls: [ './volume-booster-balance.component.scss' ]
})
export class VolumeBoosterBalanceComponent implements OnInit, OnDestroy {
  hide = false
  replaceKnobsWithSliders = false
  @Output() visibilityToggled = new EventEmitter()
  private uiSettingsSubscription?: Subscription
  constructor (
    public ui: UIService
  ) { }

  get height () {
    return this.replaceKnobsWithSliders ? 125 : 78
  }

  async ngOnInit () {
    this.syncUISettings()
    this.setupListeners()
  }

  async syncUISettings () {
    const uiSettings = await this.ui.getSettings()
    this.replaceKnobsWithSliders = !!uiSettings.replaceKnobsWithSliders
  }

  setupListeners () {
    this.uiSettingsSubscription = this.ui.settingsChanged.subscribe(uiSettings => {
      this.replaceKnobsWithSliders = !!uiSettings.replaceKnobsWithSliders
    })
  }

  ngOnDestroy () {
    this.uiSettingsSubscription?.unsubscribe()
  }

  async toggleVisibility () {
    this.hide = !this.hide
    this.visibilityToggled.emit()
  }
}
