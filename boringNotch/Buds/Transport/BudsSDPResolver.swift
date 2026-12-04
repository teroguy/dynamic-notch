import Foundation
@preconcurrency import IOBluetooth

/// Dedicated serial queues for blocking IOBluetooth work, kept outside the
/// `@MainActor` manager so background closures do not need its isolation.
enum BudsQueues {
    static let resolve = DispatchQueue(
        label: "com.theboringteam.boringnotch.buds.resolve",
        qos: .userInitiated
    )
    static let write = DispatchQueue(
        label: "com.theboringteam.boringnotch.buds.write",
        qos: .userInitiated
    )
}

/// SDP / RFCOMM discovery helpers.
///
/// These are intentionally `nonisolated` statics: they block for seconds
/// (`openConnection`, `performSDPQuery` and a polling loop), so `BudsManager`
/// only ever invokes them from `BudsQueues.resolve`, never from the main actor.
extension BudsManager {
    nonisolated static func resolveChannel(
        target: IOBluetoothDevice,
        uuidStrings: [String],
        useCache: Bool
    ) -> (channel: BluetoothRFCOMMChannelID?, linkUp: Bool) {
        var linkUp = target.isConnected()
        if !linkUp {
            let started = Date()
            let result = target.openConnection()
            linkUp = result == kIOReturnSuccess && Date().timeIntervalSince(started) < 1
            BudsDiagnosticsLog.shared.log(String(
                format: "openConnection 0x%08x in %.1fs",
                UInt32(bitPattern: result),
                Date().timeIntervalSince(started)))
        }

        let uuids: [(string: String, uuid: IOBluetoothSDPUUID)] = uuidStrings.map { string in
            let bytes = Self.uuidStringToBytes(string)
            return (string, IOBluetoothSDPUUID(bytes: bytes, length: bytes.count))
        }

        if useCache, let match = Self.firstChannel(on: target, uuids: uuids) {
            BudsDiagnosticsLog.shared.log("SPP cached: \(match.string) -> rfcomm \(match.channel)")
            return (match.channel, linkUp)
        }
        _ = target.performSDPQuery(nil)
        for _ in 0..<40 {
            Thread.sleep(forTimeInterval: 0.2)
            if let match = Self.firstChannel(on: target, uuids: uuids) {
                BudsDiagnosticsLog.shared.log("SPP found: \(match.string) -> rfcomm \(match.channel)")
                return (match.channel, linkUp)
            }
        }
        BudsDiagnosticsLog.shared.log("no SPP record for known UUIDs")
        return (nil, linkUp)
    }

    private nonisolated static func firstChannel(
        on target: IOBluetoothDevice,
        uuids: [(string: String, uuid: IOBluetoothSDPUUID)]
    ) -> (string: String, channel: BluetoothRFCOMMChannelID)? {
        for candidate in uuids {
            if let channel = Self.rfcommChannel(on: target, uuid: candidate.uuid) {
                return (candidate.string, channel)
            }
        }
        return nil
    }

    private nonisolated static func rfcommChannel(
        on target: IOBluetoothDevice,
        uuid: IOBluetoothSDPUUID
    ) -> BluetoothRFCOMMChannelID? {
        guard let record = target.getServiceRecord(for: uuid) else { return nil }
        var channelId: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&channelId) == kIOReturnSuccess else { return nil }
        return channelId
    }

    nonisolated static func uuidStringToBytes(_ uuidString: String) -> [UInt8] {
        let hex = uuidString.replacingOccurrences(of: "-", with: "")
        guard hex.count.isMultiple(of: 2) else { return [] }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            guard let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) else { break }
            if let byte = UInt8(hex[index..<next], radix: 16) {
                bytes.append(byte)
            }
            index = next
        }
        return bytes
    }
}
