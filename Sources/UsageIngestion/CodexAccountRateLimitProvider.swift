import Darwin
import Foundation
import UsageDomain

/// Reads the account-wide Codex quota through the public app-server protocol.
/// Local session logs remain anonymous history; only a verified account's
/// quota can supply the current meter.
public struct CodexAccountRateLimitProvider: Sendable {
    private let executableURL: URL?
    private let argumentsPrefix: [String]
    private let environment: [String: String]
    private let timeout: TimeInterval

    public init(
        executableURL: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: TimeInterval = 8,
        nodeExecutableURL: URL? = nil
    ) {
        self.environment = environment
        let codexURL = executableURL ?? Self.findExecutable(environment: environment)
        if let codexURL, Self.isNodeLauncher(codexURL) {
            // Finder/login-item launches don't inherit the shell's Node PATH.
            // Execute the installed CLI through an explicit interpreter instead
            // of relying on its /usr/bin/env node shebang.
            self.executableURL = nodeExecutableURL ?? Self.findNodeExecutable(environment: environment)
            self.argumentsPrefix = [codexURL.path]
        } else {
            self.executableURL = codexURL
            self.argumentsPrefix = []
        }
        self.timeout = max(1, timeout)
    }

    public func fetch(observedAt: Date = Date()) async -> [UsageLimitSnapshot] {
        guard let executableURL else { return [] }
        return await Task.detached(priority: .utility) {
            Self.fetchSynchronously(
                executableURL: executableURL,
                argumentsPrefix: argumentsPrefix,
                environment: environment,
                timeout: timeout,
                observedAt: observedAt
            )
        }.value
    }

    static func snapshots(from responseData: Data, observedAt: Date) -> [UsageLimitSnapshot] {
        for line in responseData.split(separator: 0x0A).reversed() {
            guard let object = IngestionSupport.jsonObject(Data(line)),
                  let id = object["id"] as? NSNumber, id.intValue == 2,
                  let result = object["result"] as? [String: Any]
            else { continue }

            if let byID = result["rateLimitsByLimitId"] as? [String: Any],
               let general = byID["codex"] as? [String: Any] {
                return snapshots(from: general, fallbackLimitID: "codex", observedAt: observedAt)
            }
            if let legacy = result["rateLimits"] as? [String: Any] {
                return snapshots(from: legacy, fallbackLimitID: "codex", observedAt: observedAt)
            }
        }
        return []
    }

    public func identity() async -> QuotaAccount? {
        guard let executableURL else { return nil }
        return await Task.detached(priority: .utility) {
            Self.readSession(executableURL: executableURL, argumentsPrefix: argumentsPrefix, environment: environment, timeout: timeout, observedAt: Date(), identityOnly: true)?.0
        }.value
    }

    public func fetchIdentified(observedAt: Date = Date()) async -> (account: QuotaAccount, snapshots: [UsageLimitSnapshot])? {
        guard let executableURL else { return nil }
        return await Task.detached(priority: .utility) {
            guard let result = Self.readSession(executableURL: executableURL, argumentsPrefix: argumentsPrefix, environment: environment, timeout: timeout, observedAt: observedAt, identityOnly: false),
                  let after = Self.readSession(executableURL: executableURL, argumentsPrefix: argumentsPrefix, environment: environment, timeout: timeout, observedAt: observedAt, identityOnly: true)?.0,
                  result.0.id == after.id else { return nil }
            return (account: after, snapshots: result.1.map(after.assigning))
        }.value
    }

    static func account(from data: Data) -> QuotaAccount? {
        guard let object = IngestionSupport.jsonObject(data),
              object["error"] == nil,
              let result = object["result"] as? [String: Any],
              let account = result["account"] as? [String: Any],
              account["type"] as? String == "chatgpt",
              let email = account["email"] as? String,
              !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        if let plan = account["planType"], !(plan is NSNull), !(plan is String) { return nil }
        // Public account/read exposes email, not a stable workspace/account ID.
        return QuotaAccount(source: .codex, email: email, subscriptionType: account["planType"] as? String)
    }

