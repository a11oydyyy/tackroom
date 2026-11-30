import Foundation
import TackroomKit

struct ExplanationReceipt: Encodable {
    let id: String
    let status: ExplainRequest.Status

    init(_ answer: ExplainRequest) {
        id = answer.id
        status = answer.status
    }
}

func explainJSON(_ value: some Encodable) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(value)
}

func runExplain(_ args: [String], text: String?, agent: String, json: Bool) throws {
    let service = ExplainService()
    func emit(_ value: some Encodable) throws {
        print(String(decoding: try explainJSON(value), as: UTF8.self))
    }

    switch args.first {
    case "list" where args.count == 1:
        let pending = try service.list()
        if json {
            try emit(pending)
        } else {
            if pending.isEmpty { print(L("沒有等待回答的解釋請求。")) }
            for row in pending {
                let kind = row.kind == .skill ? L("Skill") : L("更新")
                let version = row.to.map { "  \(row.from ?? "?") → \($0)" } ?? ""
                print("\(row.id)  [\(kind)]  \(row.name)\(version)")
            }
        }
    case "show" where args.count == 2:
        let material = try service.material(args[1])
        if json {
            try emit(material)
        } else {
            switch material {
            case .skill(let contents):
                for file in contents.files {
                    print(file.path + (file.withheld == true ? "  " + L("已隱藏") : ""))
                }
                print("\n" + contents.text)
                if let note = contents.note { print(note) }
            case .update(let update):
                print("\(update.name)  \(update.from ?? "?") → \(update.to)")
                for file in update.files {
                    let kind = switch file.kind {
                    case .added: L("新增")
                    case .removed: L("已移除")
                    case .modified: L("修改")
                    }
                    print("  \(kind)  \(file.path)" + (file.withheld ? "  " + L("已隱藏") : ""))
                }
                for risk in update.risks {
                    let level = risk.severity == "high" ? L("高風險") : risk.severity == "medium" ? L("需留意") : L("提醒")
                    print("  [\(level)]  \(risk.text)")
                }
                if !update.diff.isEmpty { print(update.diff) }
                if let note = update.note { print(note) }
            }
        }
    case "answer" where args.count == 2:
        let input: String
        if let text {
            input = text
        } else {
            var data = Data()
            while let chunk = try FileHandle.standardInput.read(upToCount: ExplainRequest.answerByteLimit + 1 - data.count),
                  !chunk.isEmpty {
                data.append(chunk)
                try ExplainRequest.validateAnswerSize(data.count)
            }
            guard let decoded = String(data: data, encoding: .utf8) else {
                throw TackroomError.invalid(L("請提供 UTF-8 文字。"))
            }
            input = decoded
        }
        let answer = try service.answer(args[1], text: input, agent: agent)
        if json { try emit(ExplanationReceipt(answer)) }
        else { print(L("已回答解釋請求 \(answer.id)。")) }
    default: usage()
    }
}
