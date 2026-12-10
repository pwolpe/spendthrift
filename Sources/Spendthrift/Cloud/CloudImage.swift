import Foundation

// MARK: - Drawing Tony

/// The banner picture, drawn by a cloud image model from Tony's real photo: a cartoon of him living
/// out a daydream about a purchase he really made. The photo goes along every time so it stays him.
enum CloudImage {
    static let defaultModel = Models.image
    private static let modelKey = "cloudImageModel"
    private static let defaultStampKey = "cloudImageDefaultModel"
    private static let checkedKey = "cloudImageModelCheckedAt"

    /// Resets any cached image model choice whenever the app ships with a newer `Models.image` default.
    static func syncDefaultModel(in defaults: UserDefaults = .standard, shipped: String = defaultModel) {
        if defaults.string(forKey: defaultStampKey) != shipped {
            defaults.removeObject(forKey: modelKey)
            defaults.removeObject(forKey: checkedKey)
            defaults.set(shipped, forKey: defaultStampKey)
        }
    }

    static var model: String {
        get {
            syncDefaultModel()
            return UserDefaults.standard.string(forKey: modelKey) ?? defaultModel
        }
        set {
            UserDefaults.standard.set(defaultModel, forKey: defaultStampKey)
            UserDefaults.standard.set(newValue, forKey: modelKey)
        }
    }

