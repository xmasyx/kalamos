import SwiftUI

/// «Modelli»: cosa Kalamos ha scaricato, quanto pesa, e il bottone per buttarlo.
///
/// Nasce l'11/09/2026 dalla sua segnalazione su un MacBook Air da 8 GB: l'app
/// scaricava fino a tre giga di pesi e non aveva **nessun** modo di restituirli.
/// Finché non c'era questa pagina, l'unica strada era il Finder, cioè chiedere a
/// chi usa l'app di sapere quale cartella di `Application Support` è quale.
///
/// **Una pagina sua e non un bottone dentro i selettori del motore**, perché il
/// lavoro che porta qui è «cosa occupa spazio e cosa butto», che riguarda tutti i
/// modelli insieme e non quello che stai scegliendo in quel momento.
///
/// **Divisa per mestiere dal 13/09/2026**, sua richiesta: nove righe uguali con
/// un sottotitolo ciascuna («ascolta», «ripulisce e traduce») facevano leggere
/// ogni riga per capire a cosa servisse. Adesso lo dicono i gruppi, Trascrizione
/// e Rifinitura, e la riga porta solo nome, peso e bottone. Il totale sta in
/// cima e grande, perché è la domanda con cui si apre questa pagina.
///
/// Quello che la pagina legge è lo STATO VIVO, non la bozza: si cancella la
/// realtà sul disco, non quello che il pannello sta per applicare.
struct ModelsSection: View {
    @ObservedObject var state: AppState
    let actions: PreferencesActions

    @State private var models: [StoredModel] = []
    /// Quello per cui è stata chiesta conferma. `nil` = nessuna domanda aperta.
    @State private var candidate: StoredModel?
    @State private var working = false
    @State private var errore: String?
    /// I download stanno nell'app, non qui: chiusa la finestra continuano, e
    /// riaprendola questa pagina ritrova la percentuale.
    @ObservedObject private var downloads = ModelDownloads.shared

