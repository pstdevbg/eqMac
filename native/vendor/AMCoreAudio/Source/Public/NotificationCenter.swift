//
//  NotificationCenter.swift
//  AMCoreAudio
//
//  Created by Ruben Nine on 17/04/16.
//  Copyright © 2016 9Labs. All rights reserved.
//

import Foundation

// MARK: - NotificationCenter

/// This is `AMCoreAudio`'s de facto pub-sub system.
public final class NotificationCenter {
    private struct EventSubscriberDescriptor {
        var subscriber: EventSubscriber
        var queue: DispatchQueue?
    }

    private let lock = NSRecursiveLock()
    private var subscriberDescriptorsByEvent = [String: [EventSubscriberDescriptor]]()

    private init() {}
    
    static let notificationsQueue = DispatchQueue(label: "AMCoreAudioNotificationsQueue", target: DispatchQueue.global(qos: .userInitiated))
    
    /// Returns a singleton `NotificationCenter` instance.
    public static let defaultCenter = NotificationCenter()

    /// Allows a subscriber conforming to the `EventSubscriber` protocol to receive events of
    /// the type specified by `eventType`.
    ///
    /// - Parameter subscriber: Any object conforming to the `EventSubscriber` protocol.
    /// - Parameter eventType: A class, struct or enum type conforming to the `Event` protocol.
    /// - Parameter dispatchQueue: (optional) A dispatch queue to use for delivering the events.
    public func subscribe(_ subscriber: EventSubscriber, eventType: Event.Type, dispatchQueue: DispatchQueue? = nil) {
        let type = String(describing: eventType)
        var shouldEnableDeviceMonitoring = false
        var shouldRegisterDevices = false
        var shouldRegisterStreams = false

        lock.lock()
        if subscriberDescriptorsByEvent[type] == nil {
            subscriberDescriptorsByEvent[type] = []

            if eventType is AudioHardwareEvent.Type {
                shouldEnableDeviceMonitoring = true
            }

            if eventType is AudioDeviceEvent.Type {
                shouldRegisterDevices = true
            }

            if eventType is AudioStreamEvent.Type {
                shouldRegisterStreams = true
            }
        }

        let descriptor = EventSubscriberDescriptor(subscriber: subscriber, queue: dispatchQueue)
        subscriberDescriptorsByEvent[type]!.append(descriptor)
        lock.unlock()

        if shouldEnableDeviceMonitoring {
            AudioHardware.sharedInstance.enableDeviceMonitoring()
        }
        if shouldRegisterDevices {
            AudioDevice.register = true
        }
        if shouldRegisterStreams {
            AudioStream.register = true
        }
    }

    /// Removes a subscriber from the subscription to events of a specified `eventType`.
    ///
    /// - Parameter subscriber: Any object conforming to the `EventSubscriber` protocol.
    /// - Parameter eventType: A class, struct or enum type conforming to the `Event` protocol.
    public func unsubscribe(_ subscriber: EventSubscriber, eventType: Event.Type) {
        let type = String(describing: eventType)
        var shouldDisableDeviceMonitoring = false

        lock.lock()
        if var subscribers = subscriberDescriptorsByEvent[type] {
            if let idx = subscribers.firstIndex(where: { (aSubscriber) -> Bool in aSubscriber.subscriber == subscriber }) {
                subscribers.remove(at: idx)
            }

            if subscribers.isEmpty {
                subscriberDescriptorsByEvent.removeValue(forKey: type)

                if eventType is AudioHardwareEvent.Type {
                    shouldDisableDeviceMonitoring = true
                }
            } else {
                subscriberDescriptorsByEvent[type] = subscribers
            }
        }
        lock.unlock()

        if shouldDisableDeviceMonitoring {
            AudioHardware.sharedInstance.disableDeviceMonitoring()
        }
    }

    /// Publishes an event. The event is delivered to all its subscribers.
    ///
    /// - Parameter event: The event conforming to the `Event` protocol to publish.
    func publish(_ event: Event) {
        let type = String(describing: Swift.type(of: event))

        lock.lock()
        let subscriberDescriptors = subscriberDescriptorsByEvent[type]
        lock.unlock()

        if let subscriberDescriptors = subscriberDescriptors {
            for descriptor in subscriberDescriptors {
                // If queue is present, we will dispatch the event in that queue,
                // otherwise, we will just dispatch the event in whatever happens to be the current
                // queue.
                if let queue = descriptor.queue {
                    queue.async {
                        descriptor.subscriber.eventReceiver(event)
                    }
                } else {
                    descriptor.subscriber.eventReceiver(event)
                }
            }
        }
    }
}
