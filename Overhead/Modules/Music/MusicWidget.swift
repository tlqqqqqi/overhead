import SwiftUI

/// The music glance on Home: artwork, title and artist, then shuffle, previous, play/pause,
/// next and the output device. The output button swaps the widget for a
/// short device list in place; picking one or going back returns.
struct MusicWidget: View {
    /// What the widget shows; derived from the model so it is tested.
    enum State: Equatable {
        case loading
        case empty
        case failed(reason: String, canRetry: Bool)
        case track(isPlaying: Bool)
        case devices

        @MainActor
        init(_ model: MusicModel) {
            if model.mode == .devices {
                self = .devices
                return
            }
            switch model.status {
            case .loading:
                self = .loading
            case .failed(let failure):
                switch failure {
                case .unavailable: self = .failed(reason: "Music source not installed", canRetry: false)
                case .couldNotLaunch: self = .failed(reason: "Music source could not start", canRetry: true)
                case .stopped: self = .failed(reason: "Music source stopped", canRetry: true)
                }
            case .ready:
                if model.track != nil {
                    self = .track(isPlaying: model.isPlaying)
                } else {
                    self = .empty
                }
            }
        }
    }

    let model: MusicModel
    let shortcuts: PlayerShortcutsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// DESIGN.md Motion: content moves on the critically damped content spring; Reduce Motion
    /// gets a plain cross-fade.
    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 1)
    }

    /// The controls leave to the left and the device list comes in from the right, and the
    /// reverse on the way back; both fade. The widget's frame stays the same, so nothing jumps.
    private func slide(from edge: HorizontalEdge) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let offset: CGFloat = edge == .leading ? -16 : 16
        return .opacity.combined(with: .offset(x: offset))
    }

    var body: some View {
        let state = State(model)
        ZStack {
            switch state {
            case .loading:
                MusicLoadingView()
                    .transition(.opacity)
            case .empty:
                MusicEmptyView(shortcuts: shortcuts)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            case .failed(let reason, let canRetry):
                MusicErrorView(reason: reason, retry: canRetry ? { model.retry() } : nil)
                    .transition(.opacity)
            case .track(let isPlaying):
                MusicTrackView(model: model, isPlaying: isPlaying)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(slide(from: .leading))
            case .devices:
                MusicDeviceList(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(slide(from: .trailing))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(animation, value: state)
    }
}

// MARK: - Track

private struct MusicTrackView: View {
    let model: MusicModel
    let isPlaying: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                MusicArtwork(image: model.artwork, size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.track?.title ?? "")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .help(model.track?.title ?? "")
                    if let artist = model.track?.artist {
                        Text(artist)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .help(artist)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            if model.track?.duration != nil {
                MusicProgressRow(model: model, isPlaying: isPlaying)
            }
            MusicControls(model: model, isPlaying: isPlaying)
        }
    }
}

/// Elapsed time, the bar, remaining time. While playing a 0.5 s timeline moves the bar with a
/// linear animation of the same length, so it glides without a per-frame redraw; paused, there
/// is no timeline at all.
private struct MusicProgressRow: View {
    let model: MusicModel
    let isPlaying: Bool
    /// The dragged fraction while the pointer holds the bar.
    @State private var dragFraction: Double?
    @State private var isHovered = false

    var body: some View {
        // One view tree whatever the state: switching between a ticking and a static row on
        // the first touch rebuilt the bar under the pointer, so the drag never ended and only
        // a second tap seeked. The schedule pauses instead (no ticks while
        // paused or dragged).
        let ticking = isPlaying && dragFraction == nil
        TimelineView(.animation(minimumInterval: 0.5, paused: !ticking)) { context in
            row(MusicProgress(model: model, at: ticking ? context.date : Date()), animated: ticking)
        }
    }

    @ViewBuilder
    private func row(_ progress: MusicProgress?, animated: Bool) -> some View {
        if let progress, let duration = model.track?.duration {
            let shown = dragFraction.map { MusicProgress(position: $0 * duration, duration: duration) } ?? progress
            let canSeek = model.supports(.seek(0))
            HStack(spacing: 8) {
                time(shown.elapsed, alignment: .leading)
                bar(fraction: shown.fraction, animated: animated, canSeek: canSeek, duration: duration)
                time(shown.remaining, alignment: .trailing)
            }
        }
    }

    private func time(_ text: String, alignment: Alignment) -> some View {
        Text(text)
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: 30, alignment: alignment)
            .lineLimit(1)
    }

    private func bar(fraction: Double, animated: Bool, canSeek: Bool, duration: TimeInterval) -> some View {
        let thick = canSeek && (isHovered || dragFraction != nil)
        return GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.fill.tertiary)
                Capsule().fill(.primary)
                    .frame(width: max(width * fraction, 0))
                    .animation(animated ? .linear(duration: 0.5) : nil, value: fraction)
            }
            .frame(height: thick ? 6 : 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragFraction = min(max(value.location.x / max(width, 1), 0), 1)
                    }
                    .onEnded { value in
                        let end = min(max(value.location.x / max(width, 1), 0), 1)
                        dragFraction = nil
                        model.seek(to: end * duration)
                    },
                isEnabled: canSeek
            )
        }
        .frame(height: 16)
        .onHover { isHovered = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: thick)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(MusicProgress(position: fraction * duration, duration: duration).elapsed)
    }
}

