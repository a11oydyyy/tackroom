import SwiftUI
import TackroomKit

/// 「來自 mattpocock/skills」 on the line of particulars: where an unmanaged
/// skill came from, with how that was worked out in the hint. Where no tool
/// left a record, the user can write it down themselves.
struct ProvenanceTag: View {
    @EnvironmentObject private var model: AppModel
    let name: String
    let origin: SkillProvenance
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        let words = model.provenanceWords(origin)
        // A new mark swaps in place: that is the confirmation, nothing at the bottom.
        Swaps(on: words.text) { tag(words) }
            .fixedSize()
            .popover(isPresented: $editing, arrowEdge: .bottom) { editor }
    }

    @ViewBuilder
    private func tag(_ words: (text: String, hint: String)) -> some View {
        HStack(spacing: 10) {
            if origin.canMark, case .unknown = origin {
                // The way to write it down, as quiet as 「寫備註」.
                Button(action: open) {
                    HStack(spacing: 4) {
                        Image(systemName: "mappin.and.ellipse").font(.system(size: 10))
                        Text(L("標記來源")).font(.system(size: 11.5))
                    }
                    .padding(.horizontal, 6).frame(height: 22)
                }
                .buttonStyle(HoverTint(radius: 8))
                .padding(.trailing, -6)
                .hint(L("寫下這個 skill 從哪來，例如網址或一句話。只存在 Tackroom 裡，不會改動 skill。"), wash: false)
            } else if origin.canMark {
                Button(action: open) {
                    Text(words.text).padding(.horizontal, 4).frame(height: 22)
                }
                .buttonStyle(HoverTint(radius: 8))
                .padding(.horizontal, -4)
                .hint(words.hint + (isMarked ? "" : "\n" + L("點一下可以自己標記來源")), wash: false)
            } else {
                Text(words.text).hint(words.hint, wash: false)
            }
        }
    }

    private var isMarked: Bool {
        if case .marked = origin { true } else { false }
    }

    private func open() {
        draft = model.originMarks.note(of: name)?.text ?? ""
        editing = true
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("這個 skill 從哪來？")).font(Typeface.heading)
            TextField(L("貼上網址，或寫一句話"), text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Text(L("只存在 Tackroom 裡，不會改動 skill 的檔案。"))
                .font(Typeface.aux).foregroundStyle(Theme.ink3)
            HStack {
                if isMarked {
                    Button(L("清除")) { model.markOrigin("", for: name); editing = false }
                }
                Spacer()
                Button(L("取消")) { editing = false }.keyboardShortcut(.cancelAction)
                Button(L("儲存"), action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func save() {
        model.markOrigin(String(draft.prefix(SkillNotes.maxLength)), for: name)
        editing = false
    }
}
