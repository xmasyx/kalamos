import Foundation
#if canImport(FluidAudio)
import FluidAudio
#endif

/// Un modello scaricato: dove sta, quanto pesa davvero sul disco, e se l'app lo
/// userebbe adesso com'è configurata.
struct StoredModel: Identifiable, Sendable, Equatable {
    enum Family: String, Sendable, Equatable {
        case speech        // le varianti Whisper
        case parakeet
        case cohere        // Cohere Transcribe 2.0 Nano, dal 2026-12-08
        case cleanup       // il modello MLX che ripulisce e traduce
        case punctuation   // il modello dedicato della punteggiatura veloce
    }

    let id: String
    let title: String
    /// Cosa serve, in poche parole. Non la dimensione: quella si legge dal disco.
    let role: String
    let family: Family
    /// Tutte le cartelle che gli appartengono, quelle che non ci sono comprese.
    let folders: [URL]
    let bytes: UInt64
    /// Con le impostazioni di adesso, questo modello serve. Cancellarlo non è un
    /// errore — si riscarica al prossimo uso — ma chi guarda deve saperlo prima.
    let selected: Bool
    /// Ci sono i file che il motore carica. Dal 14/09/2026, col bottone
    /// «Scarica»: un download interrotto lascia byte sul disco, e «qualche byte»
    /// non è «scaricato». Il valore predefinito tiene validi i chiamanti di prima.
    var complete: Bool = true

    var isOnDisk: Bool { bytes > 0 }
    var isComplete: Bool { isOnDisk && complete }
}

/// Cosa Kalamos ha scaricato, quanto occupa, e come si butta.
///
/// Nasce l'11/09/2026 dalla sua segnalazione: su un MacBook Air da 8 GB il
/// modello di Whisper pesa 1,5 GB e non c'era **nessun modo** di toglierlo
/// dall'app. Un'app che scarica qualche giga e non li restituisce lascia la
/// pulizia al Finder, cioè a chi non sa quale cartella è quale.
///
/// **La sicurezza sta nelle radici, non nell'attenzione.** Ogni cancellazione
/// passa da `isDeletable`, che accetta solo i tre sottoalberi dei modelli. Non è
/// una formalità: `<Application Support>/Kalamos` contiene anche `dictations`,
/// cioè le sue registrazioni, e una radice scritta larga avrebbe messo quelle
/// dietro lo stesso bottone.
enum ModelInventory {

    // MARK: - Le radici, che sono anche il cancello

    /// `<Application Support>/Kalamos/models` — Whisper e i modelli MLX, con il
    /// layout dello hub di Hugging Face.
    static var modelsRoot: URL {
        ModelStorage.base.appendingPathComponent("models", isDirectory: true)
    }

    /// `<Application Support>/Kalamos/punctuation` — il modello della
    /// punteggiatura veloce, una cartella per revisione.
    static var punctuationRoot: URL {
        ModelStorage.base.appendingPathComponent("punctuation", isDirectory: true)
    }

