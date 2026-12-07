//
//  AudioHardware.swift
//  AMCoreAudio
//
//  Created by Ruben on 7/9/15.
//  Copyright © 2015 9Labs. All rights reserved.
//

import CoreAudio
import Foundation

/// This class allows subscribing to hardware-related audio notifications.
///
/// For a comprehensive list of supported notifications, see `AudioHardwareEvent`.
public final class AudioHardware {
    /// Returns a singleton `AudioHardware` instance.
    public static let sharedInstance = AudioHardware()

    private let lock = NSRecursiveLock()
    private var allKnownDevices = [AudioDevice]()
    private var isRegisteredForNotifications = false


    private lazy var propertyListenerBlock: AudioObjectPropertyListenerBlock = { [weak self] (inNumberAddresses, inAddresses) -> Void in
        guard let strongSelf = self else { return }
        let notificationCenter = NotificationCenter.defaultCenter

        for i in 0 ..< Int(inNumberAddresses) {
            let address = inAddresses[i]

            switch address.mSelector {
            case kAudioObjectPropertyOwnedObjects:
                // Get the latest device list
                let latestDeviceList = AudioDevice.allDevices()

                strongSelf.lock.lock()
                let addedDevices = latestDeviceList.filter { (audioDevice) -> Bool in
                    !strongSelf.allKnownDevices.contains { $0 == audioDevice }
                }

                let removedDevices = strongSelf.allKnownDevices.filter { (audioDevice) -> Bool in
                    !latestDeviceList.contains { $0 == audioDevice }
                }

                // Add new devices
                for device in addedDevices {
                    strongSelf.addLocked(device: device)
                }

                // Remove old devices
                for device in removedDevices {
                    strongSelf.removeLocked(device: device)
                }
                strongSelf.lock.unlock()

                notificationCenter.publish(AudioHardwareEvent.deviceListChanged(
                    addedDevices: addedDevices,
                    removedDevices: removedDevices
                ))
            case kAudioHardwarePropertyDefaultInputDevice:
                if let audioDevice = AudioDevice.defaultInputDevice() {
                    notificationCenter.publish(AudioHardwareEvent.defaultInputDeviceChanged(audioDevice: audioDevice))
                }
            case kAudioHardwarePropertyDefaultOutputDevice:
                if let audioDevice = AudioDevice.defaultOutputDevice() {
                    notificationCenter.publish(AudioHardwareEvent.defaultOutputDeviceChanged(audioDevice: audioDevice))
                }
            case kAudioHardwarePropertyDefaultSystemOutputDevice:
                if let audioDevice = AudioDevice.defaultSystemOutputDevice() {
                    notificationCenter.publish(AudioHardwareEvent.defaultSystemOutputDeviceChanged(audioDevice: audioDevice))
                }
            default:
                break
            }
        }
    }

    // MARK: - Lifecycle Functions

    deinit {
        disableDeviceMonitoring()
    }

    // MARK: - Public Functions

    /// Enables device monitoring so events like the ones below are generated:
    ///
    /// - added or removed device
    /// - new default input device
    /// - new default output device
    /// - new default system output device
    ///
    /// - SeeAlso: `disableDeviceMonitoring()`
    public func enableDeviceMonitoring() {
        registerForNotifications()

        let devices = AudioDevice.allDevices()
        lock.lock()
        for device in devices {
            addLocked(device: device)
        }
        lock.unlock()
    }

    /// Disables device monitoring.
    ///
    /// - SeeAlso: `enableDeviceMonitoring()`
    public func disableDeviceMonitoring() {
        lock.lock()
        allKnownDevices.removeAll()
        lock.unlock()

        unregisterForNotifications()
    }

    // MARK: - Private Functions

    private func addLocked(device: AudioDevice) {
        if !allKnownDevices.contains(where: { $0 == device }) {
            allKnownDevices.append(device)
        }
    }

    private func removeLocked(device: AudioDevice) {
        allKnownDevices.removeAll { $0 == device }
    }

    // MARK: - Notification Book-keeping

    private func registerForNotifications() {
        lock.lock()
        defer { lock.unlock() }

        if isRegisteredForNotifications {
            unregisterForNotifications()
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertySelectorWildcard,
            mScope: kAudioObjectPropertyScopeWildcard,
            mElement: kAudioObjectPropertyElementWildcard
        )

        let systemObjectID = AudioObjectID(kAudioObjectSystemObject)
        let err = AudioObjectAddPropertyListenerBlock(systemObjectID, &address, NotificationCenter.notificationsQueue, propertyListenerBlock)

        if noErr != err {
            log("Error on AudioObjectAddPropertyListenerBlock: \(err)")
        }

        isRegisteredForNotifications = noErr == err
    }

    private func unregisterForNotifications() {
        lock.lock()
        defer { lock.unlock() }

        guard isRegisteredForNotifications else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertySelectorWildcard,
            mScope: kAudioObjectPropertyScopeWildcard,
            mElement: kAudioObjectPropertyElementWildcard
        )

        let systemObjectID = AudioObjectID(kAudioObjectSystemObject)
        let err = AudioObjectRemovePropertyListenerBlock(systemObjectID, &address, NotificationCenter.notificationsQueue, propertyListenerBlock)

        if noErr != err {
            log("Error on AudioObjectRemovePropertyListenerBlock: \(err)")
        }

        isRegisteredForNotifications = false
    }
}
