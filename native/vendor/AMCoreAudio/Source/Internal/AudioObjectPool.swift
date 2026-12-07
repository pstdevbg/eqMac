//
//  AudioObjectPool.swift
//  AMCoreAudio
//
//  Created by Ruben Nine on 20/09/2019.
//  Copyright © 2019 9Labs. All rights reserved.
//

import Foundation

class AudioObjectPool {
    private static let lock = NSRecursiveLock()
    private static let instancePool: NSMapTable<NSNumber, AudioObject> = NSMapTable.strongToWeakObjects()

    static func object(forKey id: AudioObjectID) -> AudioObject? {
        lock.lock()
        defer { lock.unlock() }
        return instancePool.object(forKey: NSNumber(value: UInt(id)))
    }

    static func setObject(_ object: AudioObject, forKey id: AudioObjectID) {
        lock.lock()
        defer { lock.unlock() }
        instancePool.setObject(object, forKey: NSNumber(value: UInt(id)))
    }

    static func removeObject(forKey id: AudioObjectID, ifIdenticalTo object: AudioObject? = nil) {
        lock.lock()
        defer { lock.unlock() }
        let key = NSNumber(value: UInt(id))
        if let object = object, let existing = instancePool.object(forKey: key), existing !== object {
            return
        }
        instancePool.removeObject(forKey: key)
    }

    static func allDevices() -> [AudioDevice] {
        lock.lock()
        defer { lock.unlock() }
        var devices = [AudioDevice]()
        if let enumerator = instancePool.objectEnumerator() {
            while let obj = enumerator.nextObject() {
                if let device = obj as? AudioDevice {
                    devices.append(device)
                }
            }
        }
        return devices
    }

    static func allStreams() -> [AudioStream] {
        lock.lock()
        defer { lock.unlock() }
        var streams = [AudioStream]()
        if let enumerator = instancePool.objectEnumerator() {
            while let obj = enumerator.nextObject() {
                if let stream = obj as? AudioStream {
                    streams.append(stream)
                }
            }
        }
        return streams
    }
}
