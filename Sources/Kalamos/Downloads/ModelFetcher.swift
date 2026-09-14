import Foundation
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
                      progress: @escaping @Sendable (Double?) -> Void) async throws {
        switch model.family {
        case .speech:
            #if canImport(WhisperKit)
            // La stessa riga del motore, per la stessa gara persa col monitor di
            // rete: vedi `WhisperKitTranscriber.prepare`.
            setenv("CI_DISABLE_NETWORK_MONITOR", "1", 1)
            let folder = try await WhisperKit.download(variant: model.id,
                                                       downloadBase: ModelStorage.base) { p in
                progress(p.fractionCompleted)
            }
            try WhisperKitTranscriber.assertModelArrived(in: folder, model: model.id)
            #else
            throw FetchError.unavailable(model.id)
            #endif

        case .parakeet:
            #if canImport(FluidAudio)
            _ = try await AsrModels.download(version: .v3) { p in progress(p.fractionCompleted) }
            #else
            throw FetchError.unavailable(model.id)
            #endif

        case .cleanup:
            #if canImport(MLXLLM)
            let hub = HubApi(downloadBase: ModelStorage.base)
            let configuration = LLMModelFactory.shared.configuration(id: model.id)
            _ = try await downloadModel(hub: hub, configuration: configuration) { p in
                progress(p.fractionCompleted)
            }
            #else
            throw FetchError.unavailable(model.id)
            #endif

        case .punctuation:
            try await PunctuationModel.downloadFiles { a in progress(a.frazione) }
        }

        // Ci si fida dei file, non del ritorno. `downloadModel` di MLX, senza
        // rete, restituisce la cartella locale senza errore e senza aver
        // scaricato niente: senza questa riga la pagina direbbe «finito».
        guard ModelInventory.isComplete(family: model.family, folder: model.folders[0]) else {
            throw FetchError.incomplete(model.id)
        }
    }
}
