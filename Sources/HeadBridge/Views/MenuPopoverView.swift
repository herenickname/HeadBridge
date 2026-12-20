import AppKit
import CoreAudio
import SwiftUI

/// A Phoenix 2 is one physical headset even when all three audio endpoints
/// are enumerated. Only positively identified HATOR routes are grouped.
enum MenuAudioOutputGrouping {
    enum RowID: Hashable {
        case hator
        case device(AudioDeviceID)
    }

    static func rowID(_ device: SystemAudioDevice) -> RowID {
        HatorAudioRoute.forDevice(device) == .none ? .device(device.id) : .hator
    }

    static func displayName(
        _ device: SystemAudioDevice, among devices: [SystemAudioDevice]
    ) -> String {
        let route = HatorAudioRoute.forDevice(device)
        guard route != .none else { return device.name }
        let title = "\(device.name) · \(route.shortTitle)"
        guard devices.filter({ HatorAudioRoute.forDevice($0) == route }).count > 1 else { return title }
        let identifier = HatorIdentityPolicy.normalizedMAC(from: device.uid)
            ?? HatorUSBDeviceInventory.serial(fromCoreAudioUID: device.uid) ?? device.uid
        return "\(title) …\(identifier.suffix(5))"
    }

    static func visibleOutputs(
        _ devices: [SystemAudioDevice],
        selectedID: AudioDeviceID?,
        hatorRadioMode: HatorRadioMode?,
        linked: (SystemAudioDevice) -> Bool = { _ in true }
    ) -> [SystemAudioDevice] {
        let routes = devices.map(HatorAudioRoute.forDevice).filter { $0 != .none }
        guard Set(routes).count == routes.count else { return devices }
        if !routes.contains(.wiredUSB),
            devices.contains(where: { HatorAudioRoute.forDevice($0).isWireless && !linked($0) })
        { return devices }
        guard let representative = HatorAudioRoute.preferredDevice(
            devices, selectedID: selectedID, radioMode: hatorRadioMode
        ) else { return devices }
        var includedHator = false
        return devices.compactMap { device in
            guard HatorAudioRoute.forDevice(device) != .none else { return device }
            guard !includedHator else { return nil }
            includedHator = true
            return representative
        }
    }
}

struct MenuPopoverView: View {
    @EnvironmentObject private var manager: HeadphoneManager
    @EnvironmentObject private var controller: BowersWilkinsProvider
    @EnvironmentObject private var sony: SonyMDRProvider
    @EnvironmentObject private var hator: HatorProvider
    @EnvironmentObject private var systemAudio: SystemAudioController
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var expandedDeviceID: MenuAudioOutputGrouping.RowID?
    @State private var showsInputDevices = false
    @State private var optionKeyMonitor: Any?
    @State private var menuWindow: NSWindow?
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                soundHeader
                Divider().padding(.horizontal, 14)
                outputSection

                if showsInputDevices {
                    if expandedDeviceID != systemAudio.devices.first(where: { $0.id == systemAudio.defaultDeviceID }).map(MenuAudioOutputGrouping.rowID) {
                        Divider().padding(.horizontal, 14)
                    }
                    inputSection
                }

