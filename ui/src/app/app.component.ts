import {
  Component,
  OnInit,
  OnDestroy,
  ViewChild,
  AfterContentInit,
  HostListener
} from '@angular/core'
import { Subscription } from 'rxjs'
import { UtilitiesService } from './services/utilities.service'
import { UIService } from './services/ui.service'
import { FadeInOutAnimation, FromTopAnimation } from '@eqmac/components'
import { MatDialog, MatDialogRef } from '@angular/material/dialog'
import { TransitionService } from './services/transitions.service'
import { ApplicationService } from './services/app.service'
import { SettingsService, IconMode } from './sections/settings/settings.service'
import { ToastService } from './services/toast.service'
import { OptionsDialogComponent } from './components/options-dialog/options-dialog.component'
import { Option, Options } from './components/options/options.component'
import { HeaderComponent } from './sections/header/header.component'
import { VolumeBoosterBalanceComponent } from './sections/volume/booster-balance/volume-booster-balance.component'
import { EqualizersComponent } from './sections/effects/equalizers/equalizers.component'
import { OutputsComponent } from './sections/outputs/outputs.component'

@Component({
  selector: 'app-root',
  templateUrl: './app.component.html',
  styleUrls: [ './app.component.scss' ],
  animations: [ FadeInOutAnimation, FromTopAnimation ]
})

export class AppComponent implements OnInit, AfterContentInit, OnDestroy {
  @ViewChild('container', { static: true }) container
  @ViewChild('header', { static: true }) header: HeaderComponent
  @ViewChild('volumeBoosterBalance', { static: false }) volumeBoosterBalance: VolumeBoosterBalanceComponent
  @ViewChild('equalizers', { static: false }) equalizers: EqualizersComponent
  @ViewChild('outputs', { static: false }) outputs: OutputsComponent

  loaded = false
  animationDuration = 500
  animationFps = 30

  showDropdownSections = {
    settings: false,
    help: false
  }

  private containerWidth = 400
  private containerHeight = 400
  get containerStyle () {
    return {
      width: `${this.containerWidth / this.ui.scale}px`,
      height: `${this.containerHeight / this.ui.scale}px`,
      transform: `scale(${this.ui.scale})`
    }
  }

  private applyOverlayScale () {
    const scale = this.ui.scale
    const width = `${Math.round(90 / scale)}vw`
    const cdkOverlays = document.querySelectorAll<HTMLElement>('.cdk-overlay-pane')
    for (let i = 0; i < cdkOverlays.length; i++) {
      const overlay = cdkOverlays[i]
      overlay.style.transform = `scale(${scale.toFixed(2)})`
      overlay.style.width = width
      overlay.style.maxWidth = 'none'
    }
  }

  constructor (
    public utils: UtilitiesService,
    public ui: UIService,
    public dialog: MatDialog,
    public transitions: TransitionService,
    public app: ApplicationService,
    public settings: SettingsService,
    public toast: ToastService
  ) {
    this.app.ref = this
  }

  get minHeight () {
    const divider = 3

    const {
      volumeFeatureEnabled, balanceFeatureEnabled,
      equalizersFeatureEnabled,
      outputFeatureEnabled
    } = this.ui.settings
    let minHeight = (this.header?.height ?? 0) + divider +
      ((volumeFeatureEnabled || balanceFeatureEnabled) ? ((this.volumeBoosterBalance?.height ?? 0) + divider) : 0) +
      (equalizersFeatureEnabled ? ((this.equalizers?.height ?? 0) + divider) : 0) +
      (outputFeatureEnabled ? (this.outputs?.height ?? 0) : 0)

    const dropdownSection = document.getElementById('dropdown-section')
    if (dropdownSection) {
      const dropdownHeight = dropdownSection.offsetHeight + (this.header?.height ?? 0) + divider
      if (dropdownHeight > minHeight) {
        minHeight = dropdownHeight
      }
    }

    // Grow the window so open dialogs are never cut off
    const dialogHeight = this.openDialogHeight
    if (dialogHeight > minHeight) {
      minHeight = dialogHeight
    }

    return minHeight
  }

  get openDialogHeight () {
    const margin = 40
    const panes = Array.from(document.querySelectorAll<HTMLElement>('.cdk-overlay-pane'))
    return panes.reduce((height, pane) => Math.max(height, pane.offsetHeight ? pane.offsetHeight + margin : 0), 0)
  }

  get minWidth () {
    return 400
  }

