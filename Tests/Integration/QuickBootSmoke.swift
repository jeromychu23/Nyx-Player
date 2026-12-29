import Foundation

/// Run only against a fresh, process-owned temporary device. Compare guest boot IDs,
/// since requesting a snapshot load alone does not prove that Android resumed.
@main enum QuickBootSmoke {
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("nyx-quick-" + UUID().uuidString)
    static let files = PlayerFiles(root: root)
    static var runtime: Runtime!
    static var pass = 0
    static var start = 0.0
    static var previousBoot = ""
    static var coldSeconds = 0.0
    static var interrupted = false
    static var failure: String?

    static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        guard CommandLine.arguments.count == 2 else { throw PlayerError("Expected a packaged Nyx Player.app") }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        print("Temporary device", root.path)
        launch()
        RunLoop.main.run()
    }

    static func launch() {
        do {
            pass += 1
            var settings = PlayerSettings()
            settings.developer.preferADB5555 = false
            settings.performance.quickBoot = true
            if pass >= 3 {
                settings.performance.level = .custom
                settings.profile.cores = 2
            }
            let app = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Contents")
            runtime = try Runtime(files: files, plan: settings.runtimePlan,
                                  bridge: app.appendingPathComponent("MacOS/Nyx-Bridge"),
                                  launcher: app.appendingPathComponent("Resources/Nyx-Launcher.apk"),
                                  onEvent: handle, onRawFrame: { _,_,_,_,_ in })
            start = ProcessInfo.processInfo.systemUptime
            runtime.start(.home)
        } catch { fail(error.localizedDescription) }
    }

    static func handle(_ event: RuntimeEvent) {
        defer { fflush(stdout) }
        switch event {
        case .progress(let label, _), .notice(let label): print(pass, label)
        case .storage: break
        case .ready:
            do {
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let sdk = runtime.sdk, ports = runtime.ports
                let env = ports.environment(files: files, sdk: sdk)
                let boot = try Child.capture(sdk.adb, ports.adbTarget + ["shell", "cat /proc/sys/kernel/random/boot_id"], env: env)
                let resumed = boot == previousBoot
                print(String(format: "Pass %d, ready %.2f s, resumed %@", pass, elapsed, String(resumed)))
                guard UUID(uuidString: boot) != nil, resumed == (pass == 2) else {
                    throw PlayerError("Unexpected guest boot identity")
                }
                previousBoot = boot
                if pass == 1 { coldSeconds = elapsed }
                if pass == 2 && elapsed >= coldSeconds * 0.8 { throw PlayerError("Less than 20% faster") }
                if pass == 3 {
                    // Only signal the verified process belonging to this temporary AVD.
                    let entries = try FileManager.default.contentsOfDirectory(at: files.discovery, includingPropertiesForKeys: nil)
                    guard entries.count == 1, let record = entries.first,
                          let pid = Int32(record.deletingPathExtension().lastPathComponent.dropFirst(4)), pid > 1,
                          record.lastPathComponent == "pid_\(pid).ini",
                          Connection(discovery: try String(contentsOf: record, encoding: .utf8), files: files,
                                     consolePort: ports.console, grpcPort: ports.grpc) != nil,
                          kill(pid, SIGKILL) == 0 else { throw PlayerError("Could not identify owned test VM") }
                    interrupted = true
                    return
                }
            } catch { failure = error.localizedDescription }
            runtime.stop()
        case .ended(let message):
            if let failure { fail(failure) }
            if pass == 3 && interrupted {
                guard message != nil else { fail("Expected interruption was not reported") }
            } else if let message { fail(message) }
            runtime = nil
            if pass == 4 {
                // Damage only the autosave created by this fresh test VM.
                let metadata = files.avd.appendingPathComponent("snapshots/default_boot/snapshot.pb")
                guard FileManager.default.fileExists(atPath: metadata.path),
                      !FileManager.default.fileExists(atPath: files.avd.appendingPathComponent("hardware-qemu.ini.lock").path)
                else { fail("No offline snapshot to test") }
                do { try Data().write(to: metadata, options: .atomic) }
                catch { fail(error.localizedDescription) }
            }
            if pass < 5 { launch(); return }
            guard !FileManager.default.fileExists(atPath: files.avd.appendingPathComponent("hardware-qemu.ini.lock").path)
            else { fail("Emulator still owns the device") }
            do { try FileManager.default.removeItem(at: root) } catch { fail(error.localizedDescription) }
            print("QUICK_BOOT_SMOKE_OK")
            exit(0)
        }
    }

    static func fail(_ reason: String) -> Never {
        print("QUICK_BOOT_SMOKE_FAIL", reason, "Preserved", root.path)
        exit(1)
    }
}