    var body: some View {
        let shelves = ModelInventory.shelves(models)
        let rifinitura = shelves.filter(\.kind.isRefinement)

        VStack(alignment: .leading, spacing: 28) {
            testa

            if let ascolto = shelves.first(where: { $0.kind == .transcription }) {
                gruppo(titolo: L.t("Trascrizione", "Transcription", "Transcription"),
                       mestiere: L.t("chi ti ascolta", "what hears you", "ce qui vous écoute"),
                       byte: ascolto.bytes) {
                    righe(ascolto.models)
                }
            }

            if !rifinitura.isEmpty {
                gruppo(titolo: L.t("Rifinitura", "Refinement", "Finition"),
                       mestiere: L.t("cosa succede al testo dopo", "what happens to the text next",
                                     "ce qui arrive au texte ensuite"),
                       byte: ModelInventory.totalBytes(rifinitura.flatMap(\.models))) {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(rifinitura) { shelf in
                            // Il sottogruppo ha il suo filetto sotto il nome, come
                            // il gruppo: senza, le sue righe si leggevano come testo
                            // appoggiato e non come tabella (foto del 13/09).
                            VStack(alignment: .leading, spacing: 5) {
                                Text(nome(shelf.kind))
                                    .font(Theme.font(11.5, .medium))
                                    .foregroundStyle(Theme.inkFaded)
                                Rectangle().fill(Theme.rule).frame(height: 1)
                                righe(shelf.models)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
            }

            if let errore {
                Text(errore)
                    .font(Theme.font(11.5))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(models.filter { downloads.failures[$0.id] != nil }) { model in
                let motivo = downloads.failures[model.id] ?? ""
                Text(L.t("\(model.title) non è arrivato: \(motivo). Quello che era già scaricato resta, e la freccia riparte da lì.",
                         "\(model.title) did not arrive: \(motivo). What was already downloaded stays, and the arrow continues from there.",
                         "\(model.title) n’est pas arrivé : \(motivo). Ce qui était déjà téléchargé reste, la flèche repart de là."))
                    .font(Theme.font(11.5))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: downloads.finished) { refresh() }
        .alert(candidate.map(\.title) ?? "",
               isPresented: Binding(get: { candidate != nil },
                                    set: { if !$0 { candidate = nil } }),
               presenting: candidate) { model in
            Button(L.t("Elimina", "Delete", "Supprimer"), role: .destructive) { elimina(model) }
            Button(L.t("Annulla", "Cancel", "Annuler"), role: .cancel) { candidate = nil }
        } message: { model in
            Text(domanda(model))
        }
    }

    // MARK: - La testa

    /// Titolo e nota a sinistra, il totale a destra. Il numero è l'unica cosa
    /// grande della pagina: tutto il resto sta a 11-12,5 punti, così l'occhio
    /// arriva lì prima che altrove.
    private var testa: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 7) {
                Text(L.t("Modelli sul disco", "Models on disk", "Modèles sur le disque"))
                    .font(Theme.font(13.5, .semibold))
                    .foregroundStyle(Theme.ink)
                Text(L.t("Ogni modello si scarica una volta e resta. Quelli che non usi si possono eliminare per liberare spazio: al prossimo uso Kalamos li riscarica da solo.",
                         "Each model downloads once and stays. The ones you do not use can be deleted to free space: Kalamos downloads them again by itself when next needed.",
                         "Chaque modèle se télécharge une fois et reste. Ceux que vous n’utilisez pas peuvent être supprimés : Kalamos les retéléchargera au besoin."))
                    .font(Theme.font(11.5))
                    .foregroundStyle(Theme.inkFaded)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 0) {
                Text(L.byte(Int(ModelInventory.totalBytes(models))))
                    .font(Theme.font(34, .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .fixedSize()
                Text(L.t("in tutto", "in total", "au total"))
                    .font(Theme.font(11))
                    .foregroundStyle(Theme.inkFaded)
            }
        }
    }

    // MARK: - Un gruppo

    /// Le due colonne di destra. Numeri, non proporzioni: la riga più lunga è
    /// «non scaricato», e una colonna che la tronca sarebbe una riga che mente.
    private static let colonnaPeso: CGFloat = 96
    /// Un quadrato: dal 14/09 la colonna porta icone, non parole.
    private static let colonnaBottone: CGFloat = PrefIconButton.side
    private static let spazio: CGFloat = 10
    /// Alta quanto il bottone con un po' d'aria, e uguale per tutte: una riga
    /// senza bottone più bassa delle altre farebbe ballare i filetti.
    private static let altezzaRiga: CGFloat = 34

    /// Intestazione in maiuscoletto col mestiere accanto, il peso del gruppo in
    /// colonna con i pesi delle righe, e un filetto più scuro di quelli fra le
    /// righe, così il gruppo si stacca senza bisogno di un riquadro.
    private func gruppo<Content: View>(titolo: String, mestiere: String, byte: UInt64,
                                       @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(titolo.uppercased())
                    .font(Theme.font(11, .semibold))
                    .tracking(0.9)
                    .foregroundStyle(Theme.ink)
                Text(mestiere)
                    .font(Theme.font(11.5))
                    .foregroundStyle(Theme.inkFaded)
                    .lineLimit(1)
                Spacer(minLength: 12)
                Text(byte > 0 ? L.byte(Int(byte))
                              : L.t("niente sul disco", "nothing on disk", "rien sur le disque"))
                    .font(Theme.font(11.5, .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.inkFaded)
                    .lineLimit(1)
                    .fixedSize()
                    // Stessa colonna dei pesi, non dei bottoni.
                    .padding(.trailing, Self.colonnaBottone + Self.spazio)
            }
            Rectangle().fill(Theme.ink.opacity(0.3)).frame(height: 1)
            content()
        }
    }

    private func nome(_ kind: ModelInventory.Shelf.Kind) -> String {
        switch kind {
        case .transcription: return L.t("Trascrizione", "Transcription", "Transcription")
        case .punctuation:   return L.t("Punteggiatura", "Punctuation", "Ponctuation")
        case .cleanup:       return L.t("Pulizia e traduzione", "Cleanup and translation",
                                        "Nettoyage et traduction")
        }
    }

    /// Una tabella a filetti: un filo fra una riga e l'altra, niente riquadri.
    private func righe(_ elenco: [StoredModel]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(elenco.enumerated()), id: \.element.id) { indice, model in
                if indice > 0 {
                    Rectangle().fill(Theme.rule).frame(height: 1)
                }
                riga(model)
            }
        }
    }

    // MARK: - Una riga

    @ViewBuilder
    private func riga(_ model: StoredModel) -> some View {
        HStack(alignment: .center, spacing: Self.spazio) {
            // Un modello che non c'è sta in tono tenue: l'occhio cade su quello
            // che occupa spazio davvero.
            Text(model.title)
                .font(Theme.font(12.5, .medium))
                .foregroundStyle(model.isOnDisk ? Theme.ink : Theme.inkFaded)
                .lineLimit(1)
            if model.selected {
                // L'unico blu della pagina fuori dai bottoni, e marca una cosa
                // sola: quale modello Kalamos usa adesso.
                HStack(spacing: 5) {
                    Circle().fill(Theme.pen).frame(width: 6, height: 6)
                    Text(L.t("in uso adesso", "in use now", "utilisé maintenant"))
                        .font(Theme.font(11, .medium))
                        .foregroundStyle(Theme.pen)
                        .lineLimit(1)
                }
                .fixedSize()
            }
            if downloads.jobs[model.id]?.finishing == true {
                // Sua richiesta del 14/09: i byte sono arrivati e il modello si
                // sta preparando, e un 100% muto con la × sembrava bloccato.
                Text(L.t("attendi un momento", "one moment", "un instant"))
                    .font(Theme.font(11, .medium))
                    .foregroundStyle(Theme.pen)
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: 12)
            // **Due colonne a larghezza fissa, e il posto del bottone resta
            // anche quando il bottone non c'è.** Senza, i pesi si allineano al
            // bordo sulle righe senza bottone e al bottone su quelle con, e una
            // colonna di numeri che zigzaga si legge come un difetto di
            // impaginazione — la stessa lezione dei tre bottoni del corpus, dove
            // solo la fotografia del pannello intero l'ha resa visibile.
            let job = downloads.jobs[model.id]
            Text(stato(model, job: job))
                .font(Theme.font(12))
                .foregroundStyle(job != nil ? Theme.pen : Theme.inkFaded)
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: Self.colonnaPeso, alignment: .trailing)
            // Icone e non parole (sua richiesta, 14/09): cestino, freccia in giù,
            // e la × per fermare un download. La parola resta nel suggerimento.
            if let job {
                PrefIconButton(symbol: "xmark",
                               label: L.t("Annulla il download", "Cancel the download",
                                          "Annuler le téléchargement")) { downloads.cancel(model.id) }
                    .disabled(job.cancelling)
                    .opacity(job.cancelling ? 0.45 : 1)
            } else if model.isComplete {
                PrefIconButton(symbol: "trash",
                               label: L.t("Elimina dal disco", "Delete from disk",
                                          "Supprimer du disque")) { candidate = model }
                    .disabled(working)
            } else {
                // Ogni freccia resta accesa anche mentre un altro modello scarica:
                // più download insieme, sua richiesta del 14/09.
                PrefIconButton(symbol: "arrow.down",
                               label: model.isOnDisk
                                   ? L.t("Riprendi il download", "Resume the download", "Reprendre le téléchargement")
                                   : L.t("Scarica", "Download", "Télécharger")) { scarica(model) }
                    .disabled(working)
            }
        }
        .frame(minHeight: Self.altezzaRiga)
    }

