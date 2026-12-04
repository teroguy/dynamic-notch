import AppKit
import Defaults
import SwiftUI

// Player controls extracted from `NotchHomeView` so the home shell no longer
// recompiles/re-renders alongside the player chrome.

// MARK: - [Image #17] VolumePill Capsule Slider
struct VolumePillRow: View {
    @ObservedObject var item: AppVolumeItem
    @ObservedObject var mixer = AppVolumeMixerManager.shared

    private var isAdjustable: Bool {
        item.supportsPerAppVolume && !mixer.needsAudioCapturePermission
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let fillWidth = max(0, min(width, width * item.volume))

            ZStack(alignment: .leading) {
                // Background Capsule
                Capsule()
                    .fill(Color.white.opacity(0.08))

                // Progress Fill
                Capsule()
                    .fill(Color.white.opacity(0.20))
                    .frame(width: fillWidth)

                // Content
                HStack(spacing: 8) {
                    Image(nsImage: item.icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 18, height: 18)
                        .clipShape(Circle())

                    Text(item.name)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    Spacer()

                    if item.supportsPerAppVolume {
                        Text("\(Int(item.volume * 100))%")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundColor(.white.opacity(0.85))
                    } else {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.45))
                    }
                }
                .padding(.horizontal, 10)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isAdjustable, width > 0 else { return }
                        let fraction = max(0.0, min(1.0, value.location.x / width))
                        AppVolumeMixerManager.shared.setVolume(for: item, to: fraction)
                    }
            )
        }
        .frame(height: 32)
        .opacity(isAdjustable ? 1.0 : 0.6)
        .help(isAdjustable
              ? Text("\(item.name)")
              : Text(String(localized: "Per-app volume not supported for this app")))
    }
}

// MARK: - Music Slider View
struct MusicSliderView: View {
    @Binding var duration: Double
    var color: NSColor
    let currentDate: Date
    let timestampDate: Date
    let elapsedTime: Double
    let playbackRate: Double
    let isPlaying: Bool
    var onValueChange: (Double) -> Void

    // Slider state lives here, not on the player shell: otherwise the 10 Hz
    // TimelineView invalidated the whole player + Buds card every tick.
    @State private var sliderValue: Double = 0
    @State private var dragging: Bool = false
    @State private var lastDragged: Date = .distantPast

    var body: some View {
        VStack(spacing: 2) {
            CustomSlider(
                value: $sliderValue,
                range: 0...max(duration, 1),
                color: Defaults[.sliderColor] == SliderColorEnum.albumArt
                    ? Color(nsColor: color).ensureMinimumBrightness(factor: 0.8)
                    : Defaults[.sliderColor] == SliderColorEnum.accent ? .effectiveAccent : .white,
                dragging: $dragging,
                lastDragged: $lastDragged,
                onValueChange: onValueChange
            )
            .frame(height: 6, alignment: .center)

            HStack {
                Text(timeString(from: sliderValue))
                Spacer()
                Text(timeString(from: duration))
            }
            .fontWeight(.medium)
            .foregroundColor(Color.gray.opacity(0.8))
            .font(.system(size: 9, design: .monospaced))
        }
        .onAppear {
            sliderValue = MusicManager.shared.estimatedPlaybackPosition(at: currentDate)
        }
        .onChange(of: currentDate) {
            // Ignore ticks for a moment after the user seeks with the slider; the old
            // condition froze the slider forever once `timestampDate` stopped updating.
            guard !dragging, Date().timeIntervalSince(lastDragged) > 1.0 else { return }
            sliderValue = MusicManager.shared.estimatedPlaybackPosition(at: currentDate)
        }
        .onChange(of: elapsedTime) {
            guard !dragging else { return }
            sliderValue = MusicManager.shared.estimatedPlaybackPosition(at: currentDate)
        }
    }

    func timeString(from seconds: Double) -> String {
        let totalMinutes = Int(seconds) / 60
        let remainingSeconds = Int(seconds) % 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        } else {
            return String(format: "%02d:%02d", minutes, remainingSeconds)
        }
    }
}

struct CustomSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var color: Color = .white
    @Binding var dragging: Bool
    @Binding var lastDragged: Date
    var onValueChange: ((Double) -> Void)?
    var onDragChange: ((Double) -> Void)?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = CGFloat(dragging ? 9 : 5)
            let rangeSpan = range.upperBound - range.lowerBound

            let progress = rangeSpan == .zero ? 0 : (value - range.lowerBound) / rangeSpan
            let filledTrackWidth = min(max(progress, 0), 1) * width

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(.gray.opacity(0.3))
                    .frame(height: height)

                Rectangle()
                    .fill(color)
                    .frame(width: filledTrackWidth, height: height)
            }
            .cornerRadius(height / 2)
            .frame(height: 10)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard width > 0 else { return }
                        withAnimation {
                            dragging = true
                        }
                        let newValue = range.lowerBound + Double(gesture.location.x / width) * rangeSpan
                        value = min(max(newValue, range.lowerBound), range.upperBound)
                        onDragChange?(value)
                    }
                    .onEnded { _ in
                        onValueChange?(value)
                        dragging = false
                        lastDragged = Date()
                    }
            )
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: dragging)
        }
    }
}