    /// The best image model on offer today. Prefers the shipped `Models.image` when OpenRouter serves it,
    /// and falls back to letting the writing model choose from current image-to-image models if it is ever retired.
    static func bestModel() async -> String {
        syncDefaultModel()
        let lastChecked = UserDefaults.standard.double(forKey: checkedKey)
        if lastChecked > 0, Date.now.timeIntervalSince1970 - lastChecked < 7 * 86_400,
           UserDefaults.standard.string(forKey: modelKey) != nil {
            return model
        }
        guard let url = URL(string: "https://openrouter.ai/api/v1/models"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let all = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]] else { return model }
        let candidates = all.filter { entry in
            let shape = entry["architecture"] as? [String: Any]
            let id = entry["id"] as? String ?? ""
            return (shape?["output_modalities"] as? [String])?.contains("image") == true
                && (shape?["input_modalities"] as? [String])?.contains("image") == true
                && !id.hasPrefix("openrouter/")
        }
        let ids = candidates.compactMap { $0["id"] as? String }
        guard !ids.isEmpty else { return model }
        if ids.contains(defaultModel) {
            model = defaultModel
            UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: checkedKey)
            return defaultModel
        }
        let lines = candidates.map { entry -> String in
            let released = Date(timeIntervalSince1970: (entry["created"] as? Double) ?? 0).formatted(.iso8601.year().month().day())
            let about = String(((entry["description"] as? String) ?? "").prefix(220)).replacingOccurrences(of: "\n", with: " ")
            return "\(entry["id"] as? String ?? "") | \(entry["name"] as? String ?? "") | released \(released) | \(about)"
        }
        let system = """
        Choose the one image model that will draw the best picture for this job: given a photo of a real man, \
        draw a rich, funny, cartoon illustration of him in an imagined scene, keeping his face unmistakably his. \
        Prefer the most capable, most recently released model with a strong record of keeping a person's likeness \
        from a reference photo. Avoid "lite", "mini" and "preview" versions, and prefer a model that draws in \
        around ten seconds over a slower one of similar quality. Reply with JSON only: {"model": "<id exactly as listed>"}
        """
        let reply = await Timeout.run(30) {
            try? await CloudAI.complete(job: "Daily picture: planning", system: system, user: lines.joined(separator: "\n"), json: true, maxTokens: 2_000, timeout: 25)
        }
        if let reply, let choice = CloudAI.object(from: reply)?["model"] as? String, ids.contains(choice) {
            model = choice
            UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: checkedKey)
            return choice
        }
        let fallback = ids.contains(model) ? model : defaultModel
        if reply != nil { UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: checkedKey) }
        return fallback
    }

    struct Scene: Sendable {
        let scene: String
        let caption: String
        /// What that business sells, in two or three words, for the receipt ("Coffee & donuts").
        let what: String
    }

    /// The words printed on the receipt someone in the picture holds.
    struct Receipt: Sendable {
        let merchant: String
        let what: String
        let total: String
        /// Short enough to print large: "FARMER AND THE FISH".
        var heading: String {
            var words: [String] = []
            for word in merchant.uppercased().split(separator: " ").map(String.init) {
                if (words + [word]).joined(separator: " ").count > 26, !words.isEmpty { break }
                words.append(word)
            }
            return String(words.joined(separator: " ").prefix(26))
        }
    }

    /// One sentence saying what is going on in the picture, and the dry line printed under it.
    static func scene(merchant: String, category: String, amount: Double, cast: [String] = ["Tony"],
                      trip: String? = nil, tripPlace: String? = nil,
                      visitCount: Int = 1, yearsAgo: Int? = nil, orderItem: String? = nil, season: String? = nil) async -> Scene? {
        guard !cast.isEmpty else { return nil }
        let system = """
        You design the picture at the top of Spendthrift, a playful personal budgeting app starring two friends, \
        Tony and Paul. Each picture is a wildly detailed, joyful Walter Mitty daydream: an ordinary purchase really made, \
        blown up into an unforgettable cinematic comedy adventure. Seeing it should make them laugh out loud, because \
        it is so specifically about where they really spent money.

        Character chemistry:
        - Tony is the exuberant, big-hearted adventurer who leans headfirst into the fantasy with dramatic flair and swagger.
        - Paul is his wry, observant partner-in-crime — half amused co-conspirator, half deadpan bookkeeper — who might \
        be navigating with an absurdly serious brass compass, holding up a scoreboard, balancing a tray, or presenting the \
        receipt like official evidence while Tony strikes the heroic pose (or swapping roles whenever funnier).

        Given the purchase, reply with JSON only: {"scene": "...", "receipt": "...", "what": "...", "caption": "..."}

        scene: two vivid sentences describing the daydream: what he is (or they are), what they are doing, what they wear, \
        the expressive visual comedy, and the lush cinematic setting. Tie it concretely to this exact business: what it sells, \
        its signature colors, its atmosphere, and any real detail provided (first visit vs regular, specific item ordered, trip \
        location, season, or throwback year). Pack the midground and background with witty storytelling props and funny \
        supporting characters (curious animals, impressed bystanders, tiny absurd details). Any costume must leave each man's \
        whole face clearly visible — never helmets, visors, masks or dark sunglasses. Do not ask for any words, lettering or \
        logos in the picture other than the receipt below.

        receipt: one sentence. In every picture one of them is holding the receipt for this purchase, and it is part of the \
        visual joke. Say who holds it and how, so that it belongs naturally in this scene: held aloft like a championship \
        trophy, studied like a treasure map, handed to a dragon, held up as a ticket at the velvet rope, presented to a \
        bewildered referee. It is always an ordinary long white paper till receipt, held flat and facing us, big and close \
        enough to read; never rolled up, folded, crumpled, burning or turned away. Do not write what it says.

        what: what this business sells, in one to three plain words, as a receipt would list it ("Coffee & donuts", \
        "Groceries", "Car ride", "Electricity", "Dinner for two"). Do not invent brands that were not given.

        caption: one dry, fond line to print under the picture, at most 12 words, in the voice of a deadpan \
        bookkeeper who is quietly amused by this purchase and this daydream. Wry, specific, never scolding. \
        No awards-show language, no "Nominated", no exclamation marks. Do not mention the amount.
        """
        // A different flavor of daydream each time, so the pictures don't settle into one joke.
        let flavor = ["a blockbuster action movie", "a retro space adventure", "a medieval legend", "a suave spy thriller",
                      "a BBC nature documentary", "an Olympic gold-medal final", "a golden-age superhero comic",
                      "a lush jungle expedition", "a stadium rock concert", "a mischievous fairy tale", "a clever heist movie",
                      "a sun-baked spaghetti western", "a campy monster movie", "a grand old Hollywood musical",
                      "a heroic polar expedition", "a theatrical magic show", "a sweeping samurai epic",
                      "a vintage three-ring circus", "a swashbuckling pirate voyage", "a Jules Verne deep-sea voyage",
                      "a Wes Anderson grand hotel caper", "a Formula 1 victory lap", "a time-machine expedition"].randomElement()!
        let who = cast.count > 1
            ? " This picture stars both friends, \(cast.joined(separator: " and ")), together: start the scene with \"they are\" and give Tony and Paul complementary comic roles that play off each other. Say by name which of them holds the receipt. The caption may name them both."
            : " This picture stars \(cast[0]) alone: \"he\" is \(cast[0]), the only one of the two friends in the picture, and he is the one holding the receipt. Do not mention or include \(cast[0] == "Tony" ? "Paul" : "Tony"), and do not use either name in the scene or the receipt sentence: write \"he\"."
        var extras: [String] = []
        let place = [trip, tripPlace].compactMap { $0 }.joined(separator: ", ")
        if !place.isEmpty {
            extras.append("This was bought on a trip: \(place). Set the daydream unmistakably there: its landscape, landmarks, architecture, weather and local color, with this business woven into the scene.")
        }
        if let yearsAgo, yearsAgo >= 1 {
            extras.append("This is a nostalgic \"on this day \(yearsAgo) \(yearsAgo == 1 ? "year" : "years") ago\" flashback: add subtle playful time-travel or vintage-memory props.")
        }
        if visitCount == 1 {
            extras.append("This was a very first visit to this place: weave in a playful \"uncharted territory / first expedition\" note.")
        } else if visitCount >= 15 {
            extras.append("He is a legendary regular here (\(visitCount) visits): weave in a funny VIP-regular detail like a reserved golden booth, a portrait on the wall, or staff greeting him like royalty.")
        }
        if let orderItem, !orderItem.isEmpty {
            extras.append("The actual item ordered was: \(orderItem). Make that exact object a hilarious oversized or heroic prop in the daydream.")
        }
        if let season, !season.isEmpty {
            extras.append("Season: \(season).")
        }
        let extraText = extras.isEmpty ? "" : " " + extras.joined(separator: " ")
        let user = "Purchase: \(merchant) (\(category)), \(Money.format(amount)). This time, make the daydream \(flavor).\(extraText)\(who) Hats, helmets and masks stay off so every face shows clearly."
        let reply = await Timeout.run(40) {
            try? await CloudAI.complete(job: "Daily picture: planning", system: system, user: user, json: true, maxTokens: 3_000, temperature: 1.0, timeout: 35)
        }
        guard let reply, let o = CloudAI.object(from: reply), var scene = (o["scene"] as? String), !scene.isEmpty else { return nil }
        if let holding = o["receipt"] as? String, !holding.isEmpty { scene += " " + holding }
        let what = String(((o["what"] as? String) ?? category).prefix(26))
        var caption = ((o["caption"] as? String) ?? "").replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\" \n"))
        if caption.isEmpty || caption.count > 120 || caption.hasPrefix("Nominated") { caption = "Filed under: worth it. \(merchant)." }
        return Scene(scene: scene, caption: caption, what: what.isEmpty ? category : what)
    }

    /// Plans a bespoke Month-in-Review premiere poster celebrating one finished month.
    static func monthPosterScene(month: String, totalSpent: String, topCategory: String, topMerchant: String,
                                 trip: String?, cast: [String]) async -> Scene? {
        guard !cast.isEmpty else { return nil }
        let system = """
        You design a celebratory end-of-month poster starring two friends, Tony and Paul, wrapping up one month of life \
        in Spendthrift. Reply with JSON only: {"scene": "...", "what": "...", "caption": "..."}.
        scene: two vivid sentences describing a festive movie-premiere or magazine-cover tableau starring both friends \
        celebrating the highlights of this month (their top category, favorite spot, and any trip). Tony strikes a triumphant \
        pose; Paul holds up a giant crisp paper ledger receipt summarizing the month with an amused grin. No masks or helmets. \
        Do not ask for any text or words in the image except the receipt.
        what: 2-3 words summarizing the month's theme ("\(month) recap").
        caption: one wry, warm bookkeeper line under 12 words, no exclamation marks, no dollar amounts.
        """
        let tripNote = trip.map { " Highlight trip: \($0)." } ?? ""
        let user = "Month: \(month). Total spent: \(totalSpent). Top category: \(topCategory). Most visited spot: \(topMerchant).\(tripNote) Cast: \(cast.joined(separator: " and "))."
        let reply = await Timeout.run(35) {
            try? await CloudAI.complete(job: "Month poster: planning", system: system, user: user, json: true, maxTokens: 2_000, temperature: 0.9, timeout: 30)
        }
        guard let reply, let o = CloudAI.object(from: reply), let scene = o["scene"] as? String, !scene.isEmpty else { return nil }
        let what = String(((o["what"] as? String) ?? "\(month) recap").prefix(26))
        var caption = ((o["caption"] as? String) ?? "").replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\" \n"))
        if caption.isEmpty || caption.count > 120 { caption = "\(month), signed, sealed, and filed." }
        return Scene(scene: scene, caption: caption, what: what.isEmpty ? "\(month) recap" : what)
    }

    /// Draws the scene as a wide cartoon, with Tony's photo as the model for his face. Nil if it couldn't be drawn.
    /// Every picture is drawn in a different manner, so opening the app is a small surprise each time.
    /// Only manners that can carry a real face: each was tried with the photos, and flatter ones
    /// (pixel art, paper cut, woodblock) lost the likeness.
    static let styles: [(id: String, look: String)] = [
        ("3d", "a modern 3D animated feature film: sculptural lighting, rich tactile textures, cinematic depth of field, expressive faces"),
        ("strip", "a classic mid-century newspaper comic strip: lively hand-inked black brush line, warm flat newsprint colors, gentle deadpan humor"),
        ("clay", "handcrafted stop-motion claymation: everything sculpted from modelling clay with visible thumbprints, miniature sets, warm studio rim lighting"),
        ("anime", "a hand-painted Japanese animated film: lush gouache backgrounds, luminous skies, clean expressive line work, a sense of wonder"),
        ("popart", "a 1960s pop-art comic book panel: crisp black ink outlines, vintage halftone dots, punchy flat primary colors, kinetic action lines"),
        ("poster", "a vintage 1930s luxury travel poster: bold screen-printed color blocks, sweeping geometric composition, warm limited palette, subtle linen paper grain"),
        ("watercolor", "a loose ink-and-watercolor magazine cartoon: confident nib pen lines, luminous watercolor washes, generous paper light, dry wit"),
        ("saturday", "a 1960s Saturday-morning television cartoon: crisp cel colors, bold expressive outlines, playful mid-century modern backgrounds, big goofy energy"),
        ("ligne", "classic European ligne claire adventure comic (Tintin / Moebius): razor-sharp uniform ink contours, luminous flat architectural colors, rich bustling background detail"),
        ("diorama", "a tilt-shift handcrafted miniature tabletop diorama: sculpted painted figurines in an intricately lit theatrical shoebox set, shallow depth of field, warm spotlighting"),
        ("editorial", "a New Yorker magazine cover gouache illustration: painterly matte brushwork, warm witty metropolitan palette, lively storytelling background, sharp caricature"),
    ]

    /// Picks a style suited to the subject without repeating recently used styles.
    static func style(forTrip: Bool, excluding used: Set<String>) -> (id: String, look: String) {
        let preferred: [String] = forTrip ? ["poster", "ligne", "watercolor", "anime", "editorial"] : styles.map(\.id)
        let pool = styles.filter { preferred.contains($0.id) && !used.contains($0.id) }
        if let pick = pool.randomElement() { return pick }
        return styles.filter { !used.contains($0.id) }.randomElement() ?? styles.randomElement()!
    }

    /// Draws the scene with the real photos as the reference for each face. Likeness comes first:
    /// the head is a faithful, detailed caricature portrait, and only the rest takes on the style.
    private static func receiptLines(_ receipt: Receipt, alone: Bool) -> String {
        """
        The receipt: \(alone ? "he holds" : "one of them holds") a paper till receipt for this purchase, as the scene \
        describes. It is a real prop in the picture, lit and shaded like everything else, in the hand of a person who \
        is doing something, not pasted on top. It is large (about a third of the picture's height), flat, facing \
        the viewer and unobstructed, with crisp black printed type on white paper. It reads exactly this, on three \
        lines, spelled exactly, and nothing else:
        \(receipt.heading)
        \(receipt.what)
        TOTAL \(receipt.total)
        The TOTAL line is the largest and boldest. Every character must be sharp and correct: check the digits.
        """
    }

    /// With no receipt, the picture is a plain scene (the Ask pane's portrait); `shape` is the frame.
    static func draw(scene: String, cast: [(name: String, photo: Data)], model: String, style: String, receipt: Receipt?,
                     shape: String = "21:9") async -> Data? {
        guard let key = CloudKey.load(), !cast.isEmpty else { return nil }
        let intro = cast.count == 1
            ? "The attached photo is \(cast[0].name), a real person. Make a picture starring him."
            : "The first attached photo is \(cast[0].name) and the second is \(cast[1].name), two real people who are friends. Make a picture starring both of them together, each clearly himself."
        let star = cast.count == 1 ? "\(cast[0].name) is the star" : "\(cast[0].name) and \(cast[1].name) are the stars, side by side"
        let prompt = """
        \(intro)
        Likeness comes first. Treat each photo as the reference for that man's head and reproduce it faithfully: \
        the exact face shape and proportions, hairline and hair, eyebrows, eyes, nose, mouth and smile, any beard or \
        stubble exactly as it is, and glasses if and only if he wears them in his photo, in the same frame shape. Do \
        not simplify, beautify, slim, age or generalize the face into a generic cartoon character. A colleague \
        glancing at the picture must know instantly who it is. Render the head as a detailed caricature portrait: \
        slightly larger than life, the face fully recognizable, three-quarter or front view, well lit, nothing covering it.
        Everything else (the body, costume, props, other characters and the setting) is drawn in this style: \(style). \
        The head is finished in the same medium so it belongs in the picture, but it keeps the full detail and true \
        likeness of the photo.
        \(receipt == nil ? "The scene" : "The scene, a Walter Mitty daydream"): \(scene)
        \(receipt.map { receiptLines($0, alone: cast.count == 1) } ?? "")
        \(shape == "21:9" ? "Very wide cinematic landscape picture (21:9)." : "A landscape picture (\(shape)).") \(star): in the foreground, shown from about the waist up or \
        closer so the face is large, full of joy and swagger. Keep the bottom edge of the picture free of anything \
        important. Playful, full of funny details, the kind of picture that makes someone grin. \(receipt == nil ? "No" : "Apart from the receipt, no") \
        words, letters, numbers, logos, captions or watermarks anywhere.
        """
        var content: [[String: Any]] = [["type": "text", "text": prompt]]
        for member in cast {
            content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + member.photo.base64EncodedString()]])
        }
        let body: [String: Any] = [
            "model": model,
            "modalities": ["image", "text"],
            "image_config": ["aspect_ratio": shape, "image_size": "2K"],
            "messages": [["role": "user", "content": content]],
            "usage": ["include": true],
        ]
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, timeoutInterval: 150)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Spendthrift", forHTTPHeaderField: "X-Title")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              CloudSpend.note(job: "Daily picture: drawing", model: model, usage: object["usage"] as? [String: Any]) == (),
              let message = (object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let images = message["images"] as? [[String: Any]],
              let url = (images.first?["image_url"] as? [String: Any])?["url"] as? String,
              let comma = url.firstIndex(of: ","),
              let picture = Data(base64Encoded: String(url[url.index(after: comma)...]), options: .ignoreUnknownCharacters) else { return nil }
        return picture
    }
}

