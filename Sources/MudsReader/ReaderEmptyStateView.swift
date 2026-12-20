import MudsUI
import SwiftUI

struct ReaderEmptyStateView: View {
    var onImport: () -> Void
    var onImportFromBooks: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(DS.wash)
                        .overlay(Circle().strokeBorder(DS.edge, lineWidth: 1))
                        .frame(width: 60, height: 60)
                    Image(systemName: "book.closed")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(DS.ink3)
                }
                .accessibilityHidden(true)

                Text("尚无书籍")
                    .muText(.title)

                Text("本地 EPUB · 离线阅读")
                    .muText(.secondary)

                HStack(spacing: 10) {
                    Button(action: onImport) {
                        Label("导入 EPUB…", systemImage: "plus")
                    }
                    .buttonStyle(MUButtonStyle(kind: .primary))

                    Button("从 Apple Books 导入…", action: onImportFromBooks)
                        .buttonStyle(MUButtonStyle(kind: .secondary))
                }
                .padding(.top, 6)

                HStack(spacing: 5) {
                    MUKbd("⌘O")
                    Text("导入 EPUB").muText(.meta)
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 24)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
