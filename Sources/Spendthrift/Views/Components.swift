import SwiftUI
import Charts
import AppKit

// MARK: - Look & feel

/// The look, in one place: paper and ink. The app is named for someone who spends freely, and its
/// emblem is the till receipt: slips of paper with a torn edge, dashed rules, dotted leaders and
/// typewriter totals. One accent, the blue-black of receipt ink; colors from traditional dyes do the
/// rest; space is left empty on purpose and nothing shouts.
enum Theme {
    private static func adaptive(_ light: (CGFloat, CGFloat, CGFloat), _ dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
    /// Unbleached paper (kinari) by day, sumi ink by night.
    static let paper = adaptive((0.969, 0.957, 0.929), (0.098, 0.094, 0.090))
    /// A sheet laid on the paper: a shade lighter than what it rests on.
    static let sheet = adaptive((1.0, 0.995, 0.982), (0.145, 0.139, 0.133))
    /// Receipt ink: the blue-black a till prints in. The one accent, for buttons, links and emphasis.
    static let accent = adaptive((0.17, 0.26, 0.49), (0.50, 0.61, 0.93))
    /// Brass, kept for one meaning only: money invested, which is still yours.
    static let goldLight = Color(red: 0.98, green: 0.82, blue: 0.36)
    static let goldDeep = Color(red: 0.78, green: 0.56, blue: 0.13)
    static let gold = LinearGradient(colors: [goldLight, goldDeep], startPoint: .top, endPoint: .bottom)
    /// Tokiwa, the green of pines: money in, things that went well.
    static let good = adaptive((0.20, 0.50, 0.37), (0.42, 0.72, 0.57))
    /// Kaki, persimmon: worth a look, never an alarm.
    static let caution = Color(red: 0.84, green: 0.45, blue: 0.20)
    /// Akane, madder red: money consumed, and the rare real warning.
    static let spent = Color(red: 0.78, green: 0.33, blue: 0.34)
    static let hairline = Color.primary.opacity(0.09)
    /// The same ink at full strength in light and dark: for fills that carry white text.
    static let inkFill = Color(red: 0.20, green: 0.30, blue: 0.58)
    /// Typewriter figures, for anything printed on a receipt.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

// MARK: - The receipt

/// A slip of till paper: square at the top, torn in a zigzag along the bottom.
struct ReceiptShape: InsettableShape {
    var tooth: CGFloat = 7
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> ReceiptShape { ReceiptShape(tooth: tooth, inset: inset + amount) }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        var path = Path()
        let corner: CGFloat = 3
        path.move(to: CGPoint(x: r.minX, y: r.minY + corner))
        path.addQuadCurve(to: CGPoint(x: r.minX + corner, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - corner, y: r.minY))
        path.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + corner), control: CGPoint(x: r.maxX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - tooth))
        // Whole teeth only, so the tear starts and ends at the same height.
        let count = max(4, Int((r.width / (tooth * 1.6)).rounded()))
        let step = r.width / CGFloat(count)
        for i in 0..<count {
            let x = r.maxX - CGFloat(i) * step
            path.addLine(to: CGPoint(x: x - step / 2, y: r.maxY))
            path.addLine(to: CGPoint(x: x - step, y: r.maxY - tooth))
        }
        path.closeSubpath()
        return path
    }
}

/// Anything printed on a slip of receipt paper.
struct ReceiptPaper<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.sheet, in: ReceiptShape())
            .overlay { ReceiptShape().strokeBorder(Theme.hairline) }
            .shadow(color: .black.opacity(0.06), radius: 7, y: 3)
    }
}

/// The dashed rule a till prints between sections.
struct ReceiptRule: View {
    var body: some View {
        Line().stroke(Color.primary.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [4, 3])).frame(height: 1)
    }
    private struct Line: Shape {
        func path(in rect: CGRect) -> Path { Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) } }
    }
}

/// One printed line: what it is on the left, dots, the figure on the right.
struct ReceiptLine<Label: View>: View {
    var value: String
    var valueColor: Color = .primary
    var bold = false
    /// Where a value too long for the line loses letters: the middle for an account, so its last digits stay.
    var truncation: Text.TruncationMode = .tail
    /// When given, the whole line opens something, and says what.
    var help: String?
    var action: (() -> Void)?
    @ViewBuilder var label: Label
    @State private var hovering = false

    var body: some View {
        if let action {
            Button(action: action) { line }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help(help ?? "")
        } else {
            line
        }
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // The label never wraps: a long value gives way instead.
            label.fixedSize(horizontal: true, vertical: false).layoutPriority(1)
            Dots().stroke(Color.primary.opacity(0.25), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [0.1, 4.5]))
                .frame(height: 1).frame(minWidth: 12)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
            Text(value).font(Theme.mono(13, bold ? .bold : .medium)).foregroundStyle(hovering ? Theme.accent : valueColor)
                .lineLimit(1).truncationMode(truncation).layoutPriority(2)
            if action != nil {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    .foregroundStyle(hovering ? Theme.accent : Color.secondary.opacity(0.5))
            }
        }
        .contentShape(Rectangle())
    }
    private struct Dots: Shape {
        func path(in rect: CGRect) -> Path { Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) } }
    }
}

