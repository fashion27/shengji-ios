import SwiftUI

/// 存档详情里的完整字幕只读页：支持选中复制与右上角分享，自适应浅色与深色模式。
struct TranscriptTextView: View {
    let title: String
    let text: String
    let fileURL: URL

    private var lineCount: Int {
        text.split(separator: "\n", omittingEmptySubsequences: true).count
    }

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "没有完整字幕" : text)
                .font(.body)
                .foregroundStyle(text.isEmpty ? .secondary : .primary)
                .lineSpacing(6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
        }
        .navigationTitle("完整字幕")
        .navigationSubtitle("\(title) · \(lineCount) 句")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !text.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: fileURL) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("分享完整字幕")
                }
            }
        }
    }
}
