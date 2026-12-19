import SwiftUI
import TackroomKit

/// Only the presentation is paged. Selection, validation and confirmation
/// always use the complete collection, regardless of the page on screen.
struct ReviewWindow: Equatable {
    let range: Range<Int>
    let count: Int
    let page: Int
    let last: Int

    init(count: Int, page: Int, limit: Int) {
        let size = max(1, limit)
        self.count = count
        last = max(0, count - 1) / size
        self.page = min(max(0, page), last)
        let start = self.page * size
        range = start..<min(start + size, count)
    }
}

struct ReviewPages<Element, Content: View>: View {
    let items: [Element]
    var limit: Int = 8
    @ViewBuilder let content: (ArraySlice<Element>) -> Content
    @State private var page = 0

    var body: some View {
        let window = ReviewWindow(count: items.count, page: page, limit: limit)
        if window.last == 0 {
            content(items[...])
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ReviewPager(window: window, page: $page)
                content(items[window.range])
            }
            .whenChanged(of: items.count) { page = 0 }
        }
    }
}

struct ReviewPager: View {
    let window: ReviewWindow
    @Binding var page: Int

    var body: some View {
        HStack(spacing: 10) {
            Text("\(window.range.lowerBound + 1)–\(window.range.upperBound) / \(window.count)")
                .monospacedDigit().foregroundStyle(Theme.ink2)
            Spacer(minLength: 0)
            Button { page = window.page - 1 } label: {
                Label(L("上一頁"), systemImage: "chevron.left").labelStyle(.iconOnly).frame(width: 18)
            }
            .disabled(window.page == 0)
            .controlHint(L("上一頁"), wash: false)
            Button { page = window.page + 1 } label: {
                Label(L("下一頁"), systemImage: "chevron.right").labelStyle(.iconOnly).frame(width: 18)
            }
            .disabled(window.page == window.last)
            .controlHint(L("下一頁"), wash: false)
        }
        .font(.system(size: 12)).controlSize(.small)
    }
}

struct ReviewSearch: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink3)
            TextField(L("搜尋名稱或說明"), text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3)
                }.buttonStyle(.plain).accessibilityLabel(L("清除搜尋"))
            }
        }
        .padding(.horizontal, 9).frame(height: 28)
        .font(.system(size: 12))
        .background(Theme.soft, in: RoundedRectangle(cornerRadius: 8))
    }
}
