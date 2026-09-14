import Foundation

/// Quello che uno scaricatore racconta mentre lavora.
///
/// `finishing` esiste per Parakeet (14/09/2026): i suoi byte arrivano, poi
/// FluidAudio prepara il modello e scarica i pezzi piccoli, e in quel tratto la
/// riga restava muta sul 100% con la ×. Lui l'ha visto e ha chiesto una scritta:
/// «attendi un momento».
struct FetchProgress: Sendable, Equatable {
    var fraction: Double?
    var finishing: Bool

    /// Il caso comune: la frazione dei byte, e la preparazione quando è a uno.
    static func bytes(_ fraction: Double) -> FetchProgress {
        FetchProgress(fraction: fraction, finishing: fraction >= 1)
    }
}

/// Il bottone «Scarica» della pagina Modelli, e quello che gli sta dietro.
///
/// Nasce il 14/09/2026 dalla sua osservazione: la pagina sapeva buttare un
/// modello ma non andarlo a prendere, e l'unico modo di averlo sul disco era
/// selezionarlo e dettare, cioè aspettare il download nel momento peggiore.
///
/// **Vive nell'app e non nella vista.** Chiudere le Preferenze non ferma niente,
/// e riaprendole la riga ritrova la percentuale, perché la pagina legge questo
/// oggetto invece di tenere lei lo stato.
///
/// Le regole, ognuna col suo test:
/// 1. **Più download insieme, uno per modello.** La prima versione ne faceva
///    partire uno alla volta, per prudenza sugli Air da 8 GB; provandola lui ha
///    detto che invece dovrebbe essere possibile, e ha ragione: la memoria non
///    c'entra, perché scaricare non carica niente.
/// 2. **Lo spazio si guarda prima**, contando anche quello che i download in
///    corso devono ancora scrivere: due modelli che ci stanno uno per volta
///    possono non starci insieme.
/// 3. **Annullare toglie la cartella parziale, un errore di rete no.** Chi annulla
///    ha deciso che quei byte non gli servono; chi perde la rete li vuole ancora,
///    e la punteggiatura e lo hub di Hugging Face riprendono da lì.
@MainActor
final class ModelDownloads: ObservableObject {
    typealias Fetch = @Sendable (StoredModel, @escaping @Sendable (FetchProgress) -> Void) async throws -> Void

    /// `var` e non `let` per una ragione sola: la sonda `--scatta --download-finto`
    /// la sostituisce PRIMA che la finestra nasca, così la fotografia mostra una
    /// riga a metà download senza scaricare niente. L'app non la riassegna mai.
    static var shared = ModelDownloads(
        fetch: { model, progress in try await ModelFetcher.fetch(model, progress: progress) },
        freeBytes: { ModelDownloads.freeBytesOnModelVolume() })

    struct Job: Equatable {
        let modelID: String
        var fraction: Double?
        /// I byte sono arrivati e resta la preparazione. Una volta vero resta
        /// vero: la riga non torna dalla scritta alla percentuale.
        var finishing = false
        var cancelling = false
    }

    enum Refusal: Equatable {
        case alreadyDownloading
        case alreadyComplete
        case noSpace(needed: Int64, free: Int64)
    }

    @Published private(set) var jobs: [String: Job] = [:]
    /// Il messaggio dell'ultimo download fallito, per modello. Si cancella quando
    /// quel modello riparte.
    @Published private(set) var failures: [String: String] = [:]
    /// Cresce a ogni download chiuso, bene o male: la pagina lo guarda per
    /// rileggere il disco.
    @Published private(set) var finished = 0

    /// Aria lasciata al disco oltre ai modelli. Mezzo giga: il sistema e le altre
    /// app non devono restare a zero perché è arrivato un modello.
    nonisolated static let margin: Int64 = 500_000_000

    private let fetch: Fetch
    private let freeBytes: @Sendable () -> Int64?
    private var tasks: [String: Task<Void, Never>] = [:]

    init(fetch: @escaping Fetch, freeBytes: @escaping @Sendable () -> Int64?) {
        self.fetch = fetch
        self.freeBytes = freeBytes
    }

    /// Parte, oppure dice perché no. `nil` vuol dire partito.
    func start(_ model: StoredModel) -> Refusal? {
        if jobs[model.id] != nil { return .alreadyDownloading }
        if model.isComplete { return .alreadyComplete }
        if let expected = ModelInventory.expectedBytes(for: model.id), let free = freeBytes() {
            let needed = max(Int64(expected) - Int64(model.bytes), 0) + stillArriving() + Self.margin
            if needed > free { return .noSpace(needed: needed, free: free) }
        }

        failures[model.id] = nil
        jobs[model.id] = Job(modelID: model.id)
        let fetch = self.fetch
        tasks[model.id] = Task {
            var failed: (any Error)?
            var cancelled = false
            do {
                // Dentro il lucchetto anche la pulizia: se un motore aspetta lo
                // stesso modello, entra dopo che la cartella parziale è sparita,
                // non mentre la si sta cancellando.
                try await DownloadGate.shared.exclusive(model.id) {
                    do {
                        try await fetch(model) { report in
                            Task { @MainActor in self.advance(model.id, report) }
                        }
                    } catch {
                        if Task.isCancelled { try? ModelInventory.delete(model) }
                        throw error
                    }
                }
            } catch {
                failed = error
                cancelled = Task.isCancelled
            }
            self.close(model, error: failed, cancelled: cancelled)
        }
        return nil
    }

    func cancel(_ modelID: String) {
        guard var current = jobs[modelID], !current.cancelling else { return }
        current.cancelling = true
        jobs[modelID] = current
        tasks[modelID]?.cancel()
    }

    /// Per i test e per il comando da terminale: aspetta i download partiti
    /// fino a questo momento.
    func waitUntilIdle() async {
        for task in Array(tasks.values) { await task.value }
    }

    /// Byte che i download in corso devono ancora scrivere, stimati dal peso
    /// atteso e dalla frazione arrivata. Un download senza peso atteso non conta:
    /// meglio un controllo che lascia passare che uno che inventa.
    private func stillArriving() -> Int64 {
        jobs.values.reduce(0) { sum, job in
            guard let expected = ModelInventory.expectedBytes(for: job.modelID) else { return sum }
            return sum + Int64(Double(expected) * (1 - (job.fraction ?? 0)))
        }
    }

    /// La barra non torna mai indietro: un valore vecchio che arriva dopo uno
    /// nuovo si ignora, e chi guarda una percentuale scendere smette di crederle.
    private func advance(_ id: String, _ report: FetchProgress) {
        guard var current = jobs[id], !current.cancelling else { return }
        if report.finishing { current.finishing = true }
        if let fraction = report.fraction {
            let clamped = min(max(fraction, 0), 1)
            if clamped >= (current.fraction ?? 0) { current.fraction = clamped }
        }
        if current != jobs[id] { jobs[id] = current }
    }

    private func close(_ model: StoredModel, error: (any Error)?, cancelled: Bool) {
        if cancelled {
            Log.write("download di \(model.id) annullato, cartella parziale tolta")
        } else if let error {
            Log.write("download di \(model.id) fallito: \(error)")
            failures[model.id] = error.localizedDescription
        } else {
            Log.write("download di \(model.id) finito")
        }
        jobs[model.id] = nil
        tasks[model.id] = nil
        finished += 1
    }

    /// Lo spazio che macOS dichiara usabile sul volume dei modelli. Parakeet sta
    /// nella cartella di FluidAudio, ma sullo stesso volume.
    nonisolated static func freeBytesOnModelVolume() -> Int64? {
        let values = try? ModelStorage.base
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