private struct MusicControls: View {
    let model: MusicModel
    let isPlaying: Bool

    var body: some View {
        let shuffleOn = model.track?.shuffle.isOn ?? false
        HStack(spacing: 0) {
            // On: white with a dot under it, like a lit toggle; off: secondary
            // (the artwork tint read as a warning).
            MusicIconButton(symbol: "shuffle", label: shuffleOn ? "Shuffle off" : "Shuffle on", size: 13) {
                model.toggleShuffle()
            }
            .foregroundStyle(shuffleOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .overlay(alignment: .bottom) {
                Circle()
                    .frame(width: 4, height: 4)
                    .foregroundStyle(.primary)
                    .offset(y: -2)
                    .opacity(shuffleOn ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: shuffleOn)
            .disabled(!model.supports(.setShuffle(!shuffleOn)))
            Spacer(minLength: 0)
            MusicIconButton(symbol: "backward.fill", label: "Previous", size: 15) { model.previous() }
                .disabled(!model.supports(.previous))
            Spacer(minLength: 0)
            MusicIconButton(symbol: isPlaying ? "pause.fill" : "play.fill", label: isPlaying ? "Pause" : "Play", size: 17) {
                model.togglePlayPause()
            }
            Spacer(minLength: 0)
            MusicIconButton(symbol: "forward.fill", label: "Next", size: 15) { model.next() }
                .disabled(!model.supports(.next))
            Spacer(minLength: 0)
            MusicIconButton(symbol: model.currentDeviceKind.symbol, label: "Output device", size: 13) {
                model.showDevices()
            }
            .foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
    }
}

// MARK: - Devices

private struct MusicDeviceList: View {
    let model: MusicModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                MusicIconButton(symbol: "chevron.left", label: "Back", size: 13) { model.showControls() }
                    .foregroundStyle(.secondary)
                Text("Output")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            if model.devices.isEmpty {
                Text("No output devices")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(model.devices) { device in
                            MusicDeviceRow(device: device, isCurrent: device.id == model.currentDevice) {
                                model.selectDevice(device.id)
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }
}

private struct MusicDeviceRow: View {
    let device: AudioOutputDevice
    let isCurrent: Bool
    let select: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                Image(systemName: device.kind.symbol)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(device.name)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(device.name)
                Spacer(minLength: 0)
                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(device.name)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

// MARK: - Empty

/// Nothing plays: a short line, and under it the players to open, each with its own app icon.
struct MusicEmptyView: View {
    let shortcuts: PlayerShortcutsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("No player is running")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("Want to open one?")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            HStack(spacing: 6) {
                ForEach(shortcuts.shortcuts) { shortcut in
                    PlayerShortcutButton(name: shortcut.name, icon: shortcuts.icon(for: shortcut.kind)) {
                        shortcuts.open(shortcut.kind)
                    }
                }
            }
        }
        .onAppear { shortcuts.refresh() }
    }
}

/// An app icon as a button: 36 pt, `surfaceHover` behind it on hover, 0.94 on press.
private struct PlayerShortcutButton: View {
    let name: String
    let icon: NSImage?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Group {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    // The website's icon is still loading or could not be fetched.
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(.fill.tertiary)
                        .padding(3)
                }
            }
            .frame(width: 30, height: 30)
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isHovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MusicPressStyle())
        .onHover { isHovered = $0 }
        .accessibilityLabel("Open \(name)")
        .help("Open \(name)")
    }
}

// MARK: - Loading and error

private struct MusicLoadingView: View {
    @State private var isShown = false

    var body: some View {
        HStack(spacing: 12) {
            MusicArtwork(image: nil, size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text("Track title placeholder").font(.system(size: 15, weight: .semibold))
                Text("Artist name").font(.system(size: 12))
            }
            Spacer(minLength: 0)
        }
        .redacted(reason: .placeholder)
        // Nothing for the first 0.3 s (DESIGN.md, States).
        .opacity(isShown ? 1 : 0)
        .task {
            try? await Task.sleep(for: .seconds(0.3))
            isShown = true
        }
    }
}

private struct MusicErrorView: View {
    let reason: String
    let retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.orange)
                Text(reason)
                    .foregroundStyle(.primary)
                    // Two lines fit the narrow widget shown while nothing plays.
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 13))
            if let retry {
                Button(action: retry) {
                    Text("Retry")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(Capsule().fill(.fill.quaternary))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Pieces

private struct MusicArtwork: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                shape.fill(.fill.quinary)
                    .overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: 20))
                            .foregroundStyle(.tertiary)
                    )
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

/// DESIGN.md icon button: a 28 pt circular hit area, `surfaceHover` on hover, 0.94 on press.
private struct MusicIconButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                // A command the player refused stays greyed.
                .opacity(isEnabled ? 1 : 0.3)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 28)
                .background(Circle().fill(isHovered && isEnabled ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(Color.clear)))
                .contentShape(Circle())
        }
        .buttonStyle(MusicPressStyle())
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct MusicPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 1), value: configuration.isPressed)
    }
}
