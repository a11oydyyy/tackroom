import SwiftUI
import AppKit
import TackroomKit

extension AppModel {
    // MARK: Pencil notes

    func note(of name: String) -> SkillNotes.Note? { notes.note(of: name) }

    /// Opens the note on the skill's receipt for writing, showing the skill as
    /// a plain click on its row would. A note being written on another skill
    /// is kept first.
    func writeNote(for name: String) {
        if let open = noteEditing, open != name { finishNote(for: open) }
        guard noteEditing != name else { return }
        withAnimation(Theme.spring) {
            selectedSkills = []
            selectedDoc = nil
            selectedSkill = name
            if welcomeShown { closeWelcome() }
        }
        // From the file, not this window's copy, so it starts from the latest note.
        notes = SkillNotes(url: notes.url)
        noteOriginal = notes.note(of: name)?.text
        noteDraft = noteOriginal ?? ""
        withAnimation(Theme.ease) { noteEditing = name }
    }

    /// Keeps what was written (empty text rubs the note out) and closes the
    /// editor. Only the skill being written closes it, once. If it can't be
    /// saved, the text goes to the clipboard and the error says so, so it is
    /// never stuck in an editor that may no longer be on screen.
    func finishNote(for name: String) {
        guard noteEditing == name else { return }
        var book = notes
        do {
            // Unchanged: nothing to write (and nothing to overwrite).
            let limit = SkillNotes.limit(for: noteOriginal)
            if SkillNotes.clean(noteDraft, limit: limit) != SkillNotes.clean(noteOriginal ?? "", limit: limit) {
                try book.set(noteDraft, for: name, expecting: .some(noteOriginal))
                progress.saved()
            }
        } catch {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setString(noteDraft, forType: .string) else {
                // Not even the clipboard: keep the editor and its text.
                errorMessage = L("備註沒有存好：\(error.localizedDescription)")
                return
            }
            errorMessage = L("備註沒有存好：\(error.localizedDescription) 你寫的內容已複製到剪貼簿。")
            cancelNote()
            return
        }
        withAnimation(Theme.ease) {
            notes = book
            noteEditing = nil
        }
        noteDraft = ""
        noteOriginal = nil
    }

    /// Esc: closes the editor and drops what was typed.
    func cancelNote() {
        withAnimation(Theme.ease) { noteEditing = nil }
        noteDraft = ""
        noteOriginal = nil
    }

    // MARK: Families

    /// The repository or plugin a skill came from (see `SkillFamily`), cached until the next scan.
    func family(of group: SkillGroup) -> String? {
        if let plugin = group.plugin { return plugin.id }
        // A global and a project skill may share a name but not a source, so
        // the cache tells them apart by where each came from.
        let entry = group.managementEntry
        let paths = group.placements.filter(\.isHarnessOwned).map(\.copy.entryPath)
        let id = [group.name, entry?.source ?? "", paths.first ?? "", group.hasProjectCopy ? "p" : ""].joined(separator: "\u{1F}")
        if let hit = familyKeys[id] { return hit }
        if skillsShLock == nil { skillsShLock = SkillsShLock.load(url: home.appendingPathComponent(".agents/.skill-lock.json")) }
        let key = SkillFamily.key(source: entry?.source,
                                  // skills.sh installs globally; a row with a project's own copy isn't it.
                                  installedBy: entry == nil && !group.hasProjectCopy
                                      ? skillsShLock?.source(for: group.name)?.source : nil,
                                  paths: paths)
        familyKeys[id] = .some(key)
        return key
    }
}
