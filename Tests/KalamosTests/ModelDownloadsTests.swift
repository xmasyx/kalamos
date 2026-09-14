import Foundation
import Testing
@testable import Kalamos

// Il bottone «Scarica» della pagina Modelli (14/09/2026). Lo scaricatore qui è
// finto: quello che va provato non è la rete, sono le regole che stanno intorno.
// Più download insieme ma uno per modello, lo spazio contato prima di partire, e
// cosa resta sul disco quando un download non arriva in fondo.

/// Un cancello che lo scaricatore finto aspetta finché il test non lo apre.
actor Cancello {
    private var aperto = false
    func apri() { aperto = true }
    func attendi() async throws {
        while !aperto { try await Task.sleep(for: .milliseconds(5)) }
    }
}

actor Contatore {
    private(set) var chiamate = 0
    private(set) var dentro = 0
    private(set) var massimo = 0
    func conta() { chiamate += 1 }
    func entra() { dentro += 1; massimo = max(massimo, dentro) }
    func esce() { dentro -= 1 }
}

@MainActor
struct ModelDownloadsTests {

    private func finto(_ id: String = "finto-\(UUID().uuidString)",
                       folder: URL = URL(fileURLWithPath: "/tmp/kalamos-mai-creato"),
                       bytes: UInt64 = 0, complete: Bool = false) -> StoredModel {
        StoredModel(id: id, title: "Finto", role: "", family: .speech,
                    folders: [folder], bytes: bytes, selected: false, complete: complete)
    }

    /// Una cartella dentro la radice vera dei modelli, perché la pulizia passa
    /// dal cancello di `ModelInventory.delete` e fuori dalle radici rifiuta.
    private func cartellaNellaRadice() -> URL {
        ModelInventory.modelsRoot
            .appendingPathComponent("argmaxinc/whisperkit-coreml/kalamos-test-\(UUID().uuidString)")
    }

