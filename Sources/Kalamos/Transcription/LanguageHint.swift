import Foundation

/// A second opinion on what language a transcription is actually in.
///
/// ISC-111, the "Amen". On 2026-08-01 at 01:21 Whisper marked this entirely
/// Italian sentence `lang=en`:
///
///   "Un altro problema è che nelle impostazioni di Kalamos, nelle parole tue,
///    dopo l'ultima che ha aggiunto, non mi fa vedere le altre … Amen."
///
/// Decoded with an English prior, it produced the classic trailing-silence
/// hallucination on the end. Measured over 325 dictations: 6 marked `lang=en`,
/// of which 2 plainly Italian.
///
/// Adding "amen" to the hallucination list would hide this one instance. It is a
/// blacklist, so it only ever catches what it already contains, and the next
/// wrong-language dictation invents a different word. The cause is the language
/// decision, so that is where the fix goes.
///
/// **Deliberately conservative.** Guessing wrong here is worse than not guessing:
/// it would force an Italian decode onto real English speech. So it answers
/// `nil` unless one language wins clearly, and short text always answers `nil` —
/// two words carry no evidence.
enum LanguageHint {

    /// Words that belong to ONE of these three languages and are common enough
    /// to appear in ordinary speech.
    ///
    /// Anything ambiguous across the three is left out on purpose — "come" is
    /// both Italian and English, "la" and "le" are Italian and French, "a" is
    /// everywhere. A marker that fires for two languages is not a marker.
    private static let markers: [Language: Set<String>] = [
        .italian: ["che", "perché", "sono", "della", "questo", "quando", "anche",
                   "più", "sempre", "essere", "nel", "alla", "degli", "gli",
                   "molto", "cosa", "però", "quindi", "adesso", "delle", "nelle",
                   "ancora", "dopo", "senza", "fare", "però", "solo", "già"],
        .english: ["the", "and", "that", "with", "this", "have", "from", "they",
                   "what", "would", "there", "which", "about", "been", "because",
                   "should", "could", "these", "them", "your", "will"],
        .french:  ["pas", "pour", "dans", "avec", "cette", "être", "mais", "nous",
                   "vous", "leur", "sont", "tout", "aussi", "très", "alors",
                   "faire", "plus", "cela", "donc", "chez"],
    ]

    /// The least evidence worth acting on.
    private static let minimumHits = 3
    /// And how far ahead the winner has to be. A sentence that mixes languages —
    /// Italian speech quoting an English product name — must not be re-decoded.
    private static let requiredMargin = 2

    /// The share of letters that must be Cyrillic before the alphabet decides.
    ///
    /// Not 1.0: real Russian dictation carries Latin inside it — a product name,
    /// an acronym, a URL — and a single English word must not disqualify the
    /// script. Not 0.5 either: a mostly-Italian sentence quoting two Russian
    /// words is Italian.
    private static let cyrillicShare = 0.6

    /// The language this text looks like, or nil when it is not clear.
    static func guess(_ text: String) -> Language? {
        // **The alphabet first, because for Russian the alphabet IS the marker.**
        // Word markers exist to separate three languages that share the Latin
        // script, where only vocabulary can tell them apart. Cyrillic needs none
        // of that: no Italian, English or French sentence is written in it, so
        // the letters carry more evidence than any word list, and they carry it
        // on text of any length. Adding Russian word markers on top would be a
        // second, weaker signal for a decision the first one already makes.
        //
        // Within this app the reading is unambiguous because Russian is the only
        // Cyrillic language it hears. On the day a second one arrives — Ukrainian
        // and Bulgarian are the near ones — this is the line that has to learn
        // to tell them apart, and word markers become the right tool again.
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        if !letters.isEmpty {
            let cyrillic = letters.filter { isCyrillic($0) }.count
            if Double(cyrillic) / Double(letters.count) >= cyrillicShare { return .russian }
        }

        let words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard words.count >= 6 else { return nil }   // too short to carry evidence
        let bag = Set(words)

        var scores: [Language: Int] = [:]
        for (language, marks) in markers {
            // Counted over OCCURRENCES, not distinct words: "che" three times is
            // three pieces of evidence for Italian.
            scores[language] = words.filter { marks.contains($0) }.count
            _ = bag
        }
        let ranked = scores.sorted { $0.value > $1.value }
        guard let best = ranked.first, best.value >= minimumHits else { return nil }
        let runnerUp = ranked.dropFirst().first?.value ?? 0
        guard best.value >= runnerUp * requiredMargin, best.value > runnerUp else { return nil }
        return best.key
    }

    /// Cyrillic proper, plus the supplement that holds the letters the Slavic
    /// languages outside Russian use. Ranges rather than a `CharacterSet` built
    /// from a string, so nothing depends on a list of characters someone typed.
    private static func isCyrillic(_ scalar: Unicode.Scalar) -> Bool {
        (0x0400...0x04FF).contains(Int(scalar.value))       // Cyrillic
            || (0x0500...0x052F).contains(Int(scalar.value))  // Cyrillic Supplement
    }

    /// Does the text contradict the language Whisper reported?
    ///
    /// Only ever true when the guess is confident AND different. Everything
    /// uncertain resolves to "no", because the cost of a wrong yes is decoding
    /// English speech as Italian.
    static func contradicts(_ detected: Language?, text: String) -> Language? {
        guard let detected, let guessed = guess(text), guessed != detected else { return nil }
        return guessed
    }

    /// The language to decode in again when the label on the words cannot be
    /// trusted at all — nil to keep what we have.
    ///
    /// Aggiunta il 2026-09-07, e il caso che l'ha aperta spiega perché
    /// `contradicts` da sola non bastava. Alle 17:28 una dettatura interamente
    /// italiana è uscita in spagnolo: Whisper aveva scelto `es`, che non è fra
    /// le lingue di questa app, quindi `mapLanguage` restituiva `nil`,
    /// `contradicts` usciva subito sul suo `guard let detected` e la rete non
    /// scattava **proprio nel caso in cui l'etichetta era più sbagliata**.
    ///
    /// E i marcatori, da soli, non possono salvarlo: un testo decodificato con
    /// un prior straniero non contiene le parole-spia della lingua vera — le
    /// spie sono esattamente ciò che quel decode non produce. Sul testo reale
    /// di quel giorno `guess` risponde `nil`. Perciò quando il motore dichiara
    /// una lingua che non hai attivato, il segnale non sono le parole, è la
    /// dichiarazione stessa: si ridecodifica nella lingua predefinita.
    ///
    /// - Parameters:
    ///   - reported: la lingua grezza dichiarata dal motore (nil = non l'ha detta).
    ///   - detected: quella stessa lingua mappata sulle lingue attive (nil = fuori lista).
    ///   - allowed: le lingue attive; nessuna risposta esce mai da qui.
    ///   - fallback: la lingua predefinita, usata SOLO quando il motore ha
    ///     dichiarato una lingua fuori lista.
    static func rescue(reported: String?, detected: Language?, text: String,
                       allowed: Set<Language>, fallback: Language?) -> Language? {
        let target: Language?
        if detected != nil {
            target = contradicts(detected, text: text)        // ISC-111, l'«Amen»
        } else if reported != nil {
            // Fuori lista: prima le parole, se parlano chiaro; poi il ripiego.
            target = guess(text) ?? fallback
        } else {
            // Il motore non ha detto niente: nessuna prova che sia andata
            // storta, quindi si agisce solo su un indizio testuale sicuro.
            target = guess(text)
        }
        guard let target, allowed.contains(target) else { return nil }
        return target
    }
}
