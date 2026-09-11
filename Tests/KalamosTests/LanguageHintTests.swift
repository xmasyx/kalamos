import Testing
@testable import Kalamos

/// ISC-111 — the "Amen", and the language decision behind it.
///
/// Every Italian and English sentence below is a REAL dictation out of
/// kalamos.log, not something written for the test. The two marked `lang=en` at
/// 01:21 and 01:22 on 2026-08-01 are the failure itself; the English ones from
/// the same log are the poles that matter just as much, because a hint that
/// re-decodes real English as Italian would be worse than the bug.
struct LanguageHintTests {

    // MARK: the failure

    /// 01:21:38 — marked `lang=en`, entirely Italian, "Amen." stuck on the end.
    @Test func theAmenSentenceIsItalian() {
        let real = """
        Un altro problema è che nelle impostazioni di Kalamos, nelle parole tue, \
        dopo l'ultima che ha aggiunto, non mi fa vedere le altre, quindi non ha un \
        menu che discende per queste. E questa parte va risolta anche. Amen.
        """
        #expect(LanguageHint.guess(real) == .italian)
        #expect(LanguageHint.contradicts(.english, text: real) == .italian)
    }

    /// 01:22:20 — the same failure, one minute later.
    @Test func theSecondMislabelledSentenceIsAlsoItalian() {
        let real = """
        inoltre serve anche fare il comando comand z all'interno delle eliminazioni \
        delle correzioni e delle parole nostre che vengono eliminate per sbaglio \
        serve poter mettere appunto il torna indietro
        """
        #expect(LanguageHint.contradicts(.english, text: real) == .italian)
    }

    // MARK: the poles — real English must stay English

    /// 17:14:07, genuinely English. Re-decoding this as Italian would be a much
    /// worse failure than the one being fixed.
    @Test func realEnglishIsLeftAlone() {
        let real = """
        Maybe it went through but I'm not sure because to me it gave error in that \
        page like a red message on top so I will be able to tell you later
        """
        #expect(LanguageHint.guess(real) == .english)
        #expect(LanguageHint.contradicts(.english, text: real) == nil)
    }

    /// 15:23:18, correctly marked `lang=it`. A correct label is never contradicted.
    @Test func acorrectItalianLabelIsNotContradicted() {
        let real = """
        Ok ho capito perché. Essendo che ne esistono due, aprendone due scrive due \
        volte, quindi questa cosa non deve essere possibile. Deve esistere solamente uno.
        """
        #expect(LanguageHint.contradicts(.italian, text: real) == nil)
    }

    // MARK: silence when unsure — the expensive direction

    /// 17:15:36, real, and four words long. Short text carries no evidence, and
    /// a guess made on none is just a coin toss with consequences.
    @Test func aShortSentenceIsNeverGuessed() {
        #expect(LanguageHint.guess("Ah yeah, this logo thing.") == nil)
    }

    @Test func twoWordsAreNeverGuessed() {
        #expect(LanguageHint.guess("va bene") == nil)
        #expect(LanguageHint.guess("") == nil)
    }

    /// Italian speech quoting English product names is still Italian, and must
    /// not be re-decoded just because English words appear in it.
    @Test func aMixedSentenceDoesNotFlipOnAFewForeignWords() {
        let mixed = """
        Ho aperto Claude Desktop e poi the settings, ma questo non funziona perché \
        nelle preferenze non c'è quella voce
        """
        #expect(LanguageHint.guess(mixed) == .italian)
    }

    /// And a genuinely ambiguous mix answers nothing rather than picking a side.
    @Test func anEvenMixAnswersNothing() {
        #expect(LanguageHint.guess("the che the che the che") == nil)
    }

    /// French is a language here too, and its markers must not read as Italian.
    @Test func frenchReadsAsFrench() {
        let fr = """
        Je ne sais pas si cette version fonctionne pour vous, mais nous devons \
        faire tout cela avec beaucoup plus de soin
        """
        #expect(LanguageHint.guess(fr) == .french)
    }

    /// Nothing is contradicted when Whisper reported nothing.
    @Test func noDetectedLanguageMeansNothingToContradict() {
        #expect(LanguageHint.contradicts(nil, text: "che cosa sono queste parole nelle preferenze") == nil)
    }

    // ── rescue: la lingua fuori lista (2026-09-07) ───────────────────────────

    /// Il testo VERO del 7 settembre 2026, ore 17:28:41 nel log: parlato
    /// italiano decodificato con il prior spagnolo perché Whisper aveva scelto
    /// `es`, che non è fra le lingue di questa app.
    private static let loSpagnoloDelSetteSettembre = """
    A inicio del mensaje, scusate que he esperado la jornada a responde, pero \
    he tenido dos encuentros de trabajo con dos clientes. con due clienti \
    En general, scusate, he encontrado un modo correcto.
    """

