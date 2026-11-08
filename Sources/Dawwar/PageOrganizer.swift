import AppKit
import PDFKit
import SwiftUI

/// Reorder, rotate and delete PDF pages by dragging thumbnails around a grid.
@MainActor
@Observable
final class PageOrganizerModel {
    struct Page: Identifiable, Hashable {
        let id: Int          // original page index
        var rotation: Int    // extra rotation, multiples of 90
    }

    let url: URL
    let doc: PDFDocument
    var pages: [Page]
    @ObservationIgnored var thumbs: [Int: NSImage] = [:]
    var error: String?

    init(url: URL) throws {
        guard let d = PDFDocument(url: url), d.pageCount > 0 else { throw ConvertError("ما قدرت افتح الـ PDF") }
        self.url = url
        doc = d
        pages = (0..<d.pageCount).map { Page(id: $0, rotation: 0) }
        for i in 0..<d.pageCount {
            thumbs[i] = d.page(at: i)?.thumbnail(of: NSSize(width: 220, height: 300), for: .cropBox)
        }
    }

    var changed: Bool { pages.map(\.id) != Array(0..<doc.pageCount) || pages.contains { $0.rotation % 360 != 0 } }

    func move(_ id: Int, before target: Int) {
        // Dropping on a page takes its spot: moving forward lands after it, moving back lands before it.
        guard id != target, let from = pages.firstIndex(where: { $0.id == id }),
              let targetIndex = pages.firstIndex(where: { $0.id == target }) else { return }
        let page = pages.remove(at: from)
        let to = pages.firstIndex(where: { $0.id == target }) ?? pages.count
        pages.insert(page, at: from < targetIndex ? to + 1 : to)
    }

    func rotate(_ id: Int) {
        if let i = pages.firstIndex(where: { $0.id == id }) { pages[i].rotation += 90 }
    }

    func delete(_ id: Int) {
        guard pages.count > 1 else { error = "لازم تضل صفحة وحدة عالأقل"; return }
        pages.removeAll { $0.id == id }
    }

    func save() -> URL? {
        let out = PDFDocument()
        for p in pages {
            guard let page = doc.page(at: p.id)?.copy() as? PDFPage else { continue }
            page.rotation = (page.rotation + p.rotation) % 360
            out.insert(page, at: out.pageCount)
        }
        let dest = Converter.outputURL(for: url, ext: "pdf", suffix: " (مرتّب)")
        guard out.write(to: dest) else { error = "فشل حفظ الـ PDF"; return nil }
        return dest
    }
}

struct PageOrganizerView: View {
    @Bindable var m: PageOrganizerModel
    let done: (URL?) -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("ترتيب الصفحات").font(.system(size: 15, weight: .bold, design: .rounded))
                    Text("اسحب الصفحة لمكانها الجديد · \(m.pages.count) صفحة")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
            }
            .padding(.top, 18)

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 150), spacing: 14)], spacing: 16) {
                    ForEach(Array(m.pages.enumerated()), id: \.element.id) { pos, page in
                        cell(page, number: pos + 1)
                            .draggable(String(page.id)) {
                                thumb(page).frame(width: 90, height: 120).opacity(0.9)
                            }
                            .dropDestination(for: String.self) { items, _ in
                                guard let id = items.first.flatMap(Int.init) else { return false }
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { m.move(id, before: page.id) }
                                return true
                            }
                    }
                }
                .padding(4)
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: m.pages)
            }

            HStack(spacing: 10) {
                if let e = m.error { Text(e).font(.system(size: 11)).foregroundStyle(Theme.coral) }
                Spacer()
                Button("إلغاء") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("احفظ") { if let u = m.save() { done(u) } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(Theme.teal)
                    .disabled(!m.changed)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(18)
        .foregroundStyle(.white)
        .background(SettingsBackground())
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.colorScheme, .dark)
    }

    func thumb(_ page: PageOrganizerModel.Page) -> some View {
        Group {
            if let t = m.thumbs[page.id] {
                Image(nsImage: t).resizable().scaledToFit()
            } else {
                Color.white.opacity(0.1)
            }
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .rotationEffect(.degrees(Double(page.rotation)))
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: page.rotation)
        .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
    }

    func cell(_ page: PageOrganizerModel.Page, number: Int) -> some View {
        VStack(spacing: 6) {
            thumb(page).frame(height: 150)
            HStack(spacing: 6) {
                Text("\(number)").font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                iconButton("rotate.right", help: "تدوير") { m.rotate(page.id) }
                iconButton("trash", help: "حذف الصفحة") {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { m.delete(page.id) }
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.05)))
    }

    func iconButton(_ name: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
