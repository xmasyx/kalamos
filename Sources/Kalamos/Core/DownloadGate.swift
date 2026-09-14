import Foundation

/// Un lucchetto per modello, condiviso fra la pagina «Modelli» e i motori.
///
/// Nasce il 14/09/2026 con il bottone «Scarica». Il caso che lo chiede: scegli
/// Large v3 in Trascrizione, premi «Scarica» nella pagina Modelli, e intanto
/// detti. Il motore trova il modello assente e parte a scaricarlo anche lui,
/// nella stessa cartella, mentre la pagina ci sta scrivendo. Due scrittori sugli
/// stessi file sono un modello corrotto che nessuno dei due vede.
///
/// **La chiave è l'id del modello**, lo stesso che usa l'inventario: la variante
/// di Whisper, l'id del repo MLX, `ModelInventory.parakeetID`,
/// `ModelInventory.punctuationID`. Modelli diversi non si aspettano fra loro.
///
/// Chi entra per secondo ASPETTA e poi guarda di nuovo il disco: quasi sempre
/// trova il lavoro fatto dal primo e non scarica niente.
actor DownloadGate {
    static let shared = DownloadGate()

    private var busy: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

    func exclusive<T: Sendable>(_ id: String,
                                _ work: @Sendable () async throws -> T) async throws -> T {
        while busy.contains(id) {
            await withCheckedContinuation { waiting[id, default: []].append($0) }
        }
        busy.insert(id)
        defer {
            busy.remove(id)
            // Si svegliano tutti: il primo che rientra prende il lucchetto, gli
            // altri trovano `busy` di nuovo pieno e tornano ad aspettare.
            for waiter in waiting.removeValue(forKey: id) ?? [] { waiter.resume() }
        }
        return try await work()
    }
}
