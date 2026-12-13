import SwiftUI

struct Theme {
    let redMode: Bool
    var accent: Color { redMode ? Color(red: 0.85, green: 0, blue: 0) : .yellow }
    var primary: Color { redMode ? Color(red: 0.7, green: 0, blue: 0) : .white }
    var secondary: Color { redMode ? Color(red: 0.4, green: 0, blue: 0) : .gray }
}

struct ContentView: View {
    @StateObject private var camera = CameraController()
    @StateObject private var intervalometer = Intervalometer()
    @StateObject private var level = LevelMonitor()
    @StateObject private var cardStore = CardStore()
    @State private var showCards = false
    @AppStorage("redMode") private var redMode = false
    @AppStorage("showGrid") private var showGrid = false
    @AppStorage("showLevel") private var showLevel = true
    @AppStorage("showHistogram") private var showHistogram = true
    @AppStorage("peaking") private var peaking = false
    @AppStorage("clippingWarning") private var clippingWarning = false
    @AppStorage("dimScreen") private var dimScreen = false
    @State private var showHistogramGuide = false
    @State private var brightnessBeforeDimming: CGFloat?
    @State private var selectedSetting: CameraSetting = .shutter
    @State private var showIntervalometer = false
    @State private var showSettings = false
    @State private var showPresets = false
    @State private var tapPoint: CGPoint?
    @State private var pinchStartZoom: CGFloat?
    @State private var burstTask: Task<Void, Never>?
    @State private var burstCount = 0
    /// The shutter button is held down; after a moment that starts a burst.
    @State private var shutterDown = false
    @State private var holdTask: Task<Void, Never>?
    /// Landscape: the dial along the bottom of the preview, tucked away by tapping the selected setting again.
    @State private var dialHidden = false
    @State private var lastCrash: String? = Diagnostics.takeLastCrash()
    /// How far the screen is turned from portrait, in degrees clockwise (for the level).
    @State private var interfaceRotation: Double = 0

    private var theme: Theme { Theme(redMode: redMode) }

