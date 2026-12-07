import { Component, HostBinding, OnInit, OnDestroy } from '@angular/core'
import { ColorsService } from '@eqmac/components'
import { ApplicationService } from '../../services/app.service'
import { OutputsService, Output } from './outputs.service'

@Component({
  selector: 'eqm-outputs',
  templateUrl: './outputs.component.html',
  styleUrls: [ './outputs.component.scss' ]
})
export class OutputsComponent implements OnInit, OnDestroy {
  outputs: Output[]
  selected: Output

  private destroyed = false
  private eventsSetup = false
  private readonly boundSync = () => { this.sync() }

  @HostBinding('style.height.px') height = 52

  constructor (
    public service: OutputsService,
    public app: ApplicationService,
    public colors: ColorsService
  ) { }

  async ngOnInit () {
    await this.sync()
    if (!this.destroyed) {
      this.setupEventListeners()
    }
  }

  async sync () {
    await this.syncOutputs()
    await this.syncSelected()
  }

  async syncOutputs () {
    let outputs = await this.service.getDevices()
    outputs = outputs.filter(output => !output.name.includes('CADefaultDeviceAggregate'))
    for (const output of outputs) {
      output.icon = (() => {
        switch (output.transportType) {
          case 'airPlay': return 'airplay'
          case 'bluetoothLE': return 'bluetooth'
          case 'builtIn': return output.name === 'Headphones' ? 'headphones' : 'speaker'
          case 'displayPort': return 'displayport'
          case 'fireWire': return 'firewire'
          case 'virtual': return 'cog'
          default: return output.transportType
        }
      })()
    }
    this.outputs = outputs
  }

  async syncSelected () {
    const selected = await this.service.getSelected()
    const output = this.outputs.find(output => output.id === selected.id)
    if (output) this.selected = output
  }

  async select (output: Output) {
    await this.service.select(output)
  }

  setupEventListeners () {
    this.eventsSetup = true
    this.service.onSelectedChanged(this.boundSync)
    this.service.onDevicesChanged(this.boundSync)
  }

  destroyEvents () {
    if (!this.eventsSetup) return
    this.eventsSetup = false
    this.service.offSelectedChanged(this.boundSync)
    this.service.offDevicesChanged(this.boundSync)
  }

  ngOnDestroy () {
    this.destroyed = true
    this.destroyEvents()
  }
}
