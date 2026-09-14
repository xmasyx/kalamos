import Foundation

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
/// Tre regole, e ognuna ha il suo test:
/// 1. **Un download alla volta.** Su un MacBook Air da 8 GB due giga in parallelo
///    sono la mossa sbagliata, e una coda sarebbe stato in più da spiegare.
/// 2. **Lo spazio si guarda prima**, con il peso atteso del modello: fallire a
///    metà dopo un quarto d'ora è il modo peggiore di scoprirlo.
/// 3. **Annullare toglie la cartella parziale, un errore di rete no.** Chi annulla
///    ha deciso che quei byte non gli servono; chi perde la rete li vuole ancora,
///    e la punteggiatura e lo hub di Hugging Face riprendono da lì.
@MainActor
final class ModelDownloads: ObservableObject {
    typealias Fetch = @Sendable (StoredModel, @escaping @Sendable (Double?) -> Void) async throws -> Void

    static let shared = ModelDownloads(
        fetch: { model, progress in try await ModelFetcher.fetch(model, progress: progress) },
        freeBytes: { ModelDownloads.freeBytesOnModelVolume() })

    struct Job: Equatable {
        let modelID: String
        var fraction: Double?
        var cancelling = false
    }

    struct Failure: Equatable {
        let modelID: String
        let message: String
    }

    enum Refusal: Equatable {
        case busy
        case alreadyComplete
        case noSpace(needed: Int64, free: Int64)
    }

    @Published private(set) var job: Job?
    @Published private(set) var failure: Failure?
    /// Cresce a ogni download chiuso, bene o male: la pagina lo guarda per
    /// rileggere il disco.
    @Published private(set) var finished = 0

    /// Aria lasciata al disco oltre al peso del modello. Mezzo giga: il sistema
    /// e le altre app non devono restare a zero perché è arrivato un modello.
    nonisolated static let margin: Int64 = 500_000_000

    private let fetch: Fetch
    private let freeBytes: @Sendable () -> Int64?
    private var task: Task<Void, Never>?

    init(fetch: @escaping Fetch, freeBytes: @escaping @Sendable () -> Int64?) {
        self.fetch = fetch
        self.freeBytes = freeBytes
    }

    /// Parte, oppure dice perché no. `nil` vuol dire partito.
    func start(_ model: StoredModel) -> Refusal? {
        if job != nil { return .busy }
        if model.isComplete { return .alreadyComplete }
        if let expected = ModelInventory.expectedBytes(for: model.id), let free = freeBytes() {
            let needed = max(Int64(expected) - Int64(model.bytes), 0) + Self.margin
            if needed > free { return .noSpace(needed: needed, free: free) }
        }

        failure = nil
        job = Job(modelID: model.id)
        let fetch = self.fetch
        task = Task {
            var failed: (any Error)?
            var cancelled = false
            do {
                // Dentro il lucchetto anche la pulizia: se un motore aspetta lo
                // stesso modello, entra dopo che la cartella parziale è sparita,
                // non mentre la si sta cancellando.
                try await DownloadGate.shared.exclusive(model.id) {
                    do {
                        try await fetch(model) { fraction in
                            Task { @MainActor in self.advance(model.id, fraction) }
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

    func cancel() {
        guard var current = job, !current.cancelling else { return }
        current.cancelling = true
        job = current
        task?.cancel()
    }

    /// Per i test e per il comando da terminale.
    func waitUntilIdle() async {
        await task?.value
    }

    /// La barra non torna mai indietro: un valore vecchio che arriva dopo uno
    /// nuovo si ignora, e chi guarda una percentuale scendere smette di crederle.
    private func advance(_ id: String, _ fraction: Double?) {
        guard var current = job, current.modelID == id, !current.cancelling,
              let fraction else { return }
        let clamped = min(max(fraction, 0), 1)
        if let old = current.fraction, clamped < old { return }
        current.fraction = clamped
        job = current
    }

    private func close(_ model: StoredModel, error: (any Error)?, cancelled: Bool) {
        if cancelled {
            Log.write("download di \(model.id) annullato, cartella parziale tolta")
        } else if let error {
            Log.write("download di \(model.id) fallito: \(error)")
            failure = Failure(modelID: model.id, message: error.localizedDescription)
        } else {
            Log.write("download di \(model.id) finito")
        }
        job = nil
        task = nil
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
