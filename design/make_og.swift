// The site's link preview (web/img/og-apps.jpg, 1200 × 630), drawn like the site header: dark, a faint dot grid, the
// headline on the left and the Mac and iPhone apps on the right with the brand green glowing behind them.
// Uses the same screenshots as the header (web/shots) and the app's own font.
// From the repo root: swiftc -O -parse-as-library design/make_og.swift -o /tmp/makeog && /tmp/makeog /tmp/og.png
// && sips -Z 1200 -s format jpeg -s formatOptions 88 /tmp/og.png --out web/img/og-apps.jpg (rendered at 2x, then scaled down)
import AppKit
import CoreText
import SwiftUI

extension Color {
    init(hex: Int, _ a: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: a)
    }
}

func display(_ size: CGFloat, _ weight: CGFloat) -> Font {
    let d = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: "AfacadFlux-Regular",
                                                  kCTFontVariationAttribute: [0x77676874: weight]] as CFDictionary)
    return Font(CTFontCreateWithFontDescriptor(d, size, nil))
}

func image(_ path: String) -> NSImage {
    guard let i = NSImage(contentsOf: URL(fileURLWithPath: path)) else { fatalError("missing \(path)") }
    return i
}

let green = 0x58CC02
let bg = Color(hex: 0x07080B)

/// Faint dots every 22 pt, like the header's backdrop.
struct Dots: View {
    var body: some View {
        Canvas { ctx, size in
            var y: CGFloat = 11
            while y < size.height {
                var x: CGFloat = 11
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2)), with: .color(.white.opacity(0.11)))
                    x += 22
                }
                y += 22
            }
        }
    }
}

struct Glow: View {
    let color: Int, alpha: Double, width: CGFloat, height: CGFloat, blur: CGFloat
    var body: some View {
        Ellipse()
            .fill(RadialGradient(colors: [Color(hex: color, alpha), Color(hex: color, alpha * 0.3), .clear],
                                 center: .center, startRadius: 0, endRadius: max(width, height) / 2))
            .frame(width: width, height: height)
            .blur(radius: blur)
    }
}

struct OG: View {
    let mac = image("web/shots/mac-habit-hero-2400.webp")
    let phone = image("web/shots/ios-dash-900.webp")
    let mark = image("design/Mark.png")

    var body: some View {
        ZStack(alignment: .topLeading) {
            bg
            // light from above, then the dots fading out toward the edges
            RadialGradient(colors: [.white.opacity(0.07), .clear], center: UnitPoint(x: 0.6, y: 0), startRadius: 0, endRadius: 520)
            Dots().mask(RadialGradient(colors: [.black, .black.opacity(0.4), .clear], center: UnitPoint(x: 0.62, y: 0.4),
                                       startRadius: 40, endRadius: 640))
            Glow(color: 0x46B500, alpha: 0.34, width: 760, height: 420, blur: 70).offset(x: 460, y: 220)
            Glow(color: green, alpha: 0.3, width: 380, height: 380, blur: 60).offset(x: 860, y: 300)

            // The Mac window, its own green light spilling over the top edge
            ZStack(alignment: .top) {
                Glow(color: green, alpha: 0.6, width: 600, height: 170, blur: 34).offset(y: -46)
                Image(nsImage: mac).resizable().interpolation(.high)
                    .frame(width: 672, height: 672 * 1421 / 2400)
                    .shadow(color: .white.opacity(0.25), radius: 0.6)
                    .shadow(color: .black.opacity(0.6), radius: 40, y: 30)
            }
            .offset(x: 506, y: 180)

            // The iPhone in front of the window's right edge, running off the bottom
            Image(nsImage: phone).resizable().interpolation(.high)
                .frame(width: 176, height: 176 * 1956 / 900)
                .clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
                .overlay(alignment: .top) { Capsule().fill(.black).frame(width: 47, height: 14).padding(.top, 9) }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 33, style: .continuous).fill(Color(hex: 0x050506)))
                .overlay(RoundedRectangle(cornerRadius: 33, style: .continuous).strokeBorder(.white.opacity(0.2), lineWidth: 1))
                .shadow(color: .black.opacity(0.7), radius: 34, y: 24)
                .offset(x: 994, y: 262)

            // The words, on the calm left side
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: mark).renderingMode(.template).resizable().frame(width: 30, height: 30).foregroundStyle(.white)
                    Text("Prodline").font(display(30, 680)).foregroundStyle(.white)
                }
                Spacer().frame(height: 64)
                HStack(spacing: 8) {
                    Circle().fill(Color(hex: green)).frame(width: 7, height: 7)
                        .background(Circle().fill(Color(hex: green, 0.18)).frame(width: 15, height: 15))
                    Text("For iPhone and Mac").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                }
                .padding(.horizontal, 13).padding(.vertical, 8)
                .background(Capsule().fill(.white.opacity(0.05)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 1))
                Spacer().frame(height: 22)
                Text("Watch your side projects take off.")
                    .font(display(56, 560)).foregroundStyle(.white)
                    .lineSpacing(-6)
                    .frame(width: 420, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer().frame(height: 20)
                Text("Short plans, one tick a day, and the numbers that prove it worked.")
                    .font(.system(size: 19)).foregroundStyle(.white.opacity(0.66))
                    .lineSpacing(4)
                    .frame(width: 380, alignment: .leading)
                Spacer()
                Text("prodline.build").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
            }
            .padding(.leading, 64).padding(.top, 52).padding(.bottom, 48)
            .frame(width: 600, height: 630, alignment: .topLeading)
        }
        .frame(width: 1200, height: 630)
        .clipped()
    }
}

@main
struct Main {
    @MainActor static func main() {
        CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: "prodline/fonts/AfacadFlux-VariableFont_slnt,wght.ttf") as CFURL, .process, nil)
        let r = ImageRenderer(content: OG().environment(\.colorScheme, .dark))
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { fatalError("render failed") }
        let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "og.png"
        try! png.write(to: URL(fileURLWithPath: out))
        print("wrote", out)
    }
}
