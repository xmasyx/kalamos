import Foundation
import Testing
@testable import Kalamos

// L'inventario dei modelli (11/09/2026). Quello che va provato qui non è la
// somma dei byte: è il CANCELLO. Un bottone «Elimina» che accetta un percorso
// qualunque è un bottone che, il giorno che qualcuno costruisce male una riga,
// cancella `dictations` — cioè le sue registrazioni — con lo stesso gesto.

struct ModelInventoryRootsTests {

    @Test func whatLivesInsideTheModelRootsCanBeDeleted() {
        let whisper = ModelInventory.modelsRoot
            .appendingPathComponent("argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930_turbo")
        #expect(ModelInventory.isDeletable(whisper))
        #expect(ModelInventory.isDeletable(ModelInventory.punctuationRoot.appendingPathComponent("338c2a1a")))
        if let parakeet = ModelInventory.parakeetRoot?.appendingPathComponent("parakeet-tdt-0.6b-v3") {
            #expect(ModelInventory.isDeletable(parakeet))
        }
        #expect(ModelInventory.isDeletable(
            ModelInventory.modelsRoot.appendingPathComponent(ModelInventory.cohereRepo)))
    }

    /// Le sue registrazioni vivono accanto ai modelli, sotto la stessa
    /// `Application Support/Kalamos`. Una radice scritta larga le avrebbe messe
    /// dietro questo bottone, e questo è il polo che dice che non ci sono.
    @Test func theRecordingsAreNotReachableFromHere() {
        #expect(!ModelInventory.isDeletable(ModelStorage.base.appendingPathComponent("dictations")))
        #expect(!ModelInventory.isDeletable(ModelStorage.base.appendingPathComponent("dictations/2026-09-11.wav")))
        #expect(!ModelInventory.isDeletable(ModelStorage.base))
        #expect(!ModelInventory.isDeletable(ModelStorage.base.appendingPathComponent("kalamos.log")))
    }

    /// Le radici stesse no: cancellare `models/` intero toglierebbe in un colpo
    /// anche il tokenizer condiviso, e nessuna riga della pagina lo chiede.
    @Test func theRootsThemselvesAreNotDeletable() {
        #expect(!ModelInventory.isDeletable(ModelInventory.modelsRoot))
        #expect(!ModelInventory.isDeletable(ModelInventory.punctuationRoot))
        if let parakeet = ModelInventory.parakeetRoot { #expect(!ModelInventory.isDeletable(parakeet)) }
    }

    /// Un percorso che ESCE dalla radice risalendo non passa, anche se comincia
    /// dentro: `standardizedFileURL` risolve i `..` prima del confronto.
    @Test func aPathThatClimbsOutDoesNotPass() {
        let escape = ModelInventory.modelsRoot.appendingPathComponent("../../../Documents")
        #expect(!ModelInventory.isDeletable(escape))
    }

    /// E un fratello che comincia con lo stesso nome non è dentro: la barra nel
    /// confronto esiste per questo.
    @Test func aSiblingWithTheSamePrefixIsOutside() {
        let sibling = ModelInventory.modelsRoot.deletingLastPathComponent()
            .appendingPathComponent("models-vecchi/qualcosa")
        #expect(!ModelInventory.isDeletable(sibling))
    }

    /// Il rifiuto è un errore, non un silenzio: cancellare niente e dire che è
    /// andata bene è il modo in cui una guardia diventa invisibile.
    @Test func deletingOutsideTheRootsThrows() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kalamos-inventario-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("pesi finti".utf8).write(to: tmp.appendingPathComponent("weights.bin"))

        let intruso = StoredModel(id: "finto", title: "Finto", role: "", family: .speech,
                                  folders: [tmp], bytes: ModelInventory.size(of: tmp), selected: false)
        #expect(throws: ModelInventory.DeleteError.outsideModelRoots(tmp.standardizedFileURL.path)) {
            try ModelInventory.delete(intruso)
        }
        // E soprattutto: la cartella è ancora lì.
        #expect(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("weights.bin").path))
    }

    /// **La cancellazione vera**, dentro la radice vera, su una cartella che
    /// questo test si costruisce e che non contiene i pesi di nessuno. È l'unico
    /// modo di provare che il bottone toglie davvero i byte senza far riscaricare
    /// un giga e mezzo a chi esegue i test.
    @Test func deletingInsideTheRootsActuallyRemovesTheBytes() throws {
        let fm = FileManager.default
        let finto = ModelInventory.modelsRoot
            .appendingPathComponent("argmaxinc/whisperkit-coreml/kalamos-test-\(UUID().uuidString)")
        try fm.createDirectory(at: finto, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: finto) }
        try Data(repeating: 3, count: 120_000).write(to: finto.appendingPathComponent("AudioEncoder.mlmodelc"))

        let peso = ModelInventory.size(of: finto)
        #expect(peso >= 120_000)

        let model = StoredModel(id: finto.lastPathComponent, title: "Finto", role: "", family: .speech,
                                folders: [finto], bytes: peso, selected: false)
        let liberati = try ModelInventory.delete(model)
        #expect(liberati == peso)
        #expect(!fm.fileExists(atPath: finto.path))
        // E la radice sopra è ancora al suo posto, coi modelli veri dentro.
        #expect(fm.fileExists(atPath: finto.deletingLastPathComponent().path))
    }
}

