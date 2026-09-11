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

    var body: some View {
        PrefRow(title: L.t("Modelli sul disco", "Models on disk", "Modèles sur le disque"),
                note: L.t("Ogni modello si scarica una volta e resta. Quelli che non usi si possono eliminare per liberare spazio: al prossimo uso Kalamos li riscarica da solo.",
                          "Each model downloads once and stays. The ones you do not use can be deleted to free space: Kalamos downloads them again by itself when next needed.",
                          "Chaque modèle se télécharge une fois et reste. Ceux que vous n’utilisez pas peuvent être supprimés : Kalamos les retéléchargera au besoin.")) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(models) { riga($0) }

                if let errore {
                    Text(errore)
                        .font(Theme.font(11.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider().padding(.vertical, 2)
                HStack {
                    Text(L.t("In tutto", "In total", "Au total"))
                        .font(Theme.font(12.5, .medium))
                    Spacer(minLength: 12)
                    Text(L.byte(Int(ModelInventory.totalBytes(models))))
                        .font(Theme.font(12.5, .medium))
                        .monospacedDigit()
                }
                .foregroundStyle(Theme.ink)
            }
        }
        .onAppear(perform: refresh)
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

    // MARK: - Una riga

    /// Le due colonne di destra. Numeri, non proporzioni: la riga più lunga è
    /// «non scaricato», e una colonna che la tronca sarebbe una riga che mente.
    private static let colonnaPeso: CGFloat = 96
    private static let colonnaBottone: CGFloat = 84

    @ViewBuilder
    private func riga(_ model: StoredModel) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title)
                    .font(Theme.font(12.5, .medium))
                    .foregroundStyle(Theme.ink)
                Text(model.selected
                     ? L.t("\(model.role) · in uso adesso", "\(model.role) · in use now",
                           "\(model.role) · utilisé maintenant")
                     : model.role)
                    .font(Theme.font(11))
                    .foregroundStyle(Theme.inkFaded)
            }
            Spacer(minLength: 12)
            // **Due colonne a larghezza fissa, e il posto del bottone resta
            // anche quando il bottone non c'è.** Senza, i pesi si allineano al
            // bordo sulle righe senza bottone e al bottone su quelle con, e una
            // colonna di numeri che zigzaga si legge come un difetto di
            // impaginazione — la stessa lezione dei tre bottoni del corpus, dove
            // solo la fotografia del pannello intero l'ha resa visibile.
            Text(model.isOnDisk
                 ? L.byte(Int(model.bytes))
                 : L.t("non scaricato", "not downloaded", "non téléchargé"))
                .font(Theme.font(12))
                .foregroundStyle(Theme.inkFaded)
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: Self.colonnaPeso, alignment: .trailing)
            if model.isOnDisk {
                // La larghezza va DENTRO `PrefButton`: da fuori il `.frame` è
                // ignorato, perché l'etichetta ha già `fixedSize`.
                PrefButton(title: L.t("Elimina", "Delete", "Supprimer"),
                           width: Self.colonnaBottone) { candidate = model }
                    .disabled(working)
            } else {
                Color.clear.frame(width: Self.colonnaBottone, height: 1)
            }
        }
    }

    /// La domanda dice **quanto** si libera e, se il modello serve adesso, che
    /// tornerà da solo. Una conferma che non porta il numero costringe a fidarsi
    /// di una riga letta un secondo prima.
    private func domanda(_ model: StoredModel) -> String {
        let peso = L.byte(Int(model.bytes))
        if model.selected {
            return L.t("Libera \(peso). È il modello che Kalamos usa adesso: la prossima volta che detti lo riscarica, e finché non è arrivato non puoi dettare.",
                       "Frees \(peso). This is the model Kalamos uses now: it will download again the next time you dictate, and until it arrives you cannot dictate.",
                       "Libère \(peso). C’est le modèle utilisé actuellement : il sera retéléchargé à la prochaine dictée.")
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
