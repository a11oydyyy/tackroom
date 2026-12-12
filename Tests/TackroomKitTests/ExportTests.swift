import Foundation
import Testing
@testable import TackroomKit

@Suite struct ExportTests {
    @Test func zipLeavesOutSecretsAndOutsideLinks() throws {
        let box = try Sandbox()
        let skill = try box.skill("dev", "tk-share")
        let fm = FileManager.default
        try "API_KEY=x".write(toFile: skill + "/.env", atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: skill + "/scripts", withIntermediateDirectories: true)
        try "print(1)".write(toFile: skill + "/scripts/run.py", atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: skill + "/outside", withDestinationPath: "/etc/hosts")
        try fm.createSymbolicLink(atPath: skill + "/inside.md", withDestinationPath: "SKILL.md")
        try "x".write(toFile: skill + "/notes.sqlite", atomically: true, encoding: .utf8)
        try "x".write(toFile: skill + "/notes.sqlite-wal", atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: skill + "/scripts/abs.md", withDestinationPath: skill + "/SKILL.md")
        let (zip, skipped) = try SkillExport.zip(skill, name: "tk-share", parent: box.root)
        #expect(skipped == [".env", "notes.sqlite", "notes.sqlite-wal", "outside"])
        let out = box.root.appendingPathComponent("unzipped")
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, out.path]
        try unzip.run(); unzip.waitUntilExit()
        let files = Set(try fm.subpathsOfDirectory(atPath: out.path))
        #expect(files.contains("tk-share/SKILL.md"))
        #expect(files.contains("tk-share/scripts/run.py"))
        #expect(files.contains("tk-share/inside.md"))
        #expect(!files.contains("tk-share/.env"))
        #expect(!files.contains("tk-share/outside"))
        // An absolute link inside the skill comes out relative.
        #expect(try fm.destinationOfSymbolicLink(atPath: out.path + "/tk-share/scripts/abs.md") == "../SKILL.md")
        // The result installs back like any skill.
        #expect(SkillFinder.find(in: out.path).map(\.name) == ["tk-share"])
    }

    @Test func aFolderWhoseOnlyFileLinksOutsideIsNotShared() throws {
        let box = try Sandbox()
        let fm = FileManager.default
        try fm.createDirectory(atPath: box.path("elsewhere"), withIntermediateDirectories: true)
        try "---\nname: tk-out\ndescription: x\n---\n".write(toFile: box.path("elsewhere/notes.md"), atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: box.path("wrap/tk-out"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: box.path("wrap/tk-out/SKILL.md"), withDestinationPath: box.path("elsewhere/notes.md"))
        // Only Tackroom's own single-file record is followed (decided by the app); here nothing is.
        #expect(throws: (any Error).self) { try SkillExport.zip(box.path("wrap/tk-out"), name: "tk-out") }
    }

    @Test func zipLeavesOutDirenvFilesAndLeftovers() throws {
        let box = try Sandbox()
        let skill = try box.skill("dev", "tk-env")
        let fm = FileManager.default
        try "export TOKEN=x".write(toFile: skill + "/.envrc", atomically: true, encoding: .utf8)
        try "x".write(toFile: skill + "/.SKILL.md.swp", atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: skill + "/.cache", withIntermediateDirectories: true)
        try "x".write(toFile: skill + "/.cache/blob", atomically: true, encoding: .utf8)
        let (zip, skipped) = try SkillExport.zip(skill, name: "tk-env", parent: box.root)
        #expect(skipped == [".envrc"])
        let out = box.root.appendingPathComponent("unzipped")
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, out.path]
        try unzip.run(); unzip.waitUntilExit()
        let files = Set(try fm.subpathsOfDirectory(atPath: out.path))
        #expect(files == ["tk-env", "tk-env/SKILL.md"])
    }

    @Test func aSingleFileSkillMustReallyBeAMarkdownFile() throws {
        let box = try Sandbox()
        let fm = FileManager.default
        try "TOKEN=x".write(toFile: box.path(".env"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: box.path("tk-flat.md"), withDestinationPath: box.path(".env"))
        #expect(throws: (any Error).self) { try SkillExport.zip(box.path("tk-flat.md"), name: "tk-flat") }
        try "---\nname: tk-ok\ndescription: x\n---\n".write(toFile: box.path("tk-ok.md"), atomically: true, encoding: .utf8)
        let (zip, _) = try SkillExport.zip(box.path("tk-ok.md"), name: "tk-ok")
        #expect(fm.fileExists(atPath: zip.path))
        try? fm.removeItem(at: zip.deletingLastPathComponent())
    }

    @Test func aFailedZipLeavesNothingBehind() throws {
        let box = try Sandbox()
        let skill = try box.skill("dev", "tk-locked")
        let fm = FileManager.default
        try "x".write(toFile: skill + "/locked.txt", atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: skill + "/locked.txt")
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: skill + "/locked.txt") }
        let tmp = box.root.appendingPathComponent("tmp")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try SkillExport.zip(skill, name: "tk-locked", parent: tmp) }
        #expect(try fm.contentsOfDirectory(atPath: tmp.path).isEmpty)
    }

    @Test func zipCarriesNoMetadataAndLinksIntoLeftoversAreDropped() throws {
        let box = try Sandbox()
        let skill = try box.skill("dev", "tk-meta")
        let fm = FileManager.default
        try "ref".write(toFile: skill + "/ref.md", atomically: true, encoding: .utf8)
        _ = "https://example.invalid".withCString { v in setxattr(skill + "/ref.md", "com.apple.metadata:kMDItemWhereFroms", v, strlen(v), 0, 0) }
        try fm.createDirectory(atPath: skill + "/.cache", withIntermediateDirectories: true)
        try "x".write(toFile: skill + "/.cache/r.md", atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: skill + "/cached.md", withDestinationPath: ".cache/r.md")
        let (zip, skipped) = try SkillExport.zip(skill, name: "tk-meta", parent: box.root)
        #expect(skipped == ["cached.md"])
        let list = Process()
        let pipe = Pipe()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        list.arguments = ["-Z1", zip.path]
        list.standardOutput = pipe
        try list.run(); list.waitUntilExit()
        let names = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(!names.contains("__MACOSX"))
        // It installs back through the normal way in.
        let out = try SkillArchive.extract(zip, into: box.root)
        #expect(SkillFinder.find(in: out.path).map(\.name) == ["tk-meta"])
    }

    @Test func aKeptSingleFileWithoutMdEndingCanBeShared() throws {
        let box = try Sandbox()
        try "---\nname: tk-kept\ndescription: x\n---\n".write(toFile: box.path("tk-kept"), atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try SkillExport.zip(box.path("tk-kept"), name: "tk-kept", parent: box.root) }
        let (zip, _) = try SkillExport.zip(box.path("tk-kept"), name: "tk-kept", recordedFile: true, parent: box.root)
        let out = try SkillArchive.extract(zip, into: box.root)
        #expect(SkillFinder.find(in: out.path).map(\.name) == ["tk-kept"])
    }

    @Test func aKeptFileThatIsReallyALinkIsNotShared() throws {
        let box = try Sandbox()
        try "secret".write(toFile: box.path("notes.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: box.path("tk-link"), withDestinationPath: box.path("notes.txt"))
        #expect(throws: (any Error).self) { try SkillExport.zip(box.path("tk-link"), name: "tk-link", recordedFile: true, parent: box.root) }
    }
}
