import SwiftUI
import PhotosUI

/// The project card at full size, with the cover picked right on its face.
/// Tapping the photo area opens the photo library; the photo's color becomes the accent.
struct CardCoverEditor: View {
    let name: String
    @Binding var imageData: Data?
    @Binding var accentHex: Int
    /// The color extracted from the photo (nil without a photo or for monochrome photos).
    @Binding var photoHex: Int?
    /// True while the accent follows the photo.
    @Binding var lockedToPhoto: Bool
    var cornerLabel = "Day"
    var cornerValue = "1"
    var footnote = ""

    @State private var item: PhotosPickerItem?
    @State private var loading = false

    private var image: UIImage? { imageData.flatMap(UIImage.init(data:)) }
    private var initial: String {
        name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
    }

    var body: some View {
        ProjectCardFace(name: name, initial: initial, accent: Accent(hex: accentHex), cover: image,
                        cornerLabel: cornerLabel, cornerValue: cornerValue, footnote: footnote)
            .overlay { GeometryReader { geo in photoControls(size: geo.size) } }
            .cardFloorShadow(width: 236)
            .padding(.bottom, 30)
            .onChange(of: item) { _, new in load(new) }
            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: imageData)
    }

    @ViewBuilder
    private func photoControls(size: CGSize) -> some View {
        let s = size.width / 260
        // The photo area is the top ~60% of the card, above the slab.
        ZStack {
            PhotosPicker(selection: $item, matching: .images, photoLibrary: .shared()) {
                ZStack {
                    Color.clear.contentShape(Rectangle())
                    if loading {
                        ProgressView().tint(image == nil ? Theme.ink : .white).scaleEffect(1.2)
                    } else if image == nil {
                        VStack(spacing: 8 * s) {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 26 * s, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .frame(width: 64 * s, height: 64 * s)
                                .background(Circle().fill(Theme.card))
                                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                            Text("Add cover")
                                .font(.ui(13 * s, .semibold))
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                }
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .accessibilityLabel(image == nil ? "Add cover photo" : "Change cover photo")

            if image != nil && !loading {
                Button {
                    Haptics.soft()
                    imageData = nil
                    item = nil
                    photoHex = nil
                    lockedToPhoto = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12 * s, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30 * s, height: 30 * s)
                        .background(Circle().fill(.black.opacity(0.45)))
                }
                .buttonStyle(PressableStyle(scale: 0.85))
                .accessibilityLabel("Remove cover photo")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(14 * s)
            }
        }
        // Photo area: the square artwork below the badge row, above the fade.
        .frame(width: size.width, height: size.width * 0.72)
        .padding(.top, size.height * 0.15)
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    private func load(_ new: PhotosPickerItem?) {
        guard let new else { return }
        loading = true
        Task {
            defer { loading = false }
            guard let raw = try? await new.loadTransferable(type: Data.self),
                  let square = ImageTools.squareJPEG(from: raw),
                  let img = UIImage(data: square) else { return }
            let hex = ImageTools.dominantAccentHex(img)
            withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) {
                imageData = square
                photoHex = hex
                lockedToPhoto = false
                if let hex {
                    accentHex = hex
                    lockedToPhoto = true
                }
            }
            Haptics.success()
        }
    }
}

/// Rainbow slider for the accent, with a brightness slider under it that runs from black through the
/// color to white. When a photo set the color, it locks there until unlocked.
struct AccentSlider: View {
    @Binding var accentHex: Int
    @Binding var locked: Bool
    var photoHex: Int?

    /// Kept here rather than read back from the hex: white, black and greys have no hue of their own.
    @State private var hue: Double = 0
    @State private var light: Double = 0
    /// The hex this slider last wrote, so outside changes (a photo, the lock) can be told apart.
    @State private var written: Int?
    private static let hueSteps = 48
    private static let lightSteps = 40  // each way from the pure color

    static func color(at hue: Double) -> Int {
        // Keep every stop usable as a button color.
        ImageTools.normalize(r: rgb(hue).0, g: rgb(hue).1, b: rgb(hue).2)
    }

    /// The color at `hue`, mixed toward white (`light` > 0) or black (< 0); ±1 is pure white or black.
    static func color(at hue: Double, light: Double) -> Int {
        let base = color(at: hue)
        let t = min(abs(light), 1)
        guard t > 0 else { return base }
        let target: Double = light > 0 ? 255 : 0
        func mix(_ shift: Int) -> Int { Int((Double((base >> shift) & 0xFF) * (1 - t) + target * t).rounded()) }
        let out = mix(16) << 16 | mix(8) << 8 | mix(0)
        // 0x1C1C1E is the app's own neutral, which renders differently; stay a step off it.
        return out == Accent.neutral.hex ? out + 1 : out
    }

    /// Hue and brightness for a color that may not be on the sliders (one taken from a photo): the
    /// nearest brightness at its hue. Greys keep the hue already picked.
    static func position(of hex: Int, hue fallback: Double) -> (hue: Double, light: Double) {
        let hsb = PlatformColor(Color(hex: hex)).hsba
        let hue = hsb.s < 0.04 ? fallback : Double(hsb.h)
        func distance(_ a: Int, _ b: Int) -> Int {
            [16, 8, 0].reduce(0) { $0 + abs(((a >> $1) & 0xFF) - ((b >> $1) & 0xFF)) }
        }
        let light = (-lightSteps...lightSteps).map { Double($0) / Double(lightSteps) }
            .min { distance(color(at: hue, light: $0), hex) < distance(color(at: hue, light: $1), hex) } ?? 0
        return (hue, light)
    }

    private static func rgb(_ hue: Double) -> (Double, Double, Double) {
        let c = PlatformColor(hue: hue, saturation: 0.78, brightness: 0.9, alpha: 1).rgba
        return (c.r, c.g, c.b)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Color").eyebrow()
                Spacer()
                if let photoHex {
                    Button {
                        Haptics.select()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                            locked.toggle()
                            if locked { accentHex = photoHex }
                        }
                    } label: {
                        Label(locked ? "Matched to photo" : "Custom", systemImage: locked ? "lock.fill" : "lock.open.fill")
                            .font(.ui(13, .semibold))
                            .foregroundStyle(locked ? Theme.ink : Theme.secondary)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.plain)
                }
            }
            // Hue: shown at the current brightness, but never so pale or dark the hues blur together.
            AccentTrack(value: hue, steps: Self.hueSteps, locked: locked, knobHex: accentHex,
                        colors: (0...12).map { Color(hex: Self.color(at: Double($0) / 12, light: min(max(light, -0.55), 0.55))) },
                        accessibilityLabel: "Color") { f in
                hue = min(f, 0.999)
                write()
            } onTouch: { unlock() }
            // Brightness: black, the color, white.
            AccentTrack(value: (light + 1) / 2, steps: Self.lightSteps * 2, locked: locked, knobHex: accentHex,
                        colors: (-8...8).map { Color(hex: Self.color(at: hue, light: Double($0) / 8)) },
                        accessibilityLabel: "Brightness") { f in
                light = f * 2 - 1
                write()
            } onTouch: { unlock() }
        }
        .onAppear { sync(from: accentHex) }
        .onChange(of: accentHex) { _, hex in if hex != written { sync(from: hex) } }
    }

    private func sync(from hex: Int) {
        let p = Self.position(of: hex, hue: hue)
        hue = p.hue
        light = p.light
    }

    private func write() {
        let new = Self.color(at: hue, light: light)
        guard new != accentHex else { return }
        written = new
        accentHex = new
        Haptics.select()
    }

    /// First touch while locked unlocks: the user wants their own color.
    private func unlock() {
        guard locked else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { locked = false }
    }
}