    /// La colonna del peso dice il peso quando il modello è intero, e il suo
    /// stato quando non lo è: la percentuale mentre arriva, «incompleto» se un
    /// download si è interrotto, «non scaricato» se non c'è niente.
    private func stato(_ model: StoredModel, job: ModelDownloads.Job?) -> String {
        if let job {
            guard let fraction = job.fraction else { return L.t("in arrivo…", "starting…", "en cours…") }
            return "\(Int((fraction * 100).rounded(.down)))%"
        }
        if model.isComplete { return L.byte(Int(model.bytes)) }
        if model.isOnDisk { return L.t("incompleto", "incomplete", "incomplet") }
        return L.t("non scaricato", "not downloaded", "non téléchargé")
    }

    private func scarica(_ model: StoredModel) {
        errore = nil
        switch downloads.start(model) {
        case nil, .alreadyComplete?, .alreadyDownloading?:
            break
        case .noSpace(let needed, let free)?:
            errore = L.t("\(model.title) non ci sta: contando i download in corso servono circa \(L.byte(Int(needed))) e sul disco ne restano \(L.byte(Int(free))).",
                         "\(model.title) does not fit: counting the downloads in progress it needs about \(L.byte(Int(needed))) and the disk has \(L.byte(Int(free))) left.",
                         "\(model.title) ne tient pas : avec les téléchargements en cours il faut environ \(L.byte(Int(needed))), il reste \(L.byte(Int(free))).")
        }
    }

    /// La domanda dice **quanto** si libera e, se il modello serve adesso, che
    /// tornerà da solo. Una conferma che non porta il numero costringe a fidarsi
    /// di una riga letta un secondo prima.
    private func domanda(_ model: StoredModel) -> String {
        let peso = L.byte(Int(model.bytes))
        if model.selected {
            // La seconda frase dal 8/12/2026: lui aveva cancellato Turbo per far
            // usare Parakeet, e Kalamos l'ha riscaricato alla dettatura dopo,
            // perché il motore scelto era rimasto Whisper.
            return L.t("Libera \(peso). È il modello che Kalamos usa adesso: la prossima volta che detti lo riscarica, e finché non è arrivato non puoi dettare. Per dettare con un altro motore, sceglilo in Trascrizione.",
                       "Frees \(peso). This is the model Kalamos uses now: it will download again the next time you dictate, and until it arrives you cannot dictate. To dictate with another engine, pick it in Transcription.",
                       "Libère \(peso). C’est le modèle utilisé actuellement : il sera retéléchargé à la prochaine dictée. Pour dicter avec un autre moteur, choisissez-le dans Transcription.")
        }
        return L.t("Libera \(peso). Se un giorno lo riselezioni, Kalamos lo riscarica da solo.",
                   "Frees \(peso). If you select it again one day, Kalamos downloads it by itself.",
                   "Libère \(peso). Si vous le resélectionnez un jour, Kalamos le retéléchargera.")
    }

    // MARK: - Le due azioni

    private func refresh() {
        models = ModelInventory.all(engine: state.speechEngine,
                                    speechModelID: state.whisperModel,
                                    cleanupModelID: state.cleanupModelID,
                                    formatterMode: state.formatterMode)
    }

    private func elimina(_ model: StoredModel) {
        candidate = nil
        working = true
        errore = nil
        Task { @MainActor in
            // Lo scarico dalla memoria lo fa il delegato, che è l'unico posto che
            // sa chi tiene cosa aperto.
            errore = await actions.deleteModel(model)
            working = false
            refresh()
        }
    }
}
