import SwiftUI

struct ReportPage: View {
    let book: ReportBook
    let index: Int
    private var page: ReportBook.Page { book.pages[index] }
    private let ink = Color(red: 0.07, green: 0.14, blue: 0.24)
    private let teal = Color(red: 0, green: 0.42, blue: 0.45)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("EYELEVEL").tracking(3).bold().foregroundStyle(teal)
                Spacer()
                Text(book.title).bold()
            }.font(.system(size: 15))
            Text(page.heading).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                .minimumScaleFactor(0.6).frame(height: 48)
            Text(page.detail).font(.system(size: 14)).lineLimit(2)
                .frame(height: 40, alignment: .topLeading)
            if let figure = page.figure {
                figure.frame(maxWidth: .infinity).frame(height: 318).padding(.bottom, 6)
            }
            line(page.headers, header: true).foregroundStyle(.white).background(ink)
            ForEach(page.rows.indices, id: \.self) { i in
                line(page.rows[i], header: false)
                    .background(i.isMultiple(of: 2) ? teal.opacity(0.07) : Color.white)
            }
            Spacer(minLength: 0)
            Divider()
            HStack {
                Text("—  Not measured or unavailable")
                Spacer()
                Text("Eyelevel   /   \(index + 1) of \(book.pages.count)")
            }.font(.system(size: 12, weight: .medium)).padding(.top, 10)
        }
        .padding(.horizontal, 36).padding(.vertical, 28)
        .frame(width: 960, height: 680).foregroundStyle(ink).background(.white)
    }

    private func line(_ fields: [String], header: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(fields.indices, id: \.self) { i in
                let value = fields[i]
                Text(verbatim: header || i == 0 ? value : formatted(value))
                    .lineLimit(2).minimumScaleFactor(0.68)
                    .padding(.horizontal, 8)
                    .frame(width: i == 0 ? 232 : 656 / CGFloat(max(1, fields.count - 1)), alignment: .leading)
            }
        }.font(.system(size: 14, weight: header ? .semibold : .regular)).monospacedDigit().frame(height: 34)
    }

    private func formatted(_ value: String) -> String {
        if value.isEmpty { return "—" }
        if let number = Double(value), value.contains(".") { return String(format: "%.3f", number) }
        return value
    }
}