/// One gradient track with a round knob in the current color. Horizontal drags only, so vertical ones
/// keep scrolling the page; positions snap to `steps`.
private struct AccentTrack: View {
    var value: Double
    var steps: Int
    var locked: Bool
    var knobHex: Int
    var colors: [Color]
    var accessibilityLabel: String
    var onChange: (Double) -> Void
    var onTouch: () -> Void

    @State private var dragging = false
    @State private var horizontal: Bool?
    private let knob: CGFloat = 38

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1))
                    .frame(height: 18)
                    .padding(.horizontal, knob / 2 - 9)
                    .opacity(locked ? 0.35 : 1)
                Circle()
                    .fill(Color(hex: knobHex))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 5))
                    .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 1))
                    .overlay {
                        if locked {
                            Image(systemName: "lock.fill").font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Accent(hex: knobHex).on)
                        }
                    }
                    .shadow(color: .black.opacity(dragging ? 0.25 : 0.15), radius: dragging ? 10 : 5, y: 3)
                    .frame(width: knob, height: knob)
                    .scaleEffect(dragging ? 1.15 : 1)
                    .offset(x: value * (w - knob))
            }
            .frame(height: 48)
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { g in
                        if horizontal == nil { horizontal = abs(g.translation.width) > abs(g.translation.height) }
                        guard horizontal == true else { return }
                        onTouch()
                        if !dragging {
                            withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) { dragging = true }
                            Haptics.soft()
                        }
                        let f = min(max((g.location.x - knob / 2) / (w - knob), 0), 1)
                        onChange((f * Double(steps)).rounded() / Double(steps))
                    }
                    .onEnded { _ in
                        horizontal = nil
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { dragging = false }
                    }
            )
        }
        .frame(height: 48)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { dir in
            onTouch()
            let step = 1 / Double(steps) * Double(max(1, steps / 20))
            onChange(min(max(value + (dir == .increment ? step : -step), 0), 1))
        }
    }
}