    /// **La misura che giustifica il ripiego.** Su un testo uscito da un prior
    /// straniero i marcatori della lingua vera non ci sono — sono esattamente
    /// ciò che quel decode non produce — quindi `guess` non può salvarlo.
    @Test func wordsAloneCannotRescueAForeignDecode() {
        #expect(LanguageHint.guess(Self.loSpagnoloDelSetteSettembre) == nil)
    }

    /// Quando il motore dichiara una lingua che non hai attivato, il segnale è
    /// la dichiarazione stessa: si ridecodifica nella predefinita.
    @Test func anOutOfListLanguageFallsBackToTheDefault() {
        #expect(LanguageHint.rescue(reported: "es", detected: nil,
                                    text: Self.loSpagnoloDelSetteSettembre,
                                    allowed: [.italian, .english, .french],
                                    fallback: .italian) == .italian)
    }

    /// Ma se le parole parlano chiaro, vincono loro sul ripiego.
    @Test func theWordsWinOverTheFallbackWhenTheyAreClear() {
        let english = """
        The thing that I would like to have from them is the report that they \
        have been writing about this, because there is nothing else
        """
        #expect(LanguageHint.rescue(reported: "es", detected: nil, text: english,
                                    allowed: [.italian, .english, .french],
                                    fallback: .italian) == .english)
    }

    /// Il ripiego non esce mai dalle lingue attive.
    @Test func theFallbackNeverLeavesTheEnabledSet() {
        #expect(LanguageHint.rescue(reported: "es", detected: nil,
                                    text: Self.loSpagnoloDelSetteSettembre,
                                    allowed: [.english], fallback: .italian) == nil)
    }

    /// Motore muto e nessun indizio: non si tocca niente. Il ripiego vale solo
    /// come risposta a una lingua DICHIARATA e fuori lista, non come default.
    @Test func aSilentEngineWithNoHintChangesNothing() {
        #expect(LanguageHint.rescue(reported: nil, detected: nil,
                                    text: Self.loSpagnoloDelSetteSettembre,
                                    allowed: [.italian, .english, .french],
                                    fallback: .italian) == nil)
    }

    // MARK: - Il russo, 2026-09-11

    /// Per il russo il segnale è l'ALFABETO, e vale su testo di qualunque
    /// lunghezza: la soglia di sei parole esiste per separare tre lingue latine
    /// fra loro, non per riconoscere una scrittura che le altre tre non usano.
    @Test func cyrillicTextIsRussianEvenWhenShort() {
        #expect(LanguageHint.guess("Привет, как дела?") == .russian)
        #expect(LanguageHint.guess("Сегодня утром я пошёл в магазин за хлебом и молоком") == .russian)
    }

    /// La prova che conta di più: una frase italiana non deve MAI diventare
    /// russa. L'alfabeto è una porta a senso unico.
    @Test func latinTextIsNeverRussian() {
        #expect(LanguageHint.guess("Allora facciamo così, quando arrivi mi chiami e poi ne parliamo con calma") != .russian)
        #expect(LanguageHint.guess("The thing that would have been useful there is the one they asked about") != .russian)
    }

    /// E una frase italiana che CITA due parole russe resta italiana: la soglia
    /// guarda la quota delle lettere, non la loro presenza.
    @Test func aQuotedRussianWordDoesNotFlipTheSentence() {
        let mixed = "Il titolo del libro era Война и мир, quindi guerra e pace, e questo spiega perché non lo avevo ancora finito"
        #expect(LanguageHint.guess(mixed) == .italian)
    }

    /// Whisper dichiara `ru` su una lingua attiva: nessun soccorso, si tiene
    /// quello che ha detto.
    @Test func russianReportedAndEnabledIsLeftAlone() {
        #expect(LanguageHint.rescue(reported: "ru", detected: .russian,
                                    text: "Сегодня утром я пошёл в магазин за хлебом",
                                    allowed: Set(Language.allCases),
                                    fallback: .italian) == nil)
    }

    /// Il caso dello spagnolo del 7/09, ma al contrario: il russo NON è fra le
    /// lingue attive, il motore lo dichiara, e le parole sono cirilliche. La
    /// rete deve tacere, perché `allowed` è l'ultima parola e il ripiego non
    /// migliorerebbe niente su un testo che è davvero russo.
    @Test func russianIsNotForcedOntoSomeoneWhoDisabledIt() {
        #expect(LanguageHint.rescue(reported: "ru", detected: nil,
                                    text: "Сегодня утром я пошёл в магазин за хлебом",
                                    allowed: [.italian, .english, .french],
                                    fallback: .italian) == nil)
    }

    /// E l'«Amen» di ISC-111 continua a passare dalla stessa porta.
    @Test func theAmenStillGoesThroughRescue() {
        let real = """
        Un altro problema è che nelle impostazioni di Kalamos, nelle parole tue, \
        dopo l'ultima che ha aggiunto, non mi fa vedere le altre, quindi quando \
        sono nel campo non riesco più a scorrere
        """
        #expect(LanguageHint.rescue(reported: "en", detected: .english, text: real,
                                    allowed: [.italian, .english, .french],
                                    fallback: .italian) == .italian)
    }
}
