import CoreAudio
import Atomics

public protocol CircularBufferType { init() }
extension Float: CircularBufferType {}
extension Int32: CircularBufferType {}
extension Int: CircularBufferType {}
extension Double: CircularBufferType {}

public enum CircularBufferError {
  case noError
  case tooMuch
  case cpuOverload
  case outOfRange
}

public final class AtomicBool {
  private let storage: ManagedAtomic<Bool>

  public init (_ value: Bool) {
    self.storage = ManagedAtomic<Bool>(value)
  }

  public func load () -> Bool {
    return storage.load(ordering: .acquiring)
  }

  public func store (_ value: Bool) {
    storage.store(value, ordering: .releasing)
  }

  public func exchange (_ value: Bool) -> Bool {
    return storage.exchange(value, ordering: .acquiringAndReleasing)
  }
}

public final class AtomicInt64 {
  private let storage: ManagedAtomic<Int64>

  public init (_ value: Int64) {
    self.storage = ManagedAtomic<Int64>(value)
  }

  public func load () -> Int64 {
    return storage.load(ordering: .acquiring)
  }

  public func store (_ value: Int64) {
    storage.store(value, ordering: .releasing)
  }

  @discardableResult
  public func wrappingIncrement (by delta: Int64 = 1) -> Int64 {
    return storage.wrappingIncrementThenLoad(by: delta, ordering: .acquiringAndReleasing)
  }
}

public final class AtomicDouble {
  private let storage: ManagedAtomic<UInt64>

  public init (_ value: Double) {
    self.storage = ManagedAtomic<UInt64>(value.bitPattern)
  }

  public func load () -> Double {
    return Double(bitPattern: storage.load(ordering: .acquiring))
  }

  public func store (_ value: Double) {
    storage.store(value.bitPattern, ordering: .releasing)
  }
}

public class CircularBuffer<T: CircularBufferType> {
  private(set) var channelCount: Int
  private(set) var capacity: Int
  private let timeBounds: CircularBufferTimeBounds
  private let bytesPerFrame: Int64 = Int64(MemoryLayout<T>.stride)
  private var buffer: UnsafeMutablePointer<T>

  public init (channelCount: Int, capacity: Int) {
    self.channelCount = max(1, channelCount)
    self.capacity = max(1, capacity)
    timeBounds = CircularBufferTimeBounds()
    let bufferLength = self.channelCount * self.capacity
    buffer = UnsafeMutablePointer<T>.allocate(capacity: bufferLength)
    buffer.initialize(repeating: T(), count: bufferLength)
  }

  // Number of allocated elements in buffer for all channels.
  private var bufferLength: Int {
    return channelCount * capacity
  }

  // Buffer pointer just for debug purpose.
  var bufferPointer: UnsafeMutableBufferPointer<T> {
    return UnsafeMutableBufferPointer(start: buffer, count: bufferLength)
  }

  private func ringOffset (_ sampleTime: Int64) -> Int64 {
    let cap = Int64(capacity)
    let rem = sampleTime % cap
    return rem >= 0 ? rem : rem + cap
  }

