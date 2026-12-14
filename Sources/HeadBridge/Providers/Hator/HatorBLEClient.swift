import CoreBluetooth
import Foundation
import JavaScriptCore
import OSLog

struct HatorDeviceSnapshot {
    var fields: [UInt8: [UInt8]] = [:]
    var vendor: [UInt8: UInt8] = [:]

    var rawVolume: Int? { fields[0x01]?.first.map(Int.init) }
    var equalizer: HatorEqualizerState? { HatorDSP.eqState(fields[0x04]) }
    var equalizerPresets: [HatorEqualizerPreset] { HatorDSP.eqPresets(fields[0x0C]) }
    var supportedNoiseModes: [HeadphoneNoiseMode] { HatorDSP.availableANC(fields[0x0E]) }

    var batteryPercent: Int? {
        guard let value = fields[0x00]?.first, value <= 100 else { return nil }
        return Int(value)
    }

    var noiseMode: HeadphoneNoiseMode? {
        guard let value = fields[0x0D]?.first else { return nil }
        switch value {
        case 0: return .off
        case 1: return .noiseCancellation
        case 2: return .ambient
        default: return nil
        }
    }

    func vendorBool(_ code: UInt8) -> Bool? {
        guard let value = vendor[code] else { return nil }
        if code == 0x02 { return value == 0x02 ? true : value == 0 ? false : nil }
        return value == 1 ? true : value == 0 ? false : nil
    }
}

enum HatorSystemWrite: Equatable {
    case noise(HeadphoneNoiseMode)
    case preset(UInt8)
    case customEQ([Int])

    var key: UInt8 {
        switch self {
        case .noise: return 0x0D
        case .preset, .customEQ: return 0x04
        }
    }

    func packet(sequence: UInt8) -> [UInt8]? {
        switch self {
        case .noise(let mode): return HatorDSP.noiseControl(mode, sequence: sequence)
        case .preset(let mode): return HatorDSP.equalizerPreset(mode, sequence: sequence)
        case .customEQ(let gains): return HatorDSP.customEqualizer(gains, sequence: sequence)
        }
    }

    func matches(_ fields: [UInt8: [UInt8]]) -> Bool {
        switch self {
        case .noise(let mode): return fields[0x0D]?.first == UInt8(mode.rawValue)
        case .preset(let mode): return HatorDSP.eqState(fields[0x04])?.mode == mode
        case .customEQ(let gains):
            return HatorDSP.eqState(fields[0x04]) == HatorEqualizerState(mode: 8, gains: gains)
        }
    }
}