    /// FluidAudio scarica nella SUA cartella, non nella nostra, perché la
    /// libreria è condivisa fra app diverse. Quindi Parakeet non vive sotto
    /// `Kalamos/` e va nominato a parte: è l'unica eccezione, ed è la ragione per
    /// cui le radici sono tre e non una.
    static var parakeetRoot: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FluidAudio/Models", isDirectory: true)
    }

    static var roots: [URL] { [modelsRoot, punctuationRoot, parakeetRoot].compactMap { $0 } }

    /// Dentro una delle radici, e mai la radice stessa.
    ///
    /// `standardizedFileURL` risolve i `..`, quindi un percorso costruito per
    /// uscire dall'albero non passa. Il confronto aggiunge la barra perché
    /// `…/models-vecchi` comincia per `…/models` e non è dentro `…/models`.
    static func isDeletable(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return roots.contains { root in
            let base = root.standardizedFileURL.path
            return path != base && path.hasPrefix(base + "/")
        }
    }

    // MARK: - Quanto pesa

    /// Byte occupati sul disco da una cartella, ricorsivamente.
    ///
    /// `totalFileAllocatedSize` è quello che il disco paga davvero, e su un
    /// `.mlmodelc` fatto di migliaia di file piccoli è visibilmente più della
    /// somma delle taglie logiche. Chi legge questa riga vuole sapere quanto
    /// spazio torna indietro, non quanti byte contengono i file.
    static func size(of url: URL) -> UInt64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        func bytes(_ item: URL) -> UInt64 {
            guard let values = try? item.resourceValues(forKeys: keys) else { return 0 }
            guard values.isRegularFile == true else { return 0 }
            return UInt64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        guard isDir.boolValue else { return bytes(url) }
        guard let walk = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: UInt64 = 0
        for case let item as URL in walk { total += bytes(item) }
        return total
    }

    // MARK: - L'inventario

    /// Tutto quello che l'app sa scaricare, con o senza i byte sul disco.
    ///
    /// Le impostazioni arrivano come parametri invece di essere lette da
    /// `AppState`: così l'inventario si prova senza far esistere l'app, ed è la
    /// stessa ragione per cui `Recommendation` prende la RAM come parametro.
    /// `@MainActor` perché i ruoli sono testo che l'utente legge, e `L.t` legge
    /// la lingua dell'interfaccia. Misura e cancellazione restano fuori: quelle
    /// toccano il disco e non hanno niente da dire a nessuno.
    @MainActor
    static func all(engine: SpeechEngine,
                    speechModelID: String,
                    cleanupModelID: String,
                    formatterMode: FormatterMode) -> [StoredModel] {
        var out: [StoredModel] = []

        let whisperDir = modelsRoot.appendingPathComponent("argmaxinc/whisperkit-coreml", isDirectory: true)
        for choice in ModelCatalog.speech {
            let folder = whisperDir.appendingPathComponent(choice.id, isDirectory: true)
            out.append(StoredModel(
                id: choice.id, title: "Whisper \(choice.title)",
                role: L.t("ascolta", "hears you", "écoute"),
                family: .speech, folders: [folder], bytes: size(of: folder),
                selected: engine == .whisper && speechModelID == choice.id,
                complete: isComplete(family: .speech, folder: folder)))
        }

        if let parakeet = parakeetRoot?.appendingPathComponent(parakeetID, isDirectory: true) {
            out.append(StoredModel(
                id: parakeetID, title: "Parakeet v3",
                role: L.t("ascolta", "hears you", "écoute"),
                family: .parakeet, folders: [parakeet], bytes: size(of: parakeet),
                selected: engine == .parakeet,
                complete: isComplete(family: .parakeet, folder: parakeet)))
        }

        let cohere = modelsRoot.appendingPathComponent(cohereRepo, isDirectory: true)
        out.append(StoredModel(
            id: cohereID, title: "Cohere Nano",
            role: L.t("ascolta", "hears you", "écoute"),
            family: .cohere, folders: [cohere], bytes: size(of: cohere),
            selected: engine == .cohere,
            complete: isComplete(family: .cohere, folder: cohere)))

        for choice in ModelCatalog.cleanup {
            let folder = modelsRoot.appendingPathComponent(choice.id, isDirectory: true)
            out.append(StoredModel(
                id: choice.id, title: choice.title,
                role: L.t("ripulisce e traduce", "cleans up and translates", "nettoie et traduit"),
                family: .cleanup, folders: [folder], bytes: size(of: folder),
                selected: cleanupModelID == choice.id
                    && (formatterMode == .localLLM || formatterMode == .adaptive),
                complete: isComplete(family: .cleanup, folder: folder)))
        }

        // Modello e tokenizer stanno nella stessa cartella di revisione, per
        // costruzione (`PunctuationModel.puntoBase`), quindi si buttano insieme.
        let punct = PunctuationModel.modelDir.deletingLastPathComponent()
        out.append(StoredModel(
            id: punctuationID, title: L.t("Punteggiatura veloce", "Fast punctuation", "Ponctuation rapide"),
            role: L.t("mette punti e virgole", "places periods and commas", "place points et virgules"),
            family: .punctuation, folders: [punct], bytes: size(of: punct),
            selected: formatterMode == .adaptive,
            complete: isComplete(family: .punctuation, folder: punct)))

        return out
    }

    /// Byte totali dei modelli presenti.
    static func totalBytes(_ models: [StoredModel]) -> UInt64 {
        models.reduce(0) { $0 + $1.bytes }
    }

    // MARK: - I gruppi della pagina

    /// Un gruppo della pagina «Modelli», cioè un mestiere.
    ///
    /// Nasce il 13/09/2026 dalla sua richiesta: nove righe tutte uguali
    /// costringevano a leggere il sottotitolo di ognuna per sapere a cosa
    /// servisse. I mestieri sono tre: chi ti ascolta, chi mette la punteggiatura,
    /// chi ripulisce e traduce. Gli ultimi due stanno sotto «Rifinitura» perché
    /// lavorano entrambi sul testo DOPO la trascrizione.
    struct Shelf: Sendable, Equatable, Identifiable {
        enum Kind: String, Sendable, CaseIterable {
            case transcription, punctuation, cleanup
            var isRefinement: Bool { self != .transcription }
        }

        let kind: Kind
        let models: [StoredModel]
        var id: String { kind.rawValue }
        var bytes: UInt64 { ModelInventory.totalBytes(models) }
    }

    static func kind(of family: StoredModel.Family) -> Shelf.Kind {
        switch family {
        case .speech, .parakeet, .cohere: return .transcription
        case .punctuation:       return .punctuation
        case .cleanup:           return .cleanup
        }
    }

    /// I modelli nei tre gruppi, nell'ordine della pagina. Dentro un gruppo resta
    /// l'ordine dell'inventario, che è quello dei selettori in Trascrizione: le
    /// due pagine non devono elencare le stesse cose in due ordini diversi.
    /// Un gruppo vuoto non esce, perché un'intestazione senza righe è un buco.
    static func shelves(_ models: [StoredModel]) -> [Shelf] {
        Shelf.Kind.allCases.compactMap { k in
            let inside = models.filter { kind(of: $0.family) == k }
            return inside.isEmpty ? nil : Shelf(kind: k, models: inside)
        }
    }

    // MARK: - Completo, e quanto pesa prima di arrivare

    /// Gli id che non vengono da un catalogo. Sono anche le chiavi del
    /// `DownloadGate`, quindi motore e pagina li devono leggere da qui.
    static let parakeetID = "parakeet-tdt-0.6b-v3"
    static let punctuationID = "punctuation"
    static let cohereID = "cohere-transcribe-2.0-nano"
    /// Dove lo hub mette lo snapshot, sotto `modelsRoot`. Scritto qui e non letto
    /// da `CohereTranscriber` perché l'inventario deve compilare anche senza il motore.
    static let cohereRepo = "FluidInference/cohere-transcribe-2.0-nano-coreml"

    /// Ci sono i file che il motore carica. Una cartella con dentro qualche byte
    /// non basta: è la forma di un download interrotto.
    static func isComplete(family: StoredModel.Family, folder: URL) -> Bool {
        switch family {
        case .speech:      return isWhisperComplete(folder)
        case .cleanup:     return isMLXComplete(folder)
        case .punctuation: return PunctuationModel.isDownloaded
        case .cohere:      return isCohereComplete(folder)
        case .parakeet:
            #if canImport(FluidAudio)
            return AsrModels.modelsExist(at: folder, version: .v3)
            #else
            return FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.json").path)
            #endif
        }
    }

    /// I tre pezzi che WhisperKit carica. Lo hub sposta un file al suo posto
    /// solo quando è arrivato intero (il parziale sta in `.cache`), quindi la
    /// presenza di un file è la prova che quel file è finito.
    static func isWhisperComplete(_ folder: URL) -> Bool {
        let fm = FileManager.default
        let pieces = ["AudioEncoder.mlmodelc", "MelSpectrogram.mlmodelc", "TextDecoder.mlmodelc"]
        let weighted = ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"]
        return pieces.allSatisfy {
            fm.fileExists(atPath: folder.appendingPathComponent("\($0)/coremldata.bin").path)
        } && weighted.allSatisfy {
            fm.fileExists(atPath: folder.appendingPathComponent("\($0)/weights/weight.bin").path)
        }
    }

    /// I due modelli compilati e il vocabolario, cioè quello che `CoherePipeline.loadModels` apre.
    static func isCohereComplete(_ folder: URL) -> Bool {
        let fm = FileManager.default
        let q8 = folder.appendingPathComponent("q8", isDirectory: true)
        // Anche i due `model.mil`: lo hub scarica in ordine casuale, e un download
        // interrotto dopo gli altri file sembrerebbe completo per sempre (revisione, 8/12/2026).
        return ["cohere_encoder.mlmodelc/weights/weight.bin",
                "cohere_encoder.mlmodelc/coremldata.bin",
                "cohere_encoder.mlmodelc/model.mil",
                "cohere_decoder_cache_external_v3.mlmodelc/weights/weight.bin",
                "cohere_decoder_cache_external_v3.mlmodelc/coremldata.bin",
                "cohere_decoder_cache_external_v3.mlmodelc/model.mil",
                "vocab.json"]
            .allSatisfy { fm.fileExists(atPath: q8.appendingPathComponent($0).path) }
    }

    /// `config.json` più ogni file di pesi che l'indice nomina. Senza indice,
    /// basta un `.safetensors`: i modelli piccoli ne hanno uno solo.
    static func isMLXComplete(_ folder: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.appendingPathComponent("config.json").path) else { return false }
        let index = folder.appendingPathComponent("model.safetensors.index.json")
        if let data = fm.contents(atPath: index.path),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let map = json["weight_map"] as? [String: String] {
            return Set(map.values).allSatisfy {
                fm.fileExists(atPath: folder.appendingPathComponent($0).path)
            }
        }
        let items = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        return items.contains { $0.hasSuffix(".safetensors") }
    }

    /// Quanto pesa un modello quando è arrivato, per controllare lo spazio PRIMA
    /// di partire. Misurati sul disco dove li abbiamo avuti (Turbo 1,6 GB,
    /// Parakeet 483 MB, la punteggiatura dal suo manifesto), stimati per eccesso
    /// gli altri: il controllo serve a non partire con 8 GB su un disco da 3, non
    /// a misurare, e sbagliare in alto costa solo un rifiuto su un disco già pieno.
    static func expectedBytes(for id: String) -> UInt64? {
        switch id {
        case "openai_whisper-base":                     return 200_000_000
        case "openai_whisper-small":                    return 600_000_000
        case "openai_whisper-large-v3-v20240930_turbo": return 1_700_000_000
        case "openai_whisper-large-v3":                 return 3_300_000_000
        case parakeetID:                                return 500_000_000
        case cohereID:                                  return 560_000_000
        case "mlx-community/Qwen2.5-3B-Instruct-4bit":  return 1_900_000_000
        case "mlx-community/Qwen2.5-7B-Instruct-4bit":  return 4_400_000_000
        case "mlx-community/Qwen2.5-14B-Instruct-4bit": return 8_400_000_000
        case punctuationID:                             return UInt64(PunctuationModel.totaleDownload)
        default:                                        return nil
        }
    }

    // MARK: - La cancellazione

    enum DeleteError: Error, Equatable {
        /// Una cartella fuori dalle radici dei modelli. Non si cancella, e non è
        /// un caso da gestire con un avviso: è un difetto del chiamante.
        case outsideModelRoots(String)
        case failed(String)
    }

    /// Cancella le cartelle del modello e restituisce i byte liberati.
    ///
    /// **Chi chiama deve aver già scaricato il modello dalla memoria.** Cancellare
    /// i file di un modello che una libreria sta ancora leggendo è togliere il
    /// pavimento a chi ci cammina sopra; qui non si può verificare, quindi sta
    /// scritto nel contratto e lo fa l'unico posto che sa chi tiene cosa.
    @discardableResult
    static func delete(_ model: StoredModel) throws -> UInt64 {
        for folder in model.folders where !isDeletable(folder) {
            throw DeleteError.outsideModelRoots(folder.path)
        }
        let freed = model.bytes
        for folder in model.folders {
            guard FileManager.default.fileExists(atPath: folder.path) else { continue }
            do { try FileManager.default.removeItem(at: folder) }
            catch { throw DeleteError.failed(error.localizedDescription) }
        }
        return freed
    }
}
