import Foundation
import Testing
@testable import Kalamos
#if canImport(FluidAudio) && canImport(Hub)
import FluidAudio

/// Quale lingua arriva a Cohere (8/12/2026). Il caso che conta è il russo: Cohere
/// non lo conosce, e un russo forzato non deve mai diventare un prompt di lingua.
@Suite struct CohereLanguageTests {

    @Test func aForcedLanguageCohereKnowsIsPassedOn() {
        #expect(CohereTranscriber.cohereLanguage(forced: .italian, allowed: [.italian, .english]) == .italian)
        #expect(CohereTranscriber.cohereLanguage(forced: .french, allowed: [.french]) == .french)
    }

    @Test func aForcedRussianBecomesDetection() {
        #expect(CohereTranscriber.cohereLanguage(forced: .russian, allowed: [.russian]) == nil)
        #expect(CohereTranscriber.cohereLanguage(forced: .russian, allowed: Set(Language.allCases)) == nil)
    }

    /// Senza lingua forzata decide Cohere, a meno che fra le permesse ce ne sia una
    /// sola che conosce: lì il rilevamento può solo sbagliare.
    @Test func withoutForcingOneKnownLanguageIsForcedAndSeveralAreDetected() {
        #expect(CohereTranscriber.cohereLanguage(forced: nil, allowed: [.italian]) == .italian)
        #expect(CohereTranscriber.cohereLanguage(forced: nil, allowed: [.italian, .russian]) == .italian)
        #expect(CohereTranscriber.cohereLanguage(forced: nil, allowed: [.italian, .english]) == nil)
        #expect(CohereTranscriber.cohereLanguage(forced: nil, allowed: [.russian]) == nil)
    }

    /// Le cartelle del motore sono quelle dell'inventario, che la pagina misura e cancella.
    @Test func theEngineReadsTheSameFolderThePageDeletes() {
        #expect(CohereTranscriber.folder.standardizedFileURL.path
                == ModelInventory.modelsRoot.appendingPathComponent(ModelInventory.cohereRepo).standardizedFileURL.path)
        #expect(ModelInventory.isDeletable(CohereTranscriber.modelDir))
    }
}
#endif
