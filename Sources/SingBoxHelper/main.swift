import Darwin
import Foundation
import SingBoxCore

private struct CLIOptions {
    var coreDir: String = HelperConstants.defaultCoreDir
    var binaryPath: String?
    var configPath: String?
    var coreLogPath: String?
    var socketPath: String = HelperConstants.defaultSocketPath
    var allowedUID: uid_t = getuid()
    var healthGraceSeconds: TimeInterval = 2.0
    var showHelp: Bool = false
    var showVersion: Bool = false
}

private func parseArguments(_ args: [String]) throws -> CLIOptions {
    var opts = CLIOptions()
    var index = 1
    while index < args.count {
        let flag = args[index]
        func nextValue(_ name: String) throws -> String {
            index += 1
            guard index < args.count else {
                throw NSError(
                    domain: "SingBoxHelperCLI",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Missing value for argument: \(name)"]
                )
            }
            return args[index]
        }

        switch flag {
        case "--core-dir":
            opts.coreDir = try nextValue(flag)
        case "--binary-path":
            opts.binaryPath = try nextValue(flag)
        case "--config-path":
            opts.configPath = try nextValue(flag)
        case "--core-log-path":
            opts.coreLogPath = try nextValue(flag)
        case "--socket-path":
            opts.socketPath = try nextValue(flag)
        case "--allowed-uid":
            let raw = try nextValue(flag)
            guard let parsed = UInt32(raw) else {
                throw NSError(
                    domain: "SingBoxHelperCLI",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid --allowed-uid: \(raw)"]
                )
            }
            opts.allowedUID = uid_t(parsed)
        case "--health-grace-seconds":
            let raw = try nextValue(flag)
            guard let parsed = Double(raw), parsed > 0 else {
                throw NSError(
                    domain: "SingBoxHelperCLI",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid --health-grace-seconds: \(raw)"]
                )
            }
            opts.healthGraceSeconds = parsed
        case "--version", "-v":
            opts.showVersion = true
        case "--help", "-h":
            opts.showHelp = true
        default:
            throw NSError(
                domain: "SingBoxHelperCLI",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Unknown argument: \(flag)"]
            )
        }
        index += 1
    }
    return opts
}

private func printUsage() {
    let text = """
    SingBoxHelper v\(HelperConstants.helperVersion) — Privileged local LaunchDaemon wrapper for sing-box

    Usage:
      SingBoxHelper [options]

    Options:
      --core-dir <path>              Core WorkingDirectory (default: \(HelperConstants.defaultCoreDir))
      --binary-path <path>           Path to managed sing-box binary (default: <core-dir>/bin/sing-box)
      --config-path <path>           Path to config.json or config.d (default: <core-dir>/config.json)
      --core-log-path <path>         Path to managed sing-box stdout/stderr log file
      --socket-path <path>           Unix Domain Socket path (default: \(HelperConstants.defaultSocketPath))
      --allowed-uid <uid>            Authorized client macOS UID verified via LOCAL_PEERCRED
      --health-grace-seconds <sec>   Startup verification grace window (default: 2.0)
      --version                      Print helper version
      --help                         Show this help
    """
    print(text)
}

private func logInfo(_ message: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    fputs("[\(ts)] [SingBoxHelper] \(message)\n", stderr)
}

do {
    let options = try parseArguments(CommandLine.arguments)
    if options.showHelp {
        printUsage()
        exit(0)
    }
    if options.showVersion {
        print("SingBoxHelper \(HelperConstants.helperVersion)")
        exit(0)
    }

    let coreDirURL = URL(fileURLWithPath: options.coreDir, isDirectory: true)
    let config = HelperDaemonConfig(
        coreDir: coreDirURL,
        binaryPath: options.binaryPath.map { URL(fileURLWithPath: $0) },
        configPath: options.configPath.map { URL(fileURLWithPath: $0) },
        logFilePath: options.coreLogPath.map { URL(fileURLWithPath: $0) },
        socketPath: options.socketPath,
        allowedUID: options.allowedUID,
        healthGraceSeconds: options.healthGraceSeconds
    )

    let engine = HelperDaemonEngine(config: config)
    let server = HelperUnixSocketServer(engine: engine)

    try server.start()
    logInfo("Listening on \(config.socketPath) (allowedUID=\(config.allowedUID), coreDir=\(config.coreDir.path))")

    // Ignore default SIGINT/SIGTERM termination so we can shut down cleanly.
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)

    let shutdownHandler: @Sendable () -> Void = {
        logInfo("Shutdown signal received; stopping managed sing-box and removing socket.")
        server.stop()
        let sem = DispatchSemaphore(value: 0)
        Task {
            await engine.shutdown()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 8.0)
        exit(0)
    }

    let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    sigIntSource.setEventHandler(handler: shutdownHandler)
    sigIntSource.resume()

    let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
    sigTermSource.setEventHandler(handler: shutdownHandler)
    sigTermSource.resume()

    dispatchMain()
} catch {
    fputs("SingBoxHelper error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