    private func aspetta(_ condizione: () -> Bool) async {
        for _ in 0..<400 where !condizione() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Sua richiesta del 14/09: la prima versione ne faceva partire uno alla
    /// volta, e lui ha detto che dovrebbe essere possibile scaricarne di più.
    @Test func twoModelsDownloadTogether() async {
        let cancello = Cancello()
        let contatore = Contatore()
        let downloads = ModelDownloads(fetch: { _, progress in
            await contatore.entra()
            progress(.bytes(0.3))
            try await cancello.attendi()
            await contatore.esce()
        }, freeBytes: { .max })

        let a = finto(), b = finto()
        #expect(downloads.start(a) == nil)
        #expect(downloads.start(b) == nil)
        #expect(downloads.jobs.count == 2)
        // Il cancello si apre solo quando sono dentro tutti e due: aprirlo prima
        // lascia finire il primo prima che parta il secondo, e il test misurerebbe
        // la fretta del test invece del codice (successo al primo giro).
        for _ in 0..<400 {
            if await contatore.dentro == 2 { break }
            try? await Task.sleep(for: .milliseconds(5))
        }

        await cancello.apri()
        await downloads.waitUntilIdle()
        #expect(await contatore.massimo == 2)
        #expect(downloads.jobs.isEmpty)
        #expect(downloads.failures.isEmpty)
        #expect(downloads.finished == 2)
    }

    @Test func theSameModelTwiceIsRefused() async {
        let cancello = Cancello()
        let contatore = Contatore()
        let downloads = ModelDownloads(fetch: { _, _ in
            await contatore.conta()
            try await cancello.attendi()
        }, freeBytes: { .max })

        let a = finto()
        #expect(downloads.start(a) == nil)
        #expect(downloads.start(a) == .alreadyDownloading)
        await cancello.apri()
        await downloads.waitUntilIdle()
        #expect(await contatore.chiamate == 1)
    }

    @Test func aCompleteModelIsNotDownloadedAgain() async {
        let contatore = Contatore()
        let downloads = ModelDownloads(fetch: { _, _ in await contatore.conta() }, freeBytes: { .max })
        #expect(downloads.start(finto(bytes: 10, complete: true)) == .alreadyComplete)
        #expect(downloads.jobs.isEmpty)
        #expect(await contatore.chiamate == 0)
    }

    /// Un giga libero e un 14B da scaricare: il rifiuto arriva prima di
    /// partire, con i due numeri che servono per scriverlo.
    @Test func noSpaceRefusesBeforeStarting() async {
        let contatore = Contatore()
        let downloads = ModelDownloads(fetch: { _, _ in await contatore.conta() },
                                       freeBytes: { 1_000_000_000 })
        let rifiuto = downloads.start(finto("mlx-community/Qwen2.5-14B-Instruct-4bit"))
        guard case .noSpace(let needed, let free) = rifiuto else {
            Issue.record("atteso noSpace, arrivato \(String(describing: rifiuto))")
            return
        }
        #expect(needed > free)
        #expect(free == 1_000_000_000)
        #expect(downloads.jobs.isEmpty)
        #expect(await contatore.chiamate == 0)
    }

    /// E il polo opposto: con lo spazio che basta, lo stesso modello parte.
    @Test func enoughSpaceStarts() async {
        let downloads = ModelDownloads(fetch: { _, _ in }, freeBytes: { 50_000_000_000 })
        #expect(downloads.start(finto("mlx-community/Qwen2.5-14B-Instruct-4bit")) == nil)
        await downloads.waitUntilIdle()
    }

    /// Sei giga liberi. Il 7B (4,4 attesi) ci sta; Large v3 (3,3) da solo
    /// ci starebbe, ma non insieme a quello che il 7B deve ancora scrivere;
    /// Base (0,2) sì.
    @Test func spaceCountsWhatIsStillArriving() async {
        let cancello = Cancello()
        let downloads = ModelDownloads(fetch: { _, _ in try await cancello.attendi() },
                                       freeBytes: { 6_000_000_000 })
        #expect(downloads.start(finto("mlx-community/Qwen2.5-7B-Instruct-4bit")) == nil)
        let rifiuto = downloads.start(finto("openai_whisper-large-v3"))
        if case .noSpace = rifiuto {} else {
            Issue.record("atteso noSpace, arrivato \(String(describing: rifiuto))")
        }
        #expect(downloads.start(finto("openai_whisper-base")) == nil)
        await cancello.apri()
        await downloads.waitUntilIdle()
    }

    @Test func cancellingRemovesThePartialFolder() async throws {
        let cartella = cartellaNellaRadice()
        defer { try? FileManager.default.removeItem(at: cartella) }
        let downloads = ModelDownloads(fetch: { _, _ in
            try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 50_000).write(to: cartella.appendingPathComponent("AudioEncoder.bin"))
            try await Task.sleep(for: .seconds(30))
        }, freeBytes: { .max })

        let model = finto(cartella.lastPathComponent, folder: cartella)
        #expect(downloads.start(model) == nil)
        await aspetta { FileManager.default.fileExists(atPath: cartella.appendingPathComponent("AudioEncoder.bin").path) }
        #expect(FileManager.default.fileExists(atPath: cartella.path))

        downloads.cancel(model.id)
        #expect(downloads.jobs[model.id]?.cancelling == true)
        await downloads.waitUntilIdle()

        #expect(!FileManager.default.fileExists(atPath: cartella.path))
        #expect(downloads.failures.isEmpty)
        #expect(downloads.jobs.isEmpty)
    }

