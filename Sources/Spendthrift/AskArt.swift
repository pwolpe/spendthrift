import SwiftUI

/// The picture at the head of the Ask pane. It changes like the rest of the app, without costing the
/// opening anything: a new one is drawn quietly while the app is in use (at most one a day) and put
/// away; the next time the app opens, the newest one on file is what hangs there. Nothing is drawn or
/// waited for at launch, and with no key the picture that ships with the app stays.
@MainActor @Observable
final class AskArt {
    static let shared = AskArt()

    /// The picture on show: loaded off the main thread when the Ask pane mounts, and updated if the person asks for a fresh one.
    private(set) var current: URL?
    private(set) var currentAspect: CGFloat?
    private(set) var isDrawing = false

    private static let folder: URL = {
        let dir = BudgetPaths().root.appendingPathComponent("Pictures/Ask", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// The pictures on file, newest first (their names carry the time they were drawn).
    nonisolated private static func onFile(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("ask-") && $0.pathExtension == "png" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private init() {
        let dir = Self.folder
        Task.detached(priority: .userInitiated) {
            let url = Self.onFile(in: dir).first
            let aspect = url.flatMap(Decoding.aspect(of:))
            await MainActor.run {
                if self.current == nil {
                    self.current = url
                    self.currentAspect = aspect
                }
            }
        }
    }

    /// What the two of them might be up to while waiting for a question. One is picked at random.
    static let scenes = [
        "they host a late-night talk show, sharing a desk with a microphone and two mugs, a city skyline at night behind them, leaning in as if the next guest is a very interesting question",
        "they are a pair of detectives in a cluttered office, Tony holding a magnifying glass over a long curling paper tape from an adding machine, Paul pinning notes to a corkboard strung with red thread",
        "they run a tiny roadside advice booth, elbows on the counter, a little bell and a jar of coins in front of them, waiting cheerfully for the next customer",
        "they are fortune tellers at a round table draped in velvet, peering into a crystal ball that glows with floating gold coins",
        "they are radio hosts in a cosy studio wearing big headphones around their necks, pointing at each other across two microphones mid-laugh",
        "they are explorers in a tent at night, bent over a huge map by lantern light, Tony tracing a route with a finger, Paul holding a brass compass with a wry grin",
        "they are librarians at the front desk of a grand old library whose shelves are stacked with ledgers, Paul stamping a card while Tony carries a teetering tower of books",
        "they are scientists in a laboratory of bubbling glassware, examining a single gold coin with tweezers under a bright lamp",
        "they are ship's navigators on the bridge of an old steamer, Tony enthusiastically at the wheel, Paul peering through a brass telescope, gulls overhead",
        "they are chefs at a kitchen pass, tasting from the same pot with two spoons and raising their eyebrows at each other",
        "they are astronauts at a control console, helmets off, watching a screen full of friendly blinking lights, Tony with a finger poised over a big red button while Paul checks a clipboard",
        "they are market traders behind a stall piled with fruit, weighing a single orange on brass scales with great seriousness",
        "they are old-fashioned newspaper editors in a bustling 1940s newsroom, sleeves rolled up, Tony waving a fresh front-page proof while Paul taps a vintage adding machine",
        "they are Victorian inventors beside a whimsical brass-and-clockwork ledger contraption with spinning gears and curling ticker tape, grinning proudly",
        "they are vintage alpine ski patrol buddies on a sunny snowy ridge, goggles pushed up on their foreheads, studying a giant trail map together",
        "they are whimsical yellow-submarine captains peering through dual brass periscopes while curious tropical fish swim past the porthole outside",
    ]

    /// Draws tomorrow's picture if today has none. Called once the app is up and idle; never at launch.
    func prepareNext() async {
        let env = ProcessInfo.processInfo.environment
        guard !isDrawing, CloudAI.isEnabled, env["SPENDTHRIFT_SNAPSHOT"] == nil, !Launch.enabled else { return }
        let dir = Self.folder
        let files = await Task.detached(priority: .utility) { Self.onFile(in: dir) }.value
        if let newest = files.first, let stamp = Double(newest.deletingPathExtension().lastPathComponent.dropFirst(4)),
           Date.now.timeIntervalSince1970 - stamp < 20 * 3_600 { return }
        _ = await drawOne(showImmediately: false)
    }

    /// Draws a fresh Ask-pane picture right away and fades it in when ready.
    func redrawNow() {
        guard !isDrawing, CloudAI.isEnabled else { return }
        Task { _ = await drawOne(showImmediately: true) }
    }

    private func drawOne(showImmediately: Bool) async -> URL? {
        guard !isDrawing, CloudAI.isEnabled, let tony = DailyPicture.photo else { return nil }
        isDrawing = true
        defer { isDrawing = false }
        var cast: [(name: String, photo: Data)] = [("Tony", tony)]
        if let paul = DailyPicture.paulPhoto { cast.append(("Paul", paul)) }
        let scene = Self.scenes.randomElement()!, style = CloudImage.styles.randomElement()!
        let told = cast.count == 1 ? scene.replacingOccurrences(of: "they are", with: "he is one of").replacingOccurrences(of: "they ", with: "he and an unseen partner ") : scene
        let model = await CloudImage.bestModel()
        guard let data = await CloudImage.draw(scene: told, cast: cast, model: model, style: style.look, receipt: nil, shape: "4:3"),
              NSImage(data: data) != nil else { return nil }
        let dir = Self.folder
        let target = dir.appendingPathComponent("ask-\(Int(Date.now.timeIntervalSince1970)).png")
        guard (try? data.write(to: target, options: .atomic)) != nil else { return nil }
        let aspect = await Task.detached(priority: .utility) { () -> CGFloat? in
            for old in Self.onFile(in: dir).dropFirst(8) { try? FileManager.default.removeItem(at: old) }
            return Decoding.aspect(of: target)
        }.value
        if showImmediately {
            withAnimation(.easeInOut(duration: 0.35)) {
                current = target
                currentAspect = aspect
            }
        }
        return target
    }
}

/// The Ask pane's picture: the newest one drawn, decoded off the main thread, or the one that ships with the app.
struct AskArtView: View {
    var height: CGFloat = 150
    @State private var art = AskArt.shared
    @State private var picture: (url: URL, image: NSImage)?

    var body: some View {
        Group {
            if let url = art.current, ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] == nil {
                ZStack {
                    if let picture, picture.url == url {
                        Image(nsImage: picture.image).resizable().aspectRatio(contentMode: .fit)
                            .clipShape(.rect(cornerRadius: height * 0.11, style: .continuous))
                            .shadow(color: .black.opacity(0.12), radius: 12, y: 5)
                            .transition(.opacity)
                    }
                    if art.isDrawing {
                        ProgressView().controlSize(.small)
                            .padding(8)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                }
                .frame(width: height * (art.currentAspect ?? 4.0 / 3.0), height: height)
                .accessibilityHidden(true)
                .task(id: url) {
                    let pixels = Decoding.pixels(for: height)
                    guard let small = await Task.detached(priority: .userInitiated, operation: { Decoding.thumbnail(at: url, maxPixel: pixels) }).value,
                          !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        picture = (url, NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height)))
                    }
                }
            } else {
                SpotArt(name: "ask", height: height)
            }
        }
        .contextMenu {
            if CloudAI.isEnabled {
                Button("Draw a New Picture", systemImage: "paintbrush") { art.redrawNow() }
                    .disabled(art.isDrawing)
            }
        }
    }
}
