import SwiftUI
import AppKit

/// Business logos, fetched once from the business's own website icon and kept on disk.
/// A list of real logos reads at a glance in a way that colored category squares don't.
@MainActor
final class LogoStore {
    static let shared = LogoStore()

    /// One observable cell per domain so one arriving logo only redraws the rows showing that logo.
    @MainActor @Observable
    final class Slot {
        var image: NSImage?
    }

    private var slots: [String: Slot] = [:]
    private var requested: Set<String> = []
    private var waiting: [String] = []
    private var running = 0
    private let online = ProcessInfo.processInfo.environment["SPENDTHRIFT_NO_CLOUD"] == nil
    private let folder: URL = {
        let dir = BudgetPaths().root.appendingPathComponent("Logos", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private enum FetchResult: Sendable {
        case found(Data)
        case missing
        case failed
    }

    private func slot(for domain: String) -> Slot {
        if let existing = slots[domain] { return existing }
        let created = Slot()
        slots[domain] = created
        return created
    }

    /// The logo if it's already here; otherwise nil now, and it appears when it arrives.
    func logo(for rawDomain: String) -> NSImage? {
        guard let domain = LogoFinder.clean(rawDomain) else { return nil }
        let cell = slot(for: domain)
        if let image = cell.image { return image }
        guard !requested.contains(domain) else { return nil }
        requested.insert(domain)
        let file = folder.appendingPathComponent(domain + ".png")
        let miss = folder.appendingPathComponent(domain + ".none")
        let allowNetwork = online
        Task.detached(priority: .utility) {
            if let image = NSImage(contentsOf: file) {
                await MainActor.run { cell.image = image }
                return
            }
            // Looked before and found nothing: don't ask again for a month.
            if let date = (try? miss.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               Date.now.timeIntervalSince(date) < 30 * 24 * 3600 { return }
            guard allowNetwork else { return }
            await MainActor.run {
                self.waiting.append(domain)
                self.pump()
            }
        }
        return nil
    }

    private func pump() {
        while running < 6, let domain = waiting.popLast() {
            running += 1
            let file = folder.appendingPathComponent(domain + ".png")
            let miss = folder.appendingPathComponent(domain + ".none")
            let cell = slot(for: domain)
            Task {
                let result = await Self.fetch(domain)
                running -= 1
                switch result {
                case .found(let data):
                    if let image = NSImage(data: data) {
                        cell.image = image
                        Task.detached(priority: .utility) { try? data.write(to: file, options: .atomic) }
                    }
                case .missing:
                    Task.detached(priority: .utility) { try? Data().write(to: miss, options: .atomic) }
                case .failed:
                    // Transient network failure: allow retry later.
                    requested.remove(domain)
                }
                pump()
            }
        }
    }

    nonisolated private static func fetch(_ domain: String) async -> FetchResult {
        guard let url = URL(string: "https://www.google.com/s2/favicons?sz=128&domain=\(domain)") else { return .missing }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .failed }
        if status == 404 { return .missing }
        guard status == 200 else { return .failed }
        guard let image = NSImage(data: data),
              let rep = image.representations.first, rep.pixelsWide >= 48 else {
            // (A 16-pixel reply is the service's "no icon" placeholder globe.)
            return .missing
        }
        return .found(data)
    }
}

/// A place's logo when one is known, otherwise its category's icon.
struct MerchantIcon: View {
    /// Read directly rather than from the environment: this icon is drawn in tables, menus,
    /// exported pages and pictures of screens, and not all of those pass the environment down.
    private var store: BudgetStore { .shared }
    let name: String
    let category: Category
    var size: CGFloat = 32

    var body: some View {
        if let domain = store.domain(forPlace: name), let logo = LogoStore.shared.logo(for: domain) {
            Image(nsImage: logo)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .padding(size * 0.12)
                .frame(width: size, height: size)
                .background(Color.white, in: .rect(cornerRadius: size * 0.28, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                .transition(.opacity)
        } else {
            CategoryIcon(category: category, size: size)
        }
    }
}
