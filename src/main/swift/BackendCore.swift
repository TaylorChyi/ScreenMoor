import Foundation
import Darwin

#if !BACKEND_TEST
@main
#endif
enum BackendCore {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let arguments = CommandLine.arguments
        guard arguments.count == 2 else { exit(64) }
        let binary = URL(fileURLWithPath: arguments[0]).standardizedFileURL
        let mirror = binary.deletingLastPathComponent().deletingLastPathComponent()
        // ScreenMoor.app/Contents/Helpers/ScreenMoor Mirror.app/Contents/MacOS/ScreenMoorCore
        let app = (0..<4).reduce(mirror) { url, _ in url.deletingLastPathComponent() }
        let paths = BackendWorkspace.Paths(app: app)
        switch arguments[1] {
        case "--desktop", "--desktop-fallback":
            BackendWorkspace(paths: paths, nativeUSB: arguments[1] == "--desktop").run()
        case "--mcp":
            BackendMCP.serve(hdc: paths.hdc, app: app)
        default: exit(64)
        }
    }
}