struct ModelInventorySizeTests {

    /// La misura è ricorsiva e conta i file, non le cartelle.
    @Test func sizeAddsUpEveryFileUnderTheFolder() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kalamos-taglia-\(UUID().uuidString)")
        let inner = tmp.appendingPathComponent("mlmodelc/weights")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data(repeating: 7, count: 40_000).write(to: inner.appendingPathComponent("a.bin"))
        try Data(repeating: 7, count: 60_000).write(to: tmp.appendingPathComponent("b.bin"))

        // Byte ALLOCATI, quindi arrotondati al blocco: il confronto è un
        // intervallo, non un numero. Scriverlo come uguaglianza esatta sarebbe
        // un test che misura il file system e non il codice.
        let bytes = ModelInventory.size(of: tmp)
        #expect(bytes >= 100_000)
        #expect(bytes < 400_000)
    }

    @Test func aFolderThatIsNotThereWeighsNothing() {
        let ghost = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kalamos-non-esiste-\(UUID().uuidString)")
        #expect(ModelInventory.size(of: ghost) == 0)
    }
}

@MainActor
struct ModelInventoryListingTests {

    /// L'inventario elenca tutto quello che l'app sa scaricare, presente o no:
    /// una riga «non scaricato» è un'informazione, una riga assente è un buco.
    @Test func everyModelTheAppCanDownloadIsListed() {
        let models = ModelInventory.all(engine: .whisper,
                                        speechModelID: ModelCatalog.speech[0].id,
                                        cleanupModelID: ModelCatalog.cleanup[0].id,
                                        formatterMode: .adaptive)
        #expect(models.count == ModelCatalog.speech.count + ModelCatalog.cleanup.count + 3)
        #expect(models.filter { $0.family == .parakeet }.count == 1)
        #expect(models.filter { $0.family == .cohere }.count == 1)
        #expect(models.filter { $0.family == .punctuation }.count == 1)
        #expect(models.allSatisfy { !$0.folders.isEmpty })
    }

    /// «In uso adesso» segue il motore selezionato, non la famiglia: è la riga
    /// che decide se la conferma avvisa o no che dovrà riscaricare.
    @Test func inUseFollowsTheSelectedEngine() {
        let conWhisper = ModelInventory.all(engine: .whisper, speechModelID: ModelCatalog.speech[0].id,
                                            cleanupModelID: ModelCatalog.cleanup[0].id, formatterMode: .ruleBased)
        #expect(conWhisper.first { $0.id == ModelCatalog.speech[0].id }?.selected == true)
        #expect(conWhisper.first { $0.family == .parakeet }?.selected == false)

        let conParakeet = ModelInventory.all(engine: .parakeet, speechModelID: ModelCatalog.speech[0].id,
                                             cleanupModelID: ModelCatalog.cleanup[0].id, formatterMode: .ruleBased)
        #expect(conParakeet.first { $0.id == ModelCatalog.speech[0].id }?.selected == false)
        #expect(conParakeet.first { $0.family == .parakeet }?.selected == true)
        #expect(conParakeet.first { $0.family == .cohere }?.selected == false)

        let conCohere = ModelInventory.all(engine: .cohere, speechModelID: ModelCatalog.speech[0].id,
                                           cleanupModelID: ModelCatalog.cleanup[0].id, formatterMode: .ruleBased)
        #expect(conCohere.first { $0.family == .cohere }?.selected == true)
        #expect(conCohere.first { $0.family == .parakeet }?.selected == false)
        #expect(conCohere.first { $0.id == ModelCatalog.speech[0].id }?.selected == false)
    }

