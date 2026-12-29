import SwiftUI

struct CatalogView: View {
    @State private var entries: [CatalogEntry] = []
    @State private var query = ""

    var filtered: [CatalogEntry] {
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { e in
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.name).font(.body)
                    Text("\(e.rf) · \(e.coding) · \(e.format)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .searchable(text: $query, prompt: "Search protocols")
            .navigationTitle("Protocols (\(entries.count))")
            .task { if entries.isEmpty { entries = KatCore.catalog() } }
        }
    }
}
