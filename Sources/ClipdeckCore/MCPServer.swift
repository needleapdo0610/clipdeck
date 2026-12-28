import Foundation

public final class MCPServer: @unchecked Sendable {
    private let store: DatabaseStore
    private let isoFormatter: ISO8601DateFormatter

    public init(store: DatabaseStore) {
        self.store = store
        self.isoFormatter = ISO8601DateFormatter()
        self.isoFormatter.formatOptions = [.withInternetDateTime]
    }

    public func handleMessage(_ lineData: Data) -> Data? {
        guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
            return encodeJSON(errorResponse(id: NSNull(), code: -32700, message: "Parse error"))
        }

        let method = obj["method"] as? String ?? ""
        let id = obj["id"]
        let params = obj["params"] as? [String: Any] ?? [:]

        if id == nil {
            return nil
        }
        let reqID = id!

        switch method {
        case "initialize":
            let result: [String: Any] = [
                "protocolVersion": "2024-11-05",
                "capabilities": [
                    "tools": [:]
                ],
                "serverInfo": [
                    "name": "clipdeck-mcp",
                    "version": "1.0.0"
                ]
            ]
            return encodeJSON(["jsonrpc": "2.0", "id": reqID, "result": result])

        case "ping":
            return encodeJSON(["jsonrpc": "2.0", "id": reqID, "result": [:]])

        case "tools/list":
            let result: [String: Any] = ["tools": toolDefinitions()]
            return encodeJSON(["jsonrpc": "2.0", "id": reqID, "result": result])

        case "tools/call":
            guard let name = params["name"] as? String else {
                return encodeJSON(errorResponse(id: reqID, code: -32602, message: "Missing tool name"))
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            return encodeJSON(handleToolCall(id: reqID, name: name, arguments: args))

        default:
            return encodeJSON(errorResponse(id: reqID, code: -32601, message: "Method not found: \(method)"))
        }
    }

    private func toolDefinitions() -> [[String: Any]] {
        [
            [
                "name": "search_clipboard",
                "description": "Full-text search across local Clipdeck clipboard history, including OCR text from screenshots and the custom titles and keywords users give clips. Title and keyword matches are listed first.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Search keywords"],
                        "kind": ["type": "string", "enum": ["text", "code", "link", "color", "image", "file"]],
                        "limit": ["type": "integer", "default": 10]
                    ],
                    "required": ["query"]
                ]
            ],
            [
                "name": "get_recent_clips",
                "description": "Return the most recent local clipboard items from Clipdeck.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "limit": ["type": "integer", "default": 10],
                        "kind": ["type": "string", "enum": ["text", "code", "link", "color", "image", "file"]]
                    ]
                ]
            ],
            [
                "name": "list_pinboards",
                "description": "List all Clipdeck pinboards.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "get_pinboard_items",
                "description": "Return clipboard items saved in a specific Clipdeck pinboard by name or ID, optionally filtered by a search query.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "pinboard_id": ["type": "string"],
                        "pinboard_name": ["type": "string"],
                        "query": ["type": "string", "description": "Optional search keywords; matches content, custom titles, and keywords"],
                        "limit": ["type": "integer", "default": 20]
                    ]
                ]
            ]
        ]
    }

    private func handleToolCall(id: Any, name: String, arguments: [String: Any]) -> [String: Any] {
        do {
            switch name {
            case "search_clipboard":
                let q = (arguments["query"] as? String) ?? ""
                let kind = (arguments["kind"] as? String).flatMap(ClipKind.init(rawValue:))
                let limit = min(max((arguments["limit"] as? Int) ?? 10, 1), 50)
                let items = try store.fetchClips(query: ClipQuery(searchText: q, kind: kind, limit: limit))
                return toolSuccess(id: id, payload: serializeClips(items))

            case "get_recent_clips":
                let limit = min(max((arguments["limit"] as? Int) ?? 10, 1), 50)
                let kind = (arguments["kind"] as? String).flatMap(ClipKind.init(rawValue:))
                let items = try store.fetchClips(query: ClipQuery(kind: kind, limit: limit))
                return toolSuccess(id: id, payload: serializeClips(items))

            case "list_pinboards":
                let boards = try store.listPinboards()
                let mapped = boards.map { board -> [String: Any] in
                    [
                        "id": board.id,
                        "name": board.name,
                        "color_hex": board.colorHex
                    ]
                }
                return toolSuccess(id: id, payload: mapped)

            case "get_pinboard_items":
                let limit = min(max((arguments["limit"] as? Int) ?? 20, 1), 50)
                var targetID = arguments["pinboard_id"] as? String
                if targetID == nil, let boardName = arguments["pinboard_name"] as? String {
                    let boards = try store.listPinboards()
                    targetID = boards.first(where: { $0.name.caseInsensitiveCompare(boardName) == .orderedSame })?.id
                }
                guard let resolvedID = targetID else {
                    return toolError(id: id, message: "Pinboard not found")
                }
                let search = (arguments["query"] as? String) ?? ""
                let items = try store.fetchClips(query: ClipQuery(searchText: search, pinboardID: resolvedID, limit: limit))
                return toolSuccess(id: id, payload: serializeClips(items))

            default:
                return errorResponse(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
        } catch {
            return toolError(id: id, message: error.localizedDescription)
        }
    }

    private func serializeClips(_ items: [ClipItem]) -> [[String: Any]] {
        items.map { item in
            var dict: [String: Any] = [
                "id": item.id,
                "kind": item.kind.rawValue,
                "title": item.title,
                "content": item.textContent,
                "updated_at": isoFormatter.string(from: item.updatedAt),
                "use_count": item.useCount
            ]
            if let lang = item.codeLanguage { dict["code_language"] = lang }
            if let host = item.urlHost { dict["url_host"] = host }
            if let hex = item.colorHex { dict["color_hex"] = hex }
            if let ocr = item.ocrText, !ocr.isEmpty { dict["ocr_text"] = ocr }
            if let app = item.sourceAppName { dict["source_app"] = app }
            if !item.filePaths.isEmpty { dict["file_paths"] = item.filePaths }
            if let customTitle = item.displayCustomTitle { dict["custom_title"] = customTitle }
            if !item.keywords.isEmpty { dict["keywords"] = item.keywords }
            return dict
        }
    }

    private func toolSuccess(id: Any, payload: Any) -> [String: Any] {
        let jsonText: String
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            jsonText = str
        } else {
            jsonText = "[]"
        }
        return [
            "jsonrpc": "2.0",
            "id": id,
            "result": [
                "content": [
                    ["type": "text", "text": jsonText]
                ]
            ]
        ]
    }

    private func toolError(id: Any, message: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "result": [
                "isError": true,
                "content": [
                    ["type": "text", "text": message]
                ]
            ]
        ]
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message
            ]
        ]
    }

    private func encodeJSON(_ obj: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }
}
