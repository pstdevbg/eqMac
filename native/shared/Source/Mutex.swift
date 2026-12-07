//
//  Mutex.swift
//  eqMac
//
//  Created by Nodeful on 24/09/2021.
//  Copyright © 2021 Romans Kisils. All rights reserved.
//

import Foundation

public class Mutex {
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>

  public init () {
    mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
    mutex.initialize(to: pthread_mutex_t())

    var attributes = pthread_mutexattr_t()
    guard pthread_mutexattr_init(&attributes) == 0 else {
      mutex.deinitialize(count: 1)
      mutex.deallocate()
      preconditionFailure()
    }

    pthread_mutexattr_settype(&attributes, PTHREAD_MUTEX_NORMAL)

    guard pthread_mutex_init(mutex, &attributes) == 0 else {
      pthread_mutexattr_destroy(&attributes)
      mutex.deinitialize(count: 1)
      mutex.deallocate()
      preconditionFailure()
    }

    pthread_mutexattr_destroy(&attributes)
  }

  public func lock () {
    pthread_mutex_lock(mutex)
  }

  public func unlock () {
    pthread_mutex_unlock(mutex)
  }

  deinit {
    pthread_mutex_destroy(mutex)
    mutex.deinitialize(count: 1)
    mutex.deallocate()
  }
}
