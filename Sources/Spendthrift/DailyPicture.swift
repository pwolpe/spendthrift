import SwiftUI
import AppKit

/// The banner across the top of the Overview: a cartoon of Tony, Paul or both living out a daydream
/// about something really bought, one of them holding the receipt with the real place and total. There is never a wait. What shows on opening is already on disk:
/// the picture prepared during the last visit, or one of the starters that ship with the app.
/// Meanwhile, out of sight, the next one is drawn from his real photo for the next time he opens it.
@MainActor @Observable
final class DailyPicture {
    static let shared = DailyPicture()

    private(set) var image: NSImage?
    private(set) var caption: String = ""
    private(set) var isGenerating = false
    private(set) var isAIImage = false

    @ObservationIgnored lazy var headshot: NSImage? = DailyPicture.photo.flatMap(NSImage.init(data:))

    /// Cartoon Tony, shipped with the app (loaded only if needed as a fallback).
    @ObservationIgnored lazy var cartoon: NSImage? = Bundle.main.url(forResource: "tony-cartoon", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    /// The portrait used wherever Tony's face appears small: drawn from his photo in the same
    /// style as the app's default pictures, so the sidebar, the icon and the banner are one person.
    @ObservationIgnored private lazy var portrait: NSImage? = {
        if let url = Bundle.main.url(forResource: "tony-avatar", withExtension: "png") { return NSImage(contentsOf: url) }
        let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/tony-avatar.png")
        return NSImage(contentsOf: dev)
    }()
    var avatar: NSImage? { portrait ?? croppedAvatar(cartoon ?? headshot) }

    @ObservationIgnored private var avatarCache: (source: ObjectIdentifier, image: NSImage)?
    private func croppedAvatar(_ source: NSImage?) -> NSImage? {
        guard let source else { return nil }
        if let avatarCache, avatarCache.source == ObjectIdentifier(source) { return avatarCache.image }
        guard let cg = FaceCrop.portrait(source, zoom: 1.8) else { return source }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        avatarCache = (ObjectIdentifier(source), image)
        return image
    }

    private let folder: URL = {
        let dir = BudgetPaths().root.appendingPathComponent("Pictures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var todayKey: String { DateParsing.iso.string(from: .now) }
    private var lastHighlights: [Highlight] = []
    private var lastTrips: [Highlight] = []
    private var lastMemories: [Highlight] = []

    /// Coming back to the app is another chance to prepare the next picture, if this launch hasn't yet.
    func retryIfNeeded() {
        if preparedOn != todayKey { preparedThisLaunch = false }
        guard !preparedThisLaunch, !isGenerating, !lastHighlights.isEmpty else { return }
        let highlights = lastHighlights, trips = lastTrips, memories = lastMemories
        Task { await prepareNext(highlights: highlights, trips: trips, memories: memories) }
    }

    // MARK: What to feature

    /// A recent purchase worth celebrating.
    struct Highlight: Hashable {
        let merchant: String
        let category: Category
        let amount: Double
        var date: Date?
        /// The trip this was bought on, and where it was, when the app knows.
        var trip: String? = nil
        var tripPlace: String? = nil
        /// The charge itself, so the picture can lead back to it.
        var entry: UUID? = nil
        /// How many times the person has been here (1 = first visit, >=15 = beloved regular).
        var visitCount: Int = 1
        /// Non-nil when this is an "on this day N years ago" flashback.
        var yearsAgo: Int? = nil
        /// The actual item ordered, when an Amazon order history explains this charge.
        var orderItem: String? = nil
    }

    // MARK: The pictures

    /// One picture: a starter that ships with the app, or one drawn here about a real purchase.
    struct Picture: Codable, Hashable {
        var file: String
        var caption: String
        var merchant: String?
        /// The day of the purchase, as yyyy-MM-dd.
        var date: String?
        var seen = false
        var model: String?
        var style: String?
        /// Who is in it: "tony", "paul" or "both".
        var who: String?
        /// What the purchase cost: the real number is what makes the picture land.
        var amount: Double?
        /// The trip the purchase was part of, when the picture is set there.
        var trip: String?
        /// True when someone in the picture holds the receipt. Pictures drawn before that was the rule
        /// stay on disk but are no longer shown.
        var receipt: Bool?
        /// The charge the picture is about (a `Transaction` id), so clicking it can show that charge.
        var entry: String?
    }

    /// True when a picture is about something bought on today's date in an earlier year.
    private func isMemory(_ picture: Picture, of day: String) -> Bool {
        guard picture.receipt == true, let date = picture.date, date.count == 10, day.count == 10 else { return false }
        return date.suffix(5) == day.suffix(5) && date.prefix(4) < day.prefix(4)
    }
    /// The picture on show is today's memory: this day, an earlier year.
    var showsMemory: Bool { current.map { isMemory($0, of: todayKey) } ?? false }
    /// How long ago the purchase in the picture was, when it is a memory ("Two years ago").
    var yearsAgo: Int? {
        guard showsMemory, let then = current?.date.flatMap({ Int($0.prefix(4)) }), let now = Int(todayKey.prefix(4)) else { return nil }
        return now - then
    }
    /// The charge behind the picture on show.
    var entry: UUID? { current?.entry.flatMap(UUID.init(uuidString:)) }

    /// What the picture is about ("Dunkin' · Nov 7"), shown under it. Nil for a starter.
    private(set) var source: String?
    /// The trip the picture on show is set on, if it is one of those.
    private(set) var trip: String?
    private(set) var current: Picture?
    @ObservationIgnored private var preparedThisLaunch = false
    @ObservationIgnored private var preparedOn = ""
    /// For tests: who the next picture stars, and permission to draw another in the same launch.
    @ObservationIgnored var forcedCast: String?
    @ObservationIgnored var forcedTrip = false
    func allowAnother() { preparedThisLaunch = false }

    private init() { showOnOpen() }

    private static let starterFolder: URL? = {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Starters"), FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Starters")
        return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
    }()

    private struct Starter: Codable { var id: String; var caption: String; var who: String? }
    private static let starters: [Picture] = {
        guard let folder = starterFolder, let data = try? Data(contentsOf: folder.appendingPathComponent("starters.json")),
              let list = try? JSONDecoder().decode([Starter].self, from: data) else { return [] }
        return list.map { Picture(file: "starter:\($0.id).jpg", caption: $0.caption, seen: true, who: $0.who) }
    }()

    /// True while a user-initiated redraw is underway (shown as a quiet spinner on the banner).
    private(set) var isRedrawing = false
    /// Incremented whenever the viewable gallery changes so gallery stepper buttons refresh.
    private(set) var galleryVersion = 0
    @ObservationIgnored private let gallerySaveQueue = DispatchQueue(label: "Spendthrift.DailyPicture.gallerySave", qos: .utility)

    private var galleryFile: URL { folder.appendingPathComponent("gallery.json") }
    @ObservationIgnored private var galleryCache: [Picture]?
    private var gallery: [Picture] {
        get {
            if let galleryCache { return galleryCache }
            let loaded = (try? Data(contentsOf: galleryFile)).flatMap { try? JSONDecoder().decode([Picture].self, from: $0) } ?? []
            galleryCache = loaded
            return loaded
        }
        set {
            galleryCache = newValue
            galleryVersion += 1
            let file = galleryFile
            gallerySaveQueue.async {
                if let data = try? JSONEncoder().encode(newValue) { try? data.write(to: file, options: .atomic) }
            }
        }
    }

    /// Every viewable picture on file, oldest first (starters, then receipt-verified custom drawings).
    var viewablePool: [Picture] {
        let _ = galleryVersion
        return Self.starters + gallery.filter { $0.receipt == true }
    }

    var currentGalleryIndex: Int? {
        guard let file = current?.file else { return nil }
        return viewablePool.firstIndex { $0.file == file }
    }

    var canStepBack: Bool { (currentGalleryIndex ?? 0) > 0 }
    var canStepForward: Bool {
        guard let idx = currentGalleryIndex else { return false }
        return idx + 1 < viewablePool.count
    }

    /// Flips through Tony & Paul's past daydreams instantly, completely offline.
    func stepGallery(by delta: Int) {
        let pool = viewablePool
        guard let idx = currentGalleryIndex else { return }
        var target = idx + delta
        while pool.indices.contains(target) {
            if show(pool[target], animated: true) { return }
            target += delta >= 0 ? 1 : -1
        }
    }

    /// User-triggered: draws a brand new daydream right away and fades it onto the banner.
    func drawAnotherNow() {
        guard CloudAI.isEnabled, !isGenerating, !isRedrawing, !lastHighlights.isEmpty, Self.photo != nil else { return }
        Task {
            isGenerating = true
            isRedrawing = true
            defer { isGenerating = false; isRedrawing = false }
            let saved = gallery
            let lately = Set(saved.suffix(6).compactMap(\.merchant))
            let recent = Array(lastHighlights.prefix(15))
            var pick = recent.filter { !lately.contains($0.merchant) && $0.merchant != current?.merchant }.randomElement()
                ?? recent.filter { $0.merchant != current?.merchant }.randomElement()
                ?? recent.randomElement()!
            let latelyTrips = Set(saved.suffix(4).compactMap(\.trip))
            let freshTrips = lastTrips.filter { !lately.contains($0.merchant) && !($0.trip.map(latelyTrips.contains) ?? false) }
            if pick.trip == nil, let memory = freshTrips.randomElement(), Int.random(in: 0..<3) == 0 { pick = memory }
            guard let picture = await draw(pick) else { return }
            var updated = gallery
            if let index = updated.firstIndex(where: { $0.file == picture.file }) {
                updated[index].seen = true
                gallery = updated
            }
            _ = show(picture, animated: true)
            UserDefaults.standard.set("\(todayKey)|\(picture.file)", forKey: "pictureOfTheDay")
        }
    }

    /// User-triggered: redraws the current purchase in a fresh art style and cast.
    func redrawCurrentInNewStyle() {
        guard CloudAI.isEnabled, !isGenerating, !isRedrawing, let cur = current, let merchant = cur.merchant, Self.photo != nil else {
            drawAnotherNow()
            return
        }
        let matched = (lastHighlights + lastTrips + lastMemories).first {
            (cur.entry != nil && $0.entry?.uuidString == cur.entry) || $0.merchant == merchant
        }
        let pick = matched ?? Highlight(merchant: merchant, category: .other, amount: cur.amount ?? 25,
                                        date: cur.date.flatMap { DateParsing.parse($0, format: "yyyy-MM-dd") },
                                        trip: cur.trip, entry: cur.entry.flatMap(UUID.init(uuidString:)))
        Task {
            isGenerating = true
            isRedrawing = true
            defer { isGenerating = false; isRedrawing = false }
            guard let picture = await draw(pick, avoidingStyle: cur.style) else { return }
            var updated = gallery
            if let index = updated.firstIndex(where: { $0.file == picture.file }) {
                updated[index].seen = true
                gallery = updated
            }
            _ = show(picture, animated: true)
            UserDefaults.standard.set("\(todayKey)|\(picture.file)", forKey: "pictureOfTheDay")
        }
    }

    private func url(for picture: Picture) -> URL? {
        if picture.file.hasPrefix("starter:") { return Self.starterFolder?.appendingPathComponent(String(picture.file.dropFirst(8))) }
        return folder.appendingPathComponent(picture.file)
    }

    private func show(_ picture: Picture, animated: Bool) -> Bool {
        guard let url = url(for: picture), let loaded = NSImage(contentsOf: url) else { return false }
        var label: String?
        if let merchant = picture.merchant {
            let day = picture.date.flatMap { DateParsing.parse($0, format: "yyyy-MM-dd") }
            label = day.map { "\(merchant) · \($0.formatted(.dateTime.month(.abbreviated).day().year()))" } ?? merchant
            if let amount = picture.amount { label = (label ?? merchant) + " · " + Money.format(amount) }
        }
        let apply = { self.image = loaded; self.caption = picture.caption; self.source = label; self.current = picture; self.isAIImage = true; self.trip = picture.trip }
        if animated { withAnimation(.easeInOut(duration: 0.5)) { apply() } } else { apply() }
        return true
    }

    /// One picture a day. Today's is chosen the first time the app opens that day and stays put:
    /// the one drawn last time if it hasn't been shown yet, otherwise one from the collection.
    private func showOnOpen() {
        let today = todayKey
        let chosen = UserDefaults.standard.string(forKey: "pictureOfTheDay")?.components(separatedBy: "|") ?? []
        var saved = gallery
        let pool = Self.starters + saved.filter { $0.receipt == true }
        // First choice, always: the picture of what was bought on this day in an earlier year.
        if let index = saved.lastIndex(where: { isMemory($0, of: today) }), show(saved[index], animated: false) {
            saved[index].seen = true
            gallery = saved
            UserDefaults.standard.set("\(today)|\(saved[index].file)", forKey: "pictureOfTheDay")
            return
        }
        if chosen.count == 2, chosen[0] == today, let same = pool.first(where: { $0.file == chosen[1] }), show(same, animated: false) { return }
        if let index = saved.lastIndex(where: { !$0.seen && $0.receipt == true }), show(saved[index], animated: false) {
            saved[index].seen = true
            gallery = saved
            UserDefaults.standard.set("\(today)|\(saved[index].file)", forKey: "pictureOfTheDay")
            return
        }
        // Nothing new waiting: one from the collection that wasn't yesterday's.
        for picture in pool.filter({ $0.file != chosen.last }).shuffled() where show(picture, animated: false) {
            UserDefaults.standard.set("\(today)|\(picture.file)", forKey: "pictureOfTheDay")
            return
        }
    }

    /// The real photos, sent along with every drawing so the picture is undeniably the person.
    /// Any user can supply their own photo (and optionally a friend or partner's) in Settings;
    /// otherwise Tony & Paul star by default.
    enum CastSlot { case primary, partner }

    private static let primaryNameKey = "pictureCastPrimaryName"
    private static let partnerNameKey = "pictureCastPartnerName"

    private static func customPhotoURL(for slot: CastSlot, root: URL = BudgetPaths().root) -> URL {
        let dir = root.appendingPathComponent("Pictures", isDirectory: true)
        return dir.appendingPathComponent(slot == .primary ? "cast-primary.jpg" : "cast-partner.jpg")
    }

    static var hasCustomPrimaryPhoto: Bool {
        FileManager.default.fileExists(atPath: customPhotoURL(for: .primary).path)
    }
    static var hasCustomPartnerPhoto: Bool {
        FileManager.default.fileExists(atPath: customPhotoURL(for: .partner).path)
    }
    static var hasCustomCast: Bool { hasCustomPrimaryPhoto || hasCustomPartnerPhoto }

    static var primaryName: String {
        let custom = UserDefaults.standard.string(forKey: primaryNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? "Tony" : custom
    }
    static var partnerName: String {
        let custom = UserDefaults.standard.string(forKey: partnerNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? "Paul" : custom
    }

    static func setCastNames(primary: String, partner: String) {
        let p1 = primary.trimmingCharacters(in: .whitespacesAndNewlines)
        let p2 = partner.trimmingCharacters(in: .whitespacesAndNewlines)
        if p1.isEmpty { UserDefaults.standard.removeObject(forKey: primaryNameKey) } else { UserDefaults.standard.set(p1, forKey: primaryNameKey) }
        if p2.isEmpty { UserDefaults.standard.removeObject(forKey: partnerNameKey) } else { UserDefaults.standard.set(p2, forKey: partnerNameKey) }
    }

    /// Resizes a chosen photo cleanly (max 1024px) and saves it locally for picture generation.
    @discardableResult
    static func saveCustomPhoto(_ image: NSImage, for slot: CastSlot, root: URL = BudgetPaths().root) -> Bool {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let scaled = Decoding.bitmap(cg, maxWidth: 1024) else { return false }
        let rep = NSBitmapImageRep(cgImage: scaled)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else { return false }
        let target = customPhotoURL(for: slot, root: root)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? jpeg.write(to: target, options: .atomic)) != nil
    }

    static func clearCustomPhoto(for slot: CastSlot, root: URL = BudgetPaths().root) {
        try? FileManager.default.removeItem(at: customPhotoURL(for: slot, root: root))
    }

    static func resetCastToDefault(root: URL = BudgetPaths().root) {
        clearCustomPhoto(for: .primary, root: root)
        clearCustomPhoto(for: .partner, root: root)
        UserDefaults.standard.removeObject(forKey: primaryNameKey)
        UserDefaults.standard.removeObject(forKey: partnerNameKey)
    }

    private static func bundled(_ name: String) -> Data? {
        if let url = Bundle.main.url(forResource: name, withExtension: "jpg"), let data = try? Data(contentsOf: url) { return data }
        let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/\(name).jpg")
        return try? Data(contentsOf: dev)
    }
    private static let bundledTony: Data? = bundled("tony")
    private static let bundledPaul: Data? = bundled("paul")

    static var photo: Data? {
        if let custom = try? Data(contentsOf: customPhotoURL(for: .primary)), !custom.isEmpty { return custom }
        return bundledTony
    }
    static var paulPhoto: Data? {
        if let custom = try? Data(contentsOf: customPhotoURL(for: .partner)), !custom.isEmpty { return custom }
        // If someone uploaded their own photo without a second person, star them solo rather than pairing them with a stranger.
        if hasCustomPrimaryPhoto { return nil }
        return bundledPaul
    }

    /// Out of sight, once a day: draw the picture for what was bought on this day in an earlier year
    /// (shown the moment it is ready) and the one for tomorrow, so it is waiting. `memories` are
    /// those purchases, today's first. With no earlier year to look back on, a recent purchase is drawn instead.
    func prepareNext(highlights: [Highlight], trips: [Highlight] = [], memories: [Highlight] = []) async {
        lastHighlights = highlights
        if !trips.isEmpty { lastTrips = trips }
        if !memories.isEmpty { lastMemories = memories }
        let today = todayKey
        if preparedOn != today { preparedThisLaunch = false }
        guard CloudAI.isEnabled, !preparedThisLaunch, !isGenerating, !highlights.isEmpty, Self.photo != nil else { return }
        preparedThisLaunch = true
        preparedOn = today
        isGenerating = true
        defer { isGenerating = false }

        if forcedCast == nil, !forcedTrip, !memories.isEmpty {
            for memory in memories {
                guard let id = memory.entry?.uuidString, !gallery.contains(where: { $0.receipt == true && $0.entry == id }) else { continue }
                guard let picture = await draw(memory) else { preparedThisLaunch = false; return }
                // Today's goes straight up; tomorrow's waits its turn.
                if isMemory(picture, of: today), todayKey == today, show(picture, animated: true) {
                    var saved = gallery
                    if let index = saved.firstIndex(where: { $0.file == picture.file }) { saved[index].seen = true; gallery = saved }
                    UserDefaults.standard.set("\(today)|\(picture.file)", forKey: "pictureOfTheDay")
                }
            }
            return
        }
        // No earlier year to look back on (or a test asked for something specific): a recent purchase.
        // One a day: if the next picture is already drawn and waiting, there is nothing to do.
        if forcedCast == nil, gallery.contains(where: { !$0.seen && $0.receipt == true }) { return }
        let saved = gallery
        let lately = Set(saved.suffix(8).compactMap(\.merchant))
        let recent = Array(highlights.prefix(15))
        var pick = recent.filter { !lately.contains($0.merchant) }.randomElement() ?? recent.randomElement()!
        // About one picture in three goes back to a trip: the two of them there, holding a receipt from it.
        let latelyTrips = Set(saved.suffix(6).compactMap(\.trip))
        let fresh = lastTrips.filter { !lately.contains($0.merchant) && !($0.trip.map(latelyTrips.contains) ?? false) }
        if pick.trip == nil, let memory = fresh.randomElement(), forcedTrip || Int.random(in: 0..<3) == 0 { pick = memory }
        if await draw(pick) == nil { preparedThisLaunch = false }
    }

    private static func season(for date: Date?) -> String? {
        guard let date else { return nil }
        switch Calendar.current.component(.month, from: date) {
        case 12, 1, 2: return "winter"
        case 3, 4, 5: return "spring"
        case 6, 7, 8: return "summer"
        default: return "autumn"
        }
    }

    /// Draws one picture about one real purchase and files it with the others. Nil if nothing usable came back.
    private func draw(_ pick: Highlight, avoidingStyle: String? = nil) async -> Picture? {
        guard let photo = Self.photo else { return nil }
        // Who stars this time: Tony, Paul, or the two of them, a third of the time each. Whoever has
        // appeared least in the recent pictures goes next, and never the same as last time.
        var cast: [(name: String, photo: Data)] = [(Self.primaryName, photo)]
        var who = "tony"
        if let paul = Self.paulPhoto {
            let lately = gallery.suffix(9).compactMap(\.who)
            let last: String = lately.last ?? ""
            let all: [String] = ["tony", "paul", "both"]
            let options: [String] = all.filter { $0 != last }
            let times = { (o: String) -> Int in lately.filter { $0 == o }.count }
            let fewest = options.map(times).min() ?? 0
            let fair: String = options.filter { times($0) == fewest }.randomElement() ?? "tony"
            if let forcedCast { who = forcedCast } else { who = fair }
            cast = who == "tony" ? [(Self.primaryName, photo)] : who == "paul" ? [(Self.partnerName, paul)] : [(Self.primaryName, photo), (Self.partnerName, paul)]
        }
        async let chosen = CloudImage.bestModel()
        let names = cast.map(\.name)
        async let planned = CloudImage.scene(merchant: pick.merchant, category: pick.category.displayName, amount: pick.amount, cast: names,
                                             trip: pick.trip, tripPlace: pick.tripPlace,
                                             visitCount: pick.visitCount, yearsAgo: pick.yearsAgo,
                                             orderItem: pick.orderItem, season: Self.season(for: pick.date))
        let model = await chosen
        guard let scene = await planned else {
            if ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil { print("DEBUG PICTURE no scene came back for \(pick.merchant)") }
            return nil
        }
        // A style none of the last several pictures used, tuned to trips vs everyday purchases.
        var usedLately = Set(gallery.suffix(7).compactMap(\.style))
        if let avoidingStyle { usedLately.insert(avoidingStyle) }
        let style = CloudImage.style(forTrip: pick.trip != nil, excluding: usedLately)
        // The receipt in his hand is the point of the picture: the real place, what it sells, the real total.
        let receipt = CloudImage.Receipt(merchant: pick.merchant, what: scene.what, total: Money.format(pick.amount))
        var drawn: Data?, used = model, bestMarks = Int.min
        // Drawn up to three times, keeping the best: a picture whose receipt can't be read, reads
        // wrong or isn't in anyone's hand is tried again.
        for attempt in 0..<3 {
            let with = attempt == 2 && model != CloudImage.defaultModel ? CloudImage.defaultModel : model
            guard let candidate = await CloudImage.draw(scene: scene.scene, cast: cast, model: with, style: style.look, receipt: receipt),
                  NSImage(data: candidate) != nil else { continue }
            let marks = await CloudImage.receiptReads(candidate, receipt: receipt)
            if ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil { print("DEBUG PICTURE attempt \(attempt + 1) receipt marks: \(marks.map(String.init) ?? "unknown") of 4") }
            if (marks ?? 4) > bestMarks { drawn = candidate; used = with; bestMarks = marks ?? 4 }
            if bestMarks >= 4 { break }
        }
        guard let drawn else {
            if ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil { print("DEBUG PICTURE nothing was drawn (model \(model))") }
            return nil
        }

        let file = "tony-\(Int(Date.now.timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).png"
        guard (try? drawn.write(to: folder.appendingPathComponent(file), options: .atomic)) != nil else { return nil }
        let picture = Picture(file: file, caption: scene.caption, merchant: pick.merchant,
                              date: pick.date.map { DateParsing.iso.string(from: $0) }, seen: false, model: used, style: style.id, who: who,
                              amount: pick.amount, trip: pick.trip, receipt: true, entry: pick.entry?.uuidString)
        var saved = gallery
        saved.append(picture)
        // Keep the last thirty; older ones go, with their files.
        while saved.count > 30 { try? FileManager.default.removeItem(at: folder.appendingPathComponent(saved.removeFirst().file)) }
        gallery = saved
        if ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil {
            print("DEBUG PICTURE next: \(pick.merchant) [\(used), \(style.id), \(who)] \(scene.caption)\n  scene: \(scene.scene)")
        }
        return picture
    }
}

// MARK: - The banner on the Overview

struct BannerCard: View {
    private var store: BudgetStore { .shared }
    @State private var daily = DailyPicture.shared

    var body: some View {
        // The picture hangs clean, like a print; its caption sits beneath it like a gallery label.
        // (Words laid over a picture depend on the picture; words on paper never fail to read.)
        VStack(alignment: .leading, spacing: 14) {
            Color.black.opacity(0.06)
                .aspectRatio(21.0 / 9.0, contentMode: .fit)
                .overlay {
                    // Decoded on another thread: a megabyte of picture must not hold up the page it sits on.
                    if let image = daily.image ?? daily.cartoon {
                        ReadyImage(image: image)
                            .id(ObjectIdentifier(image))
                            .transition(.opacity)
                    }
                    if daily.isRedrawing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Drawing a new daydream…").font(.callout.weight(.medium))
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .transition(.opacity)
                    }
                }
                .clipShape(.rect(cornerRadius: 18, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline) }
                .shadow(color: .black.opacity(0.10), radius: 16, y: 6)
                .onTapGesture { if daily.source != nil { open() } }
                .contextMenu {
                    if CloudAI.isEnabled {
                        if daily.current?.merchant != nil {
                            Button("Redraw in a New Style", systemImage: "paintbrush") { daily.redrawCurrentInNewStyle() }
                                .disabled(daily.isGenerating)
                        }
                        Button("Draw Another Daydream", systemImage: "sparkles") { daily.drawAnotherNow() }
                            .disabled(daily.isGenerating)
                        Divider()
                    }
                    Button("Share Picture…", systemImage: "square.and.arrow.up") { PictureSharing.share(daily) }
                }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(heading.uppercased())
                        .font(Theme.mono(11, .bold))
                        .tracking(1.2)
                        .foregroundStyle(Theme.accent)
                    Text(daily.caption.isEmpty ? "Today's daydream" : daily.caption)
                        .font(.system(size: 24, weight: .bold, design: .serif))
                        .fixedSize(horizontal: false, vertical: true)
                    if let source = daily.source {
                        // The real purchase behind the picture: this is what makes it land.
                        Button { open() } label: {
                            HStack(spacing: 6) {
                                Label(source, systemImage: "receipt")
                                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
                            }
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Show this charge")
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if daily.viewablePool.count > 1 {
                        Button { daily.stepGallery(by: -1) } label: { Image(systemName: "chevron.left") }
                            .disabled(!daily.canStepBack)
                            .help("Earlier picture")
                            .accessibilityLabel("Earlier picture")
                        Button { daily.stepGallery(by: 1) } label: { Image(systemName: "chevron.right") }
                            .disabled(!daily.canStepForward)
                            .help("Later picture")
                            .accessibilityLabel("Later picture")
                    }
                    if CloudAI.isEnabled {
                        Button { daily.drawAnotherNow() } label: {
                            if daily.isRedrawing { ProgressView().controlSize(.small) } else { Image(systemName: "paintbrush") }
                        }
                        .disabled(daily.isGenerating)
                        .help("Draw another daydream")
                        .accessibilityLabel("Draw another daydream")
                    }
                    Button { PictureSharing.share(daily) } label: { Image(systemName: "square.and.arrow.up") }
                        .help("Send today's picture to someone")
                        .accessibilityLabel("Share picture")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(.horizontal, 6)
        }
        // Once the statements are in, quietly get the next picture ready.
        .task(id: "\(store.isImporting)-\(store.transactions.count)") {
            // Tomorrow's picture can wait until today's page is on screen and settled.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, !store.isImporting else { return }
            await daily.prepareNext(highlights: store.recentHighlights(), trips: store.tripHighlights(), memories: store.memoryHighlights())
        }
    }

    /// "On this day · two years ago" when the picture is that; otherwise what it is and today's date.
    private var heading: String {
        if let years = daily.yearsAgo {
            let ago = ["One year", "Two years", "Three years", "Four years", "Five years", "Six years"]
            return "On this day · \(years <= ago.count ? ago[years - 1] : "\(years) years") ago"
        }
        let what = daily.trip.map { "From \($0)" } ?? (daily.source == nil ? "From the daydream file" : "From the receipt drawer")
        return "\(what) · \(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))"
    }

    /// The charge the picture is about: that one charge if it is still here, else everything at the place.
    private func open() {
        if let id = daily.entry, let charge = store.transactions.first(where: { $0.id == id }) {
            store.showCharges(TransactionFilter(ids: [id], title: "\(charge.merchant), \(charge.date.formatted(.dateTime.month(.wide).day().year()))"))
        } else if let merchant = daily.current?.merchant {
            store.showPlace(merchant)
        }
    }
}

// MARK: - Sending the picture to a friend

/// The day's picture with its caption underneath, as one image, handed to the Mac's share menu.
/// Only the picture and its caption go: nothing else from the app.
@MainActor
enum PictureSharing {
    static func card(_ daily: DailyPicture) -> NSImage? {
        guard let image = daily.image else { return nil }
        let view = VStack(alignment: .leading, spacing: 18) {
            Image(nsImage: image).resizable().aspectRatio(21.0 / 9.0, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 22, style: .continuous))
            Text(daily.caption).font(.system(size: 34, weight: .bold, design: .serif))
                .foregroundStyle(Color(red: 0.13, green: 0.12, blue: 0.11))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if let source = daily.source {
                    Text(source.uppercased()).font(Theme.mono(15, .semibold)).tracking(1).foregroundStyle(Color(red: 0.42, green: 0.40, blue: 0.37))
                }
                Spacer()
                Text("Spendthrift").font(.system(size: 20, weight: .bold, design: .serif)).foregroundStyle(Theme.inkFill)
            }
        }
        .padding(34)
        .frame(width: 1200)
        .background(Color(red: 0.969, green: 0.957, blue: 0.929))
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.nsImage
    }

    /// Writes the card to a temporary file; nil if there is no picture.
    static func file(_ daily: DailyPicture) -> URL? {
        guard let card = card(daily), let data = IconRenderer.png(card) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Spendthrift Share", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Spendthrift.png")
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }

    static func share(_ daily: DailyPicture) {
        guard let url = file(daily), let window = NSApp.keyWindow, let view = window.contentView else { return }
        // The menu opens where the button was clicked.
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        NSSharingServicePicker(items: [url]).show(relativeTo: NSRect(x: point.x - 10, y: point.y - 10, width: 20, height: 20), of: view, preferredEdge: .minY)
    }
}

// MARK: - A picture for each trip and event

/// Every trip or event gets its own picture: the two of them (or one) in that place, holding a
/// receipt from it. Drawn the first time the trip is opened, then kept with the other pictures.
@MainActor @Observable
final class TripPictures {
    static let shared = TripPictures()

