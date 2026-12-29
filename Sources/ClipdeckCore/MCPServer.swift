import Foundation

public final class MCPServer: @unchecked Sendable {
    private let store: DatabaseStore
    private let isoFormatter: ISO8601DateFormatter
    private let accessSettingsProvider: () -> MCPAccessSettings
    private let ignoredBundleIDsProvider: () -> Set<String>
    private let credentialStore: MCPCredentialStore
    private let clientToken: String?

    public init(
        store: DatabaseStore,
        clientToken: String? = nil,
        credentialStore: MCPCredentialStore = KeychainMCPCredentialStore(),
        accessSettingsProvider: @escaping () -> MCPAccessSettings = { MCPAccessSettings() },
        ignoredBundleIDsProvider: @escaping () -> Set<String> = { [] }
    ) {
        self.store = store
        self.clientToken = clientToken
        self.credentialStore = credentialStore
        self.accessSettingsProvider = accessSettingsProvider
        self.ignoredBundleIDsProvider = ignoredBundleIDsProvider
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

        let settings = accessSettingsProvider()

        switch method {
        case "initialize":
            let auth = MCPAccessManager.authorize(token: clientToken, requiresWrite: false, settings: settings, store: credentialStore)
            if case .denied(let reason) = auth {
                return encodeJSON(errorResponse(id: reqID, code: -32001, message: reason))
            }
            var serverInfo: [String: Any] = [
                "name": "clipdeck-mcp",
                "version": "1.1.0"
            ]
            if case .allowed(_, _, let legacyNotice) = auth, let notice = legacyNotice {
                serverInfo["migrationNotice"] = notice
            }
            let result: [String: Any] = [
                "protocolVersion": "2024-11-05",
                "capabilities": ["tools": [:]],
                "serverInfo": serverInfo
            ]
            return encodeJSON(["jsonrpc": "2.0", "id": reqID, "result": result])

        case "ping":
            let auth = MCPAccessManager.authorize(token: clientToken, requiresWrite: false, settings: settings, store: credentialStore)
            if case .denied(let reason) = auth {
                return encodeJSON(errorResponse(id: reqID, code: -32001, message: reason))
            }
            return encodeJSON(["jsonrpc": "2.0", "id": reqID, "result": [:]])

        case "tools/list":
            let auth = MCPAccessManager.authorize(token: clientToken, requiresWrite: false, settings: settings, store: credentialStore)
            switch auth {
            case .denied(let reason):
                return encodeJSON(errorResponse(id: reqID, code: -32001, message: reason))
            case .allowed(_, let allowWrite, _):
                let result: [String: Any] = ["tools": toolDefinitions(includeWriteTools: allowWrite)]
                return encodeJSON(["jsonrpc": "2.0", "id": reqID, "result": result])
            }

        case "tools/call":
            guard let name = params["name"] as? String else {
                return encodeJSON(errorResponse(id: reqID, code: -32602, message: "Missing tool name"))
            }
            let requiresWrite = (name == "create_pinboard" || name == "add_clip_to_pinboard")
            let auth = MCPAccessManager.authorize(token: clientToken, requiresWrite: requiresWrite, settings: settings, store: credentialStore)
            if case .denied(let reason) = auth {
                return encodeJSON(toolError(id: reqID, message: reason))
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            return encodeJSON(handleToolCall(id: reqID, name: name, arguments: args, settings: settings))

        default:
            return encodeJSON(errorResponse(id: reqID, code: -32601, message: "Method not found: \(method)"))
        }
    }

    private func toolDefinitions(includeWriteTools: Bool) -> [[String: Any]] {
        var defs: [[String: Any]] = [
            [
                "name": "search_clipboard",
                "description": "Full-text search across local Clipdeck clipboard history, including OCR text from screenshots and custom titles/keywords. Locked pinboard items are excluded.",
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
                "name": "get_clip_image",
                "description": "Return a stored image or thumbnail by clip ID as base64 image content. Rejects locked, excluded, or oversized images.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "clip_id": ["type": "string", "description": "Clip identifier"],
                        "variant": ["type": "string", "enum": ["thumbnail", "full"], "default": "thumbnail"],
                        "max_bytes": ["type": "integer", "description": "Optional byte size cap (clamped to server limit)"]
                    ],
                    "required": ["clip_id"]
                ]
            ],
            [
                "name": "list_pinboards",
                "description": "List unlocked Clipdeck pinboards.",
                "inputSchema": ["type": "object", "properties": [:]]
            ],
            [
                "name": "get_pinboard_items",
                "description": "Return clipboard items saved in a specific unlocked Clipdeck pinboard by name or ID.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "pinboard_id": ["type": "string"],
                        "pinboard_name": ["type": "string"],
                        "query": ["type": "string", "description": "Optional search keywords"],
                        "limit": ["type": "integer", "default": 20]
                    ]
                ]
            ]
        ]

        if includeWriteTools {
            defs.append([
                "name": "create_pinboard",
                "description": "Create a new Clipdeck pinboard (requires write permission).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "name": ["type": "string"],
                        "color_hex": ["type": "string", "default": "#0A84FF"]
                    ],
                    "required": ["name"]
                ]
            ])
            defs.append([
                "name": "add_clip_to_pinboard",
                "description": "Add an existing clip (by clip_id) or new text item (by text) to an unlocked pinboard (requires write permission).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "pinboard_id": ["type": "string"],
                        "pinboard_name": ["type": "string"],
                        "clip_id": ["type": "string"],
                        "text": ["type": "string"]
                    ]
                ]
            ])
        }
        return defs
    }

    private func handleToolCall(id: Any, name: String, arguments: [String: Any], settings: MCPAccessSettings) -> [String: Any] {
        do {
            let ignored = ignoredBundleIDsProvider()
            switch name {
            case "search_clipboard":
                let q = (arguments["query"] as? String) ?? ""
                let kind = (arguments["kind"] as? String).flatMap(ClipKind.init(rawValue:))
                let limit = min(max((arguments["limit"] as? Int) ?? 10, 1), 50)
                let items = try store.fetchClips(query: ClipQuery(searchText: q, kind: kind, limit: limit))
                    .filter { $0.sourceBundleID.map { !ignored.contains($0) } ?? true }
                return toolSuccess(id: id, payload: serializeClips(items))

            case "get_recent_clips":
                let limit = min(max((arguments["limit"] as? Int) ?? 10, 1), 50)
                let kind = (arguments["kind"] as? String).flatMap(ClipKind.init(rawValue:))
                let items = try store.fetchClips(query: ClipQuery(kind: kind, limit: limit))
                    .filter { $0.sourceBundleID.map { !ignored.contains($0) } ?? true }
                return toolSuccess(id: id, payload: serializeClips(items))

            case "get_clip_image":
                guard let clipID = arguments["clip_id"] as? String, !clipID.isEmpty else {
                    return toolError(id: id, message: "Missing clip_id")
                }
                guard let item = try store.getClip(id: clipID) else {
                    return toolError(id: id, message: "Clip not found or locked")
                }
                if (try? store.isClipInLockedPinboard(id: clipID)) == true {
                    return toolError(id: id, message: "Clip not found or locked")
                }
                if let bid = item.sourceBundleID, ignored.contains(bid) {
                    return toolError(id: id, message: "Clip belongs to an excluded application")
                }
                guard item.kind == .image else {
                    return toolError(id: id, message: "Clip is not an image")
                }
                let variant = (arguments["variant"] as? String) ?? "thumbnail"
                let requestedCap = (arguments["max_bytes"] as? Int) ?? settings.maxImageBytes
                let limit = min(max(requestedCap, 1024), max(1024, settings.maxImageBytes))

                let relPath = (variant == "full") ? (item.imagePath ?? item.thumbnailPath) : (item.thumbnailPath ?? item.imagePath)
                guard let pathStr = relPath, !pathStr.isEmpty else {
                    return toolError(id: id, message: "Image file not available for this clip")
                }
                let url = pathStr.hasPrefix("/") ? URL(fileURLWithPath: pathStr) : ClipdeckPaths.mediaDirectory.appendingPathComponent(pathStr)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    return toolError(id: id, message: "Image file is missing on disk")
                }
                let data = try Data(contentsOf: url)
                guard data.count <= limit else {
                    return toolError(id: id, message: "Image exceeds size limit (\(data.count) > \(limit) bytes). Try variant='thumbnail'.")
                }
                let ext = url.pathExtension.lowercased()
                let mimeType = (ext == "jpg" || ext == "jpeg") ? "image/jpeg" : (ext == "webp" ? "image/webp" : "image/png")
                return [
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "content": [
                            [
                                "type": "image",
                                "data": data.base64EncodedString(),
                                "mimeType": mimeType
                            ]
                        ]
                    ]
                ]

            case "list_pinboards":
                let boards = try store.listPinboards().filter { !$0.isLocked }
                let mapped = boards.map { ["id": $0.id, "name": $0.name, "color_hex": $0.colorHex] }
                return toolSuccess(id: id, payload: mapped)

            case "get_pinboard_items":
                let limit = min(max((arguments["limit"] as? Int) ?? 20, 1), 50)
                let boards = try store.listPinboards()
                var targetBoard: Pinboard?
                if let bid = arguments["pinboard_id"] as? String {
                    targetBoard = boards.first(where: { $0.id == bid })
                } else if let boardName = arguments["pinboard_name"] as? String {
                    targetBoard = boards.first(where: { $0.name.caseInsensitiveCompare(boardName) == .orderedSame })
                }
                guard let resolved = targetBoard else {
                    return toolError(id: id, message: "Pinboard not found")
                }
                guard !resolved.isLocked else {
                    return toolError(id: id, message: "Pinboard is locked")
                }
                let search = (arguments["query"] as? String) ?? ""
                let items = try store.fetchClips(query: ClipQuery(searchText: search, pinboardID: resolved.id, limit: limit))
                    .filter { $0.sourceBundleID.map { !ignored.contains($0) } ?? true }
                return toolSuccess(id: id, payload: serializeClips(items))

            case "create_pinboard":
                guard let boardName = (arguments["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !boardName.isEmpty else {
                    return toolError(id: id, message: "Pinboard name is required")
                }
                let color = (arguments["color_hex"] as? String) ?? "#0A84FF"
                let created = try store.createPinboard(name: boardName, colorHex: color)
                return toolSuccess(id: id, payload: ["id": created.id, "name": created.name, "color_hex": created.colorHex])

            case "add_clip_to_pinboard":
                let boards = try store.listPinboards()
                var targetBoard: Pinboard?
                if let bid = arguments["pinboard_id"] as? String {
                    targetBoard = boards.first(where: { $0.id == bid })
                } else if let boardName = arguments["pinboard_name"] as? String {
                    targetBoard = boards.first(where: { $0.name.caseInsensitiveCompare(boardName) == .orderedSame })
                }
                guard let board = targetBoard else {
                    return toolError(id: id, message: "Pinboard not found")
                }
                guard !board.isLocked else {
                    return toolError(id: id, message: "Cannot add items to a locked pinboard via MCP")
                }
                let resolvedClipID: String
                if let cid = arguments["clip_id"] as? String, !cid.isEmpty {
                    guard (try store.getClip(id: cid)) != nil else {
                        return toolError(id: id, message: "Clip not found or locked")
                    }
                    resolvedClipID = cid
                } else if let text = arguments["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let kind = ContentClassifier.classify(text: text).kind
                    let clip = ClipItem(kind: kind, contentHash: UUID().uuidString, textContent: text, title: String(text.prefix(80)))
                    let saved = try store.insertOrBump(clip)
                    resolvedClipID = saved.id
                } else {
                    return toolError(id: id, message: "Provide either clip_id or text")
                }
                try store.assign(clipID: resolvedClipID, toPinboard: board.id)
                return toolSuccess(id: id, payload: ["clip_id": resolvedClipID, "pinboard_id": board.id, "pinboard_name": board.name])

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
            "result": ["content": [["type": "text", "text": jsonText]]]
        ]
    }

    private func toolError(id: Any, message: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "result": ["isError": true, "content": [["type": "text", "text": message]]]
        ]
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func encodeJSON(_ obj: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }
}