extension ReceiptLine where Label == Text {
    init(_ title: String, value: String, valueColor: Color = .primary, bold: Bool = false) {
        self.init(value: value, valueColor: valueColor, bold: bold) { Text(title) }
    }
}

/// A rubber stamp, thumped onto the page when something is settled: TIED OUT, WITHIN MEANS, FILED.
/// It lands in a fifth of a second and then just sits there; nothing waits on it.
struct Stamp: View {
    let text: String
    var color: Color = Theme.good
    var size: CGFloat = 13
    var angle: Double = -8
    @State private var landed = false

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .heavy, design: .monospaced))
            .tracking(size * 0.14)
            .foregroundStyle(color)
            .padding(.horizontal, size * 0.75)
            .padding(.vertical, size * 0.38)
            .overlay { RoundedRectangle(cornerRadius: size * 0.34, style: .continuous).strokeBorder(color, lineWidth: max(1.5, size / 6)) }
            .overlay { RoundedRectangle(cornerRadius: size * 0.2, style: .continuous).strokeBorder(color.opacity(0.55), lineWidth: 0.75).padding(size * 0.2) }
            .opacity(landed ? 0.82 : 0)
            .scaleEffect(landed ? 1 : 1.9)
            .rotationEffect(.degrees(angle))
            .onAppear { withAnimation(.spring(response: 0.22, dampingFraction: 0.55)) { landed = true } }
            .accessibilityLabel(text.capitalized)
            .allowsHitTesting(false)
    }
}

/// The app's mark: a little receipt, slightly askew, with a few printed lines and a total.
struct ReceiptMark: View {
    var size: CGFloat = 30

