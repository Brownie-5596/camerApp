import SwiftUI
import UIKit

enum CameraSetting: String, CaseIterable, Identifiable {
    case iso = "ISO"
    case shutter = "SHUTTER"
    case ev = "EV"
    case focus = "FOCUS"
    case whiteBalance = "WB"
    var id: String { rawValue }
}

/// The exposure "dials": pick a setting, then turn it with the slider.
struct SettingsPanel: View {
    @ObservedObject var camera: CameraController
    @Binding var selected: CameraSetting
    let theme: Theme

    var body: some View {
        VStack(spacing: 10) {
            SettingSelector(camera: camera, selected: selected, theme: theme) { selected = $0 }
            SettingDial(camera: camera, setting: selected, theme: theme)
        }
    }
}

/// The five settings with their current values. Tap one to put it on the dial.
struct SettingSelector: View {
    @ObservedObject var camera: CameraController
    let selected: CameraSetting
    let theme: Theme
    /// A column of rows (landscape side panel) instead of a single row.
    var vertical = false
    let onSelect: (CameraSetting) -> Void

    var body: some View {
        if vertical {
            VStack(spacing: 2) {
                ForEach(CameraSetting.allCases) { setting in
                    Button {
                        onSelect(setting)
                    } label: {
                        HStack(spacing: 4) {
                            Text(setting.rawValue)
                                .font(.caption2)
                            Spacer(minLength: 2)
                            Text(valueText(setting))
                                .font(.system(.footnote, design: .monospaced).bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(selected == setting ? theme.accent : Color.clear, lineWidth: 1)
                        )
                    }
                    .foregroundStyle(selected == setting ? theme.accent : theme.primary)
                }
            }
        } else {
            HStack(spacing: 4) {
                ForEach(CameraSetting.allCases) { setting in
                    Button {
                        onSelect(setting)
                    } label: {
                        VStack(spacing: 2) {
                            Text(setting.rawValue)
                                .font(.caption2)
                            Text(valueText(setting))
                                .font(.system(.footnote, design: .monospaced).bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(selected == setting ? theme.accent : Color.clear, lineWidth: 1)
                        )
                    }
                    .foregroundStyle(selected == setting ? theme.accent : theme.primary)
                }
            }
        }
    }

    private func valueText(_ setting: CameraSetting) -> String {
        switch setting {
        case .iso:
            return (camera.autoISO ? "A " : "") + Stops.whole(camera.iso)
        case .shutter:
            if camera.autoShutter { return "A " + Stops.shutterLabel(camera.exposureSeconds) }
            return camera.bulb ? "BULB" : Stops.shutterLabel(camera.exposureSeconds)
        case .ev:
            return Stops.evLabel(camera.evBias)
        case .focus:
            return camera.autoFocus ? "AF" : String(format: "%.2f", camera.lensPosition)
        case .whiteBalance:
            return (camera.autoWhiteBalance ? "A " : "") + Stops.whole(camera.whiteBalanceKelvin) + "K"
        }
    }
}

/// The control for one setting: AUTO / MANUAL (or RESET) and a slider that clicks through the stops.
struct SettingDial: View {
    @ObservedObject var camera: CameraController
    let setting: CameraSetting
    let theme: Theme

    var body: some View {
        HStack(spacing: 12) {
            Button {
                modeAction()
            } label: {
                Text(modeTitle)
                    .font(.caption.bold())
                    .frame(width: 64)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(modeHighlighted ? theme.accent.opacity(0.25) : Color.white.opacity(0.08)))
            }
            .foregroundStyle(modeHighlighted ? theme.accent : theme.primary)

            dial
        }
    }

    private var modeTitle: String {
        switch setting {
        case .iso: return camera.autoISO ? "AUTO" : "MANUAL"
        case .shutter: return camera.autoShutter ? "AUTO" : "MANUAL"
        case .ev: return "RESET"
        case .focus: return camera.autoFocus ? "AF" : "MF"
        case .whiteBalance: return camera.autoWhiteBalance ? "AWB" : "MANUAL"
        }
    }

    private var modeHighlighted: Bool {
        switch setting {
        case .iso: return camera.autoISO
        case .shutter: return camera.autoShutter
        case .ev: return camera.evBias != 0
        case .focus: return camera.autoFocus
        case .whiteBalance: return camera.autoWhiteBalance
        }
    }

    private func modeAction() {
        switch setting {
        case .iso: camera.setAutoISO(!camera.autoISO)
        case .shutter: camera.setAutoShutter(!camera.autoShutter)
        case .ev: camera.setEVBias(0)
        case .focus: camera.setAutoFocus(!camera.autoFocus)
        case .whiteBalance: camera.setAutoWhiteBalance(!camera.autoWhiteBalance)
        }
    }

    @ViewBuilder
    private var dial: some View {
        switch setting {
        case .iso:
            StepSlider(count: camera.isoStops.count,
                       index: Stops.nearestIndex(of: camera.iso, in: camera.isoStops)) {
                camera.setISOIndex($0)
            }
        case .shutter:
            StepSlider(count: camera.shutterStops.count,
                       index: Stops.nearestIndex(of: camera.exposureSeconds, bulb: camera.bulb && !camera.autoShutter,
                                                 in: camera.shutterStops)) {
                camera.setShutterIndex($0)
            }
        case .ev:
            StepSlider(count: Stops.evBias.count,
                       index: Stops.nearestIndex(ofEV: camera.evBias)) {
                camera.setEVBias(Stops.evBias[$0])
            }
        case .focus:
            HStack(spacing: 6) {
                Image(systemName: "camera.macro").font(.caption)
                Slider(value: Binding(get: { Double(camera.lensPosition) },
                                      set: { camera.setLensPosition(Float($0)) }),
                       in: 0...1)
                Image(systemName: "mountain.2").font(.caption)
                // Tap: jump to the saved star focus. Long-press: save the current focus as star focus.
                Text("★")
                    .font(.callout.bold())
                    .foregroundStyle(camera.starFocus == nil ? theme.secondary : theme.accent)
                    .frame(width: 30, height: 28)
                    .contentShape(Rectangle())
                    .onTapGesture { camera.useStarFocus() }
                    .onLongPressGesture(minimumDuration: 0.6) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        camera.saveStarFocus()
                    }
                    .accessibilityLabel("Star focus")
                // Automatic star focus: sweeps the focus and keeps the sharpest stars.
                Button {
                    if camera.findingStarFocus {
                        camera.cancelStarFocusSearch()
                    } else {
                        camera.findStarFocus()
                    }
                } label: {
                    Text(camera.findingStarFocus ? "STOP" : "FIND")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .overlay(Capsule().stroke(theme.accent, lineWidth: 1))
                }
                .foregroundStyle(theme.accent)
            }
            .foregroundStyle(theme.secondary)
        case .whiteBalance:
            Slider(value: Binding(get: { Double(min(max(camera.whiteBalanceKelvin, 2000), 10000)) },
                                  set: { camera.setWhiteBalance(Float($0)) }),
                   in: 2000...10000)
        }
    }
}

/// A slider that clicks between fixed stops, with a haptic tick like a camera dial.
struct StepSlider: View {
    let count: Int
    let index: Int
    /// Returns whether the change was applied (it's refused while settings are locked).
    let onChange: (Int) -> Bool

    var body: some View {
        Slider(value: Binding(get: { Double(index) },
                              set: { value in
                                  let newIndex = min(max(Int(value.rounded()), 0), count - 1)
                                  if newIndex != index, onChange(newIndex) {
                                      UISelectionFeedbackGenerator().selectionChanged()
                                  }
                              }),
               in: 0...Double(max(count - 1, 1)),
               step: 1)
    }
}
