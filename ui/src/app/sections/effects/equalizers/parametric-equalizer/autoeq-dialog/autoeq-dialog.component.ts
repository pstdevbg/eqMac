import { Component, OnInit, OnDestroy, ChangeDetectorRef } from '@angular/core'
import { MatDialogRef } from '@angular/material/dialog'
import { ColorsService } from '@eqmac/components'
import { ApplicationService } from '../../../../../services/app.service'
import { ParametricEqualizerService, AutoEqModel, AutoEqResult } from '../parametric-equalizer.service'

// Lists live inside the dialog (no floating dropdowns), so they can't be cut off by a short app window
@Component({
  selector: 'eqm-autoeq-dialog',
  templateUrl: './autoeq-dialog.component.html',
  styleUrls: [ './autoeq-dialog.component.scss' ]
})
export class AutoEqDialogComponent implements OnInit, OnDestroy {
  query = ''
  brands: string[] = []
  // Brand being browsed when there is no search text
  browsedBrand?: string
  models: AutoEqModel[] = []
  selectedModel?: AutoEqModel
  selectedResult?: AutoEqResult

  status?: string
  error?: string
  busy = false

  private destroyed = false
  private searchTimeout?: ReturnType<typeof setTimeout>
  private searchCounter = 0
  private browseCounter = 0
  private runCounter = 0

  constructor (
    public dialogRef: MatDialogRef<AutoEqDialogComponent>,
    public service: ParametricEqualizerService,
    public app: ApplicationService,
    public colors: ColorsService,
    private readonly change: ChangeDetectorRef
  ) {}

  ngOnInit () {
    return this.loadBrands()
  }

  ngOnDestroy () {
    this.destroyed = true
    if (this.searchTimeout) clearTimeout(this.searchTimeout)
  }

  get mode (): 'brands' | 'models' {
    return this.query.trim().length || this.browsedBrand ? 'models' : 'brands'
  }

  async loadBrands () {
    await this.run('Loading the AutoEq database…', async () => {
      const brands = await this.service.getAutoEqBrands()
      if (this.destroyed) return
      this.brands = brands
    })
  }

  queryChanged (query: string) {
    this.query = query ?? ''
    this.browsedBrand = undefined
    this.browseCounter++
    this.clearSelection()
    if (this.searchTimeout) clearTimeout(this.searchTimeout)
    if (!this.query.trim().length) {
      this.models = []
      if (!this.destroyed) this.change.detectChanges()
      return
    }
    this.searchTimeout = setTimeout(() => this.search(), 200)
  }

  private async search () {
    const id = ++this.searchCounter
    const query = this.query
    try {
      const models = await this.service.searchAutoEq(query)
      // Ignore responses for queries the user has already typed past
      if (this.destroyed || id !== this.searchCounter) return
      this.models = models
      this.error = undefined
    } catch (err) {
      if (!this.destroyed && id === this.searchCounter) this.error = this.errorMessage(err)
    }
    if (!this.destroyed) this.change.detectChanges()
  }

  async browseBrand (brand: string) {
    const id = ++this.browseCounter
    this.browsedBrand = brand
    this.clearSelection()
    this.models = []
    await this.run(`Loading ${brand} models…`, async () => {
      const models = await this.service.getAutoEqModels(brand)
      if (this.destroyed || id !== this.browseCounter) return
      this.models = models.map(model => ({ ...model, brand }))
    })
  }

  backToBrands () {
    this.browsedBrand = undefined
    this.browseCounter++
    this.models = []
    this.clearSelection()
    if (!this.destroyed) this.change.detectChanges()
  }

  selectModel (model: AutoEqModel) {
    this.selectedModel = model
    // Entries come sorted by AutoEq's preferred measurement source, so the first one is the default
    this.selectedResult = model.entries[0]
    if (!this.destroyed) this.change.detectChanges()
  }

  selectResult (result: AutoEqResult) {
    this.selectedResult = result
    if (!this.destroyed) this.change.detectChanges()
  }

  modelLabel (model: AutoEqModel) {
    return this.browsedBrand ? model.model : `${model.brand} ${model.model}`
  }

  async load (result = this.selectedResult) {
    if (!result || this.busy) return
    let preset
    await this.run(`Loading ${result.name}…`, async () => {
      preset = await this.service.loadAutoEqResult(result)
    })
    if (!this.destroyed && preset) this.dialogRef.close(preset)
  }

  openAutoEq () {
    return this.app.openURL(new URL('https://github.com/jaakkopasanen/AutoEq'))
  }

  close () {
    this.dialogRef.close()
  }

  trackByIndex (index: number) {
    return index
  }

  private clearSelection () {
    this.selectedModel = undefined
    this.selectedResult = undefined
  }

  private errorMessage (err: any) {
    return typeof err === 'string' ? err : (err?.message ?? 'Something went wrong')
  }

  private async run (status: string, task: () => Promise<void>) {
    const id = ++this.runCounter
    this.busy = true
    this.status = status
    this.error = undefined
    if (!this.destroyed) this.change.detectChanges()
    try {
      await task()
    } catch (err) {
      if (!this.destroyed && id === this.runCounter) {
        this.error = this.errorMessage(err)
      }
    } finally {
      if (id === this.runCounter) {
        this.busy = false
        this.status = undefined
      }
      if (!this.destroyed) this.change.detectChanges()
    }
  }
}