                if let provider = activeProvider, provider.connectionState != .ready,
                    !(provider.providerID == hator.providerID && hator.hasWiredConnection) {
                    Divider().padding(.horizontal, 14)
                    connectionSection(provider)
                }
            }

            Divider()
            footer
        }
        .frame(width: 310)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: PopoverContentHeightKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(PopoverContentHeightKey.self) { contentHeight = $0 }
        .background(PopoverWindowHeightSync(contentHeight: contentHeight))
        .background(.ultraThinMaterial)
        .background(MenuWindowReader(window: $menuWindow))
        .onAppear {
            showsInputDevices = NSEvent.modifierFlags.contains(.option)
            expandedDeviceID = nil
            systemAudio.refresh()
            if activeProvider?.providerID == controller.providerID,
                !controller.isReady && controller.peripherals.isEmpty
            {
                controller.startScanning()
            }
            installOptionKeyMonitor()
        }
        .onDisappear { removeOptionKeyMonitor() }
        // The menu window can be reused between openings, in which case
        // `onAppear` does not run again; re-read Option whenever it becomes key.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard isMenuWindow(notification.object) else { return }
            showsInputDevices = NSEvent.modifierFlags.contains(.option)
            installOptionKeyMonitor()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            guard isMenuWindow(notification.object) else { return }
            removeOptionKeyMonitor()
        }
    }

    private func isMenuWindow(_ object: Any?) -> Bool {
        guard let menuWindow, let window = object as? NSWindow else { return false }
        return window === menuWindow
    }

    /// Reveals the input list when Option is pressed while the menu is already open.
    private func installOptionKeyMonitor() {
        guard optionKeyMonitor == nil else { return }
        optionKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            if event.modifierFlags.contains(.option), menuWindow == nil || event.window === menuWindow {
                showsInputDevices = true
            }
            return event
        }
    }

    private func removeOptionKeyMonitor() {
        guard let optionKeyMonitor else { return }
        NSEvent.removeMonitor(optionKeyMonitor)
        self.optionKeyMonitor = nil
    }

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Input")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 9)
                .padding(.bottom, 3)

            if systemAudio.inputDevices.isEmpty {
                Text("No input devices")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                ForEach(systemAudio.inputDevices) { device in
                    inputRow(device)
                }
            }
        }
        .padding(.bottom, 6)
    }

    private func inputRow(_ device: SystemAudioDevice) -> some View {
        let selected = systemAudio.defaultInputDeviceID == device.id
        let sticky = systemAudio.isStickyInput(device)

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(selected ? Color.accentColor : Color.secondary.opacity(0.14))
                Image(systemName: device.inputIconName)
                    .font(.system(size: 13))
                    .foregroundStyle(selected ? .white : .primary)
            }
            .frame(width: 26, height: 26)

            Text(device.name)
                .font(.system(size: 14))
                .lineLimit(1)

            Spacer(minLength: 6)

            if sticky {
                Label("Sticky", systemImage: "pin.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            }
        }
        .contentShape(Rectangle())
        .padding(.horizontal, 14)
        .padding(.vertical, 3)
        .gesture(
            TapGesture(count: 2)
                .exclusively(before: TapGesture(count: 1))
                .onEnded { value in
                    switch value {
                    case .first:
                        systemAudio.toggleStickyInput(device)
                    case .second:
                        systemAudio.selectInput(device)
                    }
                }
        )
        .help(
            sticky
                ? "Double-click to let macOS switch input automatically"
                : "Double-click to keep macOS on this input"
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var soundHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sound")
                .font(.system(size: 14, weight: .semibold))

            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Slider(
                    value: Binding(
                        get: { Double(systemAudio.volume) },
                        set: { systemAudio.setVolume(Float($0)) }
                    ),
                    in: 0...1
                )
                .disabled(!systemAudio.volumeCanBeChanged)
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            if let message = systemAudio.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var outputSection: some View {
        let visibleOutputs = MenuAudioOutputGrouping.visibleOutputs(
            systemAudio.devices,
            selectedID: systemAudio.defaultDeviceID,
            hatorRadioMode: hator.confirmedRadioMode, linked: hator.belongsToCurrentHeadset
        )
        return VStack(alignment: .leading, spacing: 4) {
            Text("Output")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 9)
                .padding(.bottom, 3)

            if systemAudio.devices.isEmpty {
                Text("No output devices")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                ForEach(visibleOutputs) { device in
                    outputDevice(device)
                }
            }
        }
        .padding(.bottom, 6)
    }

    private func outputDevice(_ device: SystemAudioDevice) -> some View {
        let provider = manager.provider(for: device)
        let showsControls =
            systemAudio.defaultDeviceID == device.id && expandedDeviceID == MenuAudioOutputGrouping.rowID(device)
            && (provider?.connectionState == .ready || provider?.providerID == hator.providerID)

        return VStack(alignment: .leading, spacing: 0) {
            outputRow(device)

            VStack(spacing: 0) {
                if let provider, showsControls {
                    providerControls(provider)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .clipped()
        }
    }

    private func outputRow(_ device: SystemAudioDevice) -> some View {
        let selected = systemAudio.defaultDeviceID == device.id
        let provider = manager.provider(for: device)
        let providerReady = provider?.connectionState == .ready || provider?.providerID == hator.providerID
        let expanded = expandedDeviceID == MenuAudioOutputGrouping.rowID(device)

        let displayName = MenuAudioOutputGrouping.displayName(
            device, among: systemAudio.devices
        )

        return Button {
            if provider != nil && selected && providerReady {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expandedDeviceID = expanded ? nil : MenuAudioOutputGrouping.rowID(device)
                }
            } else {
                systemAudio.select(device)
                if providerReady {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        expandedDeviceID = MenuAudioOutputGrouping.rowID(device)
                    }
                }
            }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(selected ? Color.accentColor : Color.secondary.opacity(0.14))
                    Image(systemName: device.iconName)
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? .white : .primary)
                }
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 2) {
                    Text(displayName)
                        .font(.system(size: 14))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let provider, let battery = provider.batteryPercent,
                        provider.providerID != hator.providerID || hator.belongsToCurrentHeadset(device)
                    {
                        HStack(spacing: 4) {
                            Image(systemName: HeadphoneBatterySymbol.name(for: battery))
                            if provider.isCharging == true {
                                Image(systemName: "bolt.fill")
                            }
                            Text("\(battery)%")
                            if let codec = provider.codecName {
                                Text("· \(codec)")
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    }
                }

                Spacer()
                if provider != nil && selected && providerReady {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .padding(.horizontal, 14)
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
    }

    private var bowersWilkinsControls: some View {
        VStack(alignment: .leading, spacing: 0) {
            if controller.capabilities.contains(.noiseControl) {
                menuSection("Noise Control") {
                    modeRow("Off", icon: "person.fill", selected: controller.ancMode == .off) {
                        controller.setANC(.off)
                    }
                    modeRow("Pass-Through", icon: "ear", selected: controller.ancMode == .passThrough) {
                        controller.setANC(.passThrough)
                    }
                    modeRow(
                        "Noise Cancellation", icon: "waveform.badge.minus",
                        selected: controller.ancMode == .noiseCancellation
                    ) {
                        controller.setANC(.noiseCancellation)
                    }
                }
            }

            if controller.capabilities.contains(.spatialAudio) {
                if controller.capabilities.contains(.noiseControl) {
                    Divider().padding(.horizontal, 14)
                }
                menuSection("True Immersion") {
                    modeRow("Off", icon: "wave.3.right.circle", selected: !controller.spatialAudioEnabled) {
                        controller.setSpatialAudio(false)
                    }
                    modeRow(
                        "Focused", icon: "dot.radiowaves.left.and.right",
                        selected: controller.spatialAudioEnabled && controller.spatialAudioPreset == 0
                    ) {
                        selectSpatialAudioPreset(0)
                    }
                    modeRow(
                        "Balanced", icon: "circle.grid.cross",
                        selected: controller.spatialAudioEnabled && controller.spatialAudioPreset == 1
                    ) {
                        selectSpatialAudioPreset(1)
                    }
                    modeRow(
                        "Expanded", icon: "arrow.up.left.and.arrow.down.right",
                        selected: controller.spatialAudioEnabled && controller.spatialAudioPreset == 2
                    ) {
                        selectSpatialAudioPreset(2)
                    }
                }
            }

            if controller.supportsToneControls {
                if controller.capabilities.contains(.noiseControl) || controller.capabilities.contains(.spatialAudio) {
                    Divider().padding(.horizontal, 14)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Bass and Treble")
                        .font(.system(size: 13, weight: .semibold))
                    toneRow(
                        "Bass",
                        value: controller.bassLevel,
                        set: controller.setBassLevel,
                        commit: controller.commitBass
                    )
                    toneRow(
                        "Treble",
                        value: controller.trebleLevel,
                        set: controller.setTrebleLevel,
                        commit: controller.commitTreble
                    )
                }
                .padding(14)
            }

            if controller.capabilities.contains(.wearSensor) || controller.capabilities.contains(.voicePrompts) {
                if controller.capabilities.contains(.noiseControl) || controller.capabilities.contains(.spatialAudio)
                    || controller.supportsToneControls
                {
                    Divider().padding(.horizontal, 14)
                }
                menuSection("Headphone Controls") {
                    if controller.capabilities.contains(.wearSensor) {
                        toggleRow(
                            "Wear sensor",
                            icon: "ear",
                            isOn: controller.wearSensorEnabled,
                            action: controller.setWearSensor
                        )
                    }
                    if controller.capabilities.contains(.voicePrompts) {
                        toggleRow(
                            "Voice prompts",
                            icon: "waveform",
                            isOn: controller.voicePromptsEnabled,
                            action: controller.setVoicePrompts
                        )
                    }
                }
            }
        }
        .background(expandedControlsSurface)
    }

    @ViewBuilder
    private func providerControls(_ provider: any HeadphoneProvider) -> some View {
        if provider.providerID == controller.providerID {
            bowersWilkinsControls
        } else if provider.providerID == sony.providerID {
            sonyControls
        } else if provider.providerID == hator.providerID {
            hatorControls
        }
    }

    private var hatorControls: some View {
        VStack(alignment: .leading, spacing: 0) {
            menuSection("Connection") {
                if hator.hasWiredConnection {
                    HStack {
                        Image(systemName: "cable.connector").frame(width: 22)
                        Text("USB")
                        Spacer()
                        if let output = systemAudio.devices.first(where: { HatorAudioRoute.forDevice($0) == .wiredUSB }),
                            let format = SystemAudioController.outputFormat(for: output) {
                            Text(format).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 14))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 5)
                } else {
                    SelectionPopoverRow(
                        "Wireless mode",
                        value: hator.displayedRadioMode?.title ?? "Unavailable",
                        icon: "antenna.radiowaves.left.and.right",
                        options: HatorRadioMode.allCases,
                        selected: hator.displayedRadioMode,
                        optionTitle: { $0.title },
                        optionEnabled: hator.isRadioModeAvailable,
                        onSelect: hator.setRadioMode
                    )
                    .disabled(!hator.canChangeRadioMode)
                    if let ambiguity = hator.identityAmbiguityMessage {
                        Text(ambiguity)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 6)
                    }
                    if let error = hator.radioSwitchError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 6)
                    }
                }
            }
            if hator.connectionRoute != .none {
                menuSection("Noise Control") {
                    ForEach(hator.supportedNoiseModes.isEmpty ? [.off, .noiseCancellation, .ambient] : hator.supportedNoiseModes) { mode in
                        modeRow(mode.title, icon: mode.icon, selected: hator.noiseMode == mode) {
                            hator.setNoiseMode(mode)
                        }
                        .disabled(!hator.canEdit(.noise))
                        .opacity(hator.canEdit(.noise) ? 1 : 0.45)
                        .help(hator.unavailabilityHint(.noise) ?? "")
                    }
                    hatorAvailabilityNote(.noise)
                }
            }
            if hator.connectionRoute != .none {
                menuSection("Equalizer") {
                    SelectionPopoverRow(
                        "EQ Preset",
                        value: hator.equalizerPresets.first(where: { $0.id == hator.equalizer?.mode })?.title ?? "—",
                        icon: "slider.horizontal.3",
                        options: hator.equalizerPresets,
                        selected: hator.equalizerPresets.first(where: { $0.id == hator.equalizer?.mode }),
                        optionTitle: { $0.title },
                        footer: "Edit the 10-band Custom EQ in HeadBridge Settings",
                        onSelect: { hator.setEqualizerPreset($0.id) }
                    )
                    .disabled(!hator.canEdit(.equalizer))
                    .opacity(hator.canEdit(.equalizer) ? 1 : 0.45)
                    .help(hator.unavailabilityHint(.equalizer) ?? "")
                    hatorAvailabilityNote(.equalizer)
                }
            }
            if hator.connectionRoute != .none {
                menuSection("Spatial Audio") {
                    toggleRow("Spatial Audio", icon: "waveform", isOn: hator.spatialEnabled ?? false, action: hator.setSpatialAudio)
                        .disabled(!hator.canEdit(.spatial))
                        .opacity(hator.canEdit(.spatial) ? 1 : 0.45)
                        .help(hator.unavailabilityHint(.spatial) ?? "Automatically activates silent Bluetooth audio if needed")
                    hatorAvailabilityNote(.spatial)
                    if let error = hator.spatialControlError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 6)
                    }
                }
            }
            if hator.connectionRoute != .none {
                menuSection("Headset Lighting") {
                    toggleRow("RGB lighting", icon: "lightbulb", isOn: hator.rgbEnabled ?? false, action: hator.setRGB)
                        .disabled(!hator.canEdit(.rgb))
                        .opacity(hator.canEdit(.rgb) ? 1 : 0.45)
                        .help(hator.unavailabilityHint(.rgb) ?? "")
                    hatorAvailabilityNote(.rgb)
                }
                menuSection("Microphone") {
                    toggleRow("Mute microphone", icon: "mic.slash", isOn: hator.microphoneMuted ?? false, action: hator.setMicrophoneMuted)
                        .disabled(!hator.canEdit(.microphone))
                        .opacity(hator.canEdit(.microphone) ? 1 : 0.45)
                        .help(hator.unavailabilityHint(.microphone) ?? "")
                    hatorAvailabilityNote(.microphone)
                }
            }
        }
        .background(expandedControlsSurface)
    }

    @ViewBuilder
    private func hatorAvailabilityNote(_ feature: HatorControlFeature) -> some View {
        if let hint = hator.unavailabilityHint(feature) {
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
        }
    }

    private var sonyControls: some View {
        VStack(alignment: .leading, spacing: 0) {
            if sony.capabilities.contains(.noiseControl) || sony.capabilities.contains(.ambientLevel) {
                menuSection("Noise Control") {
                    ForEach(sony.supportedNoiseModes) { mode in
                        modeRow(mode.title, icon: mode.icon, selected: sony.noiseMode == mode) {
                            sony.setNoiseMode(mode)
                        }
                    }
                }
            }

            if sony.noiseMode == .ambient,
                sony.capabilities.contains(.ambientLevel)
            {
                Divider().padding(.horizontal, 14)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Ambient Sound")
                        .font(.system(size: 13, weight: .semibold))
                    HStack {
                        Image(systemName: "ear")
                        Slider(
                            value: Binding(
                                get: { Double(sony.ambientLevel) },
                                set: { sony.setAmbientLevel(Int($0.rounded())) }
                            ),
                            in: 1...20,
                            step: 1
                        )
                        Text("\(sony.ambientLevel)")
                            .monospacedDigit()
                            .frame(width: 24)
                    }
                }
                .padding(14)
            }

            Divider().padding(.horizontal, 14)
            menuSection("Sony Controls") {
                if sony.capabilities.contains(.soundQualityMode) {
                    SelectionPopoverRow(
                        "Sound Quality",
                        value: soundQualityMenuValue,
                        icon: "antenna.radiowaves.left.and.right",
                        options: SonyV1SoundQualityMode.allCases,
                        selected: sony.soundQualityMode,
                        optionTitle: { $0.title },
                        footer: "Current codec: \(sony.codecName ?? "—")",
                        onSelect: sony.setSoundQualityMode
                    )
                }

                if sony.capabilities.contains(.equalizer) {
                    SelectionPopoverRow(
                        "Equalizer",
                        value: sony.equalizerPreset?.title ?? "—",
                        icon: "slider.horizontal.3",
                        options: SonyV1EqualizerPreset.allCases,
                        selected: sony.equalizerPreset,
                        optionTitle: { $0.title },
                        onSelect: sony.setEqualizerPreset
                    )
                }

                if sony.capabilities.contains(.surroundSound) {
                    SelectionPopoverRow(
                        "Surround (VPT)",
                        value: sony.surroundMode?.title ?? "—",
                        icon: "dot.radiowaves.left.and.right",
                        options: SonyV1SurroundMode.allCases,
                        selected: sony.surroundMode,
                        optionTitle: { $0.title },
                        onSelect: sony.setSurroundMode
                    )
                }

                if sony.capabilities.contains(.soundPosition) {
                    SelectionPopoverRow(
                        "Sound Position",
                        value: sony.soundPosition?.title ?? "—",
                        icon: "scope",
                        options: SonyV1SoundPosition.allCases,
                        selected: sony.soundPosition,
                        optionTitle: { $0.title },
                        onSelect: sony.setSoundPosition
                    )
                }

                if sony.capabilities.contains(.audioUpsampling) {
                    toggleRow(
                        "DSEE HX (Auto)",
                        icon: "waveform.path.ecg",
                        isOn: sony.dseeEnabled ?? false,
                        action: sony.setDSEEEnabled
                    )
                }

                if sony.capabilities.contains(.touchSensor) {
                    toggleRow(
                        "Touch Sensor",
                        icon: "hand.tap",
                        isOn: sony.touchSensorEnabled ?? true,
                        action: sony.setTouchSensorEnabled
                    )
                }

                if sony.capabilities.contains(.automaticPowerOff) {
                    SelectionPopoverRow(
                        "Automatic Power Off",
                        value: sony.automaticPowerOff?.title ?? "—",
                        icon: "timer",
                        options: SonyV1AutomaticPowerOff.allCases,
                        selected: sony.automaticPowerOff,
                        optionTitle: { $0.title },
                        onSelect: sony.setAutomaticPowerOff
                    )
                }

                if sony.capabilities.contains(.noiseOptimizer) {
                    actionRow(
                        sony.optimizerStatus?.isRunning == true ? "Cancel NC Optimizer" : "Run NC Optimizer…",
                        icon: "waveform.badge.magnifyingglass"
                    ) {
                        sony.setOptimizerRunning(sony.optimizerStatus?.isRunning != true)
                    }
                }

                toggleRow(
                    "Sync volume with macOS",
                    icon: "speaker.wave.2.fill",
                    isOn: settings.volumeSynchronizationEnabled(for: sony.providerID),
                    action: {
                        settings.setVolumeSynchronizationEnabled($0, for: sony.providerID)
                    }
                )
            }
        }
        .background(expandedControlsSurface)
    }

    private var soundQualityMenuValue: String {
        switch sony.soundQualityMode {
        case .prioritizeSoundQuality: "Quality"
        case .prioritizeStableConnection: "Stable"
        case nil: "—"
        }
    }

    private var expandedControlsSurface: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035))
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.black.opacity(colorScheme == .dark ? 0.30 : 0.16))
                        .frame(height: 0.5)
                    Rectangle()
                        .fill(Color.white.opacity(colorScheme == .dark ? 0.10 : 0.65))
                        .frame(height: 0.5)
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.white.opacity(colorScheme == .dark ? 0.08 : 0.55))
                        .frame(height: 0.5)
                    Rectangle()
                        .fill(Color.black.opacity(colorScheme == .dark ? 0.32 : 0.14))
                        .frame(height: 0.5)
                }
            }
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.10),
                radius: 3,
                y: -1
            )
    }

    private func selectSpatialAudioPreset(_ preset: Int) {
        if !controller.spatialAudioEnabled {
            controller.setSpatialAudio(true)
        }
        controller.setSpatialAudioPreset(preset)
    }

    private var activeProvider: (any HeadphoneProvider)? {
        manager.activeProvider(systemAudio: systemAudio)
    }

    @ViewBuilder
    private func connectionSection(_ provider: any HeadphoneProvider) -> some View {
        Group {
            if provider.connectionState.isConnecting {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Connecting…")
                        .font(.system(size: 13))
                }
                .frame(maxWidth: .infinity)
                .padding(14)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("\(provider.vendorName) controls")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Text(provider.connectionState.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if provider.providerID == controller.providerID && !controller.peripherals.isEmpty {
                        Picker("Headphones", selection: $controller.selectedPeripheralID) {
                            Text("Select headphones…").tag(nil as UUID?)
                            ForEach(controller.peripherals) { peripheral in
                                Text(peripheral.name)
                                    .tag(Optional(peripheral.id))
                            }
                        }
                        .labelsHidden()
                    }

                    if provider.providerID == controller.providerID {
                        HStack {
                            Button("Scan") { controller.startScanning() }
                            Button("Connect") { controller.connectSelected() }
                                .buttonStyle(.borderedProminent)
                                .disabled(controller.selectedPeripheralID == nil)
                        }
                    } else if provider.providerID == sony.providerID {
                        ForEach(sony.devices) { device in
                            Button("Connect \(device.name)") { sony.connect(to: device) }
                                .buttonStyle(.borderedProminent)
                        }
                        Button("Refresh paired devices") { sony.refreshDevices() }
                    }
                }
                .font(.system(size: 13))
                .padding(14)
            }
        }
    }

    private func menuSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 3)
            content()
        }
        .padding(.bottom, 8)
    }

    private func toneRow(
        _ title: String,
        value: Int,
        set: @escaping (Int) -> Void,
        commit: @escaping () -> Void
    ) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .frame(width: 44, alignment: .leading)
            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { set(Int($0.rounded())) }
                ),
                in: -60...60,
                step: 1,
                onEditingChanged: { editing in if !editing { commit() } }
            )
            Text(String(format: "%+d", value))
                .monospacedDigit()
                .frame(width: 34, alignment: .trailing)
        }
    }

    private func modeRow(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if selected {
                        Image(systemName: "checkmark")
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 18)

                Image(systemName: icon)
                    .font(.system(size: 13))
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 14))
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
        }
        .buttonStyle(.plain)
    }

    private func toggleRow(_ title: String, icon: String, isOn: Bool, action: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .frame(width: 22)
            Text(title)
                .font(.system(size: 14))
            Spacer()
            Toggle("", isOn: Binding(get: { isOn }, set: action))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
    }

    private func actionRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 14))
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        HStack {
            Button("HeadBridge Settings…") {
                if !HeadBridgeWindowCoordinator.focusSettingsWindow() {
                    openWindow(id: "settings")
                    DispatchQueue.main.async {
                        _ = HeadBridgeWindowCoordinator.focusSettingsWindow()
                    }
                }
            }
            Spacer()
            Button("Refresh") {
                systemAudio.refresh()
                manager.refreshAll()
            }
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .font(.system(size: 13))
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// Hands the menu-bar window to the view so key-window notifications and
/// key events can be matched against it.
private struct MenuWindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> WindowReportingView {
        let view = WindowReportingView()
        view.onWindowChange = { newWindow in
            DispatchQueue.main.async {
                if window !== newWindow { window = newWindow }
            }
        }
        return view
    }

    func updateNSView(_ view: WindowReportingView, context: Context) {}

    final class WindowReportingView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
        }
    }
}

