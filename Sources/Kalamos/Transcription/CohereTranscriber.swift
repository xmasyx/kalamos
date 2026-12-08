import Foundation
import os

#if canImport(FluidAudio) && canImport(Hub)
@preconcurrency import FluidAudio
import Hub

/// The third engine: Cohere Transcribe 2.0 Nano (450M, Apache-2.0), on-device via
/// CoreML through FluidAudio's `CoherePipeline`.
///
/// Added 2026-12-08 on the strength of one bench, the 158 dictations he reviewed
/// (`03-Plans/Kalamos/kalamos-cohere2/REFERTO.md`), raw engines, no repair:
///
///     errori, senza numeri    Whisper 4,7%   Cohere Nano 5,1%   Parakeet 8,3%
///     sulle 78 corrette a mano Whisper 6,7%  Cohere Nano 6,2%   Parakeet 9,5%
///     secondi per 49 minuti    Whisper 205   Cohere Nano 42     Parakeet 21
///
/// Against Parakeet it is better in 81 dictations and worse in 10. Against
/// Whisper it is a draw on a yardstick that leans towards Whisper, because half
/// of the truths are Whisper's own text confirmed as it was.
///
/// **What it does not do.** No Russian: Cohere knows 14 languages and Russian is
/// not one of them, so a forced Russian never reaches it as a language (the
/// FluidAudio enum has no case for it) and the note in Trascrizione says so. No
/// vocabulary channel either: his names come through `VocabularyRepair`, the
/// same text-level repair Parakeet relies on.
///
/// **Where the weights live.** Unlike Parakeet, FluidAudio does not download
/// Cohere models by itself: Kalamos fetches the q8 CoreML bundle from
/// `FluidInference/cohere-transcribe-2.0-nano-coreml` into its own models root,
/// so the Modelli page measures and deletes it like the others.
final class CohereTranscriber: Transcriber, Sendable {
    private let pipeline = CoherePipeline()
    private let modelsBox = OSAllocatedUnfairLock<CoherePipeline.LoadedModels?>(initialState: nil)
    private let idleBox = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    static var repoID: String { ModelInventory.cohereRepo }
    /// The two compiled models and the vocabulary, nothing else: the repo also
    /// carries the `.mlpackage` sources and an FP16 encoder, another gigabyte
    /// the app never loads.
    static let globs = ["q8/*.mlmodelc/*", "q8/vocab.json"]

    /// Where `HubApi(downloadBase: ModelStorage.base)` puts the snapshot.
    static var folder: URL {
        ModelInventory.modelsRoot.appendingPathComponent(repoID, isDirectory: true)
    }
    static var modelDir: URL { folder.appendingPathComponent("q8", isDirectory: true) }

    /// The files the loader opens, checked in one place for engine and page.
    static func isComplete(_ folder: URL) -> Bool { ModelInventory.isCohereComplete(folder) }

