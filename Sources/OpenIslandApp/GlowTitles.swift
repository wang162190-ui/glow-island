import Foundation
import SQLite3

enum GlowTitles {
    static func title(for id: String) -> String? {
        guard id.hasPrefix("antigravity:"),
              let uuid = UUID(uuidString: String(id.dropFirst("antigravity:".count))) else { return nil }
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db").path
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT substr(title,1,160) FROM conversation_summaries WHERE conversation_id=? AND nesting_depth=0"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        return uuid.uuidString.lowercased().withCString { key in
            guard sqlite3_bind_text(stmt, 1, key, -1, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_text(stmt, 0) else { return nil }
            let title = String(cString: bytes).trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? nil : title
        }
    }
}
