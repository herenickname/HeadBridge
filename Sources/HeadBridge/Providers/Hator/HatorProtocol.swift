import CoreAudio
import Foundation

/// Physical wireless transport reported by the Phoenix 2 vendor RCSP FF/07 field.
/// Readback and physical Mode-button pushes were both verified on firmware V0.0.116.
enum HatorRadioMode: UInt8, CaseIterable, Identifiable {
    case bluetooth = 0
    case dongle = 1

    var id: UInt8 { rawValue }
    var title: String {
        switch self {
        case .bluetooth: "Bluetooth"
        case .dongle: "2.4 GHz dongle"
        }
    }

    /// Only dongle mode requires a separately enumerated USB receiver.
    /// When the headset uses the dongle, macOS often has no Bluetooth
    /// audio endpoint even though switching back over BLE still works.
    func isAvailable(with devices: [SystemAudioDevice]) -> Bool {
        switch self {
        case .bluetooth:
            return true
        case .dongle:
            return devices.filter { HatorAudioRoute.forDevice($0) == .usbDongle }.count == 1
        }
    }

    var audioRoute: HatorAudioRoute {
        switch self {
        case .bluetooth: .bluetooth
        case .dongle: .usbDongle
        }
    }
}

enum HatorRadioDispatchDecision: Equatable {
    case proceed
    case skipAlreadyActive
    case cancelUnavailable
    case cancelInvalidState
}

/// Pre-dispatch gate for queued FF/07 radio-mode switches.
/// Receiver availability and live radio mode can both change while a request
/// waits behind another BLE transaction; sending SET for the already-active
/// mode can interrupt playback.
enum HatorRadioDispatchPolicy {
    static func availableModes(
        with devices: [SystemAudioDevice],
        hasWiredConnection: Bool
    ) -> Set<HatorRadioMode> {
        guard !hasWiredConnection else { return [] }
        return Set(HatorRadioMode.allCases.filter { $0.isAvailable(with: devices) })
    }

    static func decision(
        target: HatorRadioMode,
        freshMode: HatorRadioMode?,
        availableModes: Set<HatorRadioMode>
    ) -> HatorRadioDispatchDecision {
        guard availableModes.contains(target) else { return .cancelUnavailable }
        guard let freshMode else { return .cancelInvalidState }
        return freshMode == target ? .skipAlreadyActive : .proceed
    }

    static func decision(
        target: HatorRadioMode,
        freshMode: HatorRadioMode?,
        devices: [SystemAudioDevice],
        hasWiredConnection: Bool
    ) -> HatorRadioDispatchDecision {
        decision(
            target: target,
            freshMode: freshMode,
            availableModes: availableModes(with: devices, hasWiredConnection: hasWiredConnection)
        )
    }
}

struct HatorBLECandidate: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int

    var shortIdentifier: String {
        String(id.uuidString.prefix(8))
    }
}

struct HatorBLEBinding: Codable, Equatable {
    enum Source: String, Codable, Equatable {
        case automatic
        case explicit
    }

    let peripheralID: UUID
    let source: Source
}

/// Target-scoped BLE peripheral bindings, replacing the legacy single global UUID cache.
enum HatorDeviceBindingStore {
    private static let storageKey = "HeadBridge.HatorPhoenix2.BLEBindings.v1"
    private static let legacyGlobalKey = "HeadBridge.HatorPhoenix2.BLEUUID"

    static func binding(for targetKey: String, defaults: UserDefaults = .standard) -> HatorBLEBinding? {
        loadAll(defaults: defaults)[targetKey]
    }

    static func save(
        _ binding: HatorBLEBinding,
        for targetKey: String,
        defaults: UserDefaults = .standard
    ) {
        var all = loadAll(defaults: defaults)
        // Replacing a receiver or Bluetooth pairing must not leave the old
        // endpoint authorized for the same peripheral on that route.
        let route = targetKey.prefix { $0 != ":" }
        all = all.filter { key, value in
            value.peripheralID != binding.peripheralID || key.prefix { $0 != ":" } != route
        }
        all[targetKey] = binding
        saveAll(all, defaults: defaults)
        defaults.removeObject(forKey: legacyGlobalKey)
    }

    static func remove(for targetKey: String, defaults: UserDefaults = .standard) {
        var all = loadAll(defaults: defaults)
        guard all.removeValue(forKey: targetKey) != nil else { return }
        saveAll(all, defaults: defaults)
    }

    private static func loadAll(defaults: UserDefaults) -> [String: HatorBLEBinding] {
        guard let data = defaults.data(forKey: storageKey),
            let decoded = try? JSONDecoder().decode([String: HatorBLEBinding].self, from: data)
        else { return [:] }
        return decoded
    }