    var body: some View {
        let w = size * 0.72
        ReceiptShape(tooth: size * 0.11)
            .fill(Theme.sheet)
            .overlay { ReceiptShape(tooth: size * 0.11).strokeBorder(Theme.accent.opacity(0.55), lineWidth: max(1, size / 26)) }
            .overlay(alignment: .top) {
                VStack(alignment: .leading, spacing: size * 0.085) {
                    bar(w * 0.50, 0.9)
                    bar(w * 0.62, 0.35)
                    bar(w * 0.42, 0.35)
                    HStack(spacing: 0) { Spacer(minLength: 0); bar(w * 0.36, 0.9) }
                }
                .padding(.horizontal, w * 0.17)
                .padding(.top, size * 0.17)
            }
            .frame(width: w, height: size)
            .rotationEffect(.degrees(-7))
            .shadow(color: .black.opacity(0.10), radius: size / 14, y: size / 22)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private func bar(_ width: CGFloat, _ strength: Double) -> some View {
        Capsule().fill(Theme.accent.opacity(strength)).frame(width: width, height: max(1.5, size * 0.065))
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A sheet on paper: a hairline edge and the faintest lift, no heavy shadow.
            .background(Theme.sheet, in: .rect(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.hairline)
            }
            .shadow(color: .black.opacity(0.025), radius: 6, y: 2)
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title3.weight(.semibold))
            if let subtitle {
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Pictures

/// A face in a circle.
struct TonyAvatar: View {
    var size: CGFloat = 32

    var body: some View {
        Group {
            if let photo = DailyPicture.shared.avatar {
                Image(nsImage: photo).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .faceRing(size)
    }
}

extension View {
    /// The same quiet edge on every face: a rim of paper, then a hairline.
    func faceRing(_ size: CGFloat) -> some View {
        self.overlay(Circle().strokeBorder(Theme.sheet, lineWidth: max(1.5, size / 16)))
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
    }
}

/// Shown when the model can't be used at all. Says what happened, that nothing is lost, and what to do.
struct CloudTroubleBanner: View {
    private var store: BudgetStore { .shared }
    @State private var status = CloudStatus.shared
    @State private var checking = false
    @State private var lastCheckNote: String?

    var body: some View {
        if let reason = status.stopped, status.hasKey {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "wand.and.stars.inverse").font(.title3).foregroundStyle(Theme.caution)
                VStack(alignment: .leading, spacing: 2) {
                    Text("The AI has paused").font(.callout.weight(.semibold))
                    Text("\(reason) Everything already read is safe. Payees it couldn't sort are waiting in Double-Check, and the rest picks up where it left off.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let note = lastCheckNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(Theme.caution)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    retry()
                } label: {
                    if checking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Checking…")
                        }
                    } else {
                        Text("Try Again")
                    }
                }
                .disabled(checking)
                SettingsLink { Text("Settings") }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Theme.caution.opacity(0.09), in: .rect(cornerRadius: 12, style: .continuous))
        }
    }

    private func retry() {
        guard !checking else { return }
        checking = true
        lastCheckNote = nil
        Task {
            let problem = await CloudAI.test()
            checking = false
            if let problem {
                lastCheckNote = "Checked just now: \(problem)"
            } else {
                withAnimation(.snappy) { lastCheckNote = nil }
                store.cloudBecameAvailable()
            }
        }
    }
}

/// The whole caricature, cut out from its background so it can stand on any screen.
@MainActor @Observable
final class TonyArt {
    static let shared = TonyArt()
    private(set) var figure: NSImage?
    @ObservationIgnored private var started = false

    func prepare() {
        guard !started, let cartoon = DailyPicture.shared.cartoon,
              let cg = cartoon.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        started = true
        Task.detached(priority: .userInitiated) {
            guard let cut = Compositor.cutout(cg, cropToSubject: true) else { return }
            let image = NSImage(cgImage: cut, size: NSSize(width: cut.width, height: cut.height))
            await MainActor.run { withAnimation(.easeOut(duration: 0.3)) { self.figure = image } }
        }
    }
}

struct TonyFigure: View {
    var height: CGFloat = 180
    @State private var art = TonyArt.shared

    var body: some View {
        Group {
            if let figure = art.figure {
                Image(nsImage: figure).resizable().aspectRatio(contentMode: .fit)
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
            } else {
                TonyAvatar(size: height * 0.6)
            }
        }
        .frame(height: height)
        .onAppear { art.prepare() }
        .accessibilityLabel("Illustration")
    }
}

/// A message with an illustration: used for every empty screen.
/// A small illustration for one moment in the app (nothing to check, no trips yet…).
/// The pictures ship with the app in Resources/Art.
struct SpotArt: View {
    let name: String
    var height: CGFloat = 200
    @State private var picture: (key: String, image: NSImage)?

    @MainActor private static var cache: [String: NSImage] = [:]
    @MainActor private static var urlCache: [String: URL?] = [:]

    @MainActor fileprivate static func url(_ name: String) -> URL? {
        if let hit = urlCache[name] { return hit }
        let resolved: URL? = {
            if let url = Bundle.main.resourceURL?.appendingPathComponent("Art/\(name).jpg"), FileManager.default.fileExists(atPath: url.path) { return url }
            let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources/Art/\(name).jpg")
            return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
        }()
        urlCache[name] = resolved
        return resolved
    }

    @MainActor fileprivate static func cached(_ key: String) -> NSImage? { cache[key] }
    @MainActor fileprivate static func store(_ image: NSImage, for key: String) { cache[key] = image }

    /// The picture at the size it will be drawn, straight away. For callers that cannot wait
    /// (a rendered snapshot, a PDF); pages use the view, which never holds up the main thread.
    @MainActor static func image(_ name: String, height: CGFloat = 200) -> NSImage? {
        let pixels = Decoding.pixels(for: height)
        let key = "\(name)@\(pixels)"
        if let hit = cache[key] { return hit }
        guard let url = url(name), let small = Decoding.thumbnail(at: url, maxPixel: pixels) else { return nil }
        let image = NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
        cache[key] = image
        return image
    }

    var body: some View {
        if let url = Self.url(name) {
            // Its place is kept from the start (the file's header says how big it is); the pixels are
            // read on another thread and fade in. Decoding a picture is the slowest thing on the opening page.
            let aspect = Decoding.aspect(of: url) ?? 4.0 / 3.0
            let pixels = Decoding.pixels(for: height)
            let key = "\(name)@\(pixels)"
            let shown = (picture?.key == key ? picture?.image : nil) ?? Self.cache[key]
                ?? (ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil ? Self.image(name, height: height) : nil)
            ZStack {
                // (In a rendered snapshot nothing is drawn or awaited, so the picture is read on the spot.)
                if Boot.shared.drawn, let shown {
                    Image(nsImage: shown)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(.rect(cornerRadius: height * 0.11, style: .continuous))
                        .shadow(color: .black.opacity(0.12), radius: 12, y: 5)
                        .transition(.opacity)
                }
            }
            .frame(width: height * aspect, height: height)
            .accessibilityHidden(true)
            .task(id: key) {
                if let hit = Self.cache[key] {
                    if picture?.key != key { picture = (key, hit) }
                    return
                }
                guard let small = await Task.detached(priority: .userInitiated, operation: { Decoding.thumbnail(at: url, maxPixel: pixels) }).value,
                      !Task.isCancelled else { return }
                let image = NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
                Self.cache[key] = image
                withAnimation(.easeOut(duration: 0.2)) { picture = (key, image) }
            }
        } else {
            TonyFigure(height: height)
        }
    }
}

/// Reading pictures without making the window wait.
enum Decoding {
    private static let aspectLock = NSLock()
    nonisolated(unsafe) private static var aspectCache: [URL: CGFloat?] = [:]

    /// Sharp on a Retina screen, in steps of 100 so a few sizes share one copy.
    nonisolated static func pixels(for height: CGFloat) -> Int { Int((height * 2 * 1.6 / 100).rounded(.up)) * 100 }

    /// Width over height, from the file's header alone (nothing is decoded).
    nonisolated static func aspect(of url: URL) -> CGFloat? {
        aspectLock.lock()
        if let hit = aspectCache[url] { aspectLock.unlock(); return hit }
        aspectLock.unlock()
        let ratio: CGFloat? = {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? CGFloat, let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, height > 0 else { return nil }
            return width / height
        }()
        aspectLock.lock()
        aspectCache[url] = ratio
        aspectLock.unlock()
        return ratio
    }

    /// The picture, decoded, no larger than it will be shown. Safe to call from any thread.
    nonisolated static func thumbnail(at url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A picture already in memory, drawn once into a plain bitmap so showing it costs nothing more.
    nonisolated static func bitmap(_ image: CGImage, maxWidth: Int) -> CGImage? {
        let scale = min(1, CGFloat(maxWidth) / CGFloat(max(image.width, 1)))
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// Shows a picture once it has been decoded on another thread; until then, nothing (its place is the caller's to keep).
struct ReadyImage: View {
    let image: NSImage
    var maxWidth = 2600
    @State private var ready: (for: ObjectIdentifier, picture: NSImage)?

    var body: some View {
        ZStack {
            if ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil {
                // A rendered snapshot awaits nothing: show the picture as it is.
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else if Boot.shared.drawn, let ready, ready.for == ObjectIdentifier(image) {
                Image(nsImage: ready.picture).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
            }
        }
        .task(id: ObjectIdentifier(image)) {
            guard let lazy = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let limit = maxWidth
            guard let drawn = await Task.detached(priority: .userInitiated, operation: { Decoding.bitmap(lazy, maxWidth: limit) }).value else { return }
            let picture = NSImage(cgImage: drawn, size: image.size)
            withAnimation(.easeOut(duration: 0.2)) { ready = (ObjectIdentifier(image), picture) }
        }
    }
}

/// A name that can be changed where it stands, and looks like it: a pencil beside it, a dashed
/// line under it when the pointer is near, and a word about Return while it's being typed.
struct EditableName: View {
    @Binding var text: String
    var font: Font
    var centered = false
    var help = "Click to rename"
    /// Called when Return is pressed.
    var commit: () -> Void
    /// Called when Escape is pressed, to put the old name back.
    var cancel: () -> Void = {}
    @FocusState private var editing: Bool
    @State private var hovering = false
    @State private var cancelled = false

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // The hidden text gives the field exactly the width of the name, so the pencil sits right after it.
                Text(text.isEmpty ? "Name" : text + " ")
                    .font(font).lineLimit(1).hidden()
                    .overlay(alignment: centered ? .center : .leading) {
                        // A name too long for the space shrinks a little, then ends in "…", rather than being cut
                        // off mid-letter. While it is being edited the field shows it all, scrolling.
                        Text(text.isEmpty ? "Name" : text)
                            .font(font).lineLimit(1).minimumScaleFactor(0.75).truncationMode(.tail)
                            .foregroundStyle(text.isEmpty ? .secondary : .primary)
                            .opacity(editing ? 0 : 1)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: centered ? .center : .leading) {
                        TextField("Name", text: $text)
                            .textFieldStyle(.plain)
                            .font(font)
                            .multilineTextAlignment(centered ? .center : .leading)
                            .focused($editing)
                            .onSubmit { commit(); editing = false }
                            .onExitCommand { cancelled = true; cancel(); editing = false }
                            .onChange(of: editing) { was, now in
                                if was && !now {
                                    if cancelled { cancelled = false }
                                    else if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { cancel() }
                                    else { commit() }
                                }
                            }
                            .opacity(editing ? 1 : 0.011)
                    }
                    .overlay(alignment: .bottom) {
                        // The line a form leaves for writing on.
                        ReceiptRule().opacity(editing ? 1 : (hovering ? 0.7 : 0)).offset(y: 3)
                    }
                Button { editing = true } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(editing ? Theme.accent : Color.secondary)
                        .padding(5)
                        .background(Color.primary.opacity(hovering || editing ? 0.07 : 0.04), in: .circle)
                }
                .buttonStyle(.plain)
                .help(help)
            }
            if editing {
                Text("Return to save · Esc to cancel")
                    .font(.caption).foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: editing)
        .help(help)
    }
}

/// A small square scene, for the head of a page or a sheet: the playful stand-in
/// for what would otherwise be a plain portrait.
struct Vignette: View {
    let name: String
    var size: CGFloat = 76
    @State private var picture: (key: String, image: NSImage)?

    var body: some View {
        if let url = SpotArt.url(name) {
            let pixels = Decoding.pixels(for: size)
            let key = "\(name)@\(pixels)"
            let shown = (picture?.key == key ? picture?.image : nil) ?? SpotArt.cached(key)
                ?? (ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil ? SpotArt.image(name, height: size) : nil)
            ZStack {
                if let shown {
                    Image(nsImage: shown)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .transition(.opacity)
                }
            }
            .frame(width: size, height: size)
            .background(Theme.sheet)
            .clipShape(.rect(cornerRadius: size * 0.24, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75) }
            .shadow(color: .black.opacity(0.10), radius: size / 12, y: size / 30)
            .accessibilityHidden(true)
            .task(id: key) {
                if let hit = SpotArt.cached(key) {
                    if picture?.key != key { picture = (key, hit) }
                    return
                }
                guard let small = await Task.detached(priority: .userInitiated, operation: { Decoding.thumbnail(at: url, maxPixel: pixels) }).value,
                      !Task.isCancelled else { return }
                let image = NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
                SpotArt.store(image, for: key)
                withAnimation(.easeOut(duration: 0.15)) { picture = (key, image) }
            }
        } else {
            TonyAvatar(size: size)
        }
    }
}

struct EmptyState<Actions: View>: View {
    let title: String
    let message: String
    var figureHeight: CGFloat = 190
    /// The illustration for this moment; without one, the default figure stands in.
    var art: String? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            if let art { SpotArt(name: art, height: figureHeight + 30) } else { TonyFigure(height: figureHeight) }
            Text(title).font(.system(size: 26, weight: .bold, design: .serif))
            Text(message)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            actions.controlSize(.large).padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

extension EmptyState where Actions == EmptyView {
    init(title: String, message: String, figureHeight: CGFloat = 190, art: String? = nil) {
        self.init(title: title, message: message, figureHeight: figureHeight, art: art) { EmptyView() }
    }
}

// MARK: - Categories

struct CategoryIcon: View {
    let category: Category
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(category.color)
            Image(systemName: category.symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

/// The list of categories, for any menu.
struct CategoryChoices: View {
    private var store: BudgetStore { .shared }   // not from the environment: menus and sheets don't always pass it down
    let choose: (Category) -> Void

    var body: some View {
        Section("Spending") {
            ForEach(Category.spendingCases) { c in
                Button { choose(c) } label: { Label(c.displayName, systemImage: c.symbol) }
            }
        }
        Section("Not spending") {
            ForEach([Category.transfer, .income]) { c in
                Button { choose(c) } label: { Label(c.displayName, systemImage: c.symbol) }
            }
        }
        Section("Investments & taxes") {
            ForEach(Category.investmentCases + [.taxes]) { c in
                Button { choose(c) } label: { Label(c.displayName, systemImage: c.symbol) }
            }
        }
        Section {
            Button { store.newCategory(then: choose) } label: { Label("New Category…", systemImage: "plus") }
        }
    }
}

/// A tappable pill showing a category; tapping picks another.
struct CategoryPill: View {
    let category: Category?
    var sparkle = false
    let choose: (Category) -> Void

    var body: some View {
        Menu {
            CategoryChoices(choose: choose)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: (category ?? .unsorted).symbol)
                    .font(.caption.weight(.bold))
                    .foregroundStyle((category ?? .unsorted).color)
                Text(category?.displayName ?? "Choose…")
                if sparkle {
                    Image(systemName: "sparkles").font(.caption2).foregroundStyle(Theme.accent)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .fixedSize()
    }
}

// MARK: - Downloads

/// "We found a statement in your Downloads" — so nobody needs Finder.
struct DownloadsBanner: View {
    @Environment(BudgetStore.self) private var store

    var body: some View {
        if !store.downloadCandidates.isEmpty {
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("New in your Downloads", systemImage: "arrow.down.circle.fill")
                            .font(.headline)
                            .foregroundStyle(.tint)
                        Spacer()
                        if store.downloadCandidates.count > 1 {
                            Button("Add All") { store.importAllDownloads() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    Text("Nothing here is added until you say so. “Don't Add” leaves the file where it is and stops asking about it.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    let shown = Array(store.downloadCandidates.prefix(5))
                    ForEach(shown, id: \.self) { url in
                        DownloadRow(url: url, prominent: store.downloadCandidates.count == 1)
                        if url != shown.last { Divider() }
                    }
                    if store.downloadCandidates.count > shown.count {
                        let more = store.downloadCandidates.count - shown.count
                        Text("And \(more) more. Add All adds \(more == 1 ? "it" : "them") too.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct DownloadRow: View {
    @Environment(BudgetStore.self) private var store
    let url: URL
    let prominent: Bool
    @State private var modified: Date?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: url.pathExtension.lowercased() == "pdf" ? "doc.richtext.fill" : "tablecells.fill")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).font(.body.weight(.medium)).lineLimit(1)
                if let preview = store.downloadPreviews[url] {
                    // Whose it is comes first: a statement for an account that isn't here may not be yours at all.
                    Label(preview.isNew ? "Would start a new account, “\(preview.account)”" : "For \(preview.account)",
                          systemImage: preview.isNew ? "plus.rectangle.on.folder" : "creditcard")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(preview.isNew ? AnyShapeStyle(Theme.caution) : AnyShapeStyle(.secondary))
                    Text(preview.summary).font(.caption).foregroundStyle(.secondary)
                }
                if let modified {
                    Text("Downloaded \(modified.formatted(.relative(presentation: .named)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Don't Add") { store.dismissDownload(url) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            if prominent {
                Button("Add") { store.importFiles([url]) }.buttonStyle(.borderedProminent)
            } else {
                Button("Add") { store.importFiles([url]) }.buttonStyle(.bordered)
            }
        }
        .task(id: url) {
            let target = url
            let date = await Task.detached(priority: .utility) {
                (try? target.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }.value
            guard !Task.isCancelled else { return }
            modified = date
        }
    }
}


// MARK: - Pieces several pages share

/// Earlier and later, around the name of the stretch on screen. A nil step is the end of the road.
struct StretchStepper: View {
    let title: String
    let older: (() -> Void)?
    let newer: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Button { withAnimation(.snappy(duration: 0.2)) { older?() } } label: { Image(systemName: "chevron.left").frame(width: 20, height: 20) }
                .disabled(older == nil).help("Earlier")
            Text(title).font(.headline).frame(minWidth: 130)
            Button { withAnimation(.snappy(duration: 0.2)) { newer?() } } label: { Image(systemName: "chevron.right").frame(width: 20, height: 20) }
                .disabled(newer == nil).help("Later")
        }
        .buttonStyle(.glass)
        .controlSize(.large)
    }
}

extension View {
    /// Makes the bars of a chart respond to the pointer by their label: anywhere in a bar's column
    /// counts, so a short bar is as easy to hit as a tall one.
    func barPointer(_ proxy: ChartProxy, hover: ((String?) -> Void)? = nil, tap: @escaping (String) -> Void) -> some View {
        columnPointer(proxy, as: String.self, hover: hover, tap: tap)
    }

    /// The same for a chart whose bars are months on a date axis.
    func monthPointer(_ proxy: ChartProxy, hover: ((Month?) -> Void)? = nil, tap: @escaping (Month) -> Void) -> some View {
        columnPointer(proxy, as: Date.self, hover: hover.map { hover in { hover($0.map(Month.init(date:))) } }, tap: { tap(Month(date: $0)) })
    }

    private func columnPointer<V: Plottable>(_ proxy: ChartProxy, as type: V.Type, hover: ((V?) -> Void)?, tap: @escaping (V) -> Void) -> some View {
        GeometryReader { geo in
            let label = { (point: CGPoint) -> V? in
                guard let plotAnchor = proxy.plotFrame else { return nil }
                let frame = geo[plotAnchor]
                guard frame.contains(point) else { return nil }
                return proxy.value(atX: point.x - frame.origin.x, as: V.self)
            }
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard let hover else { return }
                    if case .active(let point) = phase { hover(label(point)) } else { hover(nil) }
                }
                .onTapGesture { point in if let picked = label(point) { tap(picked) } }
        }
    }
}

/// A row that tints when the pointer is over it, or while it is held open. `content` is told whether
/// the pointer is on the row, so a chevron can light up with it.
struct HoverRow<Content: View>: View {
    var radius: CGFloat = 9
    var tint: Color = Theme.accent
    var strength = 0.06
    /// Stays tinted without the pointer (an open row).
    var held = false
    var enabled = true
    let content: (Bool) -> Content
    @State private var hovering = false

    init(radius: CGFloat = 9, tint: Color = Theme.accent, strength: Double = 0.06, held: Bool = false, enabled: Bool = true,
         @ViewBuilder content: @escaping (Bool) -> Content) {
        self.radius = radius; self.tint = tint; self.strength = strength; self.held = held; self.enabled = enabled
        self.content = content
    }

    var body: some View {
        let on = hovering && enabled
        content(on)
            .background(on || held ? tint.opacity(strength) : .clear, in: .rect(cornerRadius: radius, style: .continuous))
            .onHover { hovering = $0 }
    }
}

/// A name or figure that opens something: tinted and underlined under the pointer.
struct LinkText: View {
    let text: String
    var font: Font = .callout
    var color: Color = .secondary
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(text).font(font).lineLimit(1)
                .foregroundStyle(hovering ? Theme.accent : color)
                .underline(hovering)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// A search box with a clear button. Looks the same on every page that has one.
struct SearchField: View {
    let prompt: String
    @Binding var text: String
    /// Large for a page's own search; small for one inside a pane.
    var large = true
    var autofocus = false
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        let radius: CGFloat = large ? 12 : 8
        HStack(spacing: large ? 8 : 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(large ? .title3 : .body)
                .focused($focused)
                .onSubmit(onSubmit)
            if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.tertiary)
                    .help("Clear the search").accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, large ? 14 : 10).padding(.vertical, large ? 10 : 6)
        .background(Theme.sheet, in: .rect(cornerRadius: radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(large && focused ? Theme.accent.opacity(0.55) : Theme.hairline) }
        .onAppear { if autofocus { focused = true } }
    }
}

/// Bars for the months a payee was paid, each opening that month's charges when given a way to.
struct MonthBars: View {
    struct Bar: Identifiable {
        let month: Month
        let total: Double
        /// Money that came back that month (refunds), drawn below the line.
        var back: Double = 0
        var id: Month { month }
    }
    let bars: [Bar]
    var height: CGFloat = 180
    /// Small: initials under the bars and no money scale (for a narrow pane).
    var compact = false
    var help: String?
    var onPick: ((Month) -> Void)?
    @State private var hovered: Month?

    var body: some View {
        Chart(bars) { bar in
            BarMark(x: .value("Month", bar.month.firstDay, unit: .month), y: .value("Total", bar.total))
                .foregroundStyle(Theme.accent.gradient)
                .cornerRadius(compact ? 3 : 4)
                .opacity(hovered == nil || hovered == bar.month ? 1 : 0.55)
            if bar.back > 0.005 {
                BarMark(x: .value("Month", bar.month.firstDay, unit: .month), y: .value("Total", -bar.back))
                    .foregroundStyle(Theme.good.gradient)
                    .cornerRadius(compact ? 3 : 4)
                    .opacity(hovered == nil || hovered == bar.month ? 1 : 0.55)
            }
        }
        .chartXAxis {
            if compact {
                AxisMarks(values: .stride(by: .month)) { _ in AxisValueLabel(format: .dateTime.month(.narrow), centered: true) }
            } else {
                AxisMarks()
            }
        }
        .chartYAxis {
            if !compact { AxisMarks(format: .currency(code: "USD").precision(.fractionLength(0))) }
        }
        .chartOverlay { proxy in
            if let onPick {
                Color.clear.monthPointer(proxy, hover: { hovered = $0 }, tap: onPick)
            }
        }
        .frame(height: height)
        .help(onPick == nil ? "" : (help ?? "Click a month to see its charges"))
    }
}

/// A payee on one line: its icon, its name, a word about it, and an amount. Opens something when given
/// a way to, and then looks like it: a chevron, and a tint under the pointer.
struct PayeeLine: View {
    let name: String
    let category: Category
    var detail: String?
    let amount: Double
    /// Its place in a ranking: the first three are gold.
    var rank: Int?
    var iconSize: CGFloat = 30
    /// The amount as written, when it is not simply the money format of `amount`.
    var amountText: String?
    var amountFont: Font = .body
    var amountColor: Color = .primary
    var help: String?
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) {
                HoverRow { hovering in
                    line(chevron: hovering)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .help(help ?? "Open \(name)")
        } else {
            line(chevron: nil)
        }
    }

    private func line(chevron hovering: Bool?) -> some View {
        HStack(spacing: 12) {
            if let rank {
                Text("\(rank)")
                    .font(.callout.weight(.bold)).monospacedDigit()
                    .foregroundStyle(rank <= 3 ? AnyShapeStyle(Theme.gold) : AnyShapeStyle(.tertiary))
                    .frame(width: 20)
            }
            MerchantIcon(name: name, category: category, size: iconSize)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.body.weight(.medium)).lineLimit(1)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Text(amountText ?? Money.format(amount)).font(amountFont).monospacedDigit().foregroundStyle(amountColor)
            if let hovering {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(hovering ? Theme.accent : Color.secondary.opacity(0.4))
            }
        }
    }
}

/// The figure a page is about, large, under a word saying what it is.
struct BigFigure: View {
    let title: String
    let amount: Double
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title3.weight(.medium)).foregroundStyle(.secondary)
            Text(Money.format(amount, cents: false))
                .font(.system(size: 54, weight: .bold, design: .rounded))
                .contentTransition(.numericText(value: amount))
                .monospacedDigit()
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
        }
    }
}

/// Holds something back until the page has drawn once. For cards below the first screenful that
/// take a moment to lay out: the window opens without waiting for them, and they fade in after.
struct AfterFirstFrame<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if Boot.shared.drawn { content.transition(.opacity) }
    }
}

/// A brief, grounded bookkeeper's note on a detail page (a payee, a card, bills & subscriptions).
/// Shows the app's own offline summary immediately, then smoothly upgrades to cached or fresh AI prose
/// whose every dollar amount and percentage has been verified against the app's own numbers.
/// Any payee named in the note is a clickable link to its page.
struct BriefNote: View {
    private var store: BudgetStore { .shared }
    let cacheKey: String
    let basis: String
    let facts: [String]
    let fallback: String
    let system: String
    var eyebrow: String? = nil
    var scrolls = true
    @State private var written: String?

    var body: some View {
        let kept = store.keptRead(cacheKey, basis: basis)
        let shown = kept ?? written ?? fallback
        let isAI = kept != nil || written != nil
        if !shown.isEmpty {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isAI ? "sparkles" : "text.quote")
                    .font(.callout)
                    .foregroundStyle(isAI ? Theme.accent : .secondary)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 4) {
                    if let eyebrow {
                        Text(eyebrow.uppercased())
                            .font(Theme.mono(10, .bold))
                            .tracking(1.1)
                            .foregroundStyle(Theme.accent)
                    }
                    Text(PlaceLinker.link(shown))
                        .font(.system(size: 16, design: .serif))
                        .lineSpacing(3)
                        .tint(Theme.accent)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .environment(\.openURL, OpenURLAction { url in
                            guard let name = PlaceLinker.name(from: url) else { return .systemAction }
                            store.showPlace(name)
                            return .handled
                        })
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.sheet, in: .rect(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline) }
            .contentTransition(.opacity)
            .task(id: "\(cacheKey)|\(basis)") {
                guard scrolls else { return }
                if let ready = store.keptRead(cacheKey, basis: basis) {
                    written = ready
                    return
                }
                written = nil
                guard CloudAI.isEnabled, !facts.isEmpty else { return }
                let text = await store.read(cacheKey, basis: basis, facts: facts, system: system)
                guard !Task.isCancelled, let text else { return }
                withAnimation(.easeOut(duration: 0.3)) { written = text }
            }
        }
    }
}

/// Subtle badge naming whose account this is ("Joint", "Paul", "Jessica", etc.).
struct OwnerPill: View {
    let owner: String

