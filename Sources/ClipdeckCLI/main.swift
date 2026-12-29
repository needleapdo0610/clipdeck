import ClipdeckCore
import Foundation

func main() {
    let dbURL = ClipdeckPaths.databaseURL
    guard FileManager.default.fileExists(atPath: dbURL.path) else {
        fputs("Clipdeck database not found at \(dbURL.path). Launch Clipdeck first.\n", stderr)
        exit(1)
    }
    do {
        let settings = ClipdeckSettings.load()
        let store = try DatabaseStore(path: dbURL.path)
        let service = AutomationService(store: store, ignoredBundleIDs: Set(settings.ignoredBundleIDs))
        let args = Array(CommandLine.arguments.dropFirst())
        let out = try AutomationService.runCLI(arguments: args, service: service)
        print(out)
    } catch {
        fputs("clipdeck-cli error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

main()
