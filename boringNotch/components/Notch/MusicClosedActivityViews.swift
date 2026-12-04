import Defaults
import SwiftUI

/// Closed-notch music live activity (wings or inline expanded variant).
///
/// Extracted from `ContentView` so album art, title and visualizer updates only
/// re-render this subtree instead of the entire notch shell.
struct MusicLiveActivityView: View {
    @ObservedObject private var musicManager = MusicManager.shared

    let albumArtNamespace: Namespace.ID
    let gestureProgress: CGFloat
    let effectiveClosedNotchHeight: CGFloat
    let closedNotchWidth: CGFloat
    /// Passed in by the parent (which observes the coordinator) so expanding a
    /// music peek re-renders this view without subscribing it to all coordinator churn.
    let isInlineExpanded: Bool

    @Default(.useMusicVisualizer) private var useMusicVisualizer

    var body: some View {
        if isInlineExpanded {
            HStack {
                closedMusicAlbumArt

                Rectangle()
                    .fill(.black)
                    .overlay(
                        HStack(alignment: .top) {
                            MarqueeText(
                                .constant(musicManager.songTitle),
                                textColor: Defaults[.coloredSpectrogram]
                                    ? Color(nsColor: musicManager.avgColor) : Color.gray,
                                minDuration: 0.4,
                                frameWidth: 100
                            )
                            Spacer(minLength: closedNotchWidth)
                            Text(musicManager.artistName)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(
                                    Defaults[.coloredSpectrogram]
                                        ? Color(nsColor: musicManager.avgColor)
                                        : Color.gray
                                )
                        }
                    )
                    .frame(width: 380)

                closedMusicVisualizer
            }
            .frame(height: effectiveClosedNotchHeight, alignment: .center)
        } else {
            ClosedNotchWingsView {
                closedMusicAlbumArt
            } right: {
                closedMusicVisualizer
            }
        }
    }

    private var closedMusicAlbumArt: some View {
        Image(nsImage: musicManager.albumArt)
            .resizable()
            .clipped()
            .clipShape(
                RoundedRectangle(
                    cornerRadius: MusicPlayerImageSizes.cornerRadiusInset.closed)
            )
            .matchedGeometryEffect(id: "albumArt", in: albumArtNamespace)
            .frame(
                width: max(0, effectiveClosedNotchHeight - 12),
                height: max(0, effectiveClosedNotchHeight - 12)
            )
    }

    @ViewBuilder
    private var closedMusicVisualizer: some View {
        HStack {
            if useMusicVisualizer {
                Rectangle()
                    .fill(
                        Defaults[.coloredSpectrogram]
                            ? Color(nsColor: musicManager.avgColor).gradient
                            : Color.gray.gradient
                    )
                    .frame(width: 50, alignment: .center)
                    .matchedGeometryEffect(id: "spectrum", in: albumArtNamespace)
                    .mask {
                        AudioSpectrumView(isPlaying: $musicManager.isPlaying)
                            .frame(width: 16, height: 12)
                    }
            } else {
                LottieAnimationContainer()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(
            width: max(
                0,
                effectiveClosedNotchHeight - 12
                    + gestureProgress / 2
            ),
            height: max(
                0,
                effectiveClosedNotchHeight - 12
            ),
            alignment: .center
        )
    }
}

/// Scrolling "title - artist" marquee shown by the standard music sneak peek.
///
/// Holds its own `MusicManager` observation so track/artist/colour changes never
/// bubble up into `ContentView`.
struct MusicSneakPeekRowView: View {
    @ObservedObject private var musicManager = MusicManager.shared
    @Default(.playerColorTinting) private var playerColorTinting

    var body: some View {
        HStack(alignment: .center) {
            Image(systemName: "music.note")
            GeometryReader { geo in
                MarqueeText(
                    .constant(musicManager.songTitle + " - " + musicManager.artistName),
                    textColor: playerColorTinting
                        ? Color(nsColor: musicManager.avgColor).ensureMinimumBrightness(factor: 0.6)
                        : .gray,
                    minDuration: 1,
                    frameWidth: geo.size.width
                )
            }
        }
        .foregroundStyle(.gray)
        .padding(.bottom, 10)
    }
}