  public func write (
    from abl: UnsafePointer<AudioBufferList>,
    start: Int64,
    end: Int64
  ) -> CircularBufferError {
    let toWrite = end - start

    if toWrite < 0 { return .outOfRange }
    if toWrite == 0 { return .noError }
    if toWrite > Int64(capacity) { return .tooMuch }

    // Adjusting bounds.
    do {
      let currentBounds = timeBounds.bounds
      if start < currentBounds.end {
        // Going backwards, throw everything out
        timeBounds.set(start: start, end: start)
      } else if end - currentBounds.start <= Int64(capacity) {
        // The buffer has not yet wrapped and will not need to
      } else {
        // Advance the start time past the region we are about to overwrite
        let newStart = end - Int64(capacity) // One buffer of time behind where we're writing
        let newEnd = max(newStart, currentBounds.end)
        timeBounds.set(start: newStart, end: newEnd)
      }
    }

    let last = timeBounds.bounds.end
    var offset0: Int64
    var offset1: Int64
    if start > last {
      // We are skipping some samples, so zero the range we are skipping
      offset0 = ringOffset(last)
      offset1 = ringOffset(start)
      if offset0 < offset1 {
        zero(offset: offset0, count: offset1 - offset0)
      } else {
        zero(offset: offset0, count: Int64(capacity) - offset0)
        if offset1 > 0 {
          zero(offset: 0, count: offset1)
        }
      }
      offset0 = offset1
    } else {
      offset0 = ringOffset(start)
    }

    offset1 = ringOffset(end)

    if offset0 < offset1 {
      store(source: abl, sourceOffset: 0, offset: offset0, count: offset1 - offset0)
    } else {
      let count = Int64(capacity) - offset0
      store(source: abl, sourceOffset: 0, offset: offset0, count: count)
      if offset1 > 0 {
        store(source: abl, sourceOffset: count, offset: 0, count: offset1)
      }
    }

    // Updating the end time
    timeBounds.set(start: timeBounds.bounds.start, end: end)

    return .noError
  }