    struct Kept: Codable, Hashable {
        var file: String
        var caption: String
        var merchant: String
        var amount: Double
        var date: String?
    }

    private(set) var kept: [String: Kept] = [:]
    private(set) var drawing: Set<String> = []
    /// Trips whose picture could not be drawn this sitting, and at which step: said on the page, with a way to try again.
    private(set) var failed: [String: String] = [:]
    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var loadingImages: Set<String> = []

    private let folder: URL = {
        let dir = BudgetPaths().root.appendingPathComponent("Pictures/Trips", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    private var index: URL { folder.appendingPathComponent("trips.json") }

    private init() {
        kept = (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([String: Kept].self, from: $0) } ?? [:]
    }

    /// Keeps an already-drawn trip picture attached when the person renames the trip.
    func renamed(from oldFingerprint: String, to newFingerprint: String) {
        guard oldFingerprint != newFingerprint, let info = kept.removeValue(forKey: oldFingerprint) else { return }
        kept[newFingerprint] = info
        if let img = images.removeValue(forKey: oldFingerprint) { images[newFingerprint] = img }
        if let err = failed.removeValue(forKey: oldFingerprint) { failed[newFingerprint] = err }
        if let data = try? JSONEncoder().encode(kept) { try? data.write(to: index, options: .atomic) }
    }

    func picture(for story: Story) -> (image: NSImage, info: Kept)? {
        let key = story.fingerprint
        guard let info = kept[key] else { return nil }
        if let image = images[key] { return (image, info) }
        let file = folder.appendingPathComponent(info.file)
        if ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil {
            guard let image = NSImage(contentsOf: file) else {
                kept.removeValue(forKey: key)
                if let data = try? JSONEncoder().encode(kept) { try? data.write(to: index, options: .atomic) }
                return nil
            }
            images[key] = image
            return (image, info)
        }
        guard !loadingImages.contains(key) else { return nil }
        loadingImages.insert(key)
        Task.detached(priority: .userInitiated) {
            let loaded = NSImage(contentsOf: file)
            await MainActor.run {
                self.loadingImages.remove(key)
                if let loaded {
                    self.images[key] = loaded
                } else {
                    // Missing or unreadable PNG: clear stale index entry so the trip can redraw instead of looping.
                    self.kept.removeValue(forKey: key)
                    if let data = try? JSONEncoder().encode(self.kept) { try? data.write(to: self.index, options: .atomic) }
                }
            }
        }
        return nil
    }

    func isDrawing(_ story: Story) -> Bool { drawing.contains(story.fingerprint) }

    /// Starts the drawing on its own: it takes half a minute, and leaving the page must not stop it
    /// (a drawing stopped halfway used to count as a failure, and the picture never came).
    func begin(_ story: Story, store: BudgetStore, again: Bool = false) {
        if again { failed[story.fingerprint] = nil }
        Task { await ensure(story, store: store) }
    }

    /// Replaces this trip's picture with a brand new drawing in a fresh style.
    func redraw(_ story: Story, store: BudgetStore) {
        let key = story.fingerprint
        guard CloudAI.isEnabled, !drawing.contains(key) else { return }
        if let old = kept.removeValue(forKey: key) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(old.file))
        }
        images.removeValue(forKey: key)
        failed.removeValue(forKey: key)
        if let data = try? JSONEncoder().encode(kept) { try? data.write(to: index, options: .atomic) }
        Task { await ensure(story, store: store) }
    }