    /// Annullarne uno non tocca l'altro.
    @Test func cancellingOneLeavesTheOtherRunning() async {
        let cancello = Cancello()
        let downloads = ModelDownloads(fetch: { _, _ in try await cancello.attendi() },
                                       freeBytes: { .max })
        let a = finto(), b = finto()
        #expect(downloads.start(a) == nil)
        #expect(downloads.start(b) == nil)

        downloads.cancel(a.id)
        await aspetta { downloads.jobs[a.id] == nil }
        #expect(downloads.jobs[a.id] == nil)
        #expect(downloads.jobs[b.id] != nil)

        await cancello.apri()
        await downloads.waitUntilIdle()
        #expect(downloads.jobs.isEmpty)
    }

    /// La rete che cade non è una decisione di chi usa l'app: i byte arrivati
    /// restano, e la pagina lo dice.
    @Test func aNetworkFailureKeepsWhatArrived() async throws {
        let cartella = cartellaNellaRadice()
        defer { try? FileManager.default.removeItem(at: cartella) }
        let downloads = ModelDownloads(fetch: { _, _ in
            try FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 50_000).write(to: cartella.appendingPathComponent("AudioEncoder.bin"))
            throw URLError(.networkConnectionLost)
        }, freeBytes: { .max })

        let model = finto(cartella.lastPathComponent, folder: cartella)
        #expect(downloads.start(model) == nil)
        await downloads.waitUntilIdle()

        #expect(FileManager.default.fileExists(atPath: cartella.appendingPathComponent("AudioEncoder.bin").path))
        #expect(downloads.failures[model.id] != nil)
        #expect(downloads.jobs.isEmpty)
    }

    @Test func progressNeverGoesBackwards() async {
        let cancello = Cancello()
        let downloads = ModelDownloads(fetch: { _, progress in
            progress(.bytes(0.5))
            progress(.bytes(0.2))
            try await cancello.attendi()
        }, freeBytes: { .max })

        let model = finto()
        #expect(downloads.start(model) == nil)
        await aspetta { downloads.jobs[model.id]?.fraction == 0.5 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(downloads.jobs[model.id]?.fraction == 0.5)
        await cancello.apri()
        await downloads.waitUntilIdle()
    }

    /// «Attendi un momento» non torna indietro alla percentuale quando un
    /// contatore riparte da zero.
    @Test func finishingStaysOnceReached() async {
        let cancello = Cancello()
        let downloads = ModelDownloads(fetch: { _, progress in
            progress(FetchProgress(fraction: 1, finishing: true))
            progress(FetchProgress(fraction: 0.1, finishing: false))
            try await cancello.attendi()
        }, freeBytes: { .max })

        let model = finto()
        #expect(downloads.start(model) == nil)
        await aspetta { downloads.jobs[model.id]?.finishing == true }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(downloads.jobs[model.id]?.finishing == true)
        #expect(downloads.jobs[model.id]?.fraction == 1)
        await cancello.apri()
        await downloads.waitUntilIdle()
    }
}

struct ParakeetProgressTests {

    /// La sequenza vera del 14/09: il primo pezzo sale a 0,5 (fine del suo
    /// download), poi si prepara, poi i pezzi piccoli ripartono da zero. La riga
    /// deve dire 0-100% sul pezzo grande, e poi «attendi un momento» fino alla
    /// fine, senza tornare a una percentuale.
    @Test func thePercentageIsTheBigPieceAndThenOneMoment() {
        var preparing = false
        func passo(_ fraction: Double, compiling: Bool = false) -> FetchProgress? {
            let r = ModelFetcher.parakeetStep(fraction: fraction, compiling: compiling, preparing: preparing)
            preparing = r.preparing
            return r.report
        }

        #expect(passo(0.1) == FetchProgress(fraction: 0.2, finishing: false))
        #expect(!preparing)
        // Il caso vero del 14/09: a un soffio da 0,5, con gli ultimi file piccoli
        // ancora in arrivo. La scritta deve già esserci.
        #expect(passo(0.4999)?.finishing == true)
        preparing = false
        // A byte arrivati la scritta parte subito, senza aspettare `.compiling`.
        #expect(passo(0.5) == FetchProgress(fraction: 1, finishing: true))
        #expect(preparing)
        #expect(passo(0.6, compiling: true) == FetchProgress(fraction: 1, finishing: true))
        // Il secondo pezzo riparte da zero: la riga non lo racconta.
        #expect(passo(0.05) == nil)
        #expect(passo(0.4) == nil)
        #expect(passo(0.8, compiling: true) == FetchProgress(fraction: 1, finishing: true))
        #expect(preparing)
    }
}