    private var keepAwake: Bool {
        let shooting = intervalometer.isRunning || camera.isStacking || camera.lightningArmed || burstTask != nil
        let waiting = camera.timerRemaining != nil || camera.findingStarFocus
        let processing = camera.finishingCount > 0 || camera.rawStackStatus != nil
        return shooting || waiting || processing
    }

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                if camera.permissionDenied {
                    Text("Camera access is off.\nTurn it on in Settings → Privacy & Security → Camera.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(theme.primary)
                        .padding()
                } else if landscape {
                    landscapeLayout(in: geometry.size)
                } else {
                    portraitLayout
                }
            }
            .onChange(of: landscape) { _, _ in updateInterfaceRotation() }
        }
        .tint(theme.accent)
        .onAppear {
            updateInterfaceRotation()
            camera.start()
            level.start()
            updateOverlays()
        }
        .onChange(of: peaking) { _, _ in updateOverlays() }
        .onChange(of: clippingWarning) { _, _ in updateOverlays() }
        .onChange(of: redMode) { _, _ in updateOverlays() }
        .onChange(of: intervalometer.isRunning) { _, running in dimForIntervalometer(running) }
        .onChange(of: keepAwake) { _, awake in UIApplication.shared.isIdleTimerDisabled = awake }
        .sheet(isPresented: $showIntervalometer) {
            IntervalometerView(intervalometer: intervalometer, camera: camera, theme: theme)
                .presentationDetents([.medium])
                .presentationBackground(.black)
        }
        .alert("CamerApp crashed last time", isPresented: Binding(get: { lastCrash != nil },
                                                                  set: { if !$0 { lastCrash = nil } })) {
            Button("Copy details") { UIPasteboard.general.string = lastCrash }
            Button("OK", role: .cancel) {}
        } message: {
            Text((lastCrash ?? "") + "\n\nTap Copy details and paste it to Claude.")
        }
        .sheet(isPresented: $showHistogramGuide) {
            HistogramGuide(theme: theme)
                .presentationBackground(.black)
        }
        .sheet(isPresented: $showPresets) {
            PresetsSheet(camera: camera, theme: theme)
                .presentationBackground(.black)
        }
        .sheet(isPresented: $showCards) {
            CardHolderView(store: cardStore, theme: theme)
                .presentationBackground(.black)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(camera: camera, theme: theme, showGrid: $showGrid, showLevel: $showLevel,
                          showHistogram: $showHistogram, peaking: $peaking, clippingWarning: $clippingWarning,
                          dimScreen: $dimScreen)
                .presentationBackground(.black)
        }
    }

    private var portraitLayout: some View {
        VStack(spacing: 8) {
            topBar
            statusLine
            preview(aspectRatio: 3.0 / 4.0, statusInside: false) { EmptyView() }
            MeterRow(camera: camera, theme: theme)
            SettingsPanel(camera: camera, selected: $selectedSetting, theme: theme)
            HStack(spacing: 12) {
                modesButton()
                Spacer()
                ForEach(camera.lenses) { lensButton($0) }
                Spacer()
                cardsButton()
            }
            HStack(spacing: 4) {
                thumbnailButton
                intervalometerButton()
                Spacer()
                shutterButton(size: 74)
                Spacer()
                selfTimerButton()
                lockButton()
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    /// Landscape: the preview fills the height of the screen. Tools run down the left; the settings,
    /// lenses and shutter sit on the right under your thumb, like a camera grip; the dial for the
    /// selected setting runs along the bottom of the preview.
    private func landscapeLayout(in size: CGSize) -> some View {
        let spacing: CGFloat = 8
        let toolsWidth: CGFloat = 50
        let minimumPanel: CGFloat = 150
        let previewWidth = max(160, min(size.height * 4 / 3, size.width - toolsWidth - minimumPanel - 2 * spacing))
        let panelWidth = max(minimumPanel, size.width - toolsWidth - previewWidth - 2 * spacing)
        return HStack(spacing: spacing) {
            landscapeTools
                .frame(width: toolsWidth)
            preview(aspectRatio: 4.0 / 3.0, statusInside: true) {
                if !dialHidden {
                    SettingDial(camera: camera, setting: selectedSetting, theme: theme)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                        .padding(6)
                }
            }
            .frame(width: previewWidth)
            landscapePanel
                .frame(width: panelWidth)
        }
        .frame(width: size.width, height: size.height)
    }

    private var landscapeTools: some View {
        VStack(spacing: 2) {
            modesButton(compact: true)
            cardsButton(compact: true)
            Spacer(minLength: 4)
            toolIcons
            Spacer(minLength: 4)
            selfTimerButton(size: 40)
            intervalometerButton(size: 40)
            lockButton(size: 40)
        }
        .padding(.vertical, 6)
        .foregroundStyle(theme.primary)
    }

    private var landscapePanel: some View {
        VStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    formatChip
                    megapixelChip
                    stackChip
                }
                VStack(spacing: 5) {
                    HStack(spacing: 5) {
                        formatChip
                        megapixelChip
                    }
                    stackChip
                }
            }
            MeterRow(camera: camera, theme: theme, compact: true)
            SettingSelector(camera: camera, selected: selectedSetting, theme: theme, vertical: true) { setting in
                if setting == selectedSetting {
                    dialHidden.toggle()
                } else {
                    selectedSetting = setting
                    dialHidden = false
                }
            }
            HStack(spacing: 6) {
                ForEach(camera.lenses) { lensButton($0, size: 32) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                thumbnailButton
                Spacer(minLength: 4)
                shutterButton(size: 68)
            }
        }
        .padding(.vertical, 6)
        .lineLimit(1)
        .foregroundStyle(theme.primary)
    }

    private func updateInterfaceRotation() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        switch scene?.interfaceOrientation {
        case .landscapeLeft: interfaceRotation = 90
        case .landscapeRight: interfaceRotation = -90
        case .portraitUpsideDown: interfaceRotation = 180
        default: interfaceRotation = 0
        }
    }

    private func updateOverlays() {
        camera.setOverlays(peaking: peaking, clipping: clippingWarning, redMode: redMode)
    }

    /// Long intervalometer sessions: dim the screen to save battery (and your night vision).
    private func dimForIntervalometer(_ running: Bool) {
        guard let screen = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.screen else { return }
        if running && dimScreen {
            brightnessBeforeDimming = screen.brightness
            screen.brightness = 0.05
        } else if let previous = brightnessBeforeDimming {
            screen.brightness = previous
            brightnessBeforeDimming = nil
        }
    }

    /// A tap takes a picture; holding the shutter for a moment shoots a burst until you let go.
    private func shutterTouch(pressed: Bool, cancelled: Bool) {
        if pressed {
            shutterDown = true
            holdTask?.cancel()
            holdTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled, shutterDown else { return }
                startBurst()
            }
            return
        }
        guard shutterDown else { return }
        shutterDown = false
        holdTask?.cancel()
        holdTask = nil
        if burstTask != nil {
            stopBurst()
        } else if !cancelled {
            shutter()
        }
    }

    private func startBurst() {
        // With a long shutter a hold is just a press: a burst would end the exposure on release.
        guard burstTask == nil, !intervalometer.isRunning, !camera.isStacking, camera.timerRemaining == nil,
              !camera.findingStarFocus, !camera.isLongExposure else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        burstCount = 0
        burstTask = Task { @MainActor in
            while !Task.isCancelled {
                let ok = await camera.takePictureAsync()
                if !ok { break }
                burstCount += 1
            }
        }
    }

    private func stopBurst() {
        guard let task = burstTask else { return }
        task.cancel()
        burstTask = nil
        // Releasing during a stacked exposure ends it and keeps what was collected.
        if camera.isStacking { camera.finishStack() }
        if burstCount > 0 { camera.show("Burst: \(burstCount) shots") }
    }

    /// Shutter button, volume buttons and Camera Control.
    private func shutter() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if intervalometer.isRunning {
            intervalometer.stop()
            if camera.isStacking { camera.finishStack() }
            return
        }
        camera.shutterPressed()
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 6) {
            formatChip
            megapixelChip
            stackChip
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                toolIcons
            }
        }
        .lineLimit(1)
        .foregroundStyle(theme.primary)
    }

    private var formatChip: some View {
        chip(camera.format.rawValue) {
            let options = OutputFormat.allCases.filter { format in
                switch format {
                case .heif: return true
                case .proRAW: return camera.proRAWSupported
                case .raw, .rawPlusHEIF: return camera.rawSupported
                }
            }
            if let i = options.firstIndex(of: camera.format) {
                camera.format = options[(i + 1) % options.count]
            }
        }
        .opacity(blendedLongExposure ? 0.4 : 1)
    }

    @ViewBuilder private var megapixelChip: some View {
        if camera.availableMegapixels.count > 1 {
            chip("\(camera.outputMegapixels)MP") {
                let choices = camera.availableMegapixels
                let i = choices.firstIndex(of: camera.outputMegapixels) ?? 0
                camera.preferredMegapixels = choices[(i + 1) % choices.count]
                if !camera.exposureAllowsHighResolution {
                    camera.show("48 MP only works at 1/15 s or faster. Longer shots are 12 MP")
                } else if camera.lastMessage == nil || !camera.lastMessage!.contains("ProRAW") {
                    camera.show("Photo size \(camera.outputMegapixels) MP \(camera.format.rawValue)")
                }
            }
            .opacity(blendedLongExposure ? 0.4 : 1)
        }
    }

    private var stackChip: some View {
        chip(camera.stackMode == .rawFrames ? camera.rawBlend.shortName : camera.stackMode.shortName) {
            let modes = StackMode.allCases
            if let i = modes.firstIndex(of: camera.stackMode) {
                camera.stackMode = modes[(i + 1) % modes.count]
                camera.show("Long exposures: \(camera.stackMode.rawValue)")
            }
        }
    }

    /// Lightning trigger, focus peaking, magnifier, red night mode and settings.
    @ViewBuilder private var toolIcons: some View {
        iconButton(camera.lightningArmed ? "bolt.fill" : "bolt", active: camera.lightningArmed) {
            camera.setLightning(!camera.lightningArmed)
        }
        .disabled(camera.isStacking)
        iconButton("scope", active: peaking) { peaking.toggle() }
        iconButton("plus.magnifyingglass", active: camera.magnifierOn) {
            camera.setMagnifier(!camera.magnifierOn)
        }
        iconButton(redMode ? "eye.fill" : "eye", active: redMode) { redMode.toggle() }
        iconButton("gearshape", active: false) { showSettings = true }
    }

    /// Blended long exposures are always HEIF from the video stream, so the format and size chips don't apply.
    private var blendedLongExposure: Bool {
        camera.isLongExposure && camera.stackMode != .rawFrames
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.caption2, design: .monospaced).bold())
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .overlay(Capsule().stroke(theme.primary, lineWidth: 1))
        }
    }

    private func iconButton(_ symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .frame(width: 30, height: 30)
        }
        .foregroundStyle(active ? theme.accent : theme.primary)
    }

    /// Everything the camera is telling you, as one line of text and its colour.
    private var currentStatus: (text: String, color: Color) {
        let parts = [statusText, camera.focusSearchStatus, camera.rawStackStatus, camera.finishingStatus,
                     camera.lastMessage].compactMap { $0 }
        if parts.isEmpty {
            // When nothing else is happening, exposure advice beats battery/storage info.
            if let hint = camera.shootingHint { return (hint, theme.accent) }
            return (camera.deviceStatus.isEmpty ? " " : camera.deviceStatus, theme.secondary)
        }
        return (parts.joined(separator: "  ·  "), camera.lastMessage != nil ? theme.accent : theme.primary)
    }

    /// One line under the top bar (portrait).
    private var statusLine: some View {
        let status = currentStatus
        return Text(status.text)
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(status.color)
            .frame(maxWidth: .infinity)
            .frame(height: 16)
    }

    /// The same line on a dark capsule at the top of the preview (landscape).
    @ViewBuilder private var statusBadge: some View {
        let status = currentStatus
        if !status.text.trimmingCharacters(in: .whitespaces).isEmpty {
            Text(status.text)
                .font(.caption.monospacedDigit())
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(status.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.55), in: Capsule())
                .padding(.top, 6)
                .padding(.horizontal, 8)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Preview

    /// The live view with its overlays. `statusInside` puts the status line on the preview itself
    /// (landscape); `bottom` is shown along its bottom edge.
    private func preview<Bottom: View>(aspectRatio: CGFloat, statusInside: Bool,
                                       @ViewBuilder bottom: () -> Bottom) -> some View {
        let topInset: CGFloat = statusInside ? 32 : 8
        let bottomContent = bottom()
        return ZStack {
            CameraPreview(camera: camera, redMode: redMode, onShutterEvent: shutter)
                .onTapGesture { location in
                    // No focus square when focus is locked (long exposure, star focus search).
                    guard camera.focus(atLayerPoint: location) else { return }
                    tapPoint = location
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        if tapPoint == location { tapPoint = nil }
                    }
                }
                .onLongPressGesture(minimumDuration: 0.6) {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    camera.toggleAEAFLock()
                }
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            let start = pinchStartZoom ?? camera.zoomFactor
                            pinchStartZoom = start
                            camera.setZoom(start * value.magnification)
                        }
                        .onEnded { _ in pinchStartZoom = nil }
                )

            Group {
                if peaking || clippingWarning, let image = camera.overlayImage {
                    Image(decorative: image, scale: 1)
                        .resizable()
                }
                if showGrid {
                    GridOverlay(color: theme.primary.opacity(0.35))
                }
                if showLevel {
                    LevelOverlay(level: level, theme: theme, interfaceRotation: interfaceRotation)
                }
                if let point = tapPoint {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(theme.accent, lineWidth: 1.5)
                        .frame(width: 70, height: 70)
                        .position(point)
                }
            }
            .allowsHitTesting(false)
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .overlay(alignment: .top) {
            if statusInside { statusBadge }
        }
        .overlay(alignment: .topLeading) {
            if showHistogram && !camera.histogram.bins.isEmpty {
                Button {
                    showHistogramGuide = true
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HistogramView(bins: camera.histogram.bins, color: theme.primary)
                        ExposureCheck(verdict: camera.histogram.verdict, theme: theme)
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, topInset)
                .padding(.leading, 8)
            }
        }
        .overlay(alignment: .topTrailing) {
            if camera.zoomFactor > 1.01 {
                Button {
                    camera.setZoom(1)
                } label: {
                    Text(String(format: "%.1f×", camera.zoomFactor))
                        .font(.caption.bold().monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.6), in: Capsule())
                }
                .foregroundStyle(theme.accent)
                .padding(.top, topInset)
                .padding(.trailing, 8)
            }
        }
        .overlay(alignment: .bottom) {
            bottomContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var statusText: String? {
        if let remaining = camera.timerRemaining {
            return "Self-timer \(remaining)"
        }
        if camera.isStacking {
            let elapsed = Double(camera.stackFrames) * camera.stackSubExposure
            if let target = camera.stackFrameTarget {
                if camera.stackFrames >= target { return "Processing…" }
                let total = Double(target) * camera.stackSubExposure
                return String(format: "Exposing %.0f / %.0fs", elapsed, total)
            }
            return String(format: "BULB %.0fs · press shutter to end", elapsed)
        }
        if burstTask != nil {
            return "Burst · \(burstCount) shots"
        }
        if intervalometer.isRunning {
            return intervalometer.statusText
        }
        if camera.lightningArmed {
            return "Watching for lightning · \(camera.lightningCount) caught"
        }
        return nil
    }

    // MARK: - Buttons

    private func modesButton(compact: Bool = false) -> some View {
        Button {
            showPresets = true
        } label: {
            Text("MODES")
                .font(.system(.caption2, design: .monospaced).bold())
                .fixedSize()
                .frame(width: compact ? 46 : 56, height: compact ? 28 : 32)
                .overlay(Capsule().stroke(theme.primary, lineWidth: 1))
        }
        .foregroundStyle(theme.primary)
    }

    /// The SD card case: what's in each camera, which cards are empty or full.
    private func cardsButton(compact: Bool = false) -> some View {
        Button {
            showCards = true
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "sdcard")
                Text("SD")
            }
            .font(.system(.caption2, design: .monospaced).bold())
            .fixedSize()
            .frame(width: compact ? 46 : 56, height: compact ? 28 : 32)
            .overlay(Capsule().stroke(theme.primary, lineWidth: 1))
        }
        .foregroundStyle(theme.primary)
        .accessibilityLabel("SD cards")
    }

    private func lensButton(_ lens: LensOption, size: CGFloat = 44) -> some View {
        Button {
            camera.selectLens(lens.id)
        } label: {
            Group {
                if lens.name == "Front" {
                    Image(systemName: "person.crop.circle")
                } else {
                    Text(lens.name)
                        .minimumScaleFactor(0.7)
                }
            }
            .font(.footnote.bold())
            .frame(width: size, height: size)
            .background(Circle().fill(Color.white.opacity(0.12)))
        }
        .foregroundStyle(lens.id == camera.currentLensID ? theme.accent : theme.primary)
    }

    private func intervalometerButton(size: CGFloat = 48) -> some View {
        Button {
            showIntervalometer = true
        } label: {
            Image(systemName: "timelapse")
                .font(size < 48 ? .title3 : .title2)
                .frame(width: size, height: size)
        }
        .foregroundStyle(intervalometer.isRunning ? theme.accent : theme.primary)
    }

    private func selfTimerButton(size: CGFloat = 48) -> some View {
        Button {
            let options = [0, 2, 10]
            let i = options.firstIndex(of: camera.selfTimerSeconds) ?? 0
            camera.selfTimerSeconds = options[(i + 1) % options.count]
            camera.show(camera.selfTimerSeconds == 0 ? "Self-timer off" : "Self-timer \(camera.selfTimerSeconds)s")
        } label: {
            VStack(spacing: 0) {
                Image(systemName: "timer").font(size < 48 ? .title3 : .title2)
                if camera.selfTimerSeconds > 0 {
                    Text("\(camera.selfTimerSeconds)s").font(.caption2.bold())
                }
            }
            .frame(width: size, height: size)
        }
        .foregroundStyle(camera.selfTimerSeconds > 0 ? theme.accent : theme.primary)
    }

    /// Last photo; tap to open the Photos app.
    private var thumbnailButton: some View {
        Button {
            if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
        } label: {
            Group {
                if let thumbnail = camera.lastThumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo.on.rectangle")
                        .font(.title3)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.primary.opacity(0.5), lineWidth: 1))
            .frame(width: 48, height: 48)
        }
        .foregroundStyle(theme.primary)
    }

    /// AE/AF lock (also: long-press the preview).
    private func lockButton(size: CGFloat = 48) -> some View {
        Button {
            camera.toggleAEAFLock()
        } label: {
            VStack(spacing: 0) {
                Image(systemName: camera.aeafLocked ? "lock.fill" : "lock.open")
                    .font(.title3)
                Text("AE/AF").font(.system(size: 8, weight: .bold))
            }
            .frame(width: size, height: size)
        }
        .foregroundStyle(camera.aeafLocked ? theme.accent : theme.primary)
    }

    private var stackProgress: Double {
        guard camera.isStacking, let target = camera.stackFrameTarget, target > 0 else { return 0 }
        return min(1, Double(camera.stackFrames) / Double(target))
    }

    /// Tap to shoot; hold to shoot a burst until you let go.
    private func shutterButton(size: CGFloat) -> some View {
        let inner = size * 0.81
        return ZStack {
            Circle()
                .stroke(theme.primary.opacity(camera.isStacking ? 0.3 : 1), lineWidth: 4)
            if camera.isStacking {
                Circle()
                    .trim(from: 0, to: camera.stackFrameTarget == nil ? 1 : stackProgress)
                    .stroke(theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if camera.isStacking || intervalometer.isRunning {
                RoundedRectangle(cornerRadius: 6)
                    .fill(theme.accent)
                    .frame(width: size * 0.38, height: size * 0.38)
            } else if let remaining = camera.timerRemaining {
                Text("\(remaining)")
                    .font(.title.bold().monospacedDigit())
                    .foregroundStyle(theme.accent)
            } else {
                Circle()
                    .fill(shutterDown || camera.isCapturing || burstTask != nil
                          ? theme.secondary
                          : (camera.isLongExposure ? theme.accent : theme.primary))
                    .frame(width: inner, height: inner)
            }
        }
        .frame(width: size, height: size)
        .overlay(PressTracker { pressed, cancelled in shutterTouch(pressed: pressed, cancelled: cancelled) })
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Shutter")
        .accessibilityAction { shutter() }
    }
}