  private func store (
    source abl: UnsafePointer<AudioBufferList>,
    sourceOffset: Int64,
    offset: Int64,
    count: Int64
  ) {
    guard count > 0, offset >= 0, Int(offset) < capacity else { return }
    let maxWrite = min(Int(count), capacity - Int(offset))
    guard maxWrite > 0 else { return }

    let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: abl))
    for channel in 0 ..< channelCount {
      let positionWrite = buffer.advanced(by: Int(offset) + channel * capacity)

      if channel < bufferList.count {
        let channelBuffer = bufferList[channel]
        guard let channelBufferData = channelBuffer.mData, channelBuffer.mDataByteSize > 0 else {
          positionWrite.initialize(repeating: T(), count: maxWrite)
          continue
        }
        assert(channelBuffer.mNumberChannels == 1) // Supporting non interleaved channels at the moment
        let channelData = channelBufferData.assumingMemoryBound(to: T.self)

        let channelCapacity = Int64(channelBuffer.mDataByteSize) / bytesPerFrame
        if sourceOffset < 0 || sourceOffset >= channelCapacity {
          positionWrite.initialize(repeating: T(), count: maxWrite)
          continue
        }

        let positionRead = channelData.advanced(by: Int(sourceOffset))
        let numberOfElements = Int(min(Int64(maxWrite), channelCapacity - sourceOffset))
        if numberOfElements > 0 {
          positionWrite.update(from: positionRead, count: numberOfElements)
        }
        if numberOfElements < maxWrite {
          positionWrite.advanced(by: numberOfElements).initialize(repeating: T(), count: maxWrite - numberOfElements)
        }
      } else {
        // ABL has fewer channels than expected. Zero only the written frame range.
        positionWrite.initialize(repeating: T(), count: maxWrite)
      }
    }
  }

  private struct Location {
    var start: Int64
    var end: Int64

    init (start: Int64, end: Int64) {
      self.start = start
      self.end = end
    }

    init (start: Int64, length: Int64) {
      self.start = start
      end = start + length
    }

    init (location: Location) {
      start = location.start
      end = location.end
    }

    var length: Int64 {
      return end - start
    }

    var isEmpty: Bool {
      return end <= start
    }
  }

  public func read (
    into abl: UnsafeMutablePointer<AudioBufferList>,
    from: Int64,
    to: Int64
  ) -> CircularBufferError {
    let count = to - from
    if count == 0 { return .noError }
    if count < 0 {
      zeroAllOutput(abl: abl)
      return .outOfRange
    }

    if to <= 0 {
      zeroOutput(abl: abl, offset: 0, count: count)
      return .outOfRange
    }

    let originalLocation = Location(start: from, end: to)
    var location = Location(start: max(0, from), end: to)

    if timeBounds.clip(start: &location.start, end: &location.end) == false {
      zeroOutput(abl: abl, offset: 0, count: count)
      return .cpuOverload
    }

    // Out of range case (underrun or overrun).
    if location.isEmpty {
      zeroOutput(abl: abl, offset: 0, count: count)
      return .outOfRange
    }

    let destinationOffset = max(0, location.start - originalLocation.start)
    if destinationOffset > 0 {
      zeroOutput(abl: abl, offset: 0, count: min(count, destinationOffset))
    }

    let destEndSize = max(0, originalLocation.end - location.end)
    if destEndSize > 0 {
      zeroOutput(abl: abl, offset: destinationOffset + location.length, count: destEndSize)
    }

    let startIndex = ringOffset(location.start)
    let endIndex = ringOffset(location.end)

    if startIndex < endIndex {
      fetch(into: abl, sourceOffset: startIndex, offset: destinationOffset, count: location.length)
    } else {
      let firstCount = Int64(capacity) - startIndex
      fetch(into: abl, sourceOffset: startIndex, offset: destinationOffset, count: firstCount)
      if endIndex > 0 {
        fetch(into: abl, sourceOffset: 0, offset: destinationOffset + firstCount, count: endIndex)
      }
    }

    return .noError
  }

  private func fetch (
    into abl: UnsafeMutablePointer<AudioBufferList>,
    sourceOffset: Int64,
    offset: Int64,
    count: Int64
  ) {
    guard count > 0, offset >= 0, sourceOffset >= 0, Int(sourceOffset) < capacity else { return }
    let safeSourceCount = min(count, Int64(capacity) - sourceOffset)
    guard safeSourceCount > 0 else { return }

    let bufferList = UnsafeMutableAudioBufferListPointer(abl)
    for channel in 0 ..< bufferList.count {
      let channelBuffer = bufferList[channel]
      guard let channelBufferData = channelBuffer.mData, channelBuffer.mDataByteSize > 0 else {
        continue
      }
      assert(channelBuffer.mNumberChannels == 1) // Supporting non interleaved channels at the moment
      let channelData = channelBufferData.assumingMemoryBound(to: T.self)

      let channelCapacity = Int64(channelBuffer.mDataByteSize) / bytesPerFrame
      if offset >= channelCapacity {
        continue
      }

      let positionWrite = channelData.advanced(by: Int(offset))
      let numberOfElements = Int(min(safeSourceCount, channelCapacity - offset))
      guard numberOfElements > 0 else { continue }

      if channel < channelCount { // Ring buffer has enough channels
        let positionRead = buffer.advanced(by: Int(sourceOffset) + channel * capacity)
        positionWrite.update(from: positionRead, count: numberOfElements)
      } else { // Ring buffer has fewer channels than output buffer
        positionWrite.initialize(repeating: T(), count: numberOfElements)
      }
    }
  }

  private func zeroOutput (
    abl: UnsafeMutablePointer<AudioBufferList>,
    offset: Int64,
    count: Int64
  ) {
    guard offset >= 0, count > 0 else { return }
    let bufferList = UnsafeMutableAudioBufferListPointer(abl)
    for channel in 0 ..< bufferList.count {
      let channelBuffer = bufferList[channel]
      guard let channelBufferData = channelBuffer.mData, channelBuffer.mDataByteSize > 0 else {
        continue
      }
      let channelData = channelBufferData.assumingMemoryBound(to: T.self)
      let channelCapacity = Int64(channelBuffer.mDataByteSize) / bytesPerFrame
      if offset >= channelCapacity {
        continue
      }
      let numberOfElements = Int(min(count, channelCapacity - offset))
      guard numberOfElements > 0 else { continue }
      let positionWrite = channelData.advanced(by: Int(offset))
      positionWrite.initialize(repeating: T(), count: numberOfElements)
    }
  }

  private func zeroAllOutput (abl: UnsafeMutablePointer<AudioBufferList>) {
    let bufferList = UnsafeMutableAudioBufferListPointer(abl)
    for channel in 0 ..< bufferList.count {
      let channelBuffer = bufferList[channel]
      guard let channelBufferData = channelBuffer.mData, channelBuffer.mDataByteSize > 0 else {
        continue
      }
      let channelData = channelBufferData.assumingMemoryBound(to: T.self)
      let channelCapacity = Int(Int64(channelBuffer.mDataByteSize) / bytesPerFrame)
      guard channelCapacity > 0 else { continue }
      channelData.initialize(repeating: T(), count: channelCapacity)
    }
  }

  func zero (offset: Int64, count: Int64) {
    guard count > 0, offset >= 0, Int(offset) < capacity else { return }
    let safeCount = min(Int(count), capacity - Int(offset))
    guard safeCount > 0 else { return }
    for channel in 0 ..< channelCount {
      let positionWrite = buffer.advanced(by: Int(offset) + channel * capacity)
      positionWrite.initialize(repeating: T(), count: safeCount)
    }
  }

  deinit {
    buffer.deinitialize(count: bufferLength)
    buffer.deallocate()
  }
}