  get maxHeight () {
    const divider = 3

    const {
      volumeFeatureEnabled, balanceFeatureEnabled,
      equalizersFeatureEnabled,
      outputFeatureEnabled
    } = this.ui.settings
    let maxHeight = (this.header?.height ?? 0) + divider +
      ((volumeFeatureEnabled || balanceFeatureEnabled) ? ((this.volumeBoosterBalance?.height ?? 0) + divider) : 0) +
      (equalizersFeatureEnabled ? ((this.equalizers?.maxHeight ?? 0) + divider) : 0) +
      (outputFeatureEnabled ? (this.outputs?.height ?? 0) : 0)

    const dropdownSection = document.getElementById('dropdown-section')
    if (dropdownSection) {
      const dropdownHeight = dropdownSection.offsetHeight + (this.header?.height ?? 0) + divider
      if (dropdownHeight > maxHeight) {
        maxHeight = dropdownHeight
      }
    }

    return maxHeight
  }

  async ngOnInit () {
    await this.sync()
    await this.fixUIMode()
    this.startDimensionsSync()
  }

  async ngAfterContentInit () {
    await this.utils.delay(this.animationDuration)
    this.loaded = true
    await this.utils.delay(1000)
    this.ui.loaded()
  }

  async sync () {
    await Promise.all([
      this.getTransitionSettings()
    ])
  }

  private dimensionsSyncInterval?: ReturnType<typeof setInterval>
  private readonly subscriptions: Subscription[] = []

  async startDimensionsSync () {
    this.handleWindowResize()
    // Resize for dialogs right away instead of waiting for the next interval tick
    const syncAfterRender = () => setTimeout(() => this.syncMinHeight(), 50)
    this.subscriptions.push(
      this.dialog.afterOpened.subscribe(() => {
        this.applyOverlayScale()
        syncAfterRender()
      }),
      this.dialog.afterAllClosed.subscribe(syncAfterRender),
      this.ui.uiScaleChanged.subscribe(() => this.applyOverlayScale())
    )
    this.dimensionsSyncInterval = setInterval(() => {
      this.syncMinHeight()
      this.syncMaxHeight()
    }, 1000)
  }

  ngOnDestroy () {
    if (this.dimensionsSyncInterval) {
      clearInterval(this.dimensionsSyncInterval)
      this.dimensionsSyncInterval = undefined
    }
    if (this.windowResizeHandlerTimer) {
      clearTimeout(this.windowResizeHandlerTimer)
      this.windowResizeHandlerTimer = undefined
    }
    for (const subscription of this.subscriptions) {
      subscription.unsubscribe()
    }
    this.subscriptions.length = 0
  }

  private previousMinHeight: number
  async syncMinHeight () {
    const minHeight = this.minHeight
    if (this.previousMinHeight === undefined) {
      this.previousMinHeight = minHeight
      await this.ui.setMinHeight({ minHeight })
      return
    }

    const diff = minHeight - this.previousMinHeight
    this.previousMinHeight = minHeight
    if (diff !== 0) {
      this.ui.onMinHeightChanged.emit()
      await this.ui.setMinHeight({ minHeight })
    }

    if (diff < 0) {
      this.ui.changeHeight({ diff })
    }
  }

  private previousMaxHeight: number
  async syncMaxHeight () {
    const maxHeight = this.maxHeight
    if (this.previousMaxHeight === undefined) {
      this.previousMaxHeight = maxHeight
      await this.ui.setMaxHeight({ maxHeight })
      return
    }

    const diff = maxHeight - this.previousMaxHeight
    this.previousMaxHeight = maxHeight
    if (diff !== 0) {
      await this.ui.setMaxHeight({ maxHeight })
    }
  }

  private windowResizeHandlerTimer: number
  @HostListener('window:resize')
  handleWindowResize () {
    if (this.windowResizeHandlerTimer) {
      clearTimeout(this.windowResizeHandlerTimer)
    }

    this.windowResizeHandlerTimer = setTimeout(async () => {
      const [ height, width ] = await Promise.all([
        this.ui.getHeight(),
        this.ui.getWidth()
      ])

      this.containerHeight = height
      this.containerWidth = width

      setTimeout(() => {
        this.ui.dimensionsChanged.emit()
      }, 100)
    }, 100) as any
  }

  async getTransitionSettings () {
    const settings = await this.transitions.getSettings()
    this.animationDuration = settings.duration
    this.animationFps = settings.fps
  }

  toggleDropdownSection (section: string) {
    for (const key in this.showDropdownSections) {
      this.showDropdownSections[key] = key === section ? !this.showDropdownSections[key] : false
    }
  }

  openDropdownSection (section: string) {
    for (const key in this.showDropdownSections) {
      this.showDropdownSections[key] = key === section
    }
  }

  async fixUIMode () {
    const [ mode, iconMode ] = await Promise.all([
      this.ui.getMode(),
      this.settings.getIconMode()
    ])

    if (mode === 'popover' && iconMode === IconMode.dock) {
      await this.ui.setMode('window')
    }
  }

  closeDropdownSection (section: string, event?: MouseEvent) {
    // if (event && event.target && ['backdrop', 'mat-dialog'].some(e => event.target.className.includes(e))) return
    if (this.dialog.openDialogs.length > 0) return
    if (section in this.showDropdownSections) {
      this.showDropdownSections[section] = false
    }
  }
}
