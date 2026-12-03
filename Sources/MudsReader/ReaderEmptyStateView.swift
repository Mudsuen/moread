import MudsUI
import SwiftUI

struct ReaderEmptyStateView: View {
    var onImport: () -> Void
    var onImportFromBooks: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            MUEmptyState(
                title: "尚无书籍",
                systemImage: "book.closed",
                detail: "本地 EPUB · 离线阅读",
                actionTitle: "导入 EPUB…",
                action: onImport
            )
            .fixedSize(horizontal: false, vertical: true)

            MUWell(padding: 8, radius: DS.radiusControl) {
                HStack(spacing: 10) {
                    Button("从 Apple Books 导入…", action: onImportFromBooks)
                        .buttonStyle(MUButtonStyle(kind: .ghost, compact: true))
                    HStack(spacing: 5) {
                        MUKbd("⌘O")
                        Text("导入").muText(.meta)
                    }
                    .padding(.trailing, 4)
                }
            }
            .fixedSize()
            .padding(.top, 4)
            Spacer(minLength: 24)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