    private static func saveAll(_ bindings: [String: HatorBLEBinding], defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(bindings) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

struct HatorBLEConnectionTarget: Equatable {
    let targetKey: String
    /// Only a user-confirmed association may populate this field.
    let preferredPeripheralID: UUID?

    var label: String {
        let route = targetKey.hasPrefix("bt:") ? "Bluetooth" : "USB receiver"
        return "\(route) …\(targetKey.split(separator: ":", maxSplits: 1).last?.suffix(5) ?? "")"
    }

    func accepts(_ id: UUID) -> Bool { preferredPeripheralID == id }
}

enum HatorIdentityResolution: Equatable {
    case unavailable
    case wired
    case resolved(HatorBLEConnectionTarget)
    case ambiguousEndpoint(String)
}

enum HatorDiscoveryDecision: Equatable {
    case keepScanning
    case connect(UUID)
    case ambiguous([HatorBLECandidate])
}

/// Resolves which physical Phoenix 2 unit a BLE session is allowed to control.
/// A name, signal strength, or a single advertisement cannot link a Core
/// Bluetooth UUID to a Classic audio address or a receiver serial number.
enum HatorIdentityPolicy {
    static func normalizedMAC(from value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 17 else { return nil }
        let candidate = String(trimmed.prefix(17))
        let separators = [Character(":"), Character("-")]
        guard let separator = separators.first(where: { candidate.contains($0) }) else { return nil }
        let octets = candidate.split(separator: separator, omittingEmptySubsequences: false)
        guard octets.count == 6,
            octets.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) })
        else { return nil }
        if trimmed.count > 17 {
            let next = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 17)]
            guard next == ":" || next == "-" else { return nil }
        }
        return octets.map { $0.lowercased() }.joined(separator: ":")
    }

    static func endpointKey(for device: SystemAudioDevice, pairedDevices: [BluetoothPairedDevice]) -> String? {
        switch HatorAudioRoute.forDevice(device) {
        case .usbDongle:
            return HatorUSBDeviceInventory.serial(fromCoreAudioUID: device.uid).map { "dongle:\($0.lowercased())" }
        case .bluetooth:
            let paired = pairedDevices.filter { BluetoothDeviceNameMatcher.normalized($0.name) == "hatorphoenix2" }
            if let mac = normalizedMAC(from: device.uid) {
                guard paired.contains(where: { normalizedMAC(from: $0.address) == mac }) else { return nil }
                return "bt:\(mac)"
            }
            let connected = paired.filter(\.isAudioConnected)
            guard connected.count == 1, let mac = normalizedMAC(from: connected[0].address) else { return nil }
            return "bt:\(mac)"
        case .none, .wiredUSB:
            return nil
        }
    }

    static func resolveTarget(
        pairedDevices: [BluetoothPairedDevice],
        audioDevices: [SystemAudioDevice],
        activeAudioDevice: SystemAudioDevice?,
        bindingLookup: (String) -> HatorBLEBinding?
    ) -> HatorIdentityResolution {
        if audioDevices.contains(where: { HatorAudioRoute.forDevice($0) == .wiredUSB }) { return .wired }
        let outputs = audioDevices.filter { HatorAudioRoute.forDevice($0).isWireless }
        guard !outputs.isEmpty,
            pairedDevices.contains(where: { BluetoothDeviceNameMatcher.normalized($0.name) == "hatorphoenix2" })
        else { return .unavailable }

        let keys = outputs.map { endpointKey(for: $0, pairedDevices: pairedDevices) }
        let ambiguous = HatorIdentityResolution.ambiguousEndpoint(
            "Select the intended HATOR audio output in macOS before linking a headset."
        )
        func target(for key: String) -> HatorBLEConnectionTarget {
            let binding = bindingLookup(key)
            return HatorBLEConnectionTarget(
                targetKey: key, preferredPeripheralID: binding?.source == .explicit ? binding?.peripheralID : nil
            )
        }

        if let activeAudioDevice, HatorAudioRoute.forDevice(activeAudioDevice).isWireless {
            guard let index = outputs.firstIndex(of: activeAudioDevice), let key = keys[index],
                keys.filter({ $0 == key }).count == 1
            else { return ambiguous }
            return .resolved(target(for: key))
        }

        // With speakers selected we can still control one known headset across
        // two routes. Never borrow a Bluetooth binding for an unknown dongle.
        let uniqueKeys = Set(keys.compactMap { $0 })
        guard uniqueKeys.count == outputs.count, let key = uniqueKeys.sorted().first else { return ambiguous }
        let first = target(for: key)
        if uniqueKeys.count > 1 {
            guard let id = first.preferredPeripheralID,
                uniqueKeys.allSatisfy({ target(for: $0).accepts(id) })
            else { return ambiguous }
        }
        return .resolved(first)
    }

    static func sortedCandidates(_ candidates: [HatorBLECandidate]) -> [HatorBLECandidate] {
        candidates.sorted {
            if $0.rssi != $1.rssi { return $0.rssi > $1.rssi }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    static func discoveryDecision(
        target: HatorBLEConnectionTarget,
        candidates: [HatorBLECandidate],
        settleWindowElapsed: Bool
    ) -> HatorDiscoveryDecision {
        let sorted = sortedCandidates(candidates)
        if let preferred = target.preferredPeripheralID {
            return sorted.contains(where: { $0.id == preferred }) ? .connect(preferred) : .keepScanning
        }
        guard !sorted.isEmpty, settleWindowElapsed else { return .keepScanning }
        return .ambiguous(sorted)
    }
}

/// Audio output selection is independent of the authenticated BLE control link.
enum HatorAudioRoute: Hashable {
    case bluetooth
    case usbDongle
    case wiredUSB
    case none

    var isWireless: Bool { self == .bluetooth || self == .usbDongle }

    var title: String {
        switch self {
        case .bluetooth: "Bluetooth"
        case .usbDongle: "2.4 GHz dongle"
        case .wiredUSB: "Wired USB-C"
        case .none: "Unavailable"
        }
    }

    var shortTitle: String {
        switch self {
        case .bluetooth: "Bluetooth"
        case .usbDongle: "Dongle"
        case .wiredUSB: "USB"
        case .none: "Unavailable"
        }
    }

    /// Cable attachment takes priority: on Phoenix 2, connecting the USB data
    /// cable enters wired mode even if macOS keeps sending audio to the receiver.
    static func preferredDevice(
        _ devices: [SystemAudioDevice], selectedID: AudioDeviceID?, radioMode: HatorRadioMode?
    ) -> SystemAudioDevice? {
        let candidates = devices.filter { forDevice($0) != .none }
        return candidates.first { forDevice($0) == .wiredUSB }
            ?? radioMode.flatMap { mode in candidates.first { forDevice($0) == mode.audioRoute } }
            ?? candidates.first { $0.id == selectedID }
            ?? candidates.first { forDevice($0) == .bluetooth }
            ?? candidates.first
    }

    static func connectionRoute(
        available: Set<Self>, active: Self, radioMode: HatorRadioMode?
    ) -> Self {
        if available.contains(.wiredUSB) { return .wiredUSB }
        guard !available.isEmpty else { return .none }
        if let radioMode { return radioMode.audioRoute }
        if available.contains(active), active != .none { return active }
        return available.contains(.bluetooth) ? .bluetooth : .usbDongle
    }

    static func forDevice(_ device: SystemAudioDevice) -> Self {
        guard BluetoothDeviceNameMatcher.normalized(device.name) == "hatorphoenix2" else {
            return .none
        }
        if device.isBluetooth { return .bluetooth }
        if device.transportType == kAudioDeviceTransportTypeUSB,
            HatorUSBDeviceInventory.serial(fromCoreAudioUID: device.uid) != nil
        {
            // Physical unplug/replug on Phoenix 2 confirmed the wired
            // headset as USB device class EF and the receiver as class 00.
            // An unknown descriptor must never be treated as the dongle.
            switch device.usbDeviceClass {
            case 0x00: return .usbDongle
            case 0xEF: return .wiredUSB
            default: return .none
            }
        }
        return .none
    }

    static func effectiveCapabilities(_ hardware: HeadphoneCapabilities, route: Self) -> HeadphoneCapabilities {
        guard route != .none, route != .wiredUSB else { return [] }
        var result = hardware
        if route == .usbDongle {
            result.remove(.spatialAudio)
        }
        return result
    }
}

/// Known availability of HeadBridge's verified vendor controls, not every
/// function the headset might implement internally. Unknown live values never
/// make a control writable.
enum HatorControlFeature: CaseIterable {
    case noise, equalizer, spatial, rgb, microphone

    func supports(_ route: HatorAudioRoute) -> Bool {
        switch self {
        case .spatial: route == .bluetooth
        default: route.isWireless
        }
    }

    var availabilityHint: String {
        self == .spatial ? "Available in Bluetooth mode." : "Available in Bluetooth and Dongle modes."
    }
}

/// Pure policy for following HATOR output or preserving another Mac output.
/// All decisions use the currently enumerated Core Audio devices, never IDs
/// cached across a wireless re-enumeration.
enum HatorAudioHandoffPolicy {
    static func preferredOutput(
        startedWithHator: Bool,
        target: HatorRadioMode,
        originalOutputUID: String?,
        devices: [SystemAudioDevice],
        currentID: AudioDeviceID?
    ) -> SystemAudioDevice? {
        let current = devices.first { $0.id == currentID }
        if startedWithHator {
            let matches = devices.filter { HatorAudioRoute.forDevice($0) == target.audioRoute }
            guard matches.count == 1, let targetDevice = matches.first, targetDevice.id != currentID else { return nil }
            return targetDevice
        }
        guard let current,
            HatorAudioRoute.forDevice(current) != .none,
            let original = devices.first(where: { $0.uid == originalOutputUID }),
            original.id != current.id
        else { return nil }
        return original
    }
}

struct HatorRCSPFrame: Equatable {
    let isCommand: Bool
    let requiresAcknowledgement: Bool
    let opcode: UInt8
    let sequence: UInt8
    let status: UInt8?
    let parameters: [UInt8]
}

/// Framing and field parsing only. Transport and authentication are separate.
enum HatorRCSP {
    static let maxFrameSize = 512

    static func command(opcode: UInt8, sequence: UInt8, parameters: [UInt8]) -> [UInt8] {
        precondition(parameters.count < maxFrameSize - 9)
        let length = parameters.count + 1
        return [
            0xFE, 0xDC, 0xBA, 0xC0, opcode,
            UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF), sequence,
        ]
            + parameters + [0xEF]
    }

    static func targetInfo(sequence: UInt8) -> [UInt8] {
        command(opcode: 0x03, sequence: sequence, parameters: [0xFF, 0xFF, 0xFF, 0xFF, 0x01])
    }

    static func systemInfo(sequence: UInt8) -> [UInt8] {
        command(opcode: 0x07, sequence: sequence, parameters: [0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
    }

    static func vendorGet(_ code: UInt8, sequence: UInt8) -> [UInt8] {
        command(opcode: 0xFF, sequence: sequence, parameters: [code, 0xFF])
    }

    static func vendorSet(_ code: UInt8, value: UInt8, sequence: UInt8) -> [UInt8] {
        command(opcode: 0xFF, sequence: sequence, parameters: [code, value])
    }

    static func acknowledgeVendor(sequence: UInt8) -> [UInt8] {
        acknowledge(opcode: 0xFF, sequence: sequence)
    }

    static func acknowledge(opcode: UInt8, sequence: UInt8) -> [UInt8] {
        [0xFE, 0xDC, 0xBA, 0x00, opcode, 0x00, 0x02, 0x00, sequence, 0xEF]
    }

    static func decode(_ bytes: [UInt8]) -> HatorRCSPFrame? {
        guard bytes.count >= 9, bytes.count <= maxFrameSize,
            bytes.starts(with: [0xFE, 0xDC, 0xBA]), bytes.last == 0xEF,
            (Int(bytes[5]) << 8) + Int(bytes[6]) + 8 == bytes.count
        else {
            return nil
        }
        let isCommand = bytes[3] & 0x80 != 0
        if isCommand {
            return HatorRCSPFrame(
                isCommand: true, requiresAcknowledgement: bytes[3] & 0x40 != 0, opcode: bytes[4],
                sequence: bytes[7], status: nil,
                parameters: Array(bytes[8..<(bytes.count - 1)]))
        }
        guard bytes.count >= 10 else { return nil }
        return HatorRCSPFrame(
            isCommand: false, requiresAcknowledgement: false, opcode: bytes[4],
            sequence: bytes[8], status: bytes[7],
            parameters: Array(bytes[9..<(bytes.count - 1)]))
    }

    /// JieLi SYS_INFO_GET function FF: length includes the attribute byte.
    static func systemFields(_ payload: [UInt8]) -> [UInt8: [UInt8]]? {
        guard payload.first == 0xFF else { return nil }
        var result: [UInt8: [UInt8]] = [:]
        var index = 1
        while index < payload.count {
            let length = Int(payload[index])
            guard length >= 1, index + length < payload.count else { return nil }
            result[payload[index + 1]] = Array(payload[(index + 2)..<(index + length + 1)])
            index += length + 1
        }
        return result
    }
}

/// Bounded incremental framing: no allocations from unchecked peer lengths.
struct HatorRCSPParser {
    private var buffer: [UInt8] = []

    mutating func reset() { buffer.removeAll() }

    mutating func append(_ input: [UInt8]) -> [HatorRCSPFrame] {
        guard input.count <= 1024 else {
            reset()
            return []
        }
        buffer.append(contentsOf: input)
        if buffer.count > 2048 {
            reset()
            return []
        }
        var frames: [HatorRCSPFrame] = []
        while buffer.count >= 9 {
            guard buffer.starts(with: [0xFE, 0xDC, 0xBA]) else {
                buffer.removeFirst()
                continue
            }
            let size = (Int(buffer[5]) << 8) + Int(buffer[6]) + 8
            guard size >= 9, size <= HatorRCSP.maxFrameSize else {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= size else { break }
            if let frame = HatorRCSP.decode(Array(buffer.prefix(size))) {
                frames.append(frame)
                buffer.removeFirst(size)
            } else {
                buffer.removeFirst()
            }
        }
        return frames
    }
}

/// Preset IDs are sourced from JieLi SYS_INFO_GET; titles correspond to the
/// nine positions shown in HATOR SyncHUB's EQ Settings grid.
struct HatorEqualizerPreset: Equatable, Identifiable {
    let id: UInt8
    let gains: [Int]

    var title: String {
        switch id {
        case 0: return "Normal"
        case 1: return "Shooters"
        case 2: return "Rock"
        case 3: return "Movie"
        case 4: return "Action"
        case 5: return "Hip-Hop/Rap"
        case 6: return "EDM"
        case 7: return "Sport"
        case 8: return "Custom"
        default: return "Preset \(id)"
        }
    }
}

struct HatorEqualizerState: Equatable {
    let mode: UInt8
    let gains: [Int]
}

/// Audio DSP commands use standard SYS_INFO_SET opcode 08. The 10 data
/// bytes after the preset selector are present even for a preset change.
enum HatorDSP {
    static let frequencies = [31, 71, 145, 400, 800, 1400, 2100, 2900, 4800, 10000]
    static let editableRange = -12...12

    static func eqState(_ bytes: [UInt8]?) -> HatorEqualizerState? {
        guard let bytes, bytes.count == 11, bytes[0] <= 8 else { return nil }
        return HatorEqualizerState(mode: bytes[0], gains: bytes.dropFirst().map { Int(Int8(bitPattern: $0)) })
    }

    static func eqPresets(_ bytes: [UInt8]?) -> [HatorEqualizerPreset] {
        guard let bytes, bytes.count == 120 else { return [] }
        let headerSize = 21
        let presetSize = 11
        let raw = (0..<9).map { i -> HatorEqualizerPreset in
            let offset = headerSize + i * presetSize
            return HatorEqualizerPreset(
                id: bytes[offset],
                gains: bytes[(offset + 1)..<(offset + presetSize)].map { Int(Int8(bitPattern: $0)) }
            )
        }
        guard raw.map(\.id) == Array(UInt8(0)...UInt8(8)) else { return [] }
        return raw
    }

    static func availableANC(_ bytes: [UInt8]?) -> [HeadphoneNoiseMode] {
        guard let bytes, let count = bytes.first.map(Int.init), count > 0,
            count <= 8, bytes.count == 1 + count * 9
        else { return [] }
        let modes = (0..<count).compactMap { index -> HeadphoneNoiseMode? in
            switch bytes[1 + index * 9] {
            case 0: return .off
            case 1: return .noiseCancellation
            case 2: return .ambient
            default: return nil
            }
        }
        guard modes.count == count, Set(modes.map(\.rawValue)).count == count else { return [] }
        return modes
    }

    static func noiseControl(_ mode: HeadphoneNoiseMode, sequence: UInt8) -> [UInt8]? {
        guard [.off, .noiseCancellation, .ambient].contains(mode) else { return nil }
        let parameters: [UInt8] = [
            0xFF, 0x0A, 0x0D, UInt8(mode.rawValue),
            0x40, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00,
        ]
        return HatorRCSP.command(opcode: 0x08, sequence: sequence, parameters: parameters)
    }

    static func equalizerPreset(_ preset: UInt8, sequence: UInt8) -> [UInt8]? {
        guard preset <= 8 else { return nil }
        return HatorRCSP.command(
            opcode: 0x08, sequence: sequence,
            parameters: [0xFF, 0x02, 0x04, preset] + Array(repeating: 0, count: 10))
    }

    static func customEqualizer(_ gains: [Int], sequence: UInt8) -> [UInt8]? {
        guard gains.count == 10, gains.allSatisfy(editableRange.contains) else { return nil }
        return HatorRCSP.command(
            opcode: 0x08, sequence: sequence,
            parameters: [0xFF, 0x0C, 0x04, 0x08] + gains.map { UInt8(bitPattern: Int8($0)) })
    }
}
