import Testing
@testable import Kalamos

// Il russo entrato l'11/09/2026. Nessuna frase qui viene da una dettatura vera:
// il repo è pubblico.
//
// Quello che questi poli provano è UNA cosa sola, ed è la stessa che il file del
// formattatore ha imparato a caro prezzo in italiano: il nome di un segno è
// anche un sostantivo, e «точка зрения» (punto di vista) non è un punto.

struct RussianFormattingTests {

    private let f = RuleBasedFormatter()

    @Test func spokenCommandsBecomeMarks() {
        #expect(f.applyCommands(to: "Ты уверен вопросительный знак", lang: .russian)
                == "Ты уверен ?")
        #expect(f.applyCommands(to: "Приходи сегодня восклицательный знак", lang: .russian)
                == "Приходи сегодня !")
        #expect(f.applyCommands(to: "Первое двоеточие хлеб", lang: .russian)
                == "Первое : хлеб")
    }

    /// «точка с запятой» deve vincere su «точка» e su «запятая» prese da sole:
    /// i comandi girano prima e in ordine di lunghezza.
    @Test func theLongestCommandWinsOverItsParts() {
        #expect(f.applyCommands(to: "Первое точка с запятой второе", lang: .russian)
                == "Первое ; второе")
    }

    @Test func newLinesAreSpoken() {
        #expect(f.applyCommands(to: "Первое новый абзац второе", lang: .russian)
                == "Первое \n\n второе")
        #expect(f.applyCommands(to: "Первое новая строка второе", lang: .russian)
                == "Первое \n второе")
    }

    /// Il segno dettato diventa segno.
    @Test func theBareNameIsTheMarkWhenItIsPunctuation() {
        #expect(f.applyPunctuationWord(to: "Я уже закончил точка", lang: .russian)
                == "Я уже закончил .")
        #expect(f.applyPunctuationWord(to: "Хлеб запятая молоко", lang: .russian)
                == "Хлеб , молоко")
    }

    /// E il sostantivo resta sostantivo: è il polo che in italiano è costato due
    /// dettature mutilate.
    @Test func theNounSurvives() {
        #expect(f.applyPunctuationWord(to: "это его точка зрения", lang: .russian)
                == "это его точка зрения")
        #expect(f.applyPunctuationWord(to: "нужна одна точка отсчёта", lang: .russian)
                == "нужна одна точка отсчёта")
        #expect(f.applyPunctuationWord(to: "тут лишняя запятая", lang: .russian)
                == "тут лишняя запятая")
    }

    /// Le tre lingue latine non vedono niente di russo: le tabelle sono per
    /// lingua, e una parola russa in una frase italiana non è un comando.
    @Test func russianEntriesDoNotLeakIntoTheOtherLanguages() {
        #expect(f.applyCommands(to: "il titolo era новый абзац", lang: .italian)
                == "il titolo era новый абзац")
        #expect(f.applyPunctuationWord(to: "il libro si chiama точка", lang: .english)
                == "il libro si chiama точка")
    }
}
