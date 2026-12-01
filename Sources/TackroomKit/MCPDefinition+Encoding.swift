import Foundation

extension MCPDefinition {
    var claudeJSON: [String: Any] {
        if let command {
            var object: [String: Any] = ["type": "stdio", "command": command, "args": args]
            if !env.isEmpty { object["env"] = env }
            return object
        }
        var object: [String: Any] = ["type": transport.rawValue, "url": url ?? ""]
        if !headers.isEmpty { object["headers"] = headers }
        return object
    }

    func codexTOML(name: String, masked: Bool = false) -> String {
        let quote = MiniTOML.quote
        func array(_ values: [String]) -> String { "[" + values.map(quote).joined(separator: ", ") + "]" }
        func table(_ values: [String: String]) -> String {
            "{ " + values.keys.sorted().map { quote($0) + " = " + quote(values[$0]!) }.joined(separator: ", ") + " }"
        }
        var lines = ["[mcp_servers." + name + "]"]
        if let command { lines.append("command = " + quote(masked && hasSecretArguments ? "•••" : command)) }
        if !args.isEmpty { lines.append("args = " + array(masked && hasSecretArguments ? args.map { _ in "•••" } : args)) }
        if !env.isEmpty { lines.append("env = " + table(masked ? env.mapValues { _ in "•••" } : env)) }
        if !envVars.isEmpty { lines.append("env_vars = " + array(envVars)) }
        if let url { lines.append("url = " + quote(masked ? Secrets.maskURL(url) : url)) }
        if !headers.isEmpty { lines.append("http_headers = " + table(masked ? headers.mapValues { _ in "•••" } : headers)) }
        if !headerEnv.isEmpty { lines.append("env_http_headers = " + table(headerEnv)) }
        if let bearerEnv { lines.append("bearer_token_env_var = " + quote(bearerEnv)) }
        return lines.joined(separator: "\n")
    }

    static func jsonData(_ json: [String: Any], pretty: Bool = false) throws -> Data {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        return try JSONSerialization.data(withJSONObject: json, options: options)
    }

    func maskedJSON(_ original: [String: Any], allValues: Bool) -> [String: Any] {
        var object = original
        for (key, value) in original {
            switch key {
            case "env", "headers":
                if let values = value as? [String: String] {
                    object[key] = Dictionary(uniqueKeysWithValues: values.map { name, value in
                        (name, allValues || Secrets.isSensitivePair(name, value) ? "•••" : value)
                    })
                } else { object[key] = "•••" }
            case "command": if hasSecretArguments { object[key] = "•••" }
            case "args": if hasSecretArguments { object[key] = args.map { _ in "•••" } }
            case "url", "serverUrl", "httpUrl":
                if let value = value as? String, allValues || hasSecretHTTP { object[key] = Secrets.maskURL(value) }
            case "type", "transport": break
            default: object[key] = "•••"
            }
        }
        return object
    }
}
