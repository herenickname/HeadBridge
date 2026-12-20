import CoreAudio
import XCTest
@testable import HeadBridge

final class HatorProtocolTests: XCTestCase {
    func testRestoreSkipsConfirmedMatchingAndUnknownValues() {
        XCTAssertFalse(HatorRestoreProfile.needsRestore(false, current: false))
        XCTAssertFalse(HatorRestoreProfile.needsRestore(true, current: true))
        XCTAssertFalse(HatorRestoreProfile.needsRestore(false, current: nil))
        XCTAssertTrue(HatorRestoreProfile.needsRestore(false, current: true))
        XCTAssertTrue(HatorRestoreProfile.needsRestore(true, current: false))
        XCTAssertFalse(
            HatorRestoreProfile.needsRestore(HeadphoneNoiseMode.noiseCancellation, current: .noiseCancellation))
        XCTAssertTrue(HatorRestoreProfile.needsRestore(HeadphoneNoiseMode.noiseCancellation, current: .off))
        let gains = Array(repeating: 0, count: 10)
        let saved = HatorEqualizerState(mode: 8, gains: gains)
        XCTAssertFalse(HatorRestoreProfile.needsRestore(saved, current: saved))
        XCTAssertTrue(HatorRestoreProfile.needsRestore(saved, current: HatorEqualizerState(mode: 0, gains: gains)))
        var different = gains
        different[3] = 1
        XCTAssertTrue(HatorRestoreProfile.needsRestore(saved, current: HatorEqualizerState(mode: 8, gains: different)))
    }

    func testRadioModeUsesVerifiedPhoenix2FF07Values() {
        XCTAssertEqual(HatorRadioMode(rawValue: 0), .bluetooth)
        XCTAssertEqual(HatorRadioMode(rawValue: 1), .dongle)
        XCTAssertNil(HatorRadioMode(rawValue: 2))
        XCTAssertNil(HatorRadioMode(rawValue: 0xFF))
        XCTAssertEqual(HatorRadioMode.bluetooth.audioRoute, .bluetooth)
        XCTAssertEqual(HatorRadioMode.dongle.audioRoute, .usbDongle)

        XCTAssertEqual(
            HatorRCSP.vendorGet(0x07, sequence: 0x42),
            [0xFE, 0xDC, 0xBA, 0xC0, 0xFF, 0x00, 0x03, 0x42, 0x07, 0xFF, 0xEF]
        )
        XCTAssertEqual(
            HatorRCSP.vendorSet(0x07, value: 1, sequence: 0x43),
            [0xFE, 0xDC, 0xBA, 0xC0, 0xFF, 0x00, 0x03, 0x43, 0x07, 0x01, 0xEF]
        )
        XCTAssertEqual(
            HatorRCSP.vendorSet(0x07, value: 0, sequence: 0x44),
            [0xFE, 0xDC, 0xBA, 0xC0, 0xFF, 0x00, 0x03, 0x44, 0x07, 0x00, 0xEF]
        )
    }