    private var symbol: String {
        owner.caseInsensitiveCompare("Joint") == .orderedSame ? "person.2.fill" : "person.fill"
    }

    var body: some View {
        Label(owner, systemImage: symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Theme.accent.opacity(0.11), in: Capsule())
    }
}

/// Clean segmented switcher for filtering a page to Everyone or one exact household owner.
struct OwnerSwitcher: View {
    @Binding var selection: String?
    let owners: [String]
    var allLabel = "Everyone"

    var body: some View {
        if !owners.isEmpty {
            Picker("Owner", selection: $selection) {
                Text(allLabel).tag(String?.none)
                ForEach(owners, id: \.self) { Text($0).tag(String?.some($0)) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }
}

/// One-click menu + custom name popover for assigning or clearing an account's household owner.
struct OwnerMenuButton: View {
    private var store: BudgetStore { .shared }
    let accountID: UUID
    let current: String?
    var compact = false
    @State private var enteringCustom = false
    @State private var draft = ""

    private var presets: [String] {
        var list = store.accountOwners
        if !list.contains(where: { $0.caseInsensitiveCompare("Joint") == .orderedSame }) { list.append("Joint") }
        return list
    }

    var body: some View {
        Menu {
            ForEach(presets, id: \.self) { name in
                Button {
                    store.setAccountOwner(accountID, owner: name)
                } label: {
                    if current?.caseInsensitiveCompare(name) == .orderedSame {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
            Divider()
            Button("New Name…") {
                draft = current ?? ""
                enteringCustom = true
            }
            if current != nil {
                Button("Clear Owner", role: .destructive) { store.setAccountOwner(accountID, owner: nil) }
            }
        } label: {
            if let current {
                OwnerPill(owner: current)
            } else {
                Label(compact ? "Owner" : "Set Owner", systemImage: "person.badge.plus")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Choose whose account this is (e.g. Joint or a person's name)")
        .popover(isPresented: $enteringCustom, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Whose account is this?").font(.headline)
                Text("Type a first name (like Jessica or Paul) or Joint.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("Name or Joint", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit(saveCustom)
                HStack {
                    Spacer()
                    Button("Cancel") { enteringCustom = false }.keyboardShortcut(.cancelAction)
                    Button("Save", action: saveCustom)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
        }
    }

    private func saveCustom() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.setAccountOwner(accountID, owner: trimmed)
        enteringCustom = false
    }

    /// Reusable submenu items for assigning an account's owner from any `Menu` or `.contextMenu`.
    @MainActor @ViewBuilder
    static func menuItems(for accountID: UUID, accountName: String, current: String?) -> some View {
        let store = BudgetStore.shared
        let presets: [String] = {
            var list = store.accountOwners
            if !list.contains(where: { $0.caseInsensitiveCompare("Joint") == .orderedSame }) { list.append("Joint") }
            return list
        }()
        ForEach(presets, id: \.self) { name in
            Button {
                store.setAccountOwner(accountID, owner: name)
            } label: {
                if current?.caseInsensitiveCompare(name) == .orderedSame {
                    Label(name, systemImage: "checkmark")
                } else {
                    Text(name)
                }
            }
        }
        Divider()
        Button("New Name…") {
            if let entered = askOwnerName(for: accountName, current: current) {
                store.setAccountOwner(accountID, owner: entered)
            }
        }
        if current != nil {
            Button("Clear Owner", role: .destructive) { store.setAccountOwner(accountID, owner: nil) }
        }
    }

    @MainActor
    static func askOwnerName(for accountName: String, current: String?) -> String? {
        let alert = NSAlert()
        alert.messageText = "Whose account is \(accountName)?"
        alert.informativeText = "Type a first name (like Alex or Sam) or Joint."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Name or Joint"
        field.stringValue = current ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
