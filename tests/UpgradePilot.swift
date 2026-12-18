import AppKit
import CryptoKit

/// Launch and quit only the uniquely identified, disposable copy of the full app.
/// No Apple Events, Accessibility privileges or user signing identities are needed.
@main
struct UpgradePilot {
    enum Failure: Error { case arguments, unexpectedBundle, earlyExit, quitFailed, timeout }

    @MainActor static func main() async {
        do {
            try await run()
        } catch {
            fputs("Upgrade pilot failed: \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { throw Failure.arguments }
        let root = URL(fileURLWithPath: args[1], isDirectory: true).resolvingSymlinksInPath()
        guard root.lastPathComponent.hasPrefix("coset-upgrade-") else { throw Failure.arguments }
        if args[2] == "--key" {
            let key = Curve25519.Signing.PrivateKey()
            try key.rawRepresentation.base64EncodedData()
                .write(
                    to: root.appendingPathComponent("fixture-key"), options: .withoutOverwriting)
            print(key.publicKey.rawRepresentation.base64EncodedString())
            return
        }

        let id = args[2]
        let url = root.appendingPathComponent("Installed/Coset Update Test.app", isDirectory: true)
        guard id.hasPrefix("studio.coset.upgrade.x"), url.resolvingSymlinksInPath().path == url.path,
            let bundle = Bundle(url: url), bundle.bundleIdentifier == id,
            (bundle.infoDictionary?["SUFeedURL"] as? String)?.hasPrefix("http://127.0.0.1:") == true
        else { throw Failure.unexpectedBundle }

        let home = root.appendingPathComponent("Home").path
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false
        config.createsNewApplicationInstance = true
        config.promptsUserIfNeeded = false
        config.arguments = ["--example", "-ApplePersistenceIgnoreState", "YES"]
        config.environment = ["COSET_HOME": home + "/Support", "HOME": home, "CFFIXED_USER_HOME": home]
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        guard app.bundleIdentifier == id, app.bundleURL?.resolvingSymlinksInPath().path == url.path else {
            throw Failure.unexpectedBundle
        }

        let quit = root.appendingPathComponent("quit").path
        var quitting = false
        for _ in 0..<900 {
            if app.isTerminated {
                guard quitting else { throw Failure.earlyExit }
                return
            }
            if app.isFinishedLaunching && !quitting {
                if !app.isHidden { app.hide() }
                if FileManager.default.fileExists(atPath: quit) {
                    guard app.terminate() else { throw Failure.quitFailed }
                    quitting = true
                }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if !quitting { app.terminate() }
        throw Failure.timeout
    }
}
