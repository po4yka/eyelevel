import SwiftUI

struct ReportExport: View {
    let label: String
    let make: () -> ReportBook
    @State private var book: ReportBook?

    var body: some View {
        Button(LocalizedStringKey(label), systemImage: "square.and.arrow.up") { book = make() }
            .sheet(item: $book) { ExportPreview(book: $0) }
    }
}

private struct ExportPreview: View {
    let book: ReportBook
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var format = ReportBook.Format.pdf
    @State private var failure: String?
    @State private var destination: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(book.title).font(.title2.bold())
                Spacer()
                Picker("Format", selection: $format) {
                    ForEach(ReportBook.Format.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented).frame(width: 240)
            }
            book.view(page).scaleEffect(0.7).frame(width: 672, height: 476)
                .shadow(color: .black.opacity(0.12), radius: 4)
            HStack {
                Button("Previous", systemImage: "chevron.left") { page -= 1 }.disabled(page == 0)
                Picker("Page", selection: $page) {
                    ForEach(book.pages.indices, id: \.self) { i in
                        Text("\(i + 1) / \(book.pages.count) · \(book.pages[i].heading)").tag(i)
                    }
                }.labelsHidden().frame(width: 220)
                Button("Next", systemImage: "chevron.right") { page += 1 }.disabled(page + 1 == book.pages.count)
                Spacer()
                Text(LocalizedStringKey(scope)).foregroundStyle(.secondary)
            }.labelStyle(.iconOnly)
            HStack {
                if destination != nil { ProgressView().controlSize(.small) }
                if let failure { Text(failure).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save \(format.rawValue)…", action: save).keyboardShortcut(.defaultAction)
            }
        }.padding(20)
            .disabled(destination != nil)
            .interactiveDismissDisabled(destination != nil)
            .task(id: destination) {
                guard let destination else { return }
                do {
                    try await book.save(format, page: page, to: destination)
                    dismiss()
                } catch {
                    failure = error.localizedDescription
                    self.destination = nil
                }
            }
    }

    private var scope: String {
        switch format {
        case .pdf: "All pages"
        case .csv:
            book.track == nil ? "Data from all pages · UTF-8" : "All tables and selected gaze coordinates · UTF-8"
        case .png: "Selected page · 1920 × 1360"
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        let suffix = format == .png ? "-\(page + 1)" : ""
        panel.nameFieldStringValue = "Eyelevel-\(book.title)\(suffix).\(format.rawValue.lowercased())"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        failure = nil
        destination = url
    }
}
