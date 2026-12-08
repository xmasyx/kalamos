import SwiftUI
import AVFoundation

/// The side effects a setting change needs beyond writing it down.
///
/// Changing the trigger key means re-registering a global event tap; changing the
/// trigger mode means telling the live recogniser. That plumbing belongs to the
/// AppDelegate, which owns those objects — so setup asks for it rather than
/// reaching for it, and the menu and this screen cannot drift apart.
struct OnboardingActions {
    var applyTriggerKey: (UInt16) -> Void
    var applyTriggerMode: (TriggerMode) -> Void
    /// Writing the engine and the two model ids down is not enough: the live
    /// engine has to be told, or the choice only takes effect at the next launch.
    /// Same reason the trigger key is applied through here rather than assigned.
    var applyRecommendation: (Recommendation) -> Void
    var requestMicrophone: (@escaping (Bool) -> Void) -> Void
    var requestAccessibility: () -> Void
    var openMicrophoneSettings: () -> Void
    var finish: () -> Void
}

/// Where each page of setup sits, and what accepting the proposal skips.
///
/// Pulled out of the view so it can be tested: "accepting makes setup shorter"
/// is a claim about a sequence of integers, and a claim nobody can check is one
/// that quietly stops being true the next time a page is inserted.
enum OnboardingFlow {
    static let machine = 1
    /// The last page the machine did NOT decide. After it come the two it did.
    static let lastAsked = 4
    static let permissions = 7
    static let questionCount = 8

    /// The pages the machine decides for you: cleanup model, and when the memory
    /// is freed. Both are answered by the amount of RAM.
    static let decided = [5, 6]

    static func next(from step: Int, accepted: Bool) -> Int {
        (step == lastAsked && accepted) ? permissions : step + 1
    }

    static func previous(from step: Int, accepted: Bool) -> Int {
        (step == permissions && accepted) ? lastAsked : step - 1
    }
}

/// What setup offers, for the settings where the app has a closed set of answers.
///
/// It exists because setup drifted away from the app and nobody noticed. The
/// trigger gained a fourth mode on 2026-07-31 (`singleTap`); Preferences picked
/// it up for free, because it builds its row from `allCases`, while setup had its
/// three written out by hand. The person running `singleTap` then reached that
/// page and saw **nothing selected** — his own setting was not drawable — and
/// could walk past it with Continue, which checked nothing. One omission, two
/// symptoms, reported 2026-08-02.
///
/// The order here is the display order, chosen: best answer first. The *coverage*
/// is not a choice — `OnboardingCoverageTests` fails if a case exists in the app
/// and is missing here, so the next mode added cannot repeat this.
enum OnboardingChoices {
    static let triggerModes: [TriggerMode] = [.hold, .singleTap, .doubleTap, .both]
    static let formatterModes: [FormatterMode] = [.adaptive, .localLLM, .ruleBased, .off]
    /// The keys offered for the trigger — **by setup AND by Preferences**, which
    /// each had their own copy until 2026-08-02. Right Shift was in one and not
    /// the other: the same drift that lost the fourth trigger mode, found the
    /// same day, in the same hour.
    ///
    /// Deliberately not every key on the keyboard: these four are the ones free
    /// on an Apple keyboard (Right Control is absent because Apple keyboards have
    /// one Control key, on the left). An open set even so — `hotKeyCode` accepts
    /// any code — which is why the page gates Continue instead of assuming an
    /// answer is always lit.
    static let triggerKeys: [UInt16] = [0x36, 0x3D, 0x3C, 0x3F]
    /// Presets, not the whole range — `idleUnloadSeconds` accepts any number.
    static let idleSeconds: [Int] = [300, 900, 0]
}

/// First-run setup.
///
/// It exists for one failure in particular. Without it someone installs Kalamos,
/// presses the key, and *nothing happens* — macOS was never asked for
/// Accessibility — with no way to find out why. Every other question here is a
/// convenience; the permissions step is the reason.
///
/// The interface language is asked first, and everything after it is written in
/// that answer. Explaining an app in a language the reader may not have is a
/// strange way to begin.
struct OnboardingView: View {
    @ObservedObject var state: AppState
    let actions: OnboardingActions

    @State private var step = Self.probeStep
    /// Only ever set by `--scatta --onboarding --passo=<n>`. A screen nobody can
    /// photograph past its first page is a screen whose later pages are checked by
    /// reading the source, which is how a list running off the bottom of a window
    /// stayed a diagnosis instead of something somebody saw.
    static var probeStep = 0
    /// True once "that's fine" was pressed: the two pages the machine already
    /// decided are then skipped, so accepting the proposal makes setup SHORTER
    /// rather than adding a page to it.
    @State private var acceptedProfile = false
    /// Read once. Nothing here changes while the window is up, and re-reading it
    /// per redraw would put a `sysctl` behind every keystroke.
    private let machine = MachineProfile.current
    /// Read straight from the settings, never copied into a `@State`. The copy is
    /// what made the first question pointless: whatever you chose here died with
    /// the window, and the menu bar stayed in English.
    private var ui: Language { state.uiLanguage }
    @State private var micGranted = Permissions.microphoneAuthorized
    @State private var axGranted = Permissions.accessibilityTrusted(prompt: false)
    @State private var micRefused = false
    /// The idle timeout is the one setting on this screen that does NOT live on
    /// AppState, so nothing publishes a change and SwiftUI has no reason to redraw.
    /// Writing it straight to Tuning left the value changed and the tile unlit —
    /// indistinguishable, from the outside, from a page where nothing is clickable.
    @State private var idleSeconds = Tuning.idleUnloadRaw

