import Foundation

struct GlowTurn: Codable, Identifiable {
    let id: String
    let time: Double
    var excerpt: String?
    enum CodingKeys: CodingKey { case id, time }
}

struct GlowInbox: Codable {
    private(set) var rows: [String: [GlowTurn]] = [:]
    private var recent: [String: [String]] = [:]

    init(legacy: [String: Double]) {
        for (key, time) in legacy {
            rows[key] = [GlowTurn(id: "legacy-\(time)", time: time)]
        }
    }

    static func restore(_ defaults: UserDefaults) -> Self {
        if let data = defaults.data(forKey: "glow.rounds"),
           let value = try? PropertyListDecoder().decode(Self.self, from: data) { return value }
        return Self(legacy: defaults.dictionary(forKey: "glow.pending") as? [String: Double] ?? [:])
    }

    static func excerpt(_ message: String?) -> String? {
        guard let message else { return nil }
        let text = message.prefix(256).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, !text.hasPrefix("```") else { return nil }
        return String(text.prefix(96))
    }

    func contains(_ key: String, id: String) -> Bool {
        recent[key]?.contains(id) == true || rows[key]?.contains(where: { $0.id == id }) == true
    }

    mutating func add(_ key: String, id: String, time: Double, message: String?) -> Bool {
        guard !contains(key, id: id) else {
            fill(key, id: id, message: message)
            return false
        }
        recent[key] = Array(((recent[key] ?? []) + [id]).suffix(16))
        rows[key, default: []].insert(GlowTurn(id: id, time: time, excerpt: Self.excerpt(message)), at: 0)
        return true
    }

    mutating func fill(_ key: String, id: String, message: String?) {
        guard let i = rows[key]?.firstIndex(where: { $0.id == id }),
              rows[key]?[i].excerpt == nil, let text = Self.excerpt(message) else { return }
        rows[key]?[i].excerpt = text
    }

    mutating func clear(_ key: String, ids: Set<String>) {
        rows[key]?.removeAll { ids.contains($0.id) }
        if rows[key]?.isEmpty == true { rows[key] = nil }
    }
}
