//
//  Transitions.swift
//  eqMac
//
//  Created by Romans Kisils on 29/06/2019.
//  Copyright © 2019 Romans Kisils. All rights reserved.
//

import Foundation
import Shared

class TransitionToken {
  fileprivate let cancelled = AtomicBool(false)
  private var workItems: [DispatchWorkItem] = []

  fileprivate func add (_ item: DispatchWorkItem) {
    workItems.append(item)
  }

  func cancel () {
    guard !cancelled.exchange(true) else { return }
    for item in workItems {
      item.cancel()
    }
    workItems.removeAll()
  }
}

class Transition {
  @discardableResult
  static func perform (from: Double, to: Double, callback: @escaping (_ value: Double) -> Void) -> TransitionToken {
    let token = TransitionToken()
    let frameCount = Constants.TRANSITION_FRAME_COUNT
    guard frameCount > 0 else {
      callback(to)
      return token
    }

    let cancelled = token.cancelled
    let distance = to - from
    let step = distance / Double(frameCount)
    for frame in 1...frameCount {
      let delay: Int = Int(round(Constants.TRANSITION_FRAME_DURATION * Double(frame)))
      let targetValue = frame == frameCount ? to : (from + step * Double(frame))
      let item = DispatchWorkItem {
        guard !cancelled.load() else { return }
        callback(targetValue)
      }
      token.add(item)
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: item)
    }
    return token
  }
}
