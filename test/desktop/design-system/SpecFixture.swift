import Foundation

/// Locates and reads the exported Pencil visual specs without depending on the
/// test runner's current working directory.
enum SpecFixture {
    static let repositoryRoot: URL = {
        var candidate = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let marker = "test/desktop/visual/specs/icon-paths.json"
        for _ in 0..<12 {
            if FileManager.default.fileExists(
                atPath: candidate.appendingPathComponent(marker).path
            ) {
                return candidate
            }
            candidate.deleteLastPathComponent()
        }
        fatalError("Unable to locate repository root from \(#filePath)")
    }()

    static let specsDirectory = repositoryRoot
        .appendingPathComponent("test/desktop/visual/specs")

    static func loadSpec(_ filename: String) throws -> [[String: Any]] {
        let url = specsDirectory.appendingPathComponent(filename)
        let data = try Data(contentsOf: url)
        guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw SpecFixtureError.unexpectedShape(filename)
        }
        return array
    }

    static func loadIconPaths() throws -> [String: Any] {
        let url = specsDirectory.appendingPathComponent("icon-paths.json")
        let data = try Data(contentsOf: url)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpecFixtureError.unexpectedShape("icon-paths.json")
        }
        return object
    }

    static func entry(
        named name: String,
        type: String? = nil,
        in spec: [[String: Any]]
    ) -> [String: Any]? {
        spec.first { entry in
            guard (entry["name"] as? String) == name else { return false }
            if let type {
                return (entry["type"] as? String) == type
            }
            return true
        }
    }

    static func bounds(of entry: [String: Any]) -> CGRect? {
        guard let bounds = entry["bounds"] as? [String: Any] else { return nil }
        let x = number(bounds["x"])
        let y = number(bounds["y"])
        let width = number(bounds["width"])
        let height = number(bounds["height"])
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func number(_ value: Any?) -> Double {
        (value as? NSNumber)?.doubleValue ?? 0
    }

    static func string(_ value: Any?) -> String? {
        value as? String
    }

    /// Collects every literal `#RRGGBB` / `#RRGGBBAA` color referenced by a
    /// spec, including gradient stops, normalized to uppercase.
    static func colors(in spec: [[String: Any]]) -> Set<String> {
        var result: Set<String> = []
        func add(_ value: Any?) {
            if let hex = value as? String, isHex(hex) {
                result.insert(hex.uppercased())
            } else if let dict = value as? [String: Any] {
                for key in ["color", "fill", "stroke"] {
                    if let nested = dict[key] {
                        add(nested)
                    }
                }
                if let stops = dict["colors"] as? [[String: Any]] {
                    for stop in stops {
                        add(stop["color"])
                    }
                }
            }
        }
        for entry in spec {
            add(entry["fill"])
            add(entry["stroke"])
        }
        return result
    }

    static func isHex(_ value: String) -> Bool {
        guard value.hasPrefix("#") else { return false }
        let digits = value.dropFirst()
        guard digits.count == 6 || digits.count == 8 else { return false }
        return digits.allSatisfy { $0.isHexDigit }
    }

    static func colors(inSpecsNamed filenames: [String]) throws -> Set<String> {
        var result: Set<String> = []
        for filename in filenames {
            result.formUnion(colors(in: try loadSpec(filename)))
        }
        return result
    }
}

enum SpecFixtureError: Error {
    case unexpectedShape(String)
}