extension CloudImage {
    /// Has the picture's receipt come out readable and right? A second model looks at it and reads it back.
    /// Returns how much is right, 0 to 4 (held, easy to read, the total, the name); 4 is a pass.
    /// Nil when nobody could say (no connection); then the picture is kept.
    static func receiptReads(_ picture: Data, receipt: Receipt) async -> Int? {
        guard let key = CloudKey.load() else { return nil }
        let question = """
        In this picture someone should be holding a paper receipt. Read what is printed on it. Reply with JSON only: \
        {"held": true or false, "merchant": "<the name printed at the top, as you read it>", "total": "<the total printed, as you read it>", \
        "easy": true or false}. "held" is whether a person is clearly holding it. "easy" is whether an ordinary viewer \
        could read the name and the total at a glance, without zooming. If there is no receipt, use empty strings and false.
        """
        let body: [String: Any] = [
            "model": CloudAI.model,
            "max_tokens": 1_500,
            "usage": ["include": true],
            "messages": [["role": "user", "content": [
                ["type": "text", "text": question],
                ["type": "image_url", "image_url": ["url": "data:image/\(picture.first == 0xFF ? "jpeg" : "png");base64," + picture.base64EncodedString()]],
            ]]],
        ]
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Spendthrift", forHTTPHeaderField: "X-Title")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              CloudSpend.note(job: "Daily picture: checking the receipt", model: (body["model"] as? String) ?? "", usage: object["usage"] as? [String: Any]) == (),
              let message = (object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let text = message["content"] as? String, let o = CloudAI.object(from: text) else { return nil }
        let digits = { (s: String) in s.filter { $0.isNumber } }
        let letters = { (s: String) in String(s.uppercased().filter { $0.isLetter }) }
        let rawTotal = (o["total"] as? String)
            ?? (o["total"] as? Double).map { String(format: "%.2f", $0) }
            ?? (o["total"] as? Int).map(String.init)
            ?? ""
        let total = digits(rawTotal), name = letters((o["merchant"] as? String) ?? "")
        let wanted = letters(receipt.heading)
        // The reader often runs the first two lines together ("HUMM Dining"), so the name need only lead.
        let nameRight = !wanted.isEmpty && (name.hasPrefix(wanted) || (name.count >= 4 && wanted.hasPrefix(name) && name.count * 10 >= wanted.count * 7))
        if ProcessInfo.processInfo.environment["SPENDTHRIFT_SNAPSHOT"] != nil { print("DEBUG RECEIPT read: \(o)") }
        // The total counts double: a wrong number is the one thing the picture must never show.
        let totalRight = total == digits(receipt.total)
        return [(o["held"] as? Bool ?? false), (o["easy"] as? Bool ?? false), nameRight].filter { $0 }.count + (totalRight ? 1 : -3)
    }
}