    /// Draws this trip's picture if it has none. Safe to call every time the trip is opened.
    func ensure(_ story: Story, store: BudgetStore) async {
        let key = story.fingerprint
        guard CloudAI.isEnabled, kept[key] == nil, !drawing.contains(key), failed[key] == nil, let tony = DailyPicture.photo else { return }
        // The charge to put on the receipt: the biggest at a place with a name.
        let dull = ["withdrawal", "atm", "fee", "payment", "transfer", "unknown", "airlines", "airways"]
        let charges = store.transactions(in: story).filter { t in t.amount >= 5 && !t.isTransfer && !dull.contains { t.merchant.lowercased().contains($0) } }
        // Something bought while there beats something booked beforehand (insurance, the outfitter's deposit).
        let onTheGround = charges.filter { t in let day = DateParsing.iso.string(from: t.date); return day >= story.start && day <= story.end }
        let pool = onTheGround.count >= 2 ? onTheGround : charges
        guard let pick = pool.sorted(by: { $0.amount > $1.amount }).prefix(4).randomElement() ?? store.transactions(in: story).max(by: { $0.amount < $1.amount }) else { return }
        drawing.insert(key)
        defer { drawing.remove(key) }

        var cast: [(name: String, photo: Data)] = [(DailyPicture.primaryName, tony)]
        if let paul = DailyPicture.paulPhoto {
            cast = [[(DailyPicture.primaryName, tony)], [(DailyPicture.partnerName, paul)], [(DailyPicture.primaryName, tony), (DailyPicture.partnerName, paul)]].randomElement()!
        }
        let castNames = cast.map(\.name)
        async let chosen = CloudImage.bestModel()
        async let planned = CloudImage.scene(merchant: pick.merchant, category: pick.category.displayName, amount: pick.amount,
                                             cast: castNames, trip: story.name, tripPlace: story.place)
        let model = await chosen
        guard let scene = await planned else { failed[key] = "the scene could not be thought up"; return }
        let style = CloudImage.style(forTrip: true, excluding: [])
        let receipt = CloudImage.Receipt(merchant: pick.merchant, what: scene.what, total: Money.format(pick.amount))
        var best: Data?, bestImage: NSImage?, bestMarks = Int.min
        for _ in 0..<2 {
            guard let candidate = await CloudImage.draw(scene: scene.scene, cast: cast, model: model, style: style.look, receipt: receipt),
                  let image = NSImage(data: candidate) else { continue }
            let marks = await CloudImage.receiptReads(candidate, receipt: receipt) ?? 4
            if marks > bestMarks { best = candidate; bestImage = image; bestMarks = marks }
            if bestMarks >= 4 { break }
        }
        guard let best, let image = bestImage else { failed[key] = "the picture did not come back"; return }
        let file = "trip-\(Int(Date.now.timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).png"
        guard (try? best.write(to: folder.appendingPathComponent(file), options: .atomic)) != nil else { failed[key] = "the picture could not be saved"; return }
        images[key] = image
        withAnimation(.easeInOut(duration: 0.4)) {
            kept[key] = Kept(file: file, caption: scene.caption, merchant: pick.merchant, amount: pick.amount, date: DateParsing.iso.string(from: pick.date))
        }
        if let data = try? JSONEncoder().encode(kept) { try? data.write(to: index, options: .atomic) }
        if ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil { print("DEBUG TRIP PICTURE \(story.name): \(pick.merchant) \(pick.amount) marks \(bestMarks) | \(scene.caption)") }
    }
}

/// The picture at the head of a trip's page: there at once if it was drawn before, otherwise a
/// quiet "drawing" strip that the page doesn't wait on.
struct TripPictureCard: View {
    let story: Story
    @State private var pictures = TripPictures.shared

