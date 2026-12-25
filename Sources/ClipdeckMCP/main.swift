import ClipdeckCore
import Foundation

func run() {
    let dbURL = ClipdeckPaths.databaseURL
    guard FileManager.default.fileExists(atPath: dbURL.path) else {
        fputs("Clipdeck database not found at \(dbURL.path). Launch Clipdeck first.\n", stderr)
        exit(1)
    }

    do {
        let store = try DatabaseStore(path: dbURL.path, readOnly: true)
        let server = MCPServer(store: store)

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
            if let response = server.handleMessage(data),
               let out = String(data: response, encoding: .utf8) {
                print(out)
                fflush(stdout)
            }
        }
    } catch {
        fputs("clipdeck-mcp error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

run()