    func testWirelessModeAvailabilityDoesNotConfuseRadioWithAudioEndpoint() {
        let bluetooth = SystemAudioDevice(
            id: 101, uid: "HATOR-Bluetooth", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let dongle = SystemAudioDevice(
            id: 102,
            uid: "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:demo:1",
            name: "HATOR PHOENIX 2", transportType: kAudioDeviceTransportTypeUSB,
            usbDeviceClass: 0x00
        )
        let unrelated = SystemAudioDevice(
            id: 103, uid: "GenericUSB", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB
        )
        // Bluetooth can be entered via BLE even when its Core Audio output
        // has disappeared because the headset currently uses the dongle.
        XCTAssertTrue(HatorRadioMode.bluetooth.isAvailable(with: []))
        XCTAssertTrue(HatorRadioMode.bluetooth.isAvailable(with: [dongle]))
        XCTAssertTrue(HatorRadioMode.bluetooth.isAvailable(with: [bluetooth, dongle]))

        // The 2.4 GHz option must be disabled without the verified receiver.
        XCTAssertFalse(HatorRadioMode.dongle.isAvailable(with: []))
        XCTAssertFalse(HatorRadioMode.dongle.isAvailable(with: [bluetooth]))
        XCTAssertFalse(HatorRadioMode.dongle.isAvailable(with: [unrelated]))
        XCTAssertTrue(HatorRadioMode.dongle.isAvailable(with: [dongle]))
        XCTAssertTrue(HatorRadioMode.dongle.isAvailable(with: [bluetooth, dongle]))
    }

    func testWiredUSBAudioIsNotMisidentifiedAs2Point4GHzReceiver() {
        let uidBase = "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:"
        let wired = SystemAudioDevice(
            id: 200, uid: uidBase + "WIRED-SERIAL:2", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0xEF
        )
        let dongle = SystemAudioDevice(
            id: 201, uid: uidBase + "DONGLE-SERIAL:1", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0x00
        )
        let unresolved = SystemAudioDevice(
            id: 202, uid: uidBase + "OTHER-SERIAL:1", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB
        )
        let otherClass = SystemAudioDevice(
            id: 203, uid: uidBase + "OTHER-SERIAL:1", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0x02
        )

        XCTAssertEqual(HatorAudioRoute.forDevice(wired), .wiredUSB)
        XCTAssertEqual(HatorAudioRoute.forDevice(dongle), .usbDongle)
        XCTAssertEqual(HatorAudioRoute.forDevice(unresolved), .none)
        XCTAssertEqual(HatorAudioRoute.forDevice(otherClass), .none)
        XCTAssertTrue(HatorAudioRoute.wiredUSB.isWireless == false)
        XCTAssertTrue(HatorAudioRoute.usbDongle.isWireless)
        XCTAssertTrue(HatorRadioMode.dongle.isAvailable(with: [dongle]))
        XCTAssertFalse(HatorRadioMode.dongle.isAvailable(with: [wired]))
        XCTAssertFalse(HatorRadioMode.dongle.isAvailable(with: [unresolved]))

        XCTAssertEqual(HatorUSBDeviceInventory.serial(fromCoreAudioUID: wired.uid), "WIRED-SERIAL")
        XCTAssertNil(HatorUSBDeviceInventory.serial(fromCoreAudioUID: "GenericUSB"))
        XCTAssertNil(HatorUSBDeviceInventory.serial(fromCoreAudioUID: uidBase + ":2"))
        XCTAssertNil(HatorUSBDeviceInventory.serial(fromCoreAudioUID: uidBase + "ser:na"))
        XCTAssertNil(HatorUSBDeviceInventory.serial(fromCoreAudioUID: uidBase + "ser:1:extra"))
    }

    func testRadioSwitchWaitsForSettlingAfterACK() {
        XCTAssertFalse(HatorBLEClient.shouldVerifyOnAck(code: 0x07))
        XCTAssertGreaterThanOrEqual(HatorBLEClient.verificationDelay(for: 0x07), 1.8)
        XCTAssertTrue(HatorBLEClient.shouldVerifyOnAck(code: 0x05))
    }

    func testRapidToggleWhileBLEWriteIsPending() {
        var state = HatorSpatialSwitchState()
        XCTAssertFalse(state.select(true))  // still no device readback
        state.receiveDevice(false)

        XCTAssertTrue(state.select(true))
        XCTAssertEqual(state.displayed, true)  // immediate ON
        XCTAssertEqual(state.beginWrite(), true)
        XCTAssertEqual(state.inFlight, true)

        state.receiveDevice(false)  // an older poll must not revert the UI
        XCTAssertEqual(state.displayed, true)
        XCTAssertTrue(state.select(false))  // immediate OFF, no waiting
        XCTAssertEqual(state.displayed, false)
        XCTAssertNil(state.beginWrite())  // no concurrent RCSP commands

        XCTAssertEqual(
            state.completeWrite(sent: true, verified: true, readback: true),
            .send(false)
        )
        XCTAssertEqual(state.inFlight, false)
        XCTAssertEqual(state.displayed, false)

        // The second (latest) RCSP command finishes. Only now settle the UI.
        state.receiveDevice(false)
        XCTAssertEqual(
            state.completeWrite(sent: false, verified: true, readback: false),
            .settled
        )
        XCTAssertFalse(state.isPending)
        XCTAssertEqual(state.displayed, false)
        XCTAssertEqual(state.confirmed, false)
    }

    func testRapidTapsCoalesceToLatestValue() {
        var state = HatorSpatialSwitchState()
        state.receiveDevice(false)
        XCTAssertTrue(state.select(true))
        XCTAssertEqual(state.beginWrite(), true)
        XCTAssertTrue(state.select(false))
        XCTAssertTrue(state.select(true))  // final user intent = ON
        XCTAssertFalse(state.select(true))  // redundant tap ignored
        XCTAssertEqual(
            state.completeWrite(sent: true, verified: true, readback: true),
            .settled
        )
        XCTAssertNil(state.inFlight)
        XCTAssertEqual(state.displayed, true)
        XCTAssertFalse(state.isPending)
    }

    func testRevertBeforeAudioStartsDoesNotSendBLECommand() {
        var state = HatorSpatialSwitchState()
        state.receiveDevice(false)
        XCTAssertTrue(state.select(true))
        XCTAssertTrue(state.select(false))
        XCTAssertNil(state.beginWrite())  // audio startup can be cancelled
        XCTAssertFalse(state.isPending)
        XCTAssertEqual(state.displayed, false)
    }

    func testFailedWriteAndCancellationRollbackToDeviceState() {
        var state = HatorSpatialSwitchState()
        state.receiveDevice(true)
        XCTAssertTrue(state.select(false))
        XCTAssertEqual(state.beginWrite(), false)
        state.receiveDevice(true)
        XCTAssertEqual(state.displayed, false)
        XCTAssertEqual(
            state.completeWrite(sent: false, verified: false, readback: true),
            .failed
        )
        XCTAssertEqual(state.displayed, true)

        XCTAssertTrue(state.select(false))
        XCTAssertEqual(state.beginWrite(), false)
        state.receiveDevice(false)
        state.cancel()  // route switch or disconnect
        XCTAssertEqual(state.displayed, false)
        XCTAssertEqual(
            state.completeWrite(sent: false, verified: true, readback: false),
            .stale
        )

        state.reset()
        XCTAssertNil(state.displayed)
        XCTAssertNil(state.confirmed)
        XCTAssertFalse(state.isPending)
    }

    func testFailedOldWriteReconcilesNewestUserIntent() {
        var state = HatorSpatialSwitchState()
        state.receiveDevice(false)
        XCTAssertTrue(state.select(true))
        XCTAssertEqual(state.beginWrite(), true)
        XCTAssertTrue(state.select(false))
        // No readback: the first write may have applied even though its GET failed.
        // Explicitly write the last chosen state rather than trusting a stale
        // cached confirmation.
        XCTAssertEqual(
            state.completeWrite(sent: true, verified: false, readback: nil),
            .send(false)
        )
        XCTAssertEqual(
            state.completeWrite(sent: false, verified: true, readback: false),
            .settled
        )
        XCTAssertEqual(state.displayed, false)

        XCTAssertTrue(state.select(true))
        XCTAssertEqual(state.beginWrite(), true)
        XCTAssertTrue(state.select(false))
        XCTAssertEqual(
            state.completeWrite(sent: true, verified: false, readback: false),
            .settled
        )  // latest requested OFF is already confirmed; no second write
    }

    @MainActor
    func testSilentPlaybackRequiresAnExplicitAudioDestination() {
        let stream = HatorSilentAudioStream()
        XCTAssertFalse(stream.start(deviceUID: ""))
        XCTAssertFalse(stream.isRunning)
        stream.stop()
        XCTAssertFalse(stream.isRunning)
    }

    func testExactVendorCommands() {
        XCTAssertEqual(
            HatorRCSP.vendorGet(0x02, sequence: 0x71),
            [0xFE, 0xDC, 0xBA, 0xC0, 0xFF, 0x00, 0x03, 0x71, 0x02, 0xFF, 0xEF])
        XCTAssertEqual(
            HatorRCSP.vendorSet(0x05, value: 0x01, sequence: 0x71),
            [0xFE, 0xDC, 0xBA, 0xC0, 0xFF, 0x00, 0x03, 0x71, 0x05, 0x01, 0xEF])
        XCTAssertEqual(
            HatorRCSP.acknowledgeVendor(sequence: 0x71),
            [0xFE, 0xDC, 0xBA, 0x00, 0xFF, 0x00, 0x02, 0x00, 0x71, 0xEF])
    }

    func testUnverifiedSpatialModeIsNeverTreatedAsOnOrOff() {
        var snapshot = HatorDeviceSnapshot()
        snapshot.vendor[0x02] = 0x01  // unverified Head Tracking mode
        XCTAssertNil(snapshot.vendorBool(0x02))
        snapshot.vendor[0x02] = 0x02
        XCTAssertEqual(snapshot.vendorBool(0x02), true)
        snapshot.vendor[0x02] = 0x00
        XCTAssertEqual(snapshot.vendorBool(0x02), false)
        snapshot.vendor[0x05] = 0x7F
        XCTAssertNil(snapshot.vendorBool(0x05))
    }

    func testSpatialAckDoesNotBypassCalibration() {
        XCTAssertFalse(HatorBLEClient.shouldVerifyOnAck(code: 0x02))
        XCTAssertGreaterThan(HatorBLEClient.verificationDelay(for: 0x02), 9)
        XCTAssertTrue(HatorBLEClient.shouldVerifyOnAck(code: 0x05))
        XCTAssertTrue(HatorBLEClient.shouldVerifyOnAck(code: 0x08))
        XCTAssertLessThan(HatorBLEClient.verificationDelay(for: 0x05), 1)
    }

    func testNoiseAndEqualizerCommandBytes() throws {
        let anc = try XCTUnwrap(HatorDSP.noiseControl(.noiseCancellation, sequence: 0x52))
        XCTAssertEqual(
            anc,
            [
                0xFE, 0xDC, 0xBA, 0xC0, 0x08, 0x00, 0x0D, 0x52,
                0xFF, 0x0A, 0x0D, 0x01, 0x40, 0, 0, 0, 0x40, 0, 0, 0, 0xEF,
            ])
        XCTAssertNil(HatorDSP.noiseControl(.windReduction, sequence: 1))

        let preset = try XCTUnwrap(HatorDSP.equalizerPreset(1, sequence: 0x37))
        XCTAssertEqual(
            preset,
            HatorRCSP.command(
                opcode: 0x08, sequence: 0x37,
                parameters: [0xFF, 0x02, 0x04, 0x01]
                    + Array(repeating: 0, count: 10)))
        XCTAssertNil(HatorDSP.equalizerPreset(9, sequence: 0x37))
        let values = [0, -12, 5, 1, 0, 0, 0, 0, 0, 12]
        let custom = try XCTUnwrap(HatorDSP.customEqualizer(values, sequence: 0x38))
        XCTAssertEqual(
            custom,
            HatorRCSP.command(
                opcode: 0x08, sequence: 0x38,
                parameters: [
                    0xFF, 0x0C, 0x04, 0x08,
                    0, 0xF4, 5, 1, 0, 0, 0, 0, 0, 12,
                ]))
        XCTAssertNil(HatorDSP.customEqualizer(Array(repeating: 0, count: 9), sequence: 1))
        XCTAssertNil(HatorDSP.customEqualizer(Array(repeating: 13, count: 10), sequence: 1))
    }

    func testEqualizerDeviceFieldsAndModeValidation() {
        let header: [UInt8] = [
            0x0A, 0x00, 0x47, 0x00, 0xAA, 0x01, 0xF4, 0x01, 0xF4,
            0x17, 0x70, 0x0B, 0x54, 0x12, 0xC0, 0x13, 0x88, 0x27,
            0x10, 0x54, 0x5F,
        ]
        let rows = (0..<9).flatMap { i -> [UInt8] in
            [UInt8(i)]
                + (0..<10).map { j -> UInt8 in
                    UInt8(bitPattern: Int8(i == 1 && j == 1 ? -16 : 0))
                }
        }
        let presets = HatorDSP.eqPresets(header + rows)
        XCTAssertEqual(presets.count, 9)
        XCTAssertEqual(
            presets.map(\.title),
            [
                "Normal", "Shooters", "Rock", "Movie", "Action", "Hip-Hop/Rap", "EDM", "Sport", "Custom",
            ])
        XCTAssertEqual(presets[1].gains[1], -16)  // raw device value, not UI clamp
        XCTAssertTrue(HatorDSP.eqPresets(Array(repeating: 0, count: 120)).isEmpty)
        XCTAssertTrue(HatorDSP.eqPresets(Array(repeating: 0, count: 119)).isEmpty)
        XCTAssertEqual(HatorDSP.eqState([0x08] + [0xF4] + Array(repeating: 0, count: 9))?.gains.first, -12)
        XCTAssertNil(HatorDSP.eqState([0x09] + Array(repeating: 0, count: 10)))
        XCTAssertNil(HatorDSP.eqState([0x08]))
    }

    func testANCDiscoveryValidatesAllModes() {
        let records = (0..<3).flatMap { [UInt8($0)] + Array(repeating: UInt8(0), count: 8) }
        XCTAssertEqual(HatorDSP.availableANC([3] + records), [.off, .noiseCancellation, .ambient])
        XCTAssertTrue(HatorDSP.availableANC([3] + Array(records.dropLast())).isEmpty)
        XCTAssertTrue(HatorDSP.availableANC([0]).isEmpty)
        XCTAssertTrue(HatorDSP.availableANC([2] + Array(repeating: 0, count: 18)).isEmpty)
    }

    func testSystemNotifyFramesAndReadbackValidation() {
        let update: [UInt8] = [
            0xFE, 0xDC, 0xBA, 0xC0, 0x09, 0, 5, 0x4D,
            0xFF, 0x02, 0x0D, 0x01, 0xEF,
        ]
        let frame = HatorRCSP.decode(update)
        XCTAssertEqual(frame?.opcode, 0x09)
        XCTAssertEqual(frame?.sequence, 0x4D)
        XCTAssertEqual(frame?.requiresAcknowledgement, true)
        XCTAssertEqual(HatorRCSP.systemFields(frame?.parameters ?? [])?[0x0D], [1])
        XCTAssertEqual(
            HatorRCSP.acknowledge(opcode: 0x09, sequence: 0x4D),
            [0xFE, 0xDC, 0xBA, 0, 0x09, 0, 2, 0, 0x4D, 0xEF])
        XCTAssertTrue(HatorSystemWrite.noise(.noiseCancellation).matches([0x0D: [1]]))
        XCTAssertFalse(HatorSystemWrite.noise(.noiseCancellation).matches([0x0D: [2]]))
        XCTAssertTrue(HatorSystemWrite.preset(1).matches([0x04: [1] + Array(repeating: 0, count: 10)]))
        XCTAssertFalse(
            HatorSystemWrite.customEQ(Array(repeating: 0, count: 10))
                .matches([0x04: [8, 1] + Array(repeating: 0, count: 9)]))
    }

    func testSplittingAndCoalescing() {
        let reply: [UInt8] = [0xFE, 0xDC, 0xBA, 0xC0, 0xFF, 0x00, 0x03, 0x71, 0x02, 0x02, 0xEF]
        var parser = HatorRCSPParser()
        XCTAssertTrue(parser.append(Array(reply.prefix(4))).isEmpty)
        let frames = parser.append(Array(reply.dropFirst(4)) + reply)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].parameters, [0x02, 0x02])
    }

    func testOversizedAndMalformedFramesDoNotEscapeBounds() {
        var parser = HatorRCSPParser()
        XCTAssertTrue(parser.append(Array(repeating: 0xAA, count: 1025)).isEmpty)
        XCTAssertTrue(parser.append([0xFE, 0xDC, 0xBA, 0xC0, 0xFF, 0xFF, 0xFF, 0x01, 0xEF]).isEmpty)
        XCTAssertNil(HatorRCSP.decode([0xFE, 0xDC, 0xBA, 0xC0, 0xFF, 0, 3, 1, 2, 0, 0]))
        XCTAssertNil(HatorRCSP.systemFields([0xFF, 0xFE, 0x00]))
        let reply: [UInt8] = [0xFE, 0xDC, 0xBA, 0x00, 0xFF, 0, 2, 0, 0x71, 0xEF]
        XCTAssertEqual(parser.append(reply).first?.status, 0)
    }

    func testSystemInfoParser() {
        let fields = HatorRCSP.systemFields([0xFF, 0x02, 0x00, 89, 0x02, 0x0D, 1])
        XCTAssertEqual(fields?[0x00], [89])
        XCTAssertEqual(fields?[0x0D], [1])
    }

    func testRadioHandoffFollowsHeadsetOnlyWhenOriginallySelected() {
        let bluetooth = SystemAudioDevice(
            id: 101, uid: "HATOR-Bluetooth", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let dongle = SystemAudioDevice(
            id: 102, uid: "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:demo:1",
            name: "HATOR PHOENIX 2", transportType: kAudioDeviceTransportTypeUSB,
            usbDeviceClass: 0x00
        )
        let speakers = SystemAudioDevice(
            id: 103, uid: "Mac-Speakers", name: "Mac mini Speakers",
            transportType: kAudioDeviceTransportTypeBuiltIn
        )
        let devices = [bluetooth, dongle, speakers]

        // The previous selected output was HATOR: follow the target radio.
        XCTAssertEqual(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: true, target: .dongle, originalOutputUID: bluetooth.uid,
                devices: devices, currentID: speakers.id
            )?.id, dongle.id
        )
        XCTAssertEqual(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: true, target: .bluetooth, originalOutputUID: dongle.uid,
                devices: devices, currentID: dongle.id
            )?.id, bluetooth.id
        )
        XCTAssertNil(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: true, target: .dongle, originalOutputUID: bluetooth.uid,
                devices: devices, currentID: dongle.id
            )
        )
        XCTAssertNil(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: true, target: .bluetooth, originalOutputUID: dongle.uid,
                devices: [dongle, speakers], currentID: dongle.id
            )
        )

        // The previous output was *not* HATOR. A delayed macOS automatic
        // redirect to newly enumerated Bluetooth must restore the speaker.
        XCTAssertEqual(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: false, target: .bluetooth, originalOutputUID: speakers.uid,
                devices: devices, currentID: bluetooth.id
            )?.id, speakers.id
        )
        XCTAssertNil(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: false, target: .dongle, originalOutputUID: speakers.uid,
                devices: devices, currentID: speakers.id
            )
        )
        XCTAssertNil(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: false, target: .bluetooth, originalOutputUID: "missing",
                devices: devices, currentID: bluetooth.id
            )
        )
    }

    func testAudioRouteFiltersOnlySpatialAudio() {
        let hardware: HeadphoneCapabilities = [.battery, .spatialAudio, .equalizer]
        let bluetooth = HatorAudioRoute.effectiveCapabilities(hardware, route: .bluetooth)
        let usb = HatorAudioRoute.effectiveCapabilities(hardware, route: .usbDongle)
        XCTAssertTrue(bluetooth.contains(.spatialAudio))
        XCTAssertFalse(usb.contains(.spatialAudio))
        XCTAssertTrue(usb.contains(.battery))
        XCTAssertTrue(usb.contains(.equalizer))
        XCTAssertEqual(HatorAudioRoute.effectiveCapabilities(hardware, route: .wiredUSB).rawValue, 0)
        XCTAssertEqual(HatorAudioRoute.effectiveCapabilities(hardware, route: .none).rawValue, 0)
    }

    func testMenuGroupsBothHatorAudioOutputsIntoOneDevice() {
        let bluetooth = SystemAudioDevice(
            id: 101, uid: "HATOR-Bluetooth", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let dongle = SystemAudioDevice(
            id: 102,
            uid: "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:demo:1",
            name: "HATOR PHOENIX 2", transportType: kAudioDeviceTransportTypeUSB,
            usbDeviceClass: 0x00
        )
        let speakers = SystemAudioDevice(
            id: 103, uid: "Mac-Speakers", name: "Mac mini Speakers",
            transportType: kAudioDeviceTransportTypeBuiltIn
        )
        let unrelated = SystemAudioDevice(
            id: 104, uid: "GenericUSB", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB
        )
        let all = [speakers, bluetooth, unrelated, dongle]
        func visible(_ selected: AudioDeviceID?, mode: HatorRadioMode?) -> [SystemAudioDevice] {
            MenuAudioOutputGrouping.visibleOutputs(
                all, selectedID: selected, hatorRadioMode: mode
            )
        }

        // A verified physical radio mode wins over a stale Mac route.
        XCTAssertEqual(visible(bluetooth.id, mode: .dongle).map(\.id), [103, 102, 104])
        XCTAssertEqual(visible(dongle.id, mode: .bluetooth).map(\.id), [103, 101, 104])
        // Without hardware readback, the selected wireless route wins.
        XCTAssertEqual(visible(bluetooth.id, mode: nil).map(\.id), [103, 101, 104])
        XCTAssertEqual(visible(dongle.id, mode: nil).map(\.id), [103, 102, 104])

        // With a different default, pick the actual radio route for the
        // one visible HATOR row, not an inactive paired endpoint.
        XCTAssertEqual(visible(speakers.id, mode: .bluetooth).map(\.id), [103, 101, 104])
        XCTAssertEqual(visible(speakers.id, mode: .dongle).map(\.id), [103, 102, 104])
        XCTAssertEqual(visible(speakers.id, mode: nil).map(\.id), [103, 101, 104])

        // Never collapse similarly named USB outputs with unrelated UIDs.
        XCTAssertEqual(
            MenuAudioOutputGrouping.visibleOutputs(
                [speakers, unrelated, dongle], selectedID: speakers.id,
                hatorRadioMode: .dongle
            ).map(\.id), [103, 104, 102]
        )

        // Do not require one route to be present to keep a single HATOR row.
        XCTAssertEqual(
            MenuAudioOutputGrouping.visibleOutputs(
                [speakers, dongle], selectedID: dongle.id, hatorRadioMode: .dongle
            ).map(\.id), [103, 102]
        )
    }

    func testMenuLeavesUnlinkedAndDuplicateOutputsSelectable() {
        let bt = SystemAudioDevice(
            id: 1, uid: "AA-BB-CC-DD-EE-FF:output", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let other = SystemAudioDevice(
            id: 2, uid: "11-22-33-44-55-66:output", name: bt.name,
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let usb = SystemAudioDevice(
            id: 3, uid: "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:SER1:1",
            name: bt.name, transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0x00
        )
        XCTAssertEqual(
            MenuAudioOutputGrouping.visibleOutputs(
                [bt, usb], selectedID: bt.id, hatorRadioMode: .dongle, linked: { $0 == bt }
            ), [bt, usb]
        )
        XCTAssertEqual(
            MenuAudioOutputGrouping.visibleOutputs([bt, other], selectedID: other.id, hatorRadioMode: .bluetooth),
            [bt, other]
        )
        XCTAssertNotEqual(
            MenuAudioOutputGrouping.displayName(bt, among: [bt, other]),
            MenuAudioOutputGrouping.displayName(other, among: [bt, other])
        )
    }

    func testMenuGroupsAllThreeRoutesAndPrefersConnectedWiredUSB() {
        let usbPrefix = "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:"
        let bt = SystemAudioDevice(
            id: 101, uid: "HATOR-BT", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let dongle = SystemAudioDevice(
            id: 102, uid: usbPrefix + "DONGLE:1", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0x00
        )
        let wired = SystemAudioDevice(
            id: 103, uid: usbPrefix + "WIRED:2", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0xEF
        )
        let speakers = SystemAudioDevice(
            id: 104, uid: "BuiltInSpeaker", name: "Mac mini Speakers",
            transportType: kAudioDeviceTransportTypeBuiltIn
        )
        let devices = [speakers, bt, dongle, wired]
        func visible(selected: AudioDeviceID?, mode: HatorRadioMode?) -> [AudioDeviceID] {
            MenuAudioOutputGrouping.visibleOutputs(
                devices, selectedID: selected, hatorRadioMode: mode
            ).map(\.id)
        }

        // The headset switches to wired mode on USB attachment, even if
        // macOS still uses the dongle. One row always selects the wired output.
        XCTAssertEqual(visible(selected: bt.id, mode: .dongle), [104, 103])
        XCTAssertEqual(visible(selected: dongle.id, mode: .bluetooth), [104, 103])
        XCTAssertEqual(visible(selected: wired.id, mode: .dongle), [104, 103])
        XCTAssertEqual(visible(selected: wired.id, mode: .bluetooth), [104, 103])
        XCTAssertEqual(visible(selected: speakers.id, mode: nil), [104, 103])

        XCTAssertEqual(
            MenuAudioOutputGrouping.displayName(wired, among: devices),
            "HATOR PHOENIX 2 · USB"
        )
        XCTAssertEqual(
            MenuAudioOutputGrouping.displayName(dongle, among: devices),
            "HATOR PHOENIX 2 · Dongle"
        )
        XCTAssertEqual(
            MenuAudioOutputGrouping.displayName(bt, among: [speakers, bt, dongle]),
            "HATOR PHOENIX 2 · Bluetooth"
        )
        XCTAssertEqual(
            MenuAudioOutputGrouping.visibleOutputs(
                [wired, dongle], selectedID: wired.id, hatorRadioMode: .dongle
            ).map(\.id), [103]
        )
    }

    func testHatorConnectionModeAndControlAvailability() {
        XCTAssertEqual(
            HatorAudioRoute.connectionRoute(
                available: [.wiredUSB, .usbDongle, .bluetooth], active: .usbDongle, radioMode: .dongle
            ), .wiredUSB)
        XCTAssertEqual(
            HatorAudioRoute.connectionRoute(
                available: [.wiredUSB], active: .none, radioMode: nil
            ), .wiredUSB)
        XCTAssertEqual(
            HatorAudioRoute.connectionRoute(
                available: [.usbDongle, .bluetooth], active: .bluetooth, radioMode: .dongle
            ), .usbDongle)
        XCTAssertEqual(
            HatorAudioRoute.connectionRoute(
                available: [.usbDongle, .bluetooth], active: .none, radioMode: .bluetooth
            ), .bluetooth)
        XCTAssertEqual(
            HatorAudioRoute.connectionRoute(
                available: [.usbDongle], active: .none, radioMode: nil
            ), .usbDongle)
        XCTAssertEqual(
            HatorAudioRoute.connectionRoute(
                available: [], active: .usbDongle, radioMode: .dongle
            ), .none)
        for feature in HatorControlFeature.allCases {
            XCTAssertTrue(feature.supports(.bluetooth))
            XCTAssertFalse(feature.supports(.wiredUSB))
            XCTAssertFalse(feature.supports(.none))
            XCTAssertEqual(feature.supports(.usbDongle), feature != .spatial)
        }
        XCTAssertEqual(HatorControlFeature.spatial.availabilityHint, "Available in Bluetooth mode.")
    }

    func testHandoffNeverConfusesWiredUSBWithDongle() {
        let prefix = "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:"
        let wired = SystemAudioDevice(
            id: 2, uid: prefix + "wired:2", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0xEF
        )
        let dongle = SystemAudioDevice(
            id: 3, uid: prefix + "dongle:1", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0x00
        )
        // A wireless handoff may pick the dongle, never the wired interface.
        XCTAssertEqual(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: true, target: .dongle,
                originalOutputUID: "BT", devices: [wired, dongle], currentID: wired.id
            )?.id, dongle.id
        )
        XCTAssertNil(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: true, target: .dongle,
                originalOutputUID: "BT", devices: [wired], currentID: wired.id
            )
        )
        // A physically attached wire acts like another output, not a radio
        // endpoint to steal during a wireless mode change.
        XCTAssertEqual(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: false, target: .bluetooth,
                originalOutputUID: wired.uid,
                devices: [wired, dongle], currentID: dongle.id
            )?.id, wired.id
        )
    }

    func testNarrowAudioMatching() {
        func device(_ name: String, _ transport: UInt32) -> SystemAudioDevice {
            .init(
                id: 123, uid: "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:demo:1", name: name,
                transportType: transport,
                usbDeviceClass: transport == kAudioDeviceTransportTypeUSB ? 0x00 : nil)
        }
        XCTAssertEqual(HatorAudioRoute.forDevice(device("HATOR PHOENIX 2", kAudioDeviceTransportTypeUSB)), .usbDongle)
        XCTAssertEqual(
            HatorAudioRoute.forDevice(device("HATOR PHOENIX 2", kAudioDeviceTransportTypeBluetooth)), .bluetooth)
        XCTAssertEqual(HatorAudioRoute.forDevice(device("HATOR PHOENIX 3", kAudioDeviceTransportTypeUSB)), .none)
        XCTAssertEqual(HatorAudioRoute.forDevice(device("HATOR PHOENIX 2", kAudioDeviceTransportTypeBuiltIn)), .none)
        let spoofed = SystemAudioDevice(
            id: 124, uid: "GenericUSB", name: "HATOR PHOENIX 2", transportType: kAudioDeviceTransportTypeUSB)
        XCTAssertEqual(HatorAudioRoute.forDevice(spoofed), .none)
    }

    func testSpatialKnownToUnknownInvalidatesConfirmationAndCancelsPending() {
        var state = HatorSpatialSwitchState()
        state.receiveDevice(true)
        XCTAssertEqual(state.confirmed, true)
        XCTAssertTrue(state.select(false))
        XCTAssertEqual(state.beginWrite(), false)
        XCTAssertTrue(state.isPending)

        // Fresh report yields nil (unsupported value like 0x01 or missing field).
        var unsupported = HatorDeviceSnapshot()
        unsupported.vendor[0x02] = 0x01
        XCTAssertNil(unsupported.vendorBool(0x02))
        state.receiveDevice(unsupported.vendorBool(0x02))

        XCTAssertNil(state.confirmed)
        XCTAssertNil(state.displayed)
        XCTAssertNil(state.requested)
        XCTAssertNil(state.inFlight)
        XCTAssertFalse(state.isPending)
        XCTAssertFalse(state.select(true))
        XCTAssertFalse(state.select(false))
        XCTAssertFalse(HatorRestoreProfile.needsRestore(true, current: state.confirmed))
        XCTAssertEqual(
            state.completeWrite(sent: false, verified: true, readback: false),
            .stale
        )

        // Missing field after a known false state also invalidates confirmation.
        state.receiveDevice(false)
        XCTAssertEqual(state.confirmed, false)
        let missing = HatorDeviceSnapshot()
        XCTAssertNil(missing.vendorBool(0x02))
        state.receiveDevice(missing.vendorBool(0x02))
        XCTAssertNil(state.confirmed)
        XCTAssertFalse(state.select(true))
    }

    func testRadioDispatchPolicyRechecksAvailabilityAndSkipsActiveMode() {
        let usbPrefix = "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:"
        let bluetooth = SystemAudioDevice(
            id: 101, uid: "AA-BB-CC-DD-EE-FF:output", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let dongle = SystemAudioDevice(
            id: 102, uid: usbPrefix + "DONGLE-A:1", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0x00
        )
        let wired = SystemAudioDevice(
            id: 103, uid: usbPrefix + "WIRED-A:2", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0xEF
        )

        // Confirmed different mode with available target proceeds.
        XCTAssertEqual(
            HatorRadioDispatchPolicy.decision(
                target: .dongle, freshMode: .bluetooth, devices: [bluetooth, dongle], hasWiredConnection: false
            ),
            .proceed
        )
        XCTAssertEqual(
            HatorRadioDispatchPolicy.decision(
                target: .bluetooth, freshMode: .dongle, devices: [dongle], hasWiredConnection: false
            ),
            .proceed
        )

        // Already in the requested mode skips redundant SET to avoid playback interruption.
        XCTAssertEqual(
            HatorRadioDispatchPolicy.decision(
                target: .bluetooth, freshMode: .bluetooth, devices: [bluetooth, dongle], hasWiredConnection: false
            ),
            .skipAlreadyActive
        )
        XCTAssertEqual(
            HatorRadioDispatchPolicy.decision(
                target: .dongle, freshMode: .dongle, devices: [dongle], hasWiredConnection: false
            ),
            .skipAlreadyActive
        )

        // Target receiver disappears while queued -> cancel before sending SET.
        XCTAssertEqual(
            HatorRadioDispatchPolicy.decision(
                target: .dongle, freshMode: .bluetooth, devices: [bluetooth], hasWiredConnection: false
            ),
            .cancelUnavailable
        )
        XCTAssertEqual(
            HatorRadioDispatchPolicy.decision(
                target: .dongle, freshMode: .bluetooth, devices: [wired], hasWiredConnection: false
            ),
            .cancelUnavailable
        )
        XCTAssertEqual(
            HatorRadioDispatchPolicy.decision(
                target: .dongle, freshMode: .bluetooth, devices: [dongle, wired], hasWiredConnection: true
            ),
            .cancelUnavailable
        )

        // Failed or invalid fresh mode read never falls back to a blind SET.
        XCTAssertEqual(
            HatorRadioDispatchPolicy.decision(
                target: .dongle, freshMode: nil, devices: [bluetooth, dongle], hasWiredConnection: false
            ),
            .cancelInvalidState
        )
    }

    func testSingleUnverifiedBLEAdvertiserCannotReceiveControlsOrRestore() {
        let paired = BluetoothPairedDevice(
            id: "aa-bb-cc-dd-ee-ff", name: "HATOR PHOENIX 2", address: "AA-BB-CC-DD-EE-FF",
            isConnected: true, isAudioConnected: true
        )
        let audio = SystemAudioDevice(
            id: 1, uid: "AA-BB-CC-DD-EE-FF:output", name: paired.name,
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let neighbor = HatorBLECandidate(id: UUID(), name: paired.name, rssi: -30)
        for cache in [nil, HatorBLEBinding(peripheralID: neighbor.id, source: .automatic)] {
            let resolution = HatorIdentityPolicy.resolveTarget(
                pairedDevices: [paired], audioDevices: [audio], activeAudioDevice: audio, bindingLookup: { _ in cache }
            )
            guard case .resolved(let target) = resolution else { return XCTFail("Missing audio target") }
            XCTAssertNil(target.preferredPeripheralID)
            XCTAssertFalse(target.accepts(neighbor.id))
            XCTAssertEqual(
                HatorIdentityPolicy.discoveryDecision(
                    target: target, candidates: [neighbor], settleWindowElapsed: true),
                .ambiguous([neighbor])
            )
        }
    }

    func testSingleHeadsetDoesNotLendItsBindingToAReceiverOrAnotherAddress() {
        let pairedA = BluetoothPairedDevice(
            id: "aa-bb-cc-dd-ee-ff", name: "HATOR PHOENIX 2", address: "AA-BB-CC-DD-EE-FF",
            isConnected: true, isAudioConnected: true
        )
        let btA = SystemAudioDevice(
            id: 1, uid: "AA-BB-CC-DD-EE-FF:output", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let btB = SystemAudioDevice(
            id: 2, uid: "11-22-33-44-55-66:output", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let dongle = SystemAudioDevice(
            id: 3, uid: "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:SER1:1",
            name: "HATOR PHOENIX 2", transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0x00
        )

        XCTAssertEqual(HatorIdentityPolicy.normalizedMAC(from: "AA-BB-CC-DD-EE-FF:output"), "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(HatorIdentityPolicy.normalizedMAC(from: "aa:bb:cc:dd:ee:ff"), "aa:bb:cc:dd:ee:ff")
        XCTAssertNil(HatorIdentityPolicy.normalizedMAC(from: "HATOR-Bluetooth"))

        let id = UUID()
        let binding = HatorBLEBinding(peripheralID: id, source: .explicit)
        func resolve(_ active: SystemAudioDevice?, receiver: HatorBLEBinding?) -> HatorIdentityResolution {
            HatorIdentityPolicy.resolveTarget(
                pairedDevices: [pairedA], audioDevices: [btA, dongle], activeAudioDevice: active,
                bindingLookup: { $0 == "bt:aa:bb:cc:dd:ee:ff" ? binding : receiver }
            )
        }
        let btTarget = HatorBLEConnectionTarget(targetKey: "bt:aa:bb:cc:dd:ee:ff", preferredPeripheralID: id)
        XCTAssertEqual(resolve(btA, receiver: nil), .resolved(btTarget))
        XCTAssertEqual(
            resolve(dongle, receiver: nil),
            .resolved(HatorBLEConnectionTarget(targetKey: "dongle:ser1", preferredPeripheralID: nil))
        )
        XCTAssertEqual(resolve(nil, receiver: binding), .resolved(btTarget))
        for receiver in [nil, HatorBLEBinding(peripheralID: UUID(), source: .explicit)] {
            guard case .ambiguousEndpoint = resolve(nil, receiver: receiver) else {
                return XCTFail("Unrelated endpoints need a selected audio output")
            }
        }

        // Mismatched Bluetooth audio MAC never binds to the other paired unit.
        let mismatch = HatorIdentityPolicy.resolveTarget(
            pairedDevices: [pairedA], audioDevices: [btB], activeAudioDevice: btB,
            bindingLookup: { _ in nil }
        )
        if case .ambiguousEndpoint = mismatch {
            // Expected.
        } else {
            XCTFail("Expected ambiguousEndpoint for mismatched audio MAC, got \(mismatch)")
        }
    }

    func testReplacingReceiverPreservesBluetoothButRetiresPreviousReceiver() {
        let suite = "HatorBindings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = HatorBLEBinding(peripheralID: UUID(), source: .explicit)
        let other = HatorBLEBinding(peripheralID: UUID(), source: .explicit)
        HatorDeviceBindingStore.save(first, for: "bt:a", defaults: defaults)
        HatorDeviceBindingStore.save(first, for: "dongle:a", defaults: defaults)
        HatorDeviceBindingStore.save(other, for: "dongle:b", defaults: defaults)
        HatorDeviceBindingStore.save(first, for: "dongle:c", defaults: defaults)
        XCTAssertNil(HatorDeviceBindingStore.binding(for: "dongle:a", defaults: defaults))
        XCTAssertEqual(HatorDeviceBindingStore.binding(for: "bt:a", defaults: defaults), first)
        XCTAssertEqual(HatorDeviceBindingStore.binding(for: "dongle:b", defaults: defaults), other)
        XCTAssertEqual(HatorDeviceBindingStore.binding(for: "dongle:c", defaults: defaults), first)
    }

    func testIdentityPolicyTwoIdenticalNamesNearbyBlocksAutomaticConnection() {
        let target = HatorBLEConnectionTarget(
            targetKey: "bt:aa:bb:cc:dd:ee:ff",
            preferredPeripheralID: nil
        )
        let first = HatorBLECandidate(id: UUID(), name: "HATOR PHOENIX 2", rssi: -48)
        let second = HatorBLECandidate(id: UUID(), name: "HATOR PHOENIX 2", rssi: -55)

        // Collect candidates, then require selection even for a lone match.
        XCTAssertEqual(
            HatorIdentityPolicy.discoveryDecision(target: target, candidates: [first], settleWindowElapsed: false),
            .keepScanning
        )
        XCTAssertEqual(
            HatorIdentityPolicy.discoveryDecision(target: target, candidates: [first], settleWindowElapsed: true),
            .ambiguous([first])
        )

        // Two identically named Phoenix 2 units nearby must block auto-connect.
        XCTAssertEqual(
            HatorIdentityPolicy.discoveryDecision(
                target: target, candidates: [second, first], settleWindowElapsed: false
            ),
            .keepScanning
        )
        XCTAssertEqual(
            HatorIdentityPolicy.discoveryDecision(
                target: target, candidates: [second, first], settleWindowElapsed: true
            ),
            .ambiguous([first, second])
        )
    }

    func testIdentityPolicyTwoPairedHeadsetsAndStaleCacheRequireExplicitSelection() {
        let suiteName = "HatorIdentityTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyUUID = UUID()
        let uuidA = UUID()
        let uuidB = UUID()
        defaults.set(legacyUUID.uuidString, forKey: "HeadBridge.HatorPhoenix2.BLEUUID")

        let pairedA = BluetoothPairedDevice(
            id: "aa-bb-cc-dd-ee-ff", name: "HATOR PHOENIX 2", address: "AA-BB-CC-DD-EE-FF",
            isConnected: true, isAudioConnected: true
        )
        let pairedB = BluetoothPairedDevice(
            id: "11-22-33-44-55-66", name: "HATOR PHOENIX 2", address: "11-22-33-44-55-66",
            isConnected: true, isAudioConnected: true
        )
        let btA = SystemAudioDevice(
            id: 1, uid: "AA-BB-CC-DD-EE-FF:output", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let btB = SystemAudioDevice(
            id: 2, uid: "11-22-33-44-55-66:output", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )

        // Legacy single global UUID is ignored and never reused.
        XCTAssertNil(HatorDeviceBindingStore.binding(for: "bt:aa:bb:cc:dd:ee:ff", defaults: defaults))

        // A stale automatic cache cannot authorize a connection, even if reachable.
        HatorDeviceBindingStore.save(
            HatorBLEBinding(peripheralID: uuidA, source: .automatic),
            for: "bt:aa:bb:cc:dd:ee:ff", defaults: defaults
        )
        XCTAssertNil(defaults.string(forKey: "HeadBridge.HatorPhoenix2.BLEUUID"))
        let unresolvedA = HatorIdentityPolicy.resolveTarget(
            pairedDevices: [pairedA, pairedB], audioDevices: [btA, btB], activeAudioDevice: btA,
            bindingLookup: { HatorDeviceBindingStore.binding(for: $0, defaults: defaults) }
        )
        guard case .resolved(let targetA) = unresolvedA else {
            return XCTFail("Expected resolved target for btA")
        }
        XCTAssertEqual(targetA.targetKey, "bt:aa:bb:cc:dd:ee:ff")
        XCTAssertNil(targetA.preferredPeripheralID)
        XCTAssertFalse(targetA.accepts(uuidA))

        // Even a single nearby advertiser cannot auto-connect while explicit selection is required.
        let candidateA = HatorBLECandidate(id: uuidA, name: "HATOR PHOENIX 2", rssi: -50)
        let candidateB = HatorBLECandidate(id: uuidB, name: "HATOR PHOENIX 2", rssi: -52)
        XCTAssertEqual(
            HatorIdentityPolicy.discoveryDecision(
                target: targetA, candidates: [candidateA], settleWindowElapsed: true
            ),
            .ambiguous([candidateA])
        )

        // Explicitly bind unit B -> connects only to uuidB and never leaks to unit A.
        HatorDeviceBindingStore.save(
            HatorBLEBinding(peripheralID: uuidB, source: .explicit),
            for: "bt:11:22:33:44:55:66",
            defaults: defaults
        )
        let boundB = HatorIdentityPolicy.resolveTarget(
            pairedDevices: [pairedA, pairedB], audioDevices: [btA, btB], activeAudioDevice: btB,
            bindingLookup: { HatorDeviceBindingStore.binding(for: $0, defaults: defaults) }
        )
        guard case .resolved(let targetB) = boundB else {
            return XCTFail("Expected resolved target for btB")
        }
        XCTAssertEqual(targetB.preferredPeripheralID, uuidB)
        XCTAssertTrue(targetB.accepts(uuidB))
        XCTAssertFalse(targetB.accepts(uuidA))
        XCTAssertEqual(
            HatorIdentityPolicy.discoveryDecision(
                target: targetB, candidates: [candidateA], settleWindowElapsed: true
            ),
            .keepScanning
        )
        XCTAssertEqual(
            HatorIdentityPolicy.discoveryDecision(
                target: targetB, candidates: [candidateA, candidateB], settleWindowElapsed: false
            ),
            .connect(uuidB)
        )

        // Two USB receivers require an active receiver selection and explicit BLE binding.
        let prefix = "AppleUSBAudioEngine:Jieli Technology:USB Composite Device:"
        let dongle1 = SystemAudioDevice(
            id: 10, uid: prefix + "SER1:1", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0x00
        )
        let dongle2 = SystemAudioDevice(
            id: 11, uid: prefix + "SER2:1", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeUSB, usbDeviceClass: 0x00
        )
        let speakers = SystemAudioDevice(
            id: 12, uid: "BuiltInSpeaker", name: "Mac mini Speakers",
            transportType: kAudioDeviceTransportTypeBuiltIn
        )
        if case .ambiguousEndpoint = HatorIdentityPolicy.resolveTarget(
            pairedDevices: [pairedA], audioDevices: [dongle1, dongle2, speakers],
            activeAudioDevice: speakers, bindingLookup: { _ in nil }
        ) {
            // Expected when neither dongle is selected.
        } else {
            XCTFail("Expected ambiguousEndpoint when two dongles are present and neither is selected")
        }
        XCTAssertFalse(HatorRadioMode.dongle.isAvailable(with: [dongle1, dongle2]))
        XCTAssertNil(
            HatorAudioHandoffPolicy.preferredOutput(
                startedWithHator: true, target: .dongle, originalOutputUID: btA.uid,
                devices: [dongle1, dongle2], currentID: btA.id
            )
        )
        guard
            case .ambiguousEndpoint = HatorIdentityPolicy.resolveTarget(
                pairedDevices: [pairedA], audioDevices: [dongle2], activeAudioDevice: dongle1,
                bindingLookup: { _ in nil }
            )
        else { return XCTFail("A disappeared receiver cannot control a replacement") }

        let dongle1Target = HatorIdentityPolicy.resolveTarget(
            pairedDevices: [pairedA], audioDevices: [dongle1, dongle2, speakers],
            activeAudioDevice: dongle1, bindingLookup: { _ in nil }
        )
        XCTAssertEqual(
            dongle1Target,
            .resolved(
                HatorBLEConnectionTarget(
                    targetKey: "dongle:ser1",
                    preferredPeripheralID: nil
                ))
        )
    }

    @MainActor
    func testProviderDisablesControlsAndRestoreWhileIdentityIsAmbiguous() {
        let suiteName = "HatorProviderAmbiguity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let provider = HatorProvider(bindingDefaults: defaults)
        defer { provider.shutdown() }

        let pairedA = BluetoothPairedDevice(
            id: "aa-bb-cc-dd-ee-ff", name: "HATOR PHOENIX 2", address: "AA-BB-CC-DD-EE-FF",
            isConnected: true, isAudioConnected: true
        )
        let pairedB = BluetoothPairedDevice(
            id: "11-22-33-44-55-66", name: "HATOR PHOENIX 2", address: "11-22-33-44-55-66",
            isConnected: true, isAudioConnected: true
        )
        let btA = SystemAudioDevice(
            id: 1, uid: "AA-BB-CC-DD-EE-FF:output", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let btB = SystemAudioDevice(
            id: 2, uid: "11-22-33-44-55-66:output", name: "HATOR PHOENIX 2",
            transportType: kAudioDeviceTransportTypeBluetooth
        )
        let speakers = SystemAudioDevice(
            id: 3, uid: "BuiltInSpeaker", name: "Mac mini Speakers",
            transportType: kAudioDeviceTransportTypeBuiltIn
        )

        provider.updateBluetoothPairedDevices([pairedA, pairedB])
        provider.updateAudioConnectedDevices([btA, btB, speakers])
        provider.updateActiveAudioDevice(speakers)

        XCTAssertNotNil(provider.identityAmbiguityMessage)
        XCTAssertFalse(provider.isIdentityVerified)
        XCTAssertNil(provider.connectedDeviceID)
        XCTAssertFalse(provider.canChangeRadioMode)
        XCTAssertFalse(provider.canChangeSpatialAudio)
        for feature in HatorControlFeature.allCases {
            XCTAssertFalse(provider.canEdit(feature))
        }
    }
}