    private let questionCount = OnboardingFlow.questionCount
    private let permissionsStepIndex = OnboardingFlow.permissions
    private let machineStepIndex = OnboardingFlow.machine
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(step < questionCount
                 ? t("Pagina \(step + 1) di \(questionCount)",
                     "Page \(step + 1) of \(questionCount)",
                     "Page \(step + 1) sur \(questionCount)")
                 : t("Pronto", "Ready", "Prêt"))
                .font(Theme.font(11, .bold))
                .tracking(1.6)
                .foregroundStyle(Theme.pen)
                .padding(.bottom, 14)

            content
            Spacer(minLength: 20)
            footer
        }
        .padding(28)
        .frame(width: 540, height: 470, alignment: .topLeading)
        .background(Theme.paper)
        .onReceive(poll) { _ in
            guard step == permissionsStepIndex else { return }
            micGranted = Permissions.microphoneAuthorized
            axGranted = Permissions.accessibilityTrusted(prompt: false)
        }
    }

    private func t(_ it: String, _ en: String, _ fr: String) -> String {
        L.t(it, en, fr)
    }

    // MARK: Steps

    @ViewBuilder private var content: some View {
        switch step {
        case 0: interfaceLanguageStep
        case 1: machineStep
        case 2: dictationLanguageStep
        case 3: triggerKeyStep
        case 4: triggerModeStep
        case 5: cleanupStep
        case 6: memoryStep
        case 7: permissionsStep
        default: doneStep
        }
    }

    /// Move on, skipping what the machine already decided for someone who said the
    /// proposal was fine.
    private func advance() { step = OnboardingFlow.next(from: step, accepted: acceptedProfile) }
    private func retreat() { step = OnboardingFlow.previous(from: step, accepted: acceptedProfile) }

    /// Whether the current page has an answer on it.
    ///
    /// Two pages offer a *subset* of what the setting accepts — the trigger key is
    /// any key code, the idle timeout any number of seconds — so a value set from
    /// Preferences or `defaults write` can leave every tile dark. Continue used to
    /// be pressable anyway, which walks someone past a question they never
    /// answered and leaves them believing they did. Reported 2026-08-02.
    ///
    /// The pages built from `allCases` cannot be empty by construction, and say so
    /// by returning true rather than by being absent from this switch.
    private var currentStepAnswered: Bool {
        switch step {
        case 3: return OnboardingChoices.triggerKeys.contains(state.hotKeyCode)
        case 6: return OnboardingChoices.idleSeconds.contains(idleSeconds)
        default: return true
        }
    }

    /// First, because everything after it is written in the answer.
    private var interfaceLanguageStep: some View {
        question(t("Lingua delle impostazioni", "Settings language", "Langue des réglages"),
                 t("La lingua in cui detti si sceglie dopo.",
                   "The language you dictate in comes next.",
                   "La langue de dictée vient ensuite.")) {
            grid([(1, "Italiano", ""), (2, "English", ""), (3, "Français", "")],
                 selected: { ui == Self.language($0) },
                 pick: { state.uiLanguage = Self.language($0) })
        }
    }

    /// What this Mac is, and what Kalamos would like to do about it.
    ///
    /// The page exists because the two that follow it were asking questions the
    /// computer can answer — the memory page printed the rule ("if you have 8 or
    /// 16 GB") and left the arithmetic to the reader.
    ///
    /// **Only facts, never a prediction.** Chip, memory, cores and free space are
    /// read from the machine; the reason under each proposal is one of those
    /// numbers. No timing appears here: the seconds this app quotes anywhere were
    /// measured on one Mac, and printing them next to somebody else's would be
    /// inventing them (ISC-152).
    private var machineStep: some View {
        // A shorter header than the other pages, on purpose. The 104 points are
        // cut for the longest hint in the flow (three lines); this page's is two,
        // so the leftover band left the facts line sitting nearer the proposals
        // than the sentence above it — "too low", his words, 2026-08-02. Nothing
        // aligns across to another page here anyway: this is the one page with no
        // grid of tiles.
        question(t("Il tuo Mac", "Your Mac", "Votre Mac"),
                 t("Ho guardato la macchina e ho scelto di conseguenza. Puoi cambiare tutto, adesso o più tardi.",
                   "I looked at the machine and chose accordingly. You can change all of it, now or later.",
                   "J’ai regardé la machine et choisi en conséquence. Tout reste modifiable, maintenant ou plus tard."),
                 headerHeight: 86) {
            // Air, and the two buttons pushed to the bottom and centred — his call
            // on 2026-08-02, looking at the first version: "it is all too
            // compressed". The page is the densest of the eight (a facts line plus
            // three two-line rows plus two buttons), and it was taking its spacing
            // from a grid of tiles that has none of that.
            //
            // The room comes from the empty band this page had underneath, not
            // from the window: 470 points is shared with the other seven, and a
            // page that grows makes the whole flow jump as you go through it.
            VStack(alignment: .leading, spacing: 0) {
                Text(machineFacts)
                    .font(Theme.font(12, .medium))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 13).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Theme.rule, lineWidth: 1.5))
                    .padding(.bottom, 18)

                VStack(alignment: .leading, spacing: 14) {
                    proposalRow(t("Ascolto", "Listening", "Écoute"), engineProposal)
                    proposalRow(t("Pulizia", "Tidy-up", "Nettoyage"), cleanupProposal)
                    proposalRow(t("Memoria", "Memory", "Mémoire"), memoryProposal)
                }

                Spacer(minLength: 18)

                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    Button {
                        acceptedProfile = true
                        applyProposal()
                        advance()
                    } label: {
                        Text(t("Va bene così", "That’s fine", "Très bien"))
                            .font(Theme.font(13, .semibold))
                            .foregroundStyle(Theme.paper)
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.pen))
                            .contentShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t("Va bene così", "That’s fine", "Très bien"))

                    Button {
                        acceptedProfile = false
                        applyProposal()
                        advance()
                    } label: {
                        Text(t("Scelgo io", "I’ll choose", "Je choisis"))
                            .font(Theme.font(13, .medium))
                            .foregroundStyle(Theme.pen)
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.penWash))
                            .contentShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t("Scelgo io", "I’ll choose", "Je choisis"))
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// The proposal for this machine. Computed rather than stored: it depends on
    /// nothing that changes while the window is open, and a stored copy is one
    /// more thing that can go stale.
    private var suggestion: Recommendation { Recommendation.recommended(for: machine) }

    /// Write the proposal down — on either button, because "I'll choose" means
    /// *see the pages*, not *start from nothing*: they open with the proposal
    /// already selected and you disagree with it if you want to.
    ///
    /// Nothing applies it on its own. Opening setup and closing it here leaves
    /// every setting exactly as it was, which is what makes this a proposal
    /// rather than something done to you while you read (ISC-153).
    private func applyProposal() {
        actions.applyRecommendation(suggestion)
        // The idle timeout is the one setting that does not live on AppState, so
        // the memory page's tile is lit from this copy and has to be told too.
        idleSeconds = suggestion.idleUnloadSeconds
    }

    private var machineFacts: String {
        let core = t("core", "cores", "cœurs")
        let free = t("liberi sul disco", "free on disk", "libres sur le disque")
        return "\(machine.chipName) · \(machine.memoryGB) GB · \(machine.coreSummary) \(core) · \(machine.freeDiskGB) GB \(free)"
    }

    /// One line of the proposal: what it is about, what was chosen, and the number
    /// that chose it. The reason is not decoration — a choice made for you in
    /// silence is one you cannot disagree with.
    private func proposalRow(_ label: String, _ value: (String, String)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(Theme.font(11.5, .bold))
                .tracking(0.8)
                .foregroundStyle(Theme.pen)
                .frame(width: 74, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(value.0).font(Theme.font(13.5, .medium)).foregroundStyle(Theme.ink)
                Text(value.1).font(Theme.font(11.5)).foregroundStyle(Theme.inkFaded)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    /// Il motore proposto, **col suo nome e col suo peso**.
    ///
    /// **La lezione, che sopravvive al motore che l'ha insegnata.** Il ramo di riserva diceva
    /// «Whisper Turbo, 1,5 GB» per qualunque motore non-Parakeet, ed era vero finché il non-Parakeet
    /// era sempre Whisper; spostato per qualche giorno il default su whisper.cpp, la stessa riga ha
    /// cominciato a stampare il nome e il peso di un ALTRO motore. Una pagina che dice al lettore
    /// cosa ha letto sulla sua macchina non può poi sbagliare la cosa che gli sta proponendo. Visto
    /// nella fotografia, che è l'unico posto dove si vedeva. (whisper.cpp è uscito il 2026-08-19; il
    /// ramo esplicito per motore resta, perché il difetto era il ramo di riserva, non quel motore.)
    private var engineProposal: (String, String) {
        let gb = machine.memoryGB
        switch (suggestion.engine, suggestion.constraint) {
        case (.parakeet, .verySmallMemory):
            return ("Parakeet", t("più leggero, 461 MB invece di 1,5 GB, e hai \(gb) GB di memoria",
                                  "lighter, 461 MB instead of 1.5 GB, and you have \(gb) GB of memory",
                                  "plus léger, 461 Mo au lieu de 1,5 Go, et vous avez \(gb) Go de mémoire"))
        case (.parakeet, _):
            return ("Parakeet", t("461 MB: sul disco restano \(machine.freeDiskGB) GB",
                                  "461 MB: you have \(machine.freeDiskGB) GB left on disk",
                                  "461 Mo : il reste \(machine.freeDiskGB) Go sur le disque"))
        case (.whisper, _):
            return ("Whisper Turbo", t("1,5 GB, scaricati una volta sola",
                                       "1.5 GB, downloaded once",
                                       "1,5 Go, téléchargés une seule fois"))
        // La raccomandazione non la propone mai (8/12/2026); il ramo c'è perché lo switch è esaustivo.
        case (.cohere, _):
            return ("Cohere Nano", t("519 MB, scaricati una volta sola",
                                     "519 MB, downloaded once",
                                     "519 Mo, téléchargés une seule fois"))
        }
    }

    private var cleanupProposal: (String, String) {
        let gb = machine.memoryGB
        guard suggestion.formatterMode == .localLLM else {
            let why = suggestion.constraint == .tightDisk
                ? t("sul disco non ci starebbe: hai \(machine.freeDiskGB) GB",
                    "it would not fit: \(machine.freeDiskGB) GB left on disk",
                    "il n’y tiendrait pas : \(machine.freeDiskGB) Go restants")
                : t("con \(gb) GB di memoria il modello starebbe stretto",
                    "on \(gb) GB of memory the model would be squeezed",
                    "avec \(gb) Go de mémoire le modèle serait à l’étroit")
            return (t("Solo punteggiatura", "Punctuation only", "Ponctuation seule"), why)
        }
        let title = ModelCatalog.cleanupTitle(for: suggestion.cleanupModelID)
        let why = suggestion.constraint == .tightMemory
            ? t("il modello piccolo, perché hai \(gb) GB di memoria",
                "the small model, because you have \(gb) GB of memory",
                "le petit modèle, car vous avez \(gb) Go de mémoire")
            : t("hai \(gb) GB di memoria, ci sta comodo",
                "you have \(gb) GB of memory, it fits comfortably",
                "vous avez \(gb) Go de mémoire, il y tient à l’aise")
        return (title, why)
    }

    /// The name of the tile this proposal points at, in the words printed ON that
    /// tile. Written separately from the sentence below on purpose: the first
    /// version of this page recommended "Always ready" while the tile it meant was
    /// called "Never", so the advice pointed at a choice that did not exist by
    /// that name. Seen in the screenshot, not in the source.
    private var memoryTileName: String {
        switch suggestion.idleUnloadSeconds {
        case 0:   return t("Mai", "Never", "Jamais")
        case 900: return t("Dopo 15 minuti", "After 15 minutes", "Après 15 minutes")
        default:  return t("Dopo 5 minuti", "After 5 minutes", "Après 5 minutes")
        }
    }

    private var memoryProposal: (String, String) {
        let gb = machine.memoryGB
        switch suggestion.idleUnloadSeconds {
        case 0:
            return (t("Mai liberata", "Never freed", "Jamais libérée"),
                    t("con \(gb) GB conviene tenere i modelli in memoria, sempre pronti",
                      "with \(gb) GB it is worth keeping the models loaded and ready",
                      "avec \(gb) Go, autant garder les modèles en mémoire, toujours prêts"))
        case 900:
            return (t("Liberata dopo 15 minuti", "Freed after 15 minutes", "Libérée après 15 minutes"),
                    t("hai \(gb) GB: pronta durante la giornata, libera la sera",
                      "you have \(gb) GB: ready through the day, free by the evening",
                      "vous avez \(gb) Go : prête la journée, libre le soir"))
        default:
            return (t("Liberata dopo 5 minuti", "Freed after 5 minutes", "Libérée après 5 minutes"),
                    t("con \(gb) GB è meglio restituirla presto al resto del Mac",
                      "with \(gb) GB it is better to give it back to the rest of the Mac",
                      "avec \(gb) Go, mieux vaut la rendre vite au reste du Mac"))
        }
    }

    private var dictationLanguageStep: some View {
        question(t("In che lingua vuoi dettare?", "Which language do you dictate in?",
                   "Dans quelle langue dictez-vous ?"),
                 t("Sceglierla è più preciso che lasciarla indovinare a ogni frase.",
                   "Choosing one is more accurate than having it guessed every sentence.",
                   "La choisir est plus précis que la laisser deviner à chaque phrase.")) {
            grid([
                (1, "Italiano", ""),
                (2, "English", ""),
                (3, "Français", ""),
                // No note, and that is the whole page's layout decision. One tile
                // with a note forces every tile on the page to reserve room for
                // one, which lifts four bare words off the centre of their boxes.
                // The sentence it carried ("if you switch often") is already the
                // hint at the top of the page, so nothing was lost by dropping it
                // and the four words sit dead centre. His call, 2026-08-02.
                (0, t("Automatico", "Detect it", "Automatique"), ""),
            ], selected: { choice in
                choice == 0 ? state.autoDetectLanguage
                            : !state.autoDetectLanguage && state.defaultLanguage == Self.language(choice)
            }, pick: { choice in
                if choice == 0 {
                    state.autoDetectLanguage = true
                } else {
                    state.autoDetectLanguage = false
                    state.defaultLanguage = Self.language(choice)
                }
            })
        }
    }

    /// Right Control is deliberately absent: Apple keyboards have one Control key,
    /// on the left. Offering a key that does not exist on the hardware the app
    /// requires is worse than offering one fewer choice.
    private var triggerKeyStep: some View {
        question(t("Quale tasto avvia la dettatura?", "Which key starts dictation?",
                   "Quelle touche lance la dictée ?"),
                 t("Scegline uno che non usi già per altro.",
                   "Pick one you do not already use for something else.",
                   "Choisissez-en une que vous n’utilisez pas déjà.")) {
            // Key names stay in English: that is what is printed on the keyboard.
            grid(OnboardingChoices.triggerKeys.map {
                ($0, HotkeyManager.displayName(for: $0), Self.keyNote($0, ui))
            }, selected: { state.hotKeyCode == $0 },
               pick: { actions.applyTriggerKey($0) })
        }
    }

    private var triggerModeStep: some View {
        question(t("Come vuoi attivare la dettatura?", "How do you want to start it?",
                   "Comment voulez-vous la lancer ?"),
                 // Four modes now, so the hint stopped naming them one by one: it
                 // used to describe two and leave the reader to work out what the
                 // others were for. The distinction that matters is holding versus
                 // not, and each tile says the rest.
                 t("Tenerlo premuto è il modo più preciso e non lascia mai il microfono aperto. Gli altri servono a parlare a lungo senza tenere il dito sul tasto.",
                   "Holding is the precise way, and never leaves the microphone open. The others are for talking at length without keeping a finger down.",
                   "Maintenir est le plus précis et ne laisse jamais le micro ouvert. Les autres servent à parler longtemps sans garder le doigt appuyé.")) {
            grid(OnboardingChoices.triggerModes.map {
                ($0, AppDelegate.modeTitle($0), Self.modeNote($0, ui))
            }, selected: { state.triggerMode == $0 },
               pick: { actions.applyTriggerMode($0) })
        }
    }

    private var cleanupStep: some View {
        question(t("Vuoi che sistemi quello che dici?", "Should it tidy up what you say?",
                   "Doit-il corriger ce que vous dites ?"),
                 t("Il modello locale mette la punteggiatura, toglie gli intercalari e sistema le frasi lasciate a metà. Si scarica una volta sola e non esce mai dal tuo Mac.",
                   "The local model adds punctuation, drops filler and resolves the sentences you abandon halfway. It downloads once and never leaves your Mac.",
                   "Le modèle local ponctue, retire les hésitations et résout les phrases abandonnées. Il se télécharge une fois et ne quitte jamais votre Mac.")) {
            VStack(alignment: .leading, spacing: 12) {
                grid(OnboardingChoices.formatterModes.map {
                    ($0, Self.formatterTitle($0, ui), Self.formatterNote($0, ui, size: modelSize))
                }, selected: { state.formatterMode == $0 },
                   pick: { state.formatterMode = $0 })

                // Which model, decided by the machine instead of asked. Said out
                // loud: a choice made for you in silence is one you cannot
                // disagree with. Nobody installing a dictation app knows their RAM.
                Text(recommendedNote(cleanupProposal.0))
                    .font(Theme.font(11.5))
                    .foregroundStyle(Theme.inkFaded)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The cleanup model this Mac was given, and how big its download is — the
    /// number in the tile used to be a hardcoded "~4 GB", which is the 7B's size
    /// and simply wrong on a Mac that got the 3B.
    private var chosenModel: ModelChoice {
        ModelCatalog.cleanup.first { $0.id == state.cleanupModelID }
            ?? ModelCatalog.cleanup[0]
    }

    private var modelSize: String {
        // "~4.3 GB · default" → "~4.3 GB"
        chosenModel.note.split(separator: "·").first?
            .trimmingCharacters(in: .whitespaces) ?? "~4 GB"
    }

    /// The line under a grid whose right answer the machine already worked out.
    /// The recommended tile is the lit one, so this says WHICH and leaves the
    /// disagreeing to the reader.
    private func recommendedNote(_ what: String) -> String {
        t("Consigliato per il tuo Mac: \(what). Si cambia quando vuoi.",
          "Recommended for your Mac: \(what). Change it whenever you like.",
          "Recommandé pour votre Mac : \(what). Modifiable à tout moment.")
    }

    /// Quanto tengono in memoria **i due modelli scelti su questa pagina**, non una cifra fissa.
    ///
    /// Diceva «circa 6 GB» a chiunque, ed era il totale di una sola configurazione: Qwen 7B più il
    /// motore grande. Chi sceglieva la pulizia solo di punteggiatura, o un Mac da 8 GB a cui la
    /// pagina precedente ha appena proposto il modello piccolo, leggeva un numero che non era il
    /// suo. È la stessa regola con cui è costruita la pagina «Il tuo Mac»: si mostra il numero letto
    /// per QUELLA macchina, mai un numero previsto per una media. Misurato il 2026-08-07 sul Mac
    /// grande: la somma dà 5,9 GB e `/usr/bin/footprint` ne legge 6,5, quindi la stima regge.
    /// I pesi vengono dalle stesse costanti con cui la pagina precedente ha deciso che ci stanno,
    /// così le due pagine non possono raccontare due storie diverse. Il modello grande da 14 GB non
    /// compare qui perché la proposta non lo sceglie mai: si prende da soli, dalle Preferenze.
    private var memoryHeldGB: Int {
        // Il peso del motore che la proposta sceglie davvero, dalla stessa costante con cui la
        // pagina precedente ha deciso che ci sta. Era `WhisperCppTranscriber.modelBytes`, cioè il
        // peso di un motore che la proposta non ha mai proposto (2026-08-19).
        let engine = Double(Recommendation.whisperBytes)
        let cleanup: Double = suggestion.formatterMode == .localLLM
            ? Double(suggestion.cleanupModelID == ModelCatalog.smallCleanupID
                     ? Recommendation.cleanup3BBytes : Recommendation.cleanup7BBytes)
            : 0
        return Int(((engine + cleanup) / 1_000_000_000).rounded())
    }

    private var memoryStep: some View {
        let gb = memoryHeldGB
        return question(t("Quando deve liberare la memoria?", "When should it free the memory?",
                          "Quand doit-il libérer la mémoire ?"),
                 t("Mentre stanno in memoria i modelli occupano circa \(gb) GB, e per tornare ci mettono qualche secondo.",
                   "While loaded, the models hold about \(gb) GB, and take a few seconds to come back.",
                   "En mémoire, les modèles occupent environ \(gb) Go et reviennent en quelques secondes.")) {
            VStack(alignment: .leading, spacing: 12) {
                // The notes no longer quote the RAM thresholds. They used to print
                // the rule — "on 8 or 16 GB" — and leave the reader to look up
                // their own machine and apply it, which is the arithmetic the
                // previous page now does for them.
                grid([
                    (300, t("Dopo 5 minuti", "After 5 minutes", "Après 5 minutes"),
                          t("torna pronta in qualche secondo", "a few seconds to come back",
                            "quelques secondes pour revenir")),
                    (900, t("Dopo 15 minuti", "After 15 minutes", "Après 15 minutes"),
                          t("se detti spesso durante il giorno", "if you dictate through the day",
                            "si vous dictez toute la journée")),
                    (0, t("Mai", "Never", "Jamais"),
                        t("sempre pronta, sempre in memoria", "always ready, always loaded",
                          "toujours prête, toujours en mémoire")),
                ], selected: { idleSeconds == $0 },
                   pick: { seconds in
                       idleSeconds = seconds        // drives the redraw
                       Tuning.setIdleUnload(seconds)
                   })

                Text(recommendedNote(memoryTileName))
                    .font(Theme.font(11.5))
                    .foregroundStyle(Theme.inkFaded)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The step that justifies the whole flow — and the one that has to *ask*,
    /// not merely report. Showing a tick next to "Microphone" while never
    /// triggering the system prompt leaves someone staring at a screen that says
    /// everything is fine, in an app that cannot hear them.
    private var permissionsStep: some View {
        question(t("Ultimo passo: i permessi", "Last step: permissions",
                   "Dernière étape : les autorisations"),
                 t("Kalamos non può darseli da solo, li concede macOS. Il microfono serve a sentirti. L’accessibilità serve a due cose: accorgersi del tasto che premi anche quando sei in un’altra app, e scrivere lì il testo. Senza accessibilità il tasto non produce alcun effetto.",
                   "Kalamos cannot grant these to itself — macOS does. The microphone lets it hear you. Accessibility does two things: it lets Kalamos notice the key you press while you are in another app, and type the text there. Without Accessibility, pressing the key has no effect at all.",
                   "Kalamos ne peut pas se les accorder : c’est macOS. Le micro sert à vous entendre. L’accessibilité sert à détecter la touche depuis une autre app et à y écrire le texte. Sans elle, la touche n’a aucun effet.")) {
            VStack(alignment: .leading, spacing: 9) {
                permissionRow(
                    granted: micGranted,
                    title: t("Microfono", "Microphone", "Microphone"),
                    why: t("per sentirti", "to hear you", "pour vous entendre"),
                    button: micRefused
                        ? t("Apri Impostazioni", "Open Settings", "Ouvrir Réglages")
                        : t("Consenti", "Allow", "Autoriser"),
                    action: {
                        if micRefused { actions.openMicrophoneSettings() }
                        else {
                            actions.requestMicrophone { granted in
                                micGranted = granted
                                micRefused = !granted
                            }
                        }
                    })
                permissionRow(
                    granted: axGranted,
                    title: t("Accessibilità", "Accessibility", "Accessibilité"),
                    why: t("per leggere il tasto e scrivere nelle altre app",
                           "to read the key and type into other apps",
                           "pour lire la touche et écrire dans les autres apps"),
                    button: t("Consenti", "Allow", "Autoriser"),
                    action: actions.requestAccessibility)

                Text(t("Dopo aver acceso l’interruttore, il segno di spunta qui sopra può metterci un attimo.",
                       "After you flip the switch, the tick above can take a moment to catch up.",
                       "Après avoir activé l’interrupteur, la coche ci-dessus peut tarder un instant."))
                    .font(Theme.font(11.5))
                    .foregroundStyle(Theme.inkFaded)
            }
        }
    }

    private var doneStep: some View {
        question(t("Ecco fatto.", "That’s it.", "Voilà."), "") {
            VStack(alignment: .leading, spacing: 11) {
                Text(Self.howToUse(state.triggerMode,
                                   HotkeyManager.displayName(for: state.hotKeyCode), ui))
                    .font(Theme.font(15))
                    .foregroundStyle(Theme.ink)
                Text(t("Hai cambiato idea a metà frase? Premi Esc e la registrazione viene buttata via.",
                       "Changed your mind mid-sentence? Press Escape and the recording is thrown away.",
                       "Changé d’avis en cours de phrase ? Appuyez sur Échap, l’enregistrement est jeté."))
                    .font(Theme.font(13))
                    .foregroundStyle(Theme.inkFaded)
                Text(t("Quello che hai scelto lo ritrovi nell’icona in alto, insieme al vocabolario, alle correzioni e a Diagnostics… se qualcosa non va.",
                       "Everything you chose is in the menu-bar icon, along with the vocabulary, the correction rules, and Diagnostics… if anything misbehaves.",
                       "Vos choix se retrouvent dans l’icône de la barre de menus, avec le vocabulaire, les corrections et Diagnostics…"))
                    .font(Theme.font(13))
                    .foregroundStyle(Theme.inkFaded)
            }
        }
    }

    // MARK: Pieces

    private func question<Content: View>(
        _ title: String, _ hint: String,
        headerHeight: CGFloat = OnboardingView.headerHeight,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Fixed height, so the choices start at the same point on every page.
            // A header that grows with its own text drags the whole block up and
            // down as you go through, which reads as the window twitching.
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(Theme.font(21, .semibold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if !hint.isEmpty {
                    Text(hint)
                        .font(Theme.font(13))
                        .foregroundStyle(Theme.inkFaded)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(height: headerHeight, alignment: .topLeading)

            content()
        }
    }

    /// Tall enough for a title plus three lines of hint — the longest page — so no
    /// page has to push the choices down to fit.
    private static let headerHeight: CGFloat = 104

    /// Generic in the id so a page can be built straight from the app's own enum
    /// (`TriggerMode`, `FormatterMode`) instead of a hand-written list of Ints that
    /// has to be kept in step with it — the drift that produced a page with
    /// nothing selected on it.
    private func grid<ID: Hashable>(_ items: [(ID, String, String)],
                                    selected: @escaping (ID) -> Bool,
                                    pick: @escaping (ID) -> Void) -> some View {
        // If ANY tile on this page carries a note, every tile reserves the room
        // for one. That is what lets the block be centred AND the titles line up
        // across a row: without the reservation, a two-line note pushes its own
        // title upward and the row reads as crooked (his report, 2026-08-02);
        // with it and no centring, a page of bare words hangs from the top of its
        // boxes (his report, an hour later). Reserve, then centre — both hold.
        let anyNote = items.contains { !$0.2.isEmpty }
        func tile(_ item: (ID, String, String)) -> some View {
            choice(title: item.1, note: item.2, reserveNote: anyNote,
                   on: selected(item.0)) { pick(item.0) }
        }

        return Group {
            if items.count == 3 {
                // Two up, one centred below. A third tile stretched across the full
                // width shouts louder than the two above it, and a third tile parked
                // bottom-left reads as a grid that ran out of items — the pyramid is
                // the only arrangement of three that looks chosen.
                VStack(spacing: 10) {
                    HStack(spacing: 10) { tile(items[0]); tile(items[1]) }
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        tile(items[2]).frame(width: Self.columnWidth)
                        Spacer(minLength: 0)
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                    GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(items, id: \.0) { tile($0) }
                }
            }
        }
    }

    /// One column of the two-column grid, for the tile at the point of the pyramid.
    /// Derived from the fixed window: 540 wide, 28 of padding each side, 10 between
    /// the columns. If the window size changes, this changes with it.
    private static let columnWidth: CGFloat = (540 - 28 * 2 - 10) / 2

    private func choice(title: String, note: String, reserveNote: Bool, on: Bool,
                        act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 5) {
                Text(title).font(Theme.font(14, .semibold)).foregroundStyle(Theme.ink)
                if reserveNote {
                    Text(note)
                        .font(Theme.font(11))
                        .foregroundStyle(Theme.inkFaded)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        // Two lines' worth, always. The height is what every tile
                        // on the page agrees on, so an empty note holds the same
                        // room as a long one and no title moves.
                        .frame(height: Self.noteHeight, alignment: .top)
                }
            }
            .multilineTextAlignment(.center)
            // One size for every choice on every page. Tiles that grow to fit their
            // own text make each page a slightly different shape, and flipping
            // through seven of them turns into a series of small jumps.
            //
            // Aligned to the TOP, not centred. Centred, a tile whose note runs to
            // two lines pushes its own title upward, so two tiles side by side put
            // their titles at different heights and the row reads as crooked —
            // visible the moment the mode page went to four tiles. The titles now
            // sit on one line and the notes hang below, however long they are.
            .frame(maxWidth: .infinity,
                   minHeight: Self.tileHeight, maxHeight: Self.tileHeight,
                   alignment: .center)
            .padding(.vertical, 9)
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(on ? Theme.penWash : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(on ? Theme.pen : Theme.rule, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(note.isEmpty ? title : "\(title), \(note)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    /// Every tile, on every page.
    private static let tileHeight: CGFloat = 56
    /// Two lines of note, reserved whether or not this tile has one.
    private static let noteHeight: CGFloat = 30

    private func permissionRow(granted: Bool, title: String, why: String,
                               button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 11) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? Theme.pen : Theme.rule)
                .font(.system(size: 16))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.font(13.5, .medium)).foregroundStyle(Theme.ink)
                Text(why).font(Theme.font(11.5)).foregroundStyle(Theme.inkFaded)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !granted {
                Button(action: action) {
                    Text(button)
                        .font(Theme.font(12, .medium))
                        .foregroundStyle(Theme.pen)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.penWash))
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(button), \(title)")
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.rule, lineWidth: 1.5))
    }

    private var footer: some View {
        HStack {
            HStack(spacing: 5) {
                ForEach(0..<questionCount, id: \.self) { i in
                    Circle()
                        .fill(i == step ? Theme.pen : Theme.rule)
                        .frame(width: 6, height: 6)
                }
            }
            Spacer()
            if step > 0 {
                Button { retreat() } label: {
                    Text(t("Indietro", "Back", "Retour"))
                        .font(Theme.font(13, .medium))
                        .foregroundStyle(Theme.inkFaded)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 2)
                .accessibilityLabel(t("Indietro", "Back", "Retour"))
            }
            // The machine page carries its own two buttons, and they are the
            // choice: a third one in the corner saying "Continue" would be a way
            // past the question that answers nothing.
            if step != machineStepIndex {
            let label = step < questionCount
                ? t("Avanti", "Continue", "Continuer")
                : t("Inizia a dettare", "Start dictating", "Commencer")
            // Greyed AND inert, together. Either one alone is a lie: a button that
            // looks pressable and does nothing reads as a broken app, and one that
            // refuses silently while looking normal reads as a broken click.
            let answered = currentStepAnswered
            Button {
                if step < questionCount { advance() } else { actions.finish() }
            } label: {
                // Everything that makes this look like a button lives INSIDE the
                // label. Applied outside, the padding and the filled rectangle are
                // decoration behind a button the size of its text — so the blue area
                // looks pressable and is not. contentShape then guarantees the whole
                // rounded rectangle is hit-tested, background or not.
                Text(label)
                    .font(Theme.font(13, .semibold))
                    .foregroundStyle(answered ? Theme.paper : Theme.inkFaded)
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 7)
                        .fill(answered ? Theme.pen : Theme.rule))
                    .contentShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .disabled(!answered)
            .keyboardShortcut(.defaultAction)
            .accessibilityLabel(label)
            .help(answered ? "" : t("Scegli un'opzione per continuare",
                                    "Pick an option to continue",
                                    "Choisissez une option pour continuer"))
            }
        }
    }

    // MARK: Mapping

    private static func language(_ choice: Int) -> Language {
        switch choice {
        case 1: return .italian
        case 3: return .french
        default: return .english
        }
    }

    /// The one-line hint under each key, mode and cleanup tile.
    ///
    /// These are `switch`es over the enum rather than a parallel array of strings,
    /// so adding a case makes the compiler ask for its wording instead of letting
    /// the tile ship with a blank line under it. `ui` is passed in — unused by
    /// `L.t`, which reads the same value — because reading it in the body is what
    /// makes SwiftUI redraw these when the language changes.
    private static func keyNote(_ code: UInt16, _ ui: Language) -> String {
        switch code {
        case 0x36: return L.t("libero su quasi tutti i Mac", "free on most Macs",
                              "libre sur presque tous les Mac")
        case 0x3D: return L.t("se non lo usi per gli accenti", "if you do not type accents with it",
                              "si vous ne tapez pas d’accents avec")
        case 0x3C: return L.t("se scrivi le maiuscole con l’altro", "if you shift with the other one",
                              "si vous utilisez l’autre pour les majuscules")
        case 0x3F: return L.t("se non l’hai rimappato", "unless you remapped it",
                              "sauf si vous l’avez remappée")
        default:   return ""
        }
    }

    static func modeNote(_ mode: TriggerMode, _ ui: Language) -> String {
        switch mode {
        case .hold:
            return L.t("un tocco singolo non fa niente", "a single tap does nothing",
                       "un appui simple ne fait rien")
        case .singleTap:
            return L.t("tocchi una volta e parli, tocchi ancora e il testo viene scritto",
                       "tap once and talk, tap again and the text is written",
                       "un appui, vous parlez ; un autre, le texte s’écrit")
        case .doubleTap:
            return L.t("a mani libere, e il tasto resta libero per il suo uso normale",
                       "hands-free, and the key keeps its normal job",
                       "mains libres, et la touche garde son rôle normal")
        case .both:
            // No longer a restatement of the title, now that the title says which
            // two gestures it means: this says when you would want each.
            return L.t("una frase tenendo premuto, le mani libere col doppio",
                       "a sentence by holding, hands-free by double-tapping",
                       "une phrase en maintenant, mains libres en double-appuyant")
        }
    }

    static func formatterTitle(_ mode: FormatterMode, _ ui: Language) -> String {
        switch mode {
        case .adaptive:  return L.t("Solo quando serve", "Only when needed", "Seulement si besoin")
        case .localLLM:  return L.t("Sì, con il modello", "Yes, use the model", "Oui, avec le modèle")
        case .ruleBased: return L.t("Solo punteggiatura", "Punctuation only", "Ponctuation seule")
        case .off:       return L.t("Niente", "Nothing", "Rien")
        }
    }

    private static func formatterNote(_ mode: FormatterMode, _ ui: Language,
                                      size: String) -> String {
        switch mode {
        case .adaptive:
            return L.t("istantaneo, tranne sui discorsi lunghi",
                       "instant, except on long speech",
                       "instantané, sauf sur les longs passages")
        case .localLLM:
            return L.t("\(size), una volta sola", "\(size), once", "\(size), une seule fois")
        case .ruleBased:
            return L.t("istantaneo, niente da scaricare", "instant, nothing to download",
                       "instantané, rien à télécharger")
        case .off:
            return L.t("le parole esatte che hai detto", "the exact words you said",
                       "les mots exacts que vous avez dits")
        }
    }

    /// `ui` is not read in here any more, and it still has to be passed: the
    /// call site reads `state.uiLanguage` to hand it over, and that read is what
    /// subscribes the view to a language change. The wording itself comes from
    /// `L.t`, like every sibling above — a switch over `(mode, ui)` had to spell
    /// out one row per language, which made adding a spoken language the app
    /// does not read into a compile error with four copied strings as its fix.
    private static func howToUse(_ mode: TriggerMode, _ key: String, _ ui: Language) -> String {
        switch mode {
        case .singleTap:
            return L.t("Tocca \(key) e parla. Toccalo di nuovo e il testo viene scritto dove hai il cursore.",
                       "Tap \(key) and speak. Tap again and the text is written at your cursor.",
                       "Appuyez sur \(key) et parlez. Réappuyez et le texte s’écrit au curseur.")
        case .doubleTap:
            return L.t("Tocca due volte \(key) e parla. Tocca di nuovo e il testo viene scritto dove hai il cursore.",
                       "Double-tap \(key) and speak. Tap again and the text is written at your cursor.",
                       "Appuyez deux fois sur \(key) et parlez. Réappuyez et le texte s’écrit au curseur.")
        case .hold:
            return L.t("Tieni premuto \(key) e parla. Quando lasci, il testo compare dove hai il cursore.",
                       "Hold \(key) and speak. Release, and the text lands at your cursor.",
                       "Maintenez \(key) et parlez. En relâchant, le texte apparaît au curseur.")
        case .both:
            return L.t("Tieni premuto \(key) e parla, oppure toccalo due volte per andare a mani libere.",
                       "Hold \(key) and speak — or double-tap it to go hands-free.",
                       "Maintenez \(key) et parlez, ou appuyez deux fois pour les mains libres.")
        }
    }
}