    /// «Scaricato» vuol dire che ci sono i file che `CoherePipeline.loadModels`
    /// apre: una cartella con dentro solo il vocabolario è un download interrotto.
    @Test func cohereIsCompleteOnlyWithTheFilesTheLoaderOpens() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kalamos-cohere-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let q8 = tmp.appendingPathComponent("q8")
        try FileManager.default.createDirectory(at: q8, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: q8.appendingPathComponent("vocab.json"))
        #expect(!ModelInventory.isCohereComplete(tmp))
        for f in ["cohere_encoder.mlmodelc/weights/weight.bin", "cohere_encoder.mlmodelc/coremldata.bin",
                  "cohere_decoder_cache_external_v3.mlmodelc/weights/weight.bin",
                  "cohere_decoder_cache_external_v3.mlmodelc/coremldata.bin",
                  "cohere_encoder.mlmodelc/model.mil"] {
            #expect(!ModelInventory.isCohereComplete(tmp), "completo prima di \(f)")
            let url = q8.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data([0]).write(to: url)
        }
        // Manca ancora il model.mil del decoder: il download interrotto proprio lì.
        #expect(!ModelInventory.isCohereComplete(tmp))
        let ultimo = q8.appendingPathComponent("cohere_decoder_cache_external_v3.mlmodelc/model.mil")
        try Data([0]).write(to: ultimo)
        #expect(ModelInventory.isCohereComplete(tmp))
    }

    /// Il modello di pulizia è «in uso» solo se la modalità lo chiama davvero.
    /// Con «Solo punteggiatura» quei 4,3 GB non servono a niente, ed è
    /// esattamente il caso in cui uno li vuole buttare senza dubbi.
    @Test func theCleanupModelIsIdleWhenTheModeDoesNotCallIt() {
        let regole = ModelInventory.all(engine: .whisper, speechModelID: ModelCatalog.speech[0].id,
                                        cleanupModelID: ModelCatalog.cleanup[0].id, formatterMode: .ruleBased)
        #expect(regole.first { $0.id == ModelCatalog.cleanup[0].id }?.selected == false)

        let modello = ModelInventory.all(engine: .whisper, speechModelID: ModelCatalog.speech[0].id,
                                         cleanupModelID: ModelCatalog.cleanup[0].id, formatterMode: .localLLM)
        #expect(modello.first { $0.id == ModelCatalog.cleanup[0].id }?.selected == true)
    }

    /// La pagina divisa conta le stesse righe della lista piatta: ogni modello in
    /// un gruppo, e in uno solo.
    @Test func everyModelLandsInExactlyOneShelf() {
        let models = ModelInventory.all(engine: .whisper, speechModelID: ModelCatalog.speech[0].id,
                                        cleanupModelID: ModelCatalog.cleanup[0].id, formatterMode: .adaptive)
        let shelves = ModelInventory.shelves(models)
        #expect(shelves.map(\.kind) == [.transcription, .punctuation, .cleanup])
        let ids = shelves.flatMap { $0.models.map(\.id) }
        #expect(ids.count == models.count)
        #expect(Set(ids) == Set(models.map(\.id)))
    }

    /// Il gruppo lo decide il mestiere, e l'ordine dentro il gruppo resta quello
    /// dei selettori.
    @Test func theShelvesFollowTheJobNotTheList() {
        let shelves = ModelInventory.shelves(
            ModelInventory.all(engine: .parakeet, speechModelID: ModelCatalog.speech[0].id,
                               cleanupModelID: ModelCatalog.cleanup[0].id, formatterMode: .localLLM))
        let ascolto = shelves.first { $0.kind == .transcription }?.models ?? []
        #expect(ascolto.allSatisfy { $0.family == .speech || $0.family == .parakeet || $0.family == .cohere })
        #expect(ascolto.prefix(ModelCatalog.speech.count).map(\.id) == ModelCatalog.speech.map(\.id))
        #expect(ascolto.count == ModelCatalog.speech.count + 2)

        let rifinitura = shelves.filter(\.kind.isRefinement).flatMap(\.models)
        #expect(rifinitura.allSatisfy { $0.family == .cleanup || $0.family == .punctuation })
        #expect(shelves.first { $0.kind == .cleanup }?.models.map(\.id) == ModelCatalog.cleanup.map(\.id))
    }

    /// Un gruppo senza modelli non esce, e il peso di un gruppo è la somma delle
    /// sue righe.
    @Test func anEmptyShelfIsDroppedAndBytesAddUp() {
        let cartella = [URL(fileURLWithPath: "/tmp/kalamos-finto")]
        let a = StoredModel(id: "a", title: "A", role: "", family: .speech,
                            folders: cartella, bytes: 3, selected: false)
        let b = StoredModel(id: "b", title: "B", role: "", family: .parakeet,
                            folders: cartella, bytes: 4, selected: true)
        let shelves = ModelInventory.shelves([a, b])
        #expect(shelves.map(\.kind) == [.transcription])
        #expect(shelves.first?.bytes == 7)
        #expect(shelves.first?.bytes == ModelInventory.totalBytes([a, b]))
    }
}