fileprivate class CircularBufferTimeBounds {
  private let queueSize: Int64
  private let queue: UnsafeMutablePointer<Bounds>
  private let atomic = ManagedAtomic<Int64>(0)

  init (queueSize: Int64 = 32) {
    self.queueSize = max(4, queueSize)
    queue = UnsafeMutablePointer<Bounds>.allocate(capacity: Int(self.queueSize))
    queue.initialize(repeating: Bounds(), count: Int(self.queueSize))
  }

  func get (start: inout Int64, end: inout Int64) -> Bool {
    for _ in 0 ..< 8 {
      let actualQueueIndex = atomic.load(ordering: .acquiring)
      let elementIndex = Int(actualQueueIndex % queueSize)
      let bounds = queue[elementIndex]
      // Ensure reads of `bounds` complete before validating against the latest published index.
      atomicMemoryFence(ordering: .acquiring)
      let afterQueueIndex = atomic.load(ordering: .acquiring)
      if bounds.queueIndex == actualQueueIndex && (afterQueueIndex - actualQueueIndex) < (queueSize - 1) {
        start = bounds.start
        end = bounds.end
        return true
      }
    }
    return false // Fail after a few tries.
  }

  func get () -> Result {
    var start: Int64 = 0
    var end: Int64 = 0
    guard get(start: &start, end: &end) else {
      return .failure
    }
    return .success(start: start, end: end)
  }

  /// **Note!** Should only be called from the writer (single-producer).
  /// - returns: Bounds from the time bounds queue at current index.
  var bounds: Bounds {
    let current = atomic.load(ordering: .relaxed)
    let elementIndex = Int(current % queueSize)
    return queue[elementIndex]
  }

  func set (start: Int64, end: Int64) {
    let current = atomic.load(ordering: .relaxed)
    let nextAbsoluteIndex = current + 1 // Always increasing
    let elementIndex = Int(nextAbsoluteIndex % queueSize)
    queue[elementIndex] = Bounds(start: start, end: end, queueIndex: nextAbsoluteIndex)
    atomic.store(nextAbsoluteIndex, ordering: .releasing)
  }

  func clip (start: inout Int64, end: inout Int64) -> Bool {
    switch get() {
    case .failure:
      return false
    case .success(let actualStart, let actualEnd):
      // Out of range case (including empty buffer).
      if actualStart >= actualEnd || start >= actualEnd || end <= actualStart {
        end = actualStart
        start = actualStart
        return true
      }
      start = max(start, actualStart)
      end = min(end, actualEnd)
      end = max(start, end) // In case of start beyond end.
      return true
    }
  }

  func clip (start: Int64, end: Int64) -> Result {
    var start = start
    var end = end
    guard clip(start: &start, end: &end) else {
      return .failure
    }
    return .success(start: start, end: end)
  }

  enum Result {
    case failure
    case success(start: Int64, end: Int64)
  }

  struct Bounds {
    var start: Int64 = 0
    var end: Int64 = 0
    var queueIndex: Int64 = 0
  }

  deinit {
    queue.deinitialize(count: Int(queueSize))
    queue.deallocate()
  }
}
