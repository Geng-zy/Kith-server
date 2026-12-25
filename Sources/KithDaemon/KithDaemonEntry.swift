// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Darwin
import Dispatch
import Foundation
import KithAI
import KithChannels
import KithCore
import KithMemory

/// Headless local-UDS daemon executable entry point.
@main
public enum KithDaemonEntry {
    public static let readinessMarker = "KITH_DAEMON_READY"

    public static func wiredModules() -> [String] {
        [KithMemoryModule.moduleName, KithAIModule.moduleName, KithChannelsModule.moduleName]
    }

    public static func main() async {
        do {
            let config = try parseArguments(Array(CommandLine.arguments.dropFirst()))
            let runtime = KithDaemonRuntime(configuration: config)
            try await runtime.start()

            let signalQueue = DispatchQueue(label: "kith.daemon.signals", qos: .userInitiated)
            let termSource = armSignalSource(SIGTERM, queue: signalQueue, runtime: runtime, reason: "sigterm")
            let intSource = armSignalSource(SIGINT, queue: signalQueue, runtime: runtime, reason: "sigint")

            // Emit readiness signal ONLY AFTER `.sock` is listening AND SIGTERM/SIGINT handlers are armed.
            let readyLine = "\(readinessMarker) pid=\(Darwin.getpid()) socket=\(config.socketURL.path)\n"
            FileHandle.standardOutput.write(Data(readyLine.utf8))
            Darwin.fflush(stdout)

            await runtime.waitUntilStopped()
            termSource.cancel()
            intSource.cancel()
            Darwin.exit(0)
        } catch {
            FileHandle.standardError.write(Data("KithDaemon startup failed: \(error)\n".utf8))
            Darwin.exit(1)
        }
    }

    private nonisolated static func armSignalSource(
        _ sig: Int32,
        queue: DispatchQueue,
        runtime: KithDaemonRuntime,
        reason: String,
    ) -> any DispatchSourceSignal {
        Darwin.signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
        source.setEventHandler {
            Task { await runtime.stop(reason: reason) }
        }
        source.resume()
        return source
    }

    static func parseArguments(_ args: [String]) throws -> KithDaemonConfiguration {
        var rootPath: String?
        var socketPath: String?
        var pidPath: String?
        var i = 0
        while i < args.count {
            if i + 1 < args.count {
                switch args[i] {
                case "--root": rootPath = args[i + 1]; i += 1
                case "--socket": socketPath = args[i + 1]; i += 1
                case "--pid": pidPath = args[i + 1]; i += 1
                default: break
                }
            }
            i += 1
        }
        let paths = try rootPath.map { KithPaths(rootURL: URL(fileURLWithPath: $0, isDirectory: true)) }
            ?? KithPaths.systemDefault()
        return KithDaemonConfiguration(
            paths: paths,
            socketURL: socketPath.map { URL(fileURLWithPath: $0, isDirectory: false) },
            pidFileURL: pidPath.map { URL(fileURLWithPath: $0, isDirectory: false) },
        )
    }
}
