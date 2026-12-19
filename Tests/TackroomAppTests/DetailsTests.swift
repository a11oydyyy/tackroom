import Foundation
import Testing
@testable import TackroomApp

@MainActor
struct RowAgentStackTests {
    @Test func reservesSpaceForOverflowOnlyWhenNeeded() {
        for count in 0...20 {
            let narrow = RowAgentStack.visibleCount(count, compact: true)
            let normal = RowAgentStack.visibleCount(count, compact: false)
            #expect(narrow == (count <= 3 ? count : 2))
            #expect(normal == (count <= 4 ? count : 3))
        }
    }
}

struct ReceiptAgeTests {
    @Test func newForAWeekWornAtAYear() {
        #expect(ReceiptAge.wear(days: 0) == 0)
        #expect(ReceiptAge.wear(days: 7) == 0)
        #expect(ReceiptAge.wear(days: 365) == 1)
        #expect(ReceiptAge.wear(days: 3000) == 1)
        #expect(ReceiptAge.wear(days: -5) == 0)
        #expect(ReceiptAge.wear(days: 90) < ReceiptAge.wear(days: 200))
    }

    /// No fold in the first month, one after it, a second after about half a year.
    @Test func foldsComeWithTheMonths() {
        #expect(ReceiptAge.folds(ReceiptAge.wear(days: 20)) == 0)
        #expect(ReceiptAge.folds(ReceiptAge.wear(days: 40)) == 1)
        #expect(ReceiptAge.folds(ReceiptAge.wear(days: 150)) == 1)
        #expect(ReceiptAge.folds(ReceiptAge.wear(days: 200)) == 2)
    }

    /// Values fade at most about a quarter, so the particulars stay readable.
    @Test func printFadesALittle() {
        #expect(ReceiptAge.fade(0) == 0)
        #expect(ReceiptAge.fade(1) <= 0.26)
        // Each line fades by its own share, never more than the whole.
        let lines = ["來源", "版本", "納入", "修改"].map { ReceiptAge.fade(0.26, line: $0) }
        #expect(lines.allSatisfy { (0.26 * 0.45 ... 0.26).contains($0) })
        #expect(Set(lines).count > 1)
    }
}

struct PostmarkTests {
    @Test func siteFromTheSource() {
        #expect(Postmark.site(of: "github:anthropics/skills") == "github.com")
        #expect(Postmark.site(of: "git:https://www.gitlab.com/a/b.git") == "gitlab.com")
        #expect(Postmark.site(of: "git:git@codeberg.org:a/b.git") == "codeberg.org")
        #expect(Postmark.site(of: "git:file:///tmp/upstream-repo") == nil)
        #expect(Postmark.site(of: "local:/Users/x/a") == nil)
        #expect(Postmark.site(of: "adopted") == nil)
    }

    @Test func sameSkillSameTilt() {
        #expect(Postmark.tilt("pdf") == Postmark.tilt("pdf"))
        #expect((-24.0 ... 24.0).contains(Postmark.tilt("pdf")))
        let rim = Postmark.rim(site: "github.com", date: Date(timeIntervalSince1970: 0))
        #expect(String(rim.site) == "github.com" && String(rim.rest).hasPrefix(" · "))
        #expect((0 ... 1).contains(Postmark.unit("pdf", 7)))
    }

    /// Blind, bronze and graphite all turn up, and a skill keeps its own.
    @Test func finishByLot() {
        let names = (0..<60).map { "skill-\($0)" }
        let finishes = Set(names.map { Postmark.finish(for: $0) })
        #expect(finishes == [.blind, .bronze, .graphite])
        #expect(Postmark.finish(for: "pdf") == Postmark.finish(for: "pdf"))
    }

    @Test func dayInDigits() {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour) = (2026, 3, 9, 12)
        #expect(Postmark.day(Calendar.current.date(from: parts)!) == "2026-03-09")
    }
}

struct SealRimTests {
    /// A letter as wide as a mono glyph, or twice that for a Chinese one.
    struct Glyph: Measured {
        let ch: Character
        let size: CGFloat
        var width: CGFloat { size * (ch.isASCII ? 0.6 : 1.2) }
    }

    @Test func asciiRimFitsAtFullSize() {
        let rim = Postmark.rim(site: "github.com", date: Date(timeIntervalSince1970: 0))
        let (letters, angles) = Postmark.lay(rim, around: 160) { Glyph(ch: $0, size: $1) }
        #expect(letters.allSatisfy { $0.size == 6.5 })
        #expect(angles.count == rim.site.count + rim.rest.count)
        #expect(zip(angles, angles.dropFirst()).allSatisfy { $0 < $1 } && angles.last! < 360)
    }

    /// A long Chinese domain shrinks, then gives up the end of the site, and never overlaps.
    @Test func longWideRimShrinksThenShortens() {
        let site = String(repeating: "網", count: 20) + ".cn"
        let rim = Postmark.rim(site: site, date: Date(timeIntervalSince1970: 0))
        let (letters, _) = Postmark.lay(rim, around: 160) { Glyph(ch: $0, size: $1) }
        #expect(letters.first!.size == 5)
        #expect(letters.contains { $0.ch == "…" })
        #expect(letters.reduce(0) { $0 + $1.width + 1.2 } <= 160)
        #expect(String(letters.map(\.ch)).contains("1970") || String(letters.map(\.ch)).contains("1969"))
    }

    /// A middle dot inside the domain doesn't stop the site from shortening, and the day stays whole.
    @Test func dotInsideTheDomain() {
        let site = "l·l" + String(repeating: "網", count: 24) + ".cn"
        let date = Date(timeIntervalSince1970: 86_400 * 200)
        let rim = Postmark.rim(site: site, date: date)
        let (letters, _) = Postmark.lay(rim, around: 160) { Glyph(ch: $0, size: $1) }
        let text = String(letters.map(\.ch))
        #expect(text.hasSuffix(String(rim.rest)))
        #expect(text.contains("…"))
        #expect(letters.reduce(0) { $0 + $1.width + 1.2 } <= 160)
    }
}
