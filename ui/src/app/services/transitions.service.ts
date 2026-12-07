import { Injectable } from '@angular/core'
import { DataService } from './data.service'

export interface TransitionSettings {
  fps: number
  duration: number
  frameCount: number
  frameDuration: number
}

@Injectable({
  providedIn: 'root'
})
export class TransitionService extends DataService {
  route = `${this.route}/transition`

  DURATION = 500
  FPS = 30
  FRAME_DURATION = 1000 / this.FPS
  FRAME_COUNT = Math.round(this.FPS * (this.DURATION / 1000))

  async getSettings (): Promise<TransitionSettings> {
    const settings: TransitionSettings = await this.request({
      method: 'GET',
      endpoint: '/'
    })

    this.DURATION = settings.duration
    this.FPS = settings.fps
    this.FRAME_DURATION = settings.frameDuration
    this.FRAME_COUNT = settings.frameCount

    return settings
  }

  perform (from: number, to: number, cb: (value: number) => any): () => void {
    const frameCount = Math.max(1, Math.round(this.FRAME_COUNT))
    const distance = to - from
    const step = distance / frameCount
    const timers: Array<ReturnType<typeof setTimeout>> = []
    let cancelled = false

    for (let frame = 1; frame <= frameCount; frame++) {
      const delay = Math.round(this.FRAME_DURATION * frame)
      const value = frame === frameCount ? to : from + step * frame
      const timer = setTimeout(() => {
        if (!cancelled) {
          cb(value)
        }
      }, delay)
      timers.push(timer)
    }

    return () => {
      cancelled = true
      for (const timer of timers) {
        clearTimeout(timer)
      }
      timers.length = 0
    }
  }
}
