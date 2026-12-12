import Cocoa
import Foundation

// MARK: - Core Input Plugin Contract (Plugin-agnostic)

struct F5RelayPluginDescriptor: Equatable {
    let id: String
    let displayName: String
    let summary: String
    let requiredPermissions: [String]
}

protocol F5RelayPluginHost: AnyObject {
    var isMasterEnabled: Bool { get }
    var isDictationActive: Bool { get }
    var sharedHIDQueue: DispatchQueue { get }

    func beginExternalAudioStream(pluginID: String, deviceName: String, sampleRate: Int)
    func appendExternalPCMChunk(pluginID: String, pcm16kMono: Data, level: Float)
    func endExternalAudioStream(pluginID: String, reason: UInt8)
    func failExternalAudioStream(pluginID: String, message: String)
    func cancelActiveDictation()
    func pluginStateDidChange(pluginID: String)
    func persistPluginPeripheralUUID(_ uuid: String, pluginID: String)
    func releaseDefaultHIDForClaimedDevicesAsync()
}

protocol F5RelayInputPlugin: AnyObject {
    var descriptor: F5RelayPluginDescriptor { get }
    var isActive: Bool { get }
    var statusDisplayText: String { get }

    func attach(host: F5RelayPluginHost)
    func syncConfig(_ snapshot: ASRConfigSnapshot, masterEnabled: Bool)
    func handleSystemWake()
    func handleHealthTick()
    func handlePermissionRefresh()
    func handleReconnectRequest()
    func stopActiveStream(reason: String)
    func shouldClaimHIDDevice(vendorID: UInt32, productID: UInt32) -> Bool
    func statusMenuItems() -> [NSMenuItem]
    func shutdown()
}

extension F5RelayInputPlugin {
    func handlePermissionRefresh() {}
}

// MARK: - Plugin Registry

final class F5RelayPluginRegistry {
    static let shared = F5RelayPluginRegistry()

    private let lock = NSLock()
    private var orderedPlugins: [F5RelayInputPlugin] = []
    private var pluginsByID: [String: F5RelayInputPlugin] = [:]
    private weak var attachedHost: F5RelayPluginHost?

    init() {}

    static func registerBuiltInPlugins() {
        #if !F5RELAY_WITHOUT_XIAOMI_PLUGIN
        shared.register(XiaomiRemotePlugin.shared)
        #endif
    }

    var plugins: [F5RelayInputPlugin] {
        lock.withLock { orderedPlugins }
    }

    func register(_ plugin: F5RelayInputPlugin) {
        let hostToAttach: F5RelayPluginHost? = lock.withLock {
            let id = plugin.descriptor.id
            if let existingIndex = orderedPlugins.firstIndex(where: { $0.descriptor.id == id }) {
                orderedPlugins[existingIndex] = plugin
            } else {
                orderedPlugins.append(plugin)
            }
            pluginsByID[id] = plugin
            return attachedHost
        }

        if let hostToAttach {
            plugin.attach(host: hostToAttach)
        }
    }

    func unregisterAll() {
        lock.withLock {
            orderedPlugins.removeAll()
            pluginsByID.removeAll()
            attachedHost = nil
        }
    }

    func plugin(id: String) -> F5RelayInputPlugin? {
        lock.withLock { pluginsByID[id] }
    }

    func attachAll(host: F5RelayPluginHost) {
        let snapshot: [F5RelayInputPlugin] = lock.withLock {
            attachedHost = host
            return orderedPlugins
        }
        for plugin in snapshot {
            plugin.attach(host: host)
        }
    }

    func syncAllConfig(_ snapshot: ASRConfigSnapshot, masterEnabled: Bool) {
        let currentPlugins = plugins
        for plugin in currentPlugins {
            plugin.syncConfig(snapshot, masterEnabled: masterEnabled)
        }
    }

    func handleSystemWake() {
        let currentPlugins = plugins
        for plugin in currentPlugins {
            plugin.handleSystemWake()
        }
    }

    func handleHealthTick() {
        let currentPlugins = plugins
        for plugin in currentPlugins {
            plugin.handleHealthTick()
        }
    }

    func handleReconnectRequest(pluginID: String? = nil) {
        if let pluginID {
            plugin(id: pluginID)?.handleReconnectRequest()
            return
        }
        let currentPlugins = plugins
        for plugin in currentPlugins {
            plugin.handleReconnectRequest()
        }
    }

    func stopActiveStream(pluginID: String, reason: String) {
        plugin(id: pluginID)?.stopActiveStream(reason: reason)
    }

    func shouldSkipDefaultHIDMapping(vendorID: UInt32, productID: UInt32) -> Bool {
        let currentPlugins = plugins
        return currentPlugins.contains { $0.shouldClaimHIDDevice(vendorID: vendorID, productID: productID) }
    }

    func statusMenuItems() -> [NSMenuItem] {
        let currentPlugins = plugins
        var items: [NSMenuItem] = []
        for plugin in currentPlugins {
            items.append(contentsOf: plugin.statusMenuItems())
        }
        return items
    }

    func shutdownAll() {
        let currentPlugins = plugins
        for plugin in currentPlugins {
            plugin.shutdown()
        }
    }
}