    /// Download only, no loading. Shared by the engine and the Modelli page.
    static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        // Lo stesso motivo di `WhisperKitTranscriber.prepare`: il monitor di rete di
        // HubApi parte «scollegato» e su una rete a consumo o a basso traffico manda
        // lo hub in modalità offline, quindi il primo download fallirebbe con
        // «Repository not available locally». (Rilievo della revisione, 8/12/2026.)
        setenv("CI_DISABLE_NETWORK_MONITOR", "1", 1)
        let hub = HubApi(downloadBase: ModelStorage.base)
        _ = try await hub.snapshot(from: repoID, matching: globs) { p in
            progress(p.fractionCompleted)
        }
    }

    /// The language Cohere is told, or nil for its own detection. A forced
    /// language it does not know (Russian) becomes detection rather than a
    /// wrong prompt; with no forcing and exactly one Cohere language allowed,
    /// that one is forced, because detection can only lose there.
    static func cohereLanguage(forced: Language?,
                               allowed: Set<Language>) -> CohereAsrConfig.Language? {
        if let forced { return CohereAsrConfig.Language(rawValue: forced.rawValue) }
        let known = allowed.compactMap { CohereAsrConfig.Language(rawValue: $0.rawValue) }
        return known.count == 1 ? known[0] : nil
    }

    func prepare() async throws {
        if modelsBox.withLock({ $0 }) != nil { scheduleIdleUnload(); return }
        if !Self.isComplete(Self.folder) {
            Self.report(.downloading(.speech, fraction: nil))
            try await DownloadGate.shared.exclusive(ModelInventory.cohereID) { () async throws -> Void in
                if !Self.isComplete(Self.folder) {
                    try await Self.download { f in
                        Task { @MainActor in AppState.shared.status = .downloading(.speech, fraction: f) }
                    }
                }
            }
            guard Self.isComplete(Self.folder) else {
                throw ModelFetcher.FetchError.incomplete(ModelInventory.cohereID)
            }
        }
        Self.report(.loading(.speech))
        let dir = Self.modelDir
        let models = try await CoherePipeline.loadModels(
            encoderDir: dir, decoderDir: dir, vocabDir: dir, model: .transcribe2Nano)
        modelsBox.withLock { $0 = models }
        scheduleIdleUnload()
        Log.write("Cohere Transcribe 2.0 Nano ready")
    }

    func transcribe(_ samples: [Float],
                    allowedLanguages: Set<Language>,
                    forced: Language?) async throws -> TranscriptionResult {
        try await prepare()
        Self.report(.transcribing)
        guard let models = modelsBox.withLock({ $0 }) else {
            return TranscriptionResult(text: "", detectedLanguage: nil)
        }

        // The silence gate every engine shares: asked to transcribe a quiet room,
        // an engine invents something.
        if WhisperKitTranscriber.isSilent(samples) {
            Log.write("recording was silent — not transcribed")
            return TranscriptionResult(text: "", detectedLanguage: forced)
        }

        let language = Self.cohereLanguage(forced: forced, allowed: allowedLanguages)
        // `transcribeLong` is byte-identical to `transcribe` up to 35 s and past
        // that uses Cohere's own sliding window (35 s every 30 s, stitched in the
        // 5 s overlap), the one the bench measured.
        let result = try await pipeline.transcribeLong(
            audio: samples, models: models, language: language)
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.cappedWindows > 0 {
            Log.write("cohere: \(result.cappedWindows) finestra/e senza fine, la coda è stata tagliata")
        }
        scheduleIdleUnload()

        // Cohere reports no language. Same rule as Parakeet: the user's choice
        // when there is one, otherwise the word-marker hint, nil when unsure.
        // Un russo forzato non arriva a Cohere (`language` è nil), quindi il testo è
        // nella lingua che ha scelto lui: l'etichetta allora viene dal testo, non dalla scelta.
        let trusted = language == nil ? nil : forced
        let detected = trusted ?? LanguageHint.guess(text).flatMap {
            allowedLanguages.contains($0) ? $0 : nil
        }
        Log.write("cohere: lang=\(detected?.rawValue ?? "?") text=\"\(text)\"")
        return TranscriptionResult(text: text, detectedLanguage: detected)
    }

    // MARK: Idle unload

    private func scheduleIdleUnload() {
        guard let seconds = Tuning.idleUnloadSeconds else {
            let old = idleBox.withLock { box -> Task<Void, Never>? in
                let p = box; box = nil; return p
            }
            old?.cancel()
            return
        }
        let newTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            if Task.isCancelled { return }
            self?.unload()
        }
        let old = idleBox.withLock { box -> Task<Void, Never>? in
            let previous = box; box = newTask; return previous
        }
        old?.cancel()
    }

    func unloadNow() {
        let old = idleBox.withLock { box -> Task<Void, Never>? in
            let previous = box; box = nil; return previous
        }
        old?.cancel()
        unload()
    }

    private func unload() {
        modelsBox.withLock { $0 = nil }
        Log.write("Cohere unloaded (idle) — RAM freed")
    }

    private static func report(_ status: DictationStatus) {
        Task { @MainActor in AppState.shared.status = status }
    }
}
#endif
