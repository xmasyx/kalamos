import Foundation
import os
#if canImport(WhisperKit)
import WhisperKit
#endif
#if canImport(FluidAudio)
import FluidAudio
#endif
#if canImport(MLXLLM)
import MLXLLM
import MLXLMCommon
import Hub
#endif

/// Scarica i file di un modello e basta: niente caricamento in memoria.
///
/// Ogni libreria ha già la sua funzione che scarica senza caricare, quindi il
/// bottone «Scarica» non tocca i motori che stanno dettando. Il lucchetto NON si
/// prende qui ma in `ModelDownloads`, che ci chiude dentro anche la pulizia:
/// prenderlo due volte sullo stesso id sarebbe aspettare sé stessi.
enum ModelFetcher {
    enum FetchError: Error, LocalizedError {
        case unavailable(String)
        case incomplete(String)

        var errorDescription: String? {
            switch self {
            case .unavailable(let id):
                return "questa build non sa scaricare \(id)"
            case .incomplete(let id):
                return "il download di \(id) è finito ma mancano dei file"
            }
        }
    }

    static func fetch(_ model: StoredModel,
                      progress: @escaping @Sendable (FetchProgress) -> Void) async throws {
        switch model.family {
        case .speech:
            #if canImport(WhisperKit)
            // La stessa riga del motore, per la stessa gara persa col monitor di
            // rete: vedi `WhisperKitTranscriber.prepare`.
            setenv("CI_DISABLE_NETWORK_MONITOR", "1", 1)
            let folder = try await WhisperKit.download(variant: model.id,
                                                       downloadBase: ModelStorage.base) { p in
                progress(.bytes(p.fractionCompleted))
            }
            try WhisperKitTranscriber.assertModelArrived(in: folder, model: model.id)
            #else
            throw FetchError.unavailable(model.id)
            #endif

        case .parakeet:
            #if canImport(FluidAudio)
            let preparing = OSAllocatedUnfairLock(initialState: false)
            _ = try await AsrModels.download(version: .v3) { p in
                let compiling: Bool
                if case .compiling = p.phase { compiling = true } else { compiling = false }
                let step = preparing.withLock { state -> FetchProgress? in
                    let result = parakeetStep(fraction: p.fractionCompleted, compiling: compiling,
                                              preparing: state)
                    state = result.preparing
                    return result.report
                }
                if let step { progress(step) }
            }
            #else
            throw FetchError.unavailable(model.id)
            #endif

        case .cohere:
            #if canImport(FluidAudio) && canImport(Hub)
            try await CohereTranscriber.download { progress(.bytes($0)) }
            #else
            throw FetchError.unavailable(model.id)
            #endif

        case .cleanup:
            #if canImport(MLXLLM)
            let hub = HubApi(downloadBase: ModelStorage.base)
            let configuration = LLMModelFactory.shared.configuration(id: model.id)
            _ = try await downloadModel(hub: hub, configuration: configuration) { p in
                progress(.bytes(p.fractionCompleted))
            }
            #else
            throw FetchError.unavailable(model.id)
            #endif

        case .punctuation:
            try await PunctuationModel.downloadFiles { a in progress(.bytes(a.frazione)) }
        }

        // Ci si fida dei file, non del ritorno. `downloadModel` di MLX, senza
        // rete, restituisce la cartella locale senza errore e senza aver
        // scaricato niente: senza questa riga la pagina direbbe «finito».
        guard ModelInventory.isComplete(family: model.family, folder: model.folders[0]) else {
            throw FetchError.incomplete(model.id)
        }
    }

    /// Da quello che FluidAudio racconta a quello che la riga deve dire.
    ///
    /// **Il difetto che l'ha fatta nascere (14/09/2026, visto da lui):** Parakeet
    /// arriva in più pezzi, e FluidAudio crea un contatore nuovo per ogni pezzo,
    /// che va da 0 a 1: la prima metà è il download, la seconda la preparazione
    /// del modello (`downloadPhaseWeight: 0.5` in `ProgressReporter`). La barra
    /// non torna indietro, quindi si fermava al 100% alla fine del PRIMO pezzo e
    /// restava lì, muta, mentre gli altri scaricavano e si preparavano.
    ///
    /// Il primo pezzo è il codificatore, cioè quasi tutti i byte (riproduzione del
    /// 14/09: sale regolare fino al 50% e poi salta). Quindi la percentuale
    /// racconta quel download riportato a 0-100, e dalla prima preparazione in poi
    /// la riga dice «attendi un momento» e ignora i contatori che ripartono.
    static func parakeetStep(fraction: Double, compiling: Bool,
                             preparing: Bool) -> (report: FetchProgress?, preparing: Bool) {
        if compiling { return (FetchProgress(fraction: 1, finishing: true), true) }
        if preparing { return (nil, true) }
        // La scritta parte al 99% e non a 1, e non all'annuncio della preparazione.
        // FluidAudio pesa i byte: gli ultimi file sono piccoli, e per 4 secondi la
        // frazione resta a un soffio da 0,5 senza toccarla (binario installato,
        // 14:48 e di nuovo 14:50: 100% arrotondato a 15,2 s, `.compiling` a 19,2).
        // Una soglia a 1 non scattava mai in quel tratto, e la riga restava muta.
        let scaricato = min(max(fraction / 0.5, 0), 1)
        let pronto = scaricato >= 0.99
        return (FetchProgress(fraction: scaricato, finishing: pronto), pronto)
    }
}
