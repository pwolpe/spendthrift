import Foundation
import PDFKit
import AppKit
import Vision

// MARK: - Reading the pictures of paid checks

/// A statement says "Check #109 $175,000" and nothing more; the picture of the check, printed on a
/// later page, says who it was written to and what for. The model reads those pictures.
/// Before any check image leaves the Mac, Vision locates and paints black bars over the account
/// holder's name, street address, city/ZIP, MICR routing & account numbers, and SSNs/phones/emails.
enum CheckReader {
    struct Check: Sendable {
        var number: String
        var amount: Double
        var payee: String
        var memo: String
        var category: Category?
        var confident: Bool
    }

    private static let checkPageRE = try! NSRegularExpression(pattern: #"(?i)check images|check ?# ?\d+ +date +\d|#0{3,}\d+ +\$[\d,]+\.\d\d"#)
    private static let sensitiveNumberRE = try! NSRegularExpression(pattern: #"\b\d{3}-?\d{2}-?\d{4}\b|\b\d{8,}\b"#)
    private static let captionRE = try! NSRegularExpression(pattern: #"(?i)\bcheck\s*#|\bamount\s*\$|\$\s*[\d,]+\.\d{2}\b"#)
    private static let micrDigitsRE = try! NSRegularExpression(pattern: #"[⑆⑇⑈⑉]|(?:\d[\s|:;\-]*){8,}"#)

    private static func stripSensitive(_ s: String) -> String {
        sensitiveNumberRE.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The pages of a statement that show check pictures (their captions are text: "Check # 109 Date … Amount …").
    static func picturePages(of document: PDFDocument) -> [PDFPage] {
        (0..<min(document.pageCount, 60)).compactMap { document.page(at: $0) }.filter { page in
            guard let text = page.string else { return false }
            return checkPageRE.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }.prefix(4).map { $0 }
    }

    /// Extracts holder names from the statement's first few pages so they can be masked out of check images.
    static func holderNames(in document: PDFDocument) -> Set<String> {
        let head = (0..<min(document.pageCount, 3)).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
        return Redactor.holderNames(in: head)
    }

    /// Visually masks account holder names, addresses, MICR routing/account numbers, SSNs, phones, and emails.
    /// Returns nil if Vision OCR fails, so an unredacted check image never leaves the Mac.
    nonisolated static func redact(_ cgImage: CGImage, holderNames: Set<String> = []) -> CGImage? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: cgImage).perform([request])) != nil else { return nil }
        let seen = (request.results ?? []).compactMap { obs in obs.topCandidates(1).first.map { (box: obs.boundingBox, text: $0.string) } }

        let nameTokens: [String] = holderNames.flatMap { full -> [String] in
            let parts = full.split(whereSeparator: \.isWhitespace).map(String.init)
            var out = [full.lowercased()]
            if let last = parts.last, last.count >= 3 { out.append(last.lowercased()) }
            return out
        }

        var masks: [CGRect] = []
        var addressBoxes: [CGRect] = []

        for item in seen {
            let t = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            let ns = NSRange(t.startIndex..., in: t)
            let isCaption = captionRE.firstMatch(in: t, range: ns) != nil
            let isAddress = Redactor.isAddressLine(t)
            let normalized = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let hasSensitiveNumber = !isCaption && (
                micrDigitsRE.firstMatch(in: t, range: ns) != nil
                || sensitiveNumberRE.firstMatch(in: t, range: ns) != nil
                || Redactor.scrub(normalized) != normalized
            )
            let lower = t.lowercased()
            let hasHolder = !isCaption && nameTokens.contains { token in
                lower.range(of: "\\b" + NSRegularExpression.escapedPattern(for: token) + "\\b", options: .regularExpression) != nil
            }
            if isAddress {
                addressBoxes.append(item.box)
                masks.append(item.box)
            } else if hasSensitiveNumber || hasHolder {
                masks.append(item.box)
            }
        }

        // Also mask the line directly above any detected street address on the check (the printed account holder's name).
        for addr in addressBoxes {
            for item in seen {
                let t = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty, captionRE.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) == nil else { continue }
                let dy = item.box.minY - addr.maxY
                let sameColumn = abs(item.box.minX - addr.minX) < max(addr.width, 0.12)
                if dy >= -0.005, dy <= max(addr.height * 2.2, 0.03), sameColumn {
                    masks.append(item.box)
                }
            }
        }

        let w = cgImage.width, h = cgImage.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        for box in masks {
            let padX = max(CGFloat(w) * 0.006, 6), padY = max(CGFloat(h) * 0.004, 4)
            let rect = CGRect(x: box.minX * CGFloat(w) - padX,
                              y: box.minY * CGFloat(h) - padY,
                              width: box.width * CGFloat(w) + padX * 2,
                              height: box.height * CGFloat(h) + padY * 2)
            ctx.fill(rect)
        }
        return ctx.makeImage()
    }

    @MainActor static func picture(of page: PDFPage, holderNames: Set<String> = []) -> Data? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = 1_700 / max(bounds.width, 1)
        let size = NSSize(width: bounds.width * scale, height: bounds.height * scale)
        let image = page.thumbnail(of: size, for: .mediaBox)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let redacted = redact(cg, holderNames: holderNames) else { return nil }
        return IconRenderer.png(NSImage(cgImage: redacted, size: size))
    }