    private static func fetchSynchronously(executableURL: URL, argumentsPrefix: [String], environment: [String: String], timeout: TimeInterval, observedAt: Date) -> [UsageLimitSnapshot] {
        readSession(executableURL: executableURL, argumentsPrefix: argumentsPrefix, environment: environment, timeout: timeout, observedAt: observedAt, identityOnly: false)?.1 ?? []
    }

    private static func readSession(executableURL: URL, argumentsPrefix: [String], environment: [String: String], timeout: TimeInterval, observedAt: Date, identityOnly: Bool) -> (QuotaAccount, [UsageLimitSnapshot])? {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let collector = CodexRateLimitOutputCollector()
        process.executableURL = executableURL
        process.arguments = argumentsPrefix + ["app-server", "--disable", "plugins", "--disable", "apps", "--stdio"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = environment.merging(["RUST_LOG": "error", "NO_COLOR": "1"]) { _, new in new }
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { collector.finish() } else { collector.append(chunk) }
        }
        defer {
            try? input.fileHandleForWriting.close()
            output.fileHandleForReading.readabilityHandler = nil
            if process.isRunning {
                process.terminate()
                let deadline = Date().addingTimeInterval(1)
                while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
                if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            }
            if process.processIdentifier > 0 { process.waitUntilExit() }
        }
        func send(_ message: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: message)
            data.append(0x0A)
            if let id = message["id"] as? Int {
                collector.expectResponse(for: id)
            }
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        do {
            try process.run()
            let deadline = DispatchTime.now() + timeout
            try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "tkmy", "title": "TKMY", "version": "1"], "capabilities": [:]]])
            guard let initialized = collector.wait(for: 1, until: deadline),
                  IngestionSupport.jsonObject(initialized.data)?["error"] == nil else { return nil }
            try send(["method": "initialized"])
            try send(["id": 3, "method": "account/read", "params": ["refreshToken": false]])
            guard let baseline = collector.wait(for: 3, until: deadline),
                  let before = account(from: baseline.data) else { return nil }
            if identityOnly {
                guard collector.isStable(since: baseline) else { return nil }
                return (before, [])
            }
            try send(["id": 2, "method": "account/rateLimits/read", "params": NSNull()])
            guard let quota = collector.wait(for: 2, until: deadline),
                  baseline.position < quota.position else { return nil }
            try send(["id": 4, "method": "account/read", "params": ["refreshToken": false]])
            guard let confirmation = collector.wait(for: 4, until: deadline),
                  quota.position < confirmation.position,
                  let after = account(from: confirmation.data),
                  before.id == after.id, collector.isStable(since: baseline) else { return nil }
            return (after, snapshots(from: quota.data, observedAt: observedAt))
        } catch { return nil }
    }

    private static func snapshots(
        from value: [String: Any],
        fallbackLimitID: String,
        observedAt: Date
    ) -> [UsageLimitSnapshot] {
        let limitID = IngestionSupport.string(value, "limitId", "limit_id") ?? fallbackLimitID
        guard limitID.lowercased() == "codex" else { return [] }
        return ["primary", "secondary"].compactMap { key in
            guard let window = value[key] as? [String: Any],
                  let usedPercent = finiteNumber(window["usedPercent"] ?? window["used_percent"]),
                  (0...100).contains(usedPercent),
                  let minutes = positiveWholeInt(
                      window["windowDurationMins"]
                          ?? window["window_duration_mins"]
                          ?? window["windowMinutes"]
                          ?? window["window_minutes"]
                  )
            else { return nil }
            let resetValue = window["resetsAt"] ?? window["resets_at"]
            return UsageLimitSnapshot(
                source: .codex,
                limitID: limitID,
                usedPercent: usedPercent,
                windowMinutes: minutes,
                resetsAt: safeDate(resetValue),
                observedAt: observedAt
            )
        }
    }

    private static func finiteNumber(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite
        else { return nil }
        return number.doubleValue
    }

    private static func positiveWholeInt(_ value: Any?) -> Int? {
        guard let number = finiteNumber(value), number > 0 else { return nil }
        return Int(exactly: number)
    }

    private static func safeDate(_ value: Any?) -> Date? {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        guard let date = IngestionSupport.date(value),
              date.timeIntervalSinceReferenceDate.isFinite,
              Int64(exactly: (date.timeIntervalSince1970 * 1_000).rounded()) != nil
        else { return nil }
        return date
    }

    private static func isNodeLauncher(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 128),
              let header = String(data: data, encoding: .utf8)?.components(separatedBy: .newlines).first
        else { return false }
        return header.trimmingCharacters(in: .whitespaces) == "#!/usr/bin/env node"
    }

    private static func findNodeExecutable(environment: [String: String]) -> URL? {
        let paths = (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/node" }
            + ["/opt/homebrew/bin/node", "/usr/local/bin/node"]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    private static func findExecutable(environment: [String: String]) -> URL? {
        let fileManager = FileManager.default
        var candidates: [String] = []
        if let override = environment["TKMY_CODEX_EXECUTABLE"], !override.isEmpty {
            candidates.append(override)
        }
        candidates.append("/Applications/Codex.app/Contents/Resources/codex")
        if let path = environment["PATH"] {
            candidates.append(contentsOf: path.split(separator: ":").map { "\($0)/codex" })
        }
        if let home = environment["HOME"], !home.isEmpty {
            candidates.append("\(home)/.bun/bin/codex")
            candidates.append("\(home)/.local/bin/codex")
        }
        candidates.append("/opt/homebrew/bin/codex")
        candidates.append("/usr/local/bin/codex")

        for path in candidates {
            let expanded = NSString(string: path).expandingTildeInPath
            if fileManager.isExecutableFile(atPath: expanded) {
                return URL(fileURLWithPath: expanded).standardizedFileURL
            }
        }
        return nil
    }
}

final class CodexRateLimitOutputCollector: @unchecked Sendable {
    struct Response {
        let data: Data
        let position: Int
    }

    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var remainder = Data()
    private var pendingResponseIDs: Set<Int> = []
    private var responses: [Int: Response] = [:]
    private var receivedBytes = 0
    private var finished = false
    private var invalid = false
    private var position = 0
    private var lastAccountUpdatePosition = 0

    func expectResponse(for id: Int) {
        _ = lock.withLock { pendingResponseIDs.insert(id) }
    }

    func isStable(since baseline: Response) -> Bool {
        // Only updates after the verified response invalidate the session.
        lock.withLock { !invalid && lastAccountUpdatePosition < baseline.position }
    }

    func append(_ data: Data) {
        lock.withLock {
            guard !finished, !invalid else { return }
            receivedBytes += data.count
            guard receivedBytes <= 1_048_576 else { invalid = true; return }
            remainder.append(data)
            while let newline = remainder.firstIndex(of: 0x0A) {
                let line = Data(remainder[..<newline])
                remainder.removeSubrange(...newline)
                guard let object = IngestionSupport.jsonObject(line) else { continue }
                position += 1
                if object["method"] as? String == "account/updated" {
                    lastAccountUpdatePosition = position
                    continue
                }
                guard object["method"] == nil, let number = object["id"] as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let id = Int(exactly: number.doubleValue), (1...4).contains(id) else { continue }
                // Never buffer a reply to a request we haven't started sending or already answered.
                guard pendingResponseIDs.remove(id) != nil, responses[id] == nil else {
                    invalid = true
                    return
                }
                responses[id] = Response(data: line, position: position)
            }
        }
        semaphore.signal()
    }
    func finish() { lock.withLock { finished = true }; semaphore.signal() }
    func wait(for id: Int, until deadline: DispatchTime) -> Response? {
        while true {
            let state = lock.withLock { (response: invalid ? nil : responses[id], done: finished || invalid) }
            guard DispatchTime.now() < deadline else { return nil }
            if let response = state.response { return response }
            guard !state.done, semaphore.wait(timeout: deadline) == .success else { return nil }
        }
    }
}