private struct PopoverContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The menu-bar window does not always follow the content when a device's
/// controls expand, which leaves the content centred and clipped at both
/// ends. Keep the window as tall as the content, anchored to its top edge.
private struct PopoverWindowHeightSync: NSViewRepresentable {
    let contentHeight: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let contentHeight = contentHeight
        DispatchQueue.main.async {
            guard let window = view.window, contentHeight > 0 else { return }
            let chrome = window.frame.height - window.contentLayoutRect.height
            var target = contentHeight + chrome
            if let visible = window.screen?.visibleFrame {
                target = min(target, window.frame.maxY - visible.minY)
            }
            guard abs(window.frame.height - target) > 0.5 else { return }
            var frame = window.frame
            frame.origin.y = frame.maxY - target
            frame.size.height = target
            window.setFrame(frame, display: true)
        }
    }
}

private struct SelectionPopoverRow<Option: Identifiable & Equatable>: View {
    let title: String
    let value: String
    let icon: String
    let options: [Option]
    let selected: Option?
    let optionTitle: (Option) -> String
    let optionEnabled: (Option) -> Bool
    let footer: String?
    let onSelect: (Option) -> Void

    @State private var isPresented = false

    init(
        _ title: String,
        value: String,
        icon: String,
        options: [Option],
        selected: Option?,
        optionTitle: @escaping (Option) -> String,
        optionEnabled: @escaping (Option) -> Bool = { _ in true },
        footer: String? = nil,
        onSelect: @escaping (Option) -> Void
    ) {
        self.title = title
        self.value = value
        self.icon = icon
        self.options = options
        self.selected = selected
        self.optionTitle = optionTitle
        self.optionEnabled = optionEnabled
        self.footer = footer
        self.onSelect = onSelect
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 14))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(value)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(options) { option in
                    Button {
                        onSelect(option)
                        isPresented = false
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .semibold))
                                .opacity(selected == option ? 1 : 0)
                                .frame(width: 14)
                            Text(optionTitle(option))
                                .font(.system(size: 13))
                            Spacer(minLength: 12)
                        }
                        .contentShape(Rectangle())
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .disabled(!optionEnabled(option))
                }

                if let footer {
                    Divider().padding(.vertical, 4)
                    Text(footer)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.bottom, 4)
                }
            }
            .padding(7)
            .frame(minWidth: 210)
        }
    }
}