    static func read(_ picture: Data) async -> [Check]? {
        guard let key = CloudKey.load() else { return nil }
        let question = """
        This page of a bank statement shows pictures of paid checks, each with a printed caption giving its number and \
        amount. For every check you can read, reply with:
        - number: the check number from the caption, digits only, without leading zeros
        - amount: the amount from the caption, as a number
        - payee: who it is made out to ("Pay to the order of"), written out properly ("United States Treasury", not "US Treas")
        - memo: what the memo or "For" line says, in a few words; "" if blank or unreadable
        - category: exactly one of: \(Category.pickable.map(\.rawValue).joined(separator: "; "))
        - confident: true if the payee is clearly readable and the category follows from the payee or memo; false if you are guessing

        A check to the US Treasury, the IRS or a state tax department is "Income Taxes". A check to an investment fund, \
        a REIT or a brokerage is "Investing & Capital Calls". Rent, a contractor, a housing association or condo, furniture and repairs \
        are Home. A check to a person with nothing to say what it was for is Other, with confident false.
        Never copy an account number, routing number or Social Security number into any field.
        Reply with JSON only: {"checks": [{"number": "", "amount": 0, "payee": "", "memo": "", "category": "", "confident": true}]}
        """
        let model = CloudAI.model
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 3_000,
            "usage": ["include": true],
            "messages": [["role": "user", "content": [
                ["type": "text", "text": question],
                ["type": "image_url", "image_url": ["url": "data:image/png;base64," + picture.base64EncodedString()]],
            ]]],
        ]
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Spendthrift", forHTTPHeaderField: "X-Title")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              CloudSpend.note(job: "Reading checks", model: model, usage: object["usage"] as? [String: Any]) == (),
              let message = (object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let text = message["content"] as? String, let list = CloudAI.object(from: text)?["checks"] as? [[String: Any]] else { return nil }
        return list.compactMap { item in
            let number = ((item["number"] as? String) ?? (item["number"] as? Int).map(String.init) ?? "").filter(\.isNumber)
            let trimmed = String(number.drop(while: { $0 == "0" }))
            guard !trimmed.isEmpty, let amount = (item["amount"] as? Double) ?? (item["amount"] as? String).flatMap(MoneyParsing.parse),
                  let rawPayee = item["payee"] as? String else { return nil }
            // Belt and braces: nothing shaped like a Social Security or account number is kept.
            let payee = stripSensitive(rawPayee)
            guard payee.filter(\.isLetter).count >= 2 else { return nil }
            let memo = stripSensitive((item["memo"] as? String) ?? "")
            let category = (item["category"] as? String).flatMap { wanted in Category.pickable.first { $0.rawValue.caseInsensitiveCompare(wanted) == .orderedSame } }
            return Check(number: trimmed, amount: abs(amount), payee: String(payee.prefix(60)), memo: String(memo.prefix(80)),
                         category: category, confident: (item["confident"] as? Bool) ?? false)
        }
    }
}
