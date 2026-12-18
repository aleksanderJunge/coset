import AppKit
import CryptoKit

/// Disposable signed application that uses the production updater controller.
/// Both the application ID and Ed25519 key are unique to each test run.
@main
final class UpdateHarness:NSObject,NSApplicationDelegate{
    static func main()throws{
        if CommandLine.arguments.count==3,CommandLine.arguments[1]=="--create-fixture"{
            let key=Curve25519.Signing.PrivateKey()
            let file=URL(fileURLWithPath:CommandLine.arguments[2])
            try key.rawRepresentation.base64EncodedData().write(to:file,options:.withoutOverwriting)
            print(key.publicKey.rawRepresentation.base64EncodedString())
            return
        }
        let app=NSApplication.shared
        let owner=UpdateHarness()
        app.setActivationPolicy(.accessory)
        app.delegate=owner
        withExtendedLifetime(owner){app.run()}
    }
    var ticks=0,announced=false
    func applicationDidFinishLaunching(_ notification:Notification){
        setbuf(stdout,nil)
        let updater=Updates.shared
        updater.start()
        print("Started",updater.automaticChecks,updater.automaticInstall)
        Timer.scheduledTimer(withTimeInterval:0.1,repeats:true){timer in
            self.ticks+=1
            if !updater.problem.isEmpty {
                print("Update failed",updater.problem)
                timer.invalidate()
                // Let Sparkle tear down its installer before the next launch.
                DispatchQueue.main.asyncAfter(deadline:.now()+1) { exit(2) }
                return
            }
            if updater.visible && !self.announced {
                print("Announced",updater.version)
                self.announced=true
            }
            if updater.ready{
                print("Staged",updater.version)
                timer.invalidate()
                NSApp.terminate(nil)
            }
            if self.ticks>=220 {print("Updater timed out");exit(3)}
        }
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply{
        DispatchQueue.main.asyncAfter(deadline:.now()+0.1){
            print("Closing after simulated editor flush")
            sender.reply(toApplicationShouldTerminate:true)
        }
        return .terminateLater
    }
}
