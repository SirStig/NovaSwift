import SwiftUI
import NovaSwiftKit
import NovaSwiftEngine

/// DITL #2000 item 8. Lists only known systems, not merely adjacent ones.
struct SystemFinderView: View {
    @ObservedObject var nav: NavigationModel
    @ObservedObject var pilot: PilotStore
    var onSelect: (SystRes) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @State private var query = ""

    /// Discovery level > 0.
    private var known: [SystRes] {
        guard nav.game != nil else { return [] }
        return nav.systems().filter { pilot.state.isSystemExplored($0.id) }
    }

    private var filtered: [SystRes] {
        let q = StarMapFind.normalize(query)
        guard !q.isEmpty else { return known.sorted { $0.displayName < $1.displayName } }
        return known.filter { StarMapFind.normalize($0.displayName).starts(with: q) }
            .sorted { $0.displayName < $1.displayName }
    }

    /// Longest common prefix wins (0x004aab30).
    private func submit() {
        if let id = StarMapFind.find(query, in: known.map { ($0.id, $0.displayName) }),
           let system = nav.system(id) {
            model.audio.play(.beep5)   // NovaUi_RunStarmapSearchDialog 0x004aab30: a match, snd 154
            pick(system)
        } else {
            model.audio.play(.beep4)   // no match, snd 153
        }
    }

    private func pick(_ system: SystRes) {
        // The original's Find only selects and centres.
        if nav.autoRoutePlotting { nav.plotCourse(to: system.id) }
        nav.selectedSystemID = system.id
        onSelect(system)
        dismiss()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
            // Not `.searchable`, so Ⓐ can open the pad keyboard.
            TextField("System name", text: $query)
                #if !os(tvOS)
                .textFieldStyle(.roundedBorder)
                #endif
                .onSubmit { submit() }
                .padTextEntry("System name", text: $query, onCommit: submit)
                .padding(.horizontal).padding(.vertical, 8)
            List(filtered, id: \.id) { system in
                Button {
                    pick(system)
                } label: {
                    HStack {
                        Text(system.displayName).novaFont(.body)
                        Spacer()
                        if system.id == nav.currentSystemID {
                            Text("Current").novaFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.novaPlain)
            }
            .cursorScrollable()
            .overlay {
                if filtered.isEmpty {
                    Text(known.isEmpty ? "No charted systems yet." : "No systems match “\(query)”.")
                        .novaFont(.body).foregroundStyle(.secondary)
                }
            }
            }
            .navigationTitle("Named System")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .buttonStyle(.novaPlain)
                }
            }
        }
        .cursorCancel { dismiss() }
        .presentationDetents([.medium, .large])
    }
}