struct DownloadGateTests {

    /// Due chiamate sullo stesso id non stanno mai dentro insieme; due id
    /// diversi sì, perché modelli diversi non si devono aspettare.
    @Test func theGateNeverLetsTheSameModelRunTwice() async throws {
        let gate = DownloadGate()
        let stesso = Contatore()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try await gate.exclusive("uno") {
                        await stesso.entra()
                        try await Task.sleep(for: .milliseconds(20))
                        await stesso.esce()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await stesso.massimo == 1)

        let diversi = Contatore()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<2 {
                group.addTask {
                    try await gate.exclusive("modello-\(i)") {
                        await diversi.entra()
                        try await Task.sleep(for: .milliseconds(60))
                        await diversi.esce()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await diversi.massimo == 2)
    }

    /// Un errore dentro non lascia il lucchetto chiuso per sempre.
    @Test func anErrorReleasesTheGate() async throws {
        let gate = DownloadGate()
        await #expect(throws: URLError.self) {
            try await gate.exclusive("uno") { () async throws -> Void in throw URLError(.timedOut) }
        }
        let fatto = try await gate.exclusive("uno") { () async throws -> Bool in true }
        #expect(fatto)
    }
}

struct ModelCompletenessTests {

    private func cartella() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kalamos-completo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func file(_ base: URL, _ rel: String) throws {
        let url = base.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    @Test func whisperIsCompleteOnlyWithEveryPiece() throws {
        let dir = try cartella()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(!ModelInventory.isWhisperComplete(dir))
        try file(dir, "AudioEncoder.mlmodelc/coremldata.bin")
        try file(dir, "AudioEncoder.mlmodelc/weights/weight.bin")
        try file(dir, "MelSpectrogram.mlmodelc/coremldata.bin")
        try file(dir, "TextDecoder.mlmodelc/coremldata.bin")
        // Il decoder senza pesi è esattamente un download interrotto.
        #expect(!ModelInventory.isWhisperComplete(dir))
        try file(dir, "TextDecoder.mlmodelc/weights/weight.bin")
        #expect(ModelInventory.isWhisperComplete(dir))
    }

    @Test func mlxIsCompleteOnlyWhenEveryShardInTheIndexIsThere() throws {
        let dir = try cartella()
        defer { try? FileManager.default.removeItem(at: dir) }
        try file(dir, "config.json")
        let index = #"{"weight_map":{"a":"model-00001-of-00002.safetensors","b":"model-00002-of-00002.safetensors"}}"#
        try Data(index.utf8).write(to: dir.appendingPathComponent("model.safetensors.index.json"))
        try file(dir, "model-00001-of-00002.safetensors")
        #expect(!ModelInventory.isMLXComplete(dir))
        try file(dir, "model-00002-of-00002.safetensors")
        #expect(ModelInventory.isMLXComplete(dir))
    }

    @Test func mlxWithoutConfigIsNotComplete() throws {
        let dir = try cartella()
        defer { try? FileManager.default.removeItem(at: dir) }
        try file(dir, "model.safetensors")
        #expect(!ModelInventory.isMLXComplete(dir))
    }

    /// Qualche byte sul disco non è «scaricato».
    @Test func bytesAloneAreNotComplete() {
        let parziale = StoredModel(id: "p", title: "P", role: "", family: .speech,
                                   folders: [URL(fileURLWithPath: "/tmp/p")], bytes: 5,
                                   selected: false, complete: false)
        #expect(parziale.isOnDisk)
        #expect(!parziale.isComplete)
    }
}