/// Single-owner BLE transport for Phoenix 2. All delegate events are delivered on the main queue.
final class HatorBLEClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static func shouldVerifyOnAck(code: UInt8) -> Bool {
        // RF transport and Spatial both need time to settle after an ACK.
        code != 0x02 && code != 0x07
    }
    static func verificationDelay(for code: UInt8) -> TimeInterval {
        switch code {
        case 0x02: 9.5
        case 0x07: 1.8
        default: 0.5
        }
    }
    var onConnection: ((HeadphoneConnectionState) -> Void)?
    var onSnapshot: ((HatorDeviceSnapshot) -> Void)?
    var onVerifiedWrite: ((UInt8, UInt8, Bool, UInt8?) -> Void)?
    var onVerifiedSystemWrite: ((HatorSystemWrite, Bool) -> Void)?
    var onRadioWriteCancelled: ((HatorRadioMode) -> Void)?
    var onDiscoveredCandidates: (([HatorBLECandidate]) -> Void)?
    var onAmbiguousDiscovery: (([HatorBLECandidate]) -> Void)?
    var onStaleCacheEvicted: ((String, UUID) -> Void)?
    var connectedIdentifier: UUID? { hasReadySession ? peripheral?.identifier : nil }
    var spatialWritesAllowed = false
    var availableRadioModes: Set<HatorRadioMode> = []
    var writesAllowed = false {
        didSet {
            if !writesAllowed {
                desiredWrites.removeAll()
                writeOrder.removeAll()
                queuedSystemWrites.removeAll()
                if phase == .precheckWrite {
                    activeWrite = nil
                    phase = .ready
                    requestSequence = nextSequence()
                }
            } else {
                processWritesIfReady()
            }
        }
    }

    func cancelQueuedVendor(_ code: UInt8) {
        desiredWrites.removeValue(forKey: code)
        writeOrder.removeAll(where: { $0 == code })
    }

    @discardableResult
    func cancelQueuedOrPrecheckVendor(_ code: UInt8) -> Bool {
        let hadQueued = desiredWrites.removeValue(forKey: code) != nil
        writeOrder.removeAll(where: { $0 == code })
        if phase == .precheckWrite, activeWrite?.code == code {
            activeWrite = nil
            phase = .ready
            requestSequence = nextSequence()
            processWritesIfReady()
            return true
        }
        return hadQueued
    }

    private enum Phase: Equatable {
        case idle, scanning, awaitingSelection, connecting, discovering
        case authDevice, authChallenge, authConfirmation
        case targetInfo, systemInfo, vendorRead, ready, precheckWrite, writing, verifyWrite, verifySystemWrite, retrying
    }

    private let logger = Logger(subsystem: "io.github.herenickname.HeadBridge", category: "HatorBLE")
    private let serviceUUID = CBUUID(string: "AE00")
    private let txUUID = CBUUID(string: "AE01")
    private let rxUUID = CBUUID(string: "AE02")
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var js: JSContext?
    private var phase: Phase = .idle
    private var parser = HatorRCSPParser()
    private var nonce: [UInt8] = []
    private var sequence = UInt8.random(in: 0x30...0xD0)
    private var requestSequence: UInt8 = 0
    private var vendorIndex = 0
    private let vendorCodes: [UInt8] = [0x02, 0x05, 0x07, 0x08]
    private var snapshot = HatorDeviceSnapshot()
    private var desiredWrites: [UInt8: UInt8] = [:]
    private var writeOrder: [UInt8] = []
    private var activeWrite: (code: UInt8, value: UInt8)?
    private var queuedSystemWrites: [HatorSystemWrite] = []
    private var activeSystemWrite: HatorSystemWrite?
    private var generation = 0
    private var retryCount = 0
    private var isStarted = false
    private var isShutdown = false
    private var connectionTarget: HatorBLEConnectionTarget?
    private var discoveredByID: [UUID: HatorBLECandidate] = [:]
    private var discoveredPeripheralsByID: [UUID: CBPeripheral] = [:]
    private var settleTimerArmed = false
    private var ambiguousWindowArmed = false
    private var attemptedCached = false
    private var attemptedCachedUUID: UUID?
    private var scanOnNextAttempt = false
    private var needsRefresh = false
    private var refreshScheduled = false
    private var hasReadySession = false

    func start(target: HatorBLEConnectionTarget) {
        logger.notice(
            "BLE start requested started=\(self.isStarted) shutdown=\(self.isShutdown) state=\(self.central?.state.rawValue ?? -1)"
        )
        guard !isShutdown else { return }
        if isStarted, connectionTarget == target { return }
        if isStarted { stop() }
        connectionTarget = target
        isStarted = true
        guard loadAuth() else {
            isStarted = false
            connectionTarget = nil
            onConnection?(.failed("JieLi authentication module missing"))
            return
        }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
            if let central { reportPendingBluetoothPermission(for: central) }
        } else if central?.state == .poweredOn {
            beginConnect()
        } else if let central, central.state == .unknown {
            reportPendingBluetoothPermission(for: central)
        } else if central?.state == .unauthorized || central?.state == .unsupported {
            onConnection?(.failed("Bluetooth access is unavailable in System Settings"))
        }
    }

    func rescan(target: HatorBLEConnectionTarget) {
        guard !isShutdown else { return }
        stop()
        scanOnNextAttempt = true
        start(target: target)
    }

    func stop() {
        isStarted = false
        connectionTarget = nil
        generation &+= 1
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral?.delegate = nil
        peripheral = nil
        tx = nil
        parser.reset()
        nonce.removeAll()
        snapshot = HatorDeviceSnapshot()
        desiredWrites.removeAll()
        writeOrder.removeAll()
        activeWrite = nil
        activeSystemWrite = nil
        queuedSystemWrites.removeAll()
        discoveredByID.removeAll()
        discoveredPeripheralsByID.removeAll()
        settleTimerArmed = false
        ambiguousWindowArmed = false
        attemptedCached = false
        attemptedCachedUUID = nil
        scanOnNextAttempt = false
        writesAllowed = false
        phase = .idle
        hasReadySession = false
        needsRefresh = false
        refreshScheduled = false
        onSnapshot?(snapshot)
        onConnection?(.idle)
    }

    func shutdown() {
        stop()
        isShutdown = true
        central?.delegate = nil
        central = nil
        js = nil
    }

    func refresh() {
        guard phase == .ready else { needsRefresh = true; return }
        requestSystemInfo()
    }

    /// Only independently verified reversible vendor controls.
    func setSystem(_ command: HatorSystemWrite) {
        guard isStarted, hasReadySession, writesAllowed, command.packet(sequence: 0) != nil else { return }
        // Coalesce repeated slider changes and rapid ANC mode clicks.
        queuedSystemWrites.removeAll(where: { $0.key == command.key })
        guard queuedSystemWrites.count < 3 else { return }
        queuedSystemWrites.append(command)
        processWritesIfReady()
    }

    func setVendor(_ code: UInt8, value: UInt8) {
        // A transient UI refresh must not enqueue the same in-flight command again.
        if let activeWrite, activeWrite.code == code, activeWrite.value == value { return }
        guard isStarted, hasReadySession, writesAllowed, [0x02, 0x05, 0x07, 0x08].contains(code),
            code != 0x02 || spatialWritesAllowed
        else { return }
        guard
            (code == 0x02 && [0, 2].contains(value))
                || (code != 0x02 && [0, 1].contains(value))
        else { return }
        if desiredWrites[code] == nil {
            guard writeOrder.count < 3 else { return }
            writeOrder.append(code)
        }
        desiredWrites[code] = value
        processWritesIfReady()
    }

    private func reportPendingBluetoothPermission(for manager: CBCentralManager) {
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self, weak manager] in
            guard let self, let manager, self.isStarted, !self.isShutdown,
                self.central === manager, manager.state == .unknown,
                self.generation == token
            else { return }
            self.logger.warning("CoreBluetooth still reports unknown; verify Bluetooth permission for this build")
            self.onConnection?(.failed("Check HeadBridge Bluetooth access in System Settings"))
            // Keep the manager alive: macOS may deliver poweredOn after consent.
        }
    }

    private func loadAuth() -> Bool {
        if js != nil { return true }
        #if SWIFT_PACKAGE
            let resource = Bundle.module.url(forResource: "jl-auth-bundle", withExtension: "js")
        #else
            let resource = Bundle.main.url(forResource: "jl-auth-bundle", withExtension: "js")
        #endif
        guard let resource,
            let script = try? String(contentsOf: resource, encoding: .utf8),
            let context = JSContext()
        else { return false }
        context.evaluateScript(script)
        guard context.exception == nil,
            context.evaluateScript("typeof JieLiAuth.getEncryptedAuthData")?.toString() == "function"
        else { return false }
        js = context
        return true
    }

    private func encrypt(_ challenge: [UInt8]) -> [UInt8]? {
        guard challenge.count == 17, challenge.first == 0, let js else { return nil }
        let input = challenge.map(String.init).joined(separator: ",")
        let expression = "Array.from(JieLiAuth.getEncryptedAuthData(new Uint8Array([\(input)])))"
        guard let response = js.evaluateScript(expression), js.exception == nil,
            let values = response.toArray() as? [NSNumber], values.count == 17
        else { return nil }
        return values.map(\.uint8Value)
    }

    private func nextSequence() -> UInt8 {
        sequence &+= 1
        return sequence
    }

    private func beginConnect() {
        logger.notice("BLE beginConnect state=\(self.central?.state.rawValue ?? -1)")
        guard isStarted, !isShutdown, central?.state == .poweredOn, let target = connectionTarget else { return }
        generation &+= 1
        let token = generation
        parser.reset()
        nonce = []
        hasReadySession = false
        writesAllowed = false
        needsRefresh = false
        refreshScheduled = false
        tx = nil
        snapshot = HatorDeviceSnapshot()
        activeWrite = nil
        activeSystemWrite = nil
        queuedSystemWrites.removeAll()
        discoveredByID.removeAll()
        discoveredPeripheralsByID.removeAll()
        settleTimerArmed = false
        ambiguousWindowArmed = false
        peripheral = nil
        attemptedCached = false
        attemptedCachedUUID = nil

        if !scanOnNextAttempt,
            let uuid = HatorIdentityPolicy.shouldAllowCachedDirectConnect(target: target)
        {
            if let cached = central?.retrievePeripherals(withIdentifiers: [uuid]).first {
                peripheral = cached
                attemptedCached = true
                attemptedCachedUUID = uuid
                phase = .connecting
                onConnection?(.connecting)
                central?.connect(cached, options: nil)
            } else {
                if !target.preferredIsExplicit {
                    evictStaleCache(uuid, targetKey: target.targetKey)
                }
                startDiscoveryScan(token: token)
            }
        } else {
            scanOnNextAttempt = false
            startDiscoveryScan(token: token)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 18) { [weak self] in
            // A ready session can be busy with a read or write at this deadline.
            guard let self, self.generation == token,
                !self.hasReadySession, self.phase != .retrying, self.phase != .idle,
                self.phase != .awaitingSelection
            else { return }
            if self.phase == .scanning, !self.discoveredByID.isEmpty,
                self.connectionTarget?.requireExplicitSelection == true,
                self.connectionTarget?.preferredIsExplicit == false
            {
                self.enterAwaitingSelection()
                return
            }
            self.retry()
        }
    }

    private func startDiscoveryScan(token: Int) {
        phase = .scanning
        onConnection?(.scanning)
        central?.scanForPeripherals(withServices: nil, options: nil)
        if connectionTarget?.requireExplicitSelection == true,
            connectionTarget?.preferredIsExplicit == false
        {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                guard let self, self.generation == token, self.phase == .scanning,
                    !self.discoveredByID.isEmpty
                else { return }
                self.enterAwaitingSelection()
            }
        }
    }

    private func enterAwaitingSelection() {
        central?.stopScan()
        phase = .awaitingSelection
        let sorted = HatorIdentityPolicy.sortedCandidates(Array(discoveredByID.values))
        onDiscoveredCandidates?(sorted)
        onAmbiguousDiscovery?(sorted)
    }

    private func evictStaleCache(_ uuid: UUID, targetKey: String) {
        if let target = connectionTarget, target.targetKey == targetKey, !target.preferredIsExplicit {
            connectionTarget = HatorBLEConnectionTarget(
                targetKey: target.targetKey,
                preferredPeripheralID: nil,
                preferredIsExplicit: false,
                requireExplicitSelection: target.requireExplicitSelection
            )
        }
        onStaleCacheEvicted?(targetKey, uuid)
    }

    private func retry() {
        logger.notice("BLE retry phase=\(String(describing: self.phase), privacy: .public) count=\(self.retryCount)")
        guard isStarted, !isShutdown, phase != .retrying else { return }
        if attemptedCached {
            if let uuid = attemptedCachedUUID, let target = connectionTarget, !target.preferredIsExplicit {
                evictStaleCache(uuid, targetKey: target.targetKey)
            }
            scanOnNextAttempt = true
        }
        attemptedCached = false
        attemptedCachedUUID = nil
        retryCount = min(retryCount + 1, 6)
        generation &+= 1
        let token = generation
        phase = .retrying
        onConnection?(.connecting)
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral?.delegate = nil
        peripheral = nil
        tx = nil
        parser.reset()
        snapshot = HatorDeviceSnapshot()
        activeWrite = nil
        activeSystemWrite = nil
        queuedSystemWrites.removeAll()
        desiredWrites.removeAll()
        writeOrder.removeAll()
        hasReadySession = false
        writesAllowed = false
        needsRefresh = false
        refreshScheduled = false
        onSnapshot?(snapshot)
        let delay = min(30.0, pow(2.0, Double(retryCount - 1)))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == token, self.isStarted else { return }
            if self.central?.state == .poweredOn { self.beginConnect() } else { self.waitForBluetooth(token: token) }
        }
    }

    private func waitForBluetooth(token: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.generation == token, self.isStarted else { return }
            if self.central?.state == .poweredOn { self.beginConnect() } else { self.waitForBluetooth(token: token) }
        }
    }

    private func send(_ bytes: [UInt8]) {
        guard isStarted, let peripheral, let tx else { return }
        peripheral.writeValue(Data(bytes), for: tx, type: .withoutResponse)
    }

    private func requestTargetInfo() {
        phase = .targetInfo
        requestSequence = nextSequence()
        send(HatorRCSP.targetInfo(sequence: requestSequence))
    }

    private func requestSystemInfo() {
        phase = .systemInfo
        requestSequence = nextSequence()
        send(HatorRCSP.systemInfo(sequence: requestSequence))
        let token = generation
        let expected = requestSequence
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, self.generation == token, self.phase == .systemInfo,
                self.requestSequence == expected
            else { return }
            self.retry()
        }
    }

    private func requestNextVendor() {
        guard vendorIndex < vendorCodes.count else {
            phase = .ready
            let firstReady = !hasReadySession
            hasReadySession = true
            retryCount = 0
            if snapshot.vendorBool(0x02) == nil {
                cancelQueuedVendor(0x02)
            }
            onSnapshot?(snapshot)
            if firstReady { onConnection?(.ready) }
            scheduleRefresh()
            processWritesIfReady()
            return
        }
        phase = .vendorRead
        let code = vendorCodes[vendorIndex]
        requestSequence = nextSequence()
        send(HatorRCSP.vendorGet(code, sequence: requestSequence))
        let token = generation
        let index = vendorIndex
        let expected = requestSequence
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.generation == token,
                self.phase == .vendorRead, self.vendorIndex == index, self.requestSequence == expected
            else { return }
            self.vendorIndex += 1
            self.requestNextVendor()
        }
    }

    private func scheduleRefresh() {
        // A status GET, manual refresh, or a write may all finish in the same
        // interval. Keep only one periodic poll in flight per BLE session.
        guard !refreshScheduled else { return }
        refreshScheduled = true
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.generation == token, self.isStarted else { return }
            self.refreshScheduled = false
            if self.phase == .ready {
                self.requestSystemInfo()
            } else {
                self.needsRefresh = true
            }
        }
    }

    private func processWritesIfReady() {
        guard phase == .ready, activeWrite == nil else { return }
        if needsRefresh {
            needsRefresh = false
            requestSystemInfo()
            return
        }
        guard writesAllowed else { return }
        if !queuedSystemWrites.isEmpty {
            let command = queuedSystemWrites.removeFirst()
            guard let packet = command.packet(sequence: nextSequence()) else { return }
            activeSystemWrite = command
            phase = .writing
            requestSequence = sequence
            send(packet)
            let token = generation
            let expected = requestSequence
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
                guard let self, self.generation == token, self.phase == .writing,
                    self.requestSequence == expected, self.activeSystemWrite != nil
                else { return }
                self.verifyActiveSystemWrite()
            }
            return
        }
        guard !writeOrder.isEmpty else { return }
        let code = writeOrder.removeFirst()
        guard let value = desiredWrites.removeValue(forKey: code) else { return }
        if code == 0x02 && (!spatialWritesAllowed || snapshot.vendorBool(0x02) == nil) {
            processWritesIfReady()
            return
        }
        if code == 0x07 {
            guard let target = HatorRadioMode(rawValue: value) else {
                processWritesIfReady()
                return
            }
            guard availableRadioModes.contains(target) else {
                onRadioWriteCancelled?(target)
                processWritesIfReady()
                return
            }
            activeWrite = (code, value)
            phase = .precheckWrite
            requestSequence = nextSequence()
            send(HatorRCSP.vendorGet(0x07, sequence: requestSequence))
            let token = generation
            let expected = requestSequence
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self, self.generation == token,
                    self.phase == .precheckWrite, self.requestSequence == expected
                else { return }
                self.completeWrite(confirmed: false, readback: nil)
            }
            return
        }
        activeWrite = (code, value)
        dispatchActiveVendorSet()
    }

    private func dispatchActiveVendorSet() {
        guard let activeWrite else { return }
        phase = .writing
        requestSequence = nextSequence()
        send(HatorRCSP.vendorSet(activeWrite.code, value: activeWrite.value, sequence: requestSequence))
        let token = generation
        let expected = requestSequence
        // Spatial ON may take several seconds to calibrate on this firmware.
        // Do not mistake an immediate pre-calibration GET for the final state.
        let verificationDelay = Self.verificationDelay(for: activeWrite.code)
        DispatchQueue.main.asyncAfter(deadline: .now() + verificationDelay) { [weak self] in
            guard let self, self.generation == token,
                self.phase == .writing, self.requestSequence == expected
            else { return }
            self.verifyActiveWrite()
        }
    }

    private func verifyActiveWrite() {
        guard let activeWrite else { return }
        phase = .verifyWrite
        requestSequence = nextSequence()
        send(HatorRCSP.vendorGet(activeWrite.code, sequence: requestSequence))
        let token = generation
        let expected = requestSequence
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.generation == token,
                self.phase == .verifyWrite, self.requestSequence == expected
            else { return }
            self.completeWrite(confirmed: false, readback: nil)
        }
    }

    private func verifyActiveSystemWrite() {
        guard activeSystemWrite != nil else { return }
        phase = .verifySystemWrite
        requestSequence = nextSequence()
        send(HatorRCSP.systemInfo(sequence: requestSequence))
        let token = generation
        let expected = requestSequence
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.generation == token, self.phase == .verifySystemWrite,
                self.requestSequence == expected
            else { return }
            self.completeSystemWrite(confirmed: false)
        }
    }

    private func completeSystemWrite(confirmed: Bool) {
        guard let command = activeSystemWrite else { return }
        activeSystemWrite = nil
        phase = .ready
        onVerifiedSystemWrite?(command, confirmed)
        processWritesIfReady()
    }

    private func completeWrite(confirmed: Bool, readback: UInt8?) {
        guard let activeWrite else { return }
        if let readback { snapshot.vendor[activeWrite.code] = readback }
        onSnapshot?(snapshot)
        onVerifiedWrite?(activeWrite.code, activeWrite.value, confirmed, readback)
        self.activeWrite = nil
        phase = .ready
        processWritesIfReady()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        logger.notice(
            "BLE central state=\(central.state.rawValue) started=\(self.isStarted) phase=\(String(describing: self.phase), privacy: .public)"
        )
        guard isStarted else { return }
        if central.state == .unauthorized {
            onConnection?(.failed("Allow HeadBridge Bluetooth access in System Settings"))
            return
        }
        if central.state == .unsupported {
            onConnection?(.failed("Bluetooth LE is not supported on this Mac"))
            return
        }
        if central.state == .poweredOff, phase == .idle {
            onConnection?(.failed("Turn on Bluetooth to connect the headset"))
            return
        }
        if central.state == .poweredOn, phase == .idle || phase == .retrying {
            beginConnect()
        } else if central.state != .poweredOn, phase != .idle, phase != .retrying {
            retry()
        }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover device: CBPeripheral,
        advertisementData: [String: Any], rssi: NSNumber
    ) {
        guard isStarted, phase == .scanning, let target = connectionTarget else { return }
        let name = device.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        guard BluetoothDeviceNameMatcher.normalized(name) == "hatorphoenix2" else { return }

        discoveredByID[device.identifier] = HatorBLECandidate(
            id: device.identifier, name: name, rssi: rssi.intValue
        )
        discoveredPeripheralsByID[device.identifier] = device
        let sorted = HatorIdentityPolicy.sortedCandidates(Array(discoveredByID.values))
        onDiscoveredCandidates?(sorted)

        switch HatorIdentityPolicy.discoveryDecision(
            target: target, candidates: sorted, settleWindowElapsed: false
        ) {
        case .connect(let id):
            guard let selected = discoveredPeripheralsByID[id] else { return }
            connectDiscovered(selected, central: central)
        case .ambiguous(let candidates):
            onAmbiguousDiscovery?(candidates)
            guard !ambiguousWindowArmed else { return }
            ambiguousWindowArmed = true
            let token = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.generation == token, self.phase == .scanning else { return }
                self.enterAwaitingSelection()
            }
        case .keepScanning:
            guard !settleTimerArmed else { return }
            settleTimerArmed = true
            let token = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self, self.generation == token, self.phase == .scanning,
                    let activeTarget = self.connectionTarget, let central = self.central
                else { return }
                let latest = HatorIdentityPolicy.sortedCandidates(Array(self.discoveredByID.values))
                switch HatorIdentityPolicy.discoveryDecision(
                    target: activeTarget, candidates: latest, settleWindowElapsed: true
                ) {
                case .connect(let id):
                    guard let selected = self.discoveredPeripheralsByID[id] else { return }
                    self.connectDiscovered(selected, central: central)
                case .ambiguous:
                    self.enterAwaitingSelection()
                case .keepScanning:
                    break
                }
            }
        }
    }

    private func connectDiscovered(_ device: CBPeripheral, central: CBCentralManager) {
        central.stopScan()
        peripheral = device
        phase = .connecting
        onConnection?(.connecting)
        central.connect(device, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect device: CBPeripheral) {
        guard isStarted, peripheral === device, phase == .connecting else { return }
        phase = .discovering
        device.delegate = self
        device.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) {
        guard peripheral === device else { return }
        retry()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) {
        guard peripheral === device else { return }
        retry()
    }

    func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === device, phase == .discovering else { return }
        guard error == nil,
            let service = device.services?.first(where: { $0.uuid == serviceUUID })
        else {
            retry()
            return
        }
        device.discoverCharacteristics([txUUID, rxUUID], for: service)
    }

    func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === device, phase == .discovering else { return }
        guard error == nil,
            let write = service.characteristics?.first(where: { $0.uuid == txUUID }),
            let read = service.characteristics?.first(where: { $0.uuid == rxUUID })
        else {
            retry()
            return
        }
        tx = write
        device.setNotifyValue(true, for: read)
    }

    func peripheral(
        _ device: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard peripheral === device, phase == .discovering else { return }
        guard error == nil, characteristic.uuid == rxUUID, characteristic.isNotifying else {
            retry()
            return
        }
        nonce = (0..<16).map { _ in UInt8.random(in: 0...255) }
        phase = .authDevice
        send([0] + nonce)
    }

    func peripheral(
        _ device: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard peripheral === device, characteristic.uuid == rxUUID,
            error == nil, let data = characteristic.value
        else { return }
        let bytes = [UInt8](data)
        switch phase {
        case .authDevice:
            guard bytes.count == 17, bytes.first == 1,
                encrypt([0] + nonce) == bytes
            else { retry(); return }
            phase = .authChallenge
            send([2, 0x70, 0x61, 0x73, 0x73])
        case .authChallenge:
            if bytes.first == 0xFE { return }
            guard bytes.count == 17, bytes.first == 0,
                let proof = encrypt(bytes)
            else { retry(); return }
            phase = .authConfirmation
            send(proof)
        case .authConfirmation:
            if bytes.first == 0xFE { return }
            guard bytes == [2, 0x70, 0x61, 0x73, 0x73] else { retry(); return }
            requestTargetInfo()
        default:
            for frame in parser.append(bytes) { handle(frame) }
        }
    }

    private func handle(_ frame: HatorRCSPFrame) {
        if frame.isCommand, frame.opcode == 0x09 {
            if frame.requiresAcknowledgement {
                send(HatorRCSP.acknowledge(opcode: 0x09, sequence: frame.sequence))
            }
            // Device-originated updates must not displace an in-flight GET/SET.
            // Merge just the reported fields, preserving the other state.
            if let changes = HatorRCSP.systemFields(frame.parameters),
                !changes.isEmpty
            {
                snapshot.fields.merge(changes) { _, update in update }
                if hasReadySession { onSnapshot?(snapshot) }
            }
            return
        }
        if frame.isCommand, frame.opcode == 0xFF, frame.parameters.count == 2 {
            send(HatorRCSP.acknowledgeVendor(sequence: frame.sequence))
            let code = frame.parameters[0]
            let value = frame.parameters[1]
            if phase == .vendorRead, vendorIndex < vendorCodes.count,
                code == vendorCodes[vendorIndex], value != 0xFF
            {
                snapshot.vendor[code] = value
                vendorIndex += 1
                requestNextVendor()
            } else if phase == .precheckWrite, let activeWrite,
                code == activeWrite.code, value != 0xFF
            {
                snapshot.vendor[code] = value
                onSnapshot?(snapshot)
                guard let target = HatorRadioMode(rawValue: activeWrite.value) else {
                    completeWrite(confirmed: false, readback: value)
                    return
                }
                switch HatorRadioDispatchPolicy.decision(
                    target: target,
                    freshMode: HatorRadioMode(rawValue: value),
                    availableModes: availableRadioModes
                ) {
                case .proceed:
                    dispatchActiveVendorSet()
                case .skipAlreadyActive:
                    completeWrite(confirmed: true, readback: value)
                case .cancelUnavailable:
                    self.activeWrite = nil
                    phase = .ready
                    onRadioWriteCancelled?(target)
                    processWritesIfReady()
                case .cancelInvalidState:
                    completeWrite(confirmed: false, readback: value)
                }
            } else if phase == .verifyWrite, let activeWrite,
                code == activeWrite.code, value != 0xFF
            {
                completeWrite(confirmed: value == activeWrite.value, readback: value)
            } else if phase == .ready, [0x02, 0x05, 0x07, 0x08].contains(code) {
                snapshot.vendor[code] = value
                if code == 0x02, snapshot.vendorBool(0x02) == nil {
                    cancelQueuedVendor(0x02)
                }
                onSnapshot?(snapshot)
            }
            return
        }
        guard !frame.isCommand else { return }
        switch phase {
        case .targetInfo:
            guard frame.opcode == 0x03, frame.sequence == requestSequence,
                frame.status == 0
            else { return }
            requestSystemInfo()
        case .systemInfo:
            guard frame.opcode == 0x07, frame.sequence == requestSequence,
                frame.status == 0, let fields = HatorRCSP.systemFields(frame.parameters)
            else { return }
            snapshot.fields = fields
            snapshot.vendor = [:]
            vendorIndex = 0
            requestNextVendor()
        case .writing:
            guard frame.sequence == requestSequence else { return }
            if let _ = activeSystemWrite, frame.opcode == 0x08 {
                if frame.status == 0 { verifyActiveSystemWrite() } else { completeSystemWrite(confirmed: false) }
            } else if frame.opcode == 0xFF, frame.status == 0,
                activeWrite.map({ Self.shouldVerifyOnAck(code: $0.code) }) == true
            {
                // Spatial ON may need calibration before a fresh GET confirms
                // the new state; the acknowledgement alone must not bypass
                // the delayed verification scheduled for that command.
                verifyActiveWrite()
            }
        case .verifySystemWrite:
            guard frame.opcode == 0x07, frame.sequence == requestSequence else { return }
            guard frame.status == 0, let changes = HatorRCSP.systemFields(frame.parameters) else {
                completeSystemWrite(confirmed: false)
                return
            }
            let verified = activeSystemWrite?.matches(changes) == true
            snapshot.fields.merge(changes) { _, update in update }
            onSnapshot?(snapshot)
            completeSystemWrite(confirmed: verified)
        default: break
        }
    }
}