    var body: some View {
        // A stack, not a group: it has to exist even while empty, or the drawing below would never start.
        VStack(spacing: 0) {
            if let (image, info) = pictures.picture(for: story) {
                VStack(alignment: .leading, spacing: 10) {
                    Color.black.opacity(0.06)
                        .aspectRatio(21.0 / 9.0, contentMode: .fit)
                        .overlay { ReadyImage(image: image).id(ObjectIdentifier(image)) }
                        .clipShape(.rect(cornerRadius: 16, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline) }
                        .shadow(color: .black.opacity(0.10), radius: 14, y: 5)
                        .contextMenu {
                            if CloudAI.isEnabled {
                                Button("Redraw in a New Style", systemImage: "paintbrush") { pictures.redraw(story, store: .shared) }
                            }
                        }
                    Text(info.caption).font(.system(size: 19, weight: .bold, design: .serif)).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Image(systemName: "receipt")
                        LinkText(text: info.merchant, help: "Open \(info.merchant): every charge, by month") { BudgetStore.shared.showPlace(info.merchant) }
                        Text("· \(Money.format(info.amount))").font(.callout)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                .transition(.opacity)
            } else if let why = pictures.failed[story.fingerprint] {
                HStack(spacing: 10) {
                    Image(systemName: "paintbrush").foregroundStyle(.secondary)
                    Text("No picture this time: \(why).").font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Try Again") { pictures.begin(story, store: .shared, again: true) }.controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.sheet, in: .rect(cornerRadius: 11, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline) }
            } else if pictures.isDrawing(story) {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Drawing a picture from this \(story.kind == .trip ? "trip" : "event")…").font(.callout).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.sheet, in: .rect(cornerRadius: 11, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline) }
            }
        }
        .task(id: story.fingerprint) { pictures.begin(story, store: .shared) }
    }
}

// MARK: - Month-in-Review Premiere Posters

/// A bespoke premiere poster for each finished month's recap, starring Tony & Paul celebrating
/// that month's highlights. Drawn once on demand and kept on disk; offline falls back to the daily picture.
@MainActor @Observable
final class MonthPictures {
    static let shared = MonthPictures()

    struct Kept: Codable, Hashable {
        var file: String
        var caption: String
    }

    private(set) var kept: [String: Kept] = [:]
    private(set) var images: [String: NSImage] = [:]
    private(set) var drawing: Set<String> = []
    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private var failed: Set<String> = []

    private let folder: URL = {
        let dir = BudgetPaths().root.appendingPathComponent("Pictures/Months", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    private var index: URL { folder.appendingPathComponent("months.json") }

    private init() {
        kept = (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([String: Kept].self, from: $0) } ?? [:]
    }

    func picture(for month: Month) -> (image: NSImage, info: Kept)? {
        let key = month.key
        guard let info = kept[key] else { return nil }
        if let image = images[key] { return (image, info) }
        guard !loading.contains(key) else { return nil }
        loading.insert(key)
        let file = folder.appendingPathComponent(info.file)
        Task.detached(priority: .userInitiated) {
            let loaded = NSImage(contentsOf: file)
            await MainActor.run {
                self.loading.remove(key)
                if let loaded {
                    self.images[key] = loaded
                } else {
                    self.kept.removeValue(forKey: key)
                    if let data = try? JSONEncoder().encode(self.kept) { try? data.write(to: self.index, options: .atomic) }
                }
            }
        }
        return nil
    }

    func ensure(month: Month, store: BudgetStore) async {
        let key = month.key
        guard CloudAI.isEnabled, kept[key] == nil, !drawing.contains(key), !failed.contains(key), let tony = DailyPicture.photo else { return }
        let spending = store.spending(in: month)
        guard spending.count >= 5 else { return }
        drawing.insert(key)
        defer { drawing.remove(key) }
        let total = Money.format(store.totalSpent(in: month), cents: false)
        let topCat = store.categoryTotals(in: month).first?.category.displayName ?? "Everyday spending"
        let topPlace = store.topMerchants(in: month, limit: 1).first?.name ?? topCat
        let trip = store.stories.first { $0.start <= "\(month.key)-31" && $0.end >= "\(month.key)-01" }?.name
        var cast: [(name: String, photo: Data)] = [(DailyPicture.primaryName, tony)]
        if let paul = DailyPicture.paulPhoto { cast.append((DailyPicture.partnerName, paul)) }
        let castNames = cast.map(\.name)
        async let chosen = CloudImage.bestModel()
        async let planned = CloudImage.monthPosterScene(month: month.title, totalSpent: total, topCategory: topCat,
                                                        topMerchant: topPlace, trip: trip, cast: castNames)
        let model = await chosen
        guard let scene = await planned else { failed.insert(key); return }
        let style = CloudImage.style(forTrip: trip != nil, excluding: [])
        let receipt = CloudImage.Receipt(merchant: month.title, what: scene.what, total: total)
        guard let data = await CloudImage.draw(scene: scene.scene, cast: cast, model: model, style: style.look, receipt: receipt),
              let image = NSImage(data: data) else { failed.insert(key); return }
        let file = "month-\(key)-\(Int(Date.now.timeIntervalSince1970)).png"
        guard (try? data.write(to: folder.appendingPathComponent(file), options: .atomic)) != nil else { failed.insert(key); return }
        images[key] = image
        withAnimation(.easeInOut(duration: 0.4)) {
            kept[key] = Kept(file: file, caption: scene.caption)
        }
        if let encoded = try? JSONEncoder().encode(kept) { try? encoded.write(to: index, options: .atomic) }
    }
}
