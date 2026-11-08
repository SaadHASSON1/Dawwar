import AppKit
import SwiftUI

/// Last few results, shown in the menu-bar popover (click → Finder, drag → anywhere).
@MainActor
enum Recents {
    private static let key = "recents"
    private static let limit = 6

    static var items: [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var paths = urls.map(\.path) + (UserDefaults.standard.stringArray(forKey: key) ?? [])
        var seen = Set<String>()
        paths = paths.filter { seen.insert($0).inserted }
        UserDefaults.standard.set(Array(paths.prefix(limit)), forKey: key)
        MenuState.shared.recents = items
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
        MenuState.shared.recents = []
    }
}

struct RecentsList: View {
    let items: [URL]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("آخر التحويلات").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Button("مسح") { Recents.clear() }
                    .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            ForEach(items, id: \.self) { url in
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable().frame(width: 22, height: 22)
                        .overlay(DragOut(files: [url]))
                    Text("\u{2066}\(url.lastPathComponent)\u{2069}")
                        .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.05)))
                .contentShape(Rectangle())
                .onTapGesture {
                    StatusBar.shared.close()
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .help("كبسة: بيفتح بالـ Finder · اسحب الأيقونة لوين ما بدك")
            }
        }
    }
}
