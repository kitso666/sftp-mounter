import SwiftUI
import AppKit
import Foundation
import Darwin

// MARK: - Models

enum ConnectionMode: String, Codable, CaseIterable, Sendable, Hashable {
    case mount = "mount"
    case sync = "sync"

    var label: String {
        switch self {
        case .mount: return "SFTP 挂载"
        case .sync: return "高速本地同步"
        }
    }
}

enum MountState: Sendable, Hashable {
    case mounted
    case disconnected
    case unmounted
}

enum SyncState: Sendable, Hashable {
    case watching
    case syncing
    case disconnected
    case conflict
    case inactive
}

struct SyncProgress: Sendable, Hashable {
    let receivedFiles: Int
    let expectedFiles: Int
    let receivedBytes: Int64
    let expectedBytes: Int64
    let currentFile: String

    var fraction: Double {
        if expectedBytes > 0 {
            return min(1.0, max(0.0, Double(receivedBytes) / Double(expectedBytes)))
        }
        if expectedFiles > 0 {
            return min(1.0, max(0.0, Double(receivedFiles) / Double(expectedFiles)))
        }
        return 0
    }
}

struct SyncSessionInfo: Sendable, Hashable {
    let state: SyncState
    let statusText: String
    let remotePath: String
    let localPath: String
    let filesCount: Int
    let totalBytes: Int64
    let conflictCount: Int
    let lastError: String?
    let progress: SyncProgress?
}

struct SFTPProfile: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let host: String
    let port: String
    let user: String
    let remotePath: String
    let mountPath: String
    let syncRemotePath: String
    let syncLocalPath: String
    let syncIgnores: String
    let syncIncludeVCS: Bool
    let preferredMode: ConnectionMode
    let hasPassword: Bool
    let hasKeyFile: Bool
    let mountState: MountState
    let disconnectReason: String?
    let syncInfo: SyncSessionInfo?
    let lastConnectedAt: Date?
    let connectCount: Int

    var isMounted: Bool { mountState == .mounted }
    var isMountDisconnected: Bool { mountState == .disconnected }
    var isSyncActive: Bool {
        guard let info = syncInfo else { return false }
        return info.state != .inactive
    }
    var isSyncHealthy: Bool {
        guard let info = syncInfo else { return false }
        return info.state == .watching || info.state == .syncing
    }
    var isSyncTransferring: Bool {
        syncInfo?.state == .syncing
    }
    var isSyncDisconnected: Bool {
        syncInfo?.state == .disconnected
    }
    var hasAnyActiveConnection: Bool {
        isMounted || isSyncHealthy || syncInfo?.state == .conflict
    }
    var hasAnyDisconnectAlert: Bool {
        isMountDisconnected || isSyncDisconnected
    }
}

struct ProfileMeta: Codable, Sendable {
    var remotePath: String?
    var mountPath: String?
    var syncRemotePath: String?
    var syncLocalPath: String?
    var syncIgnores: String?
    var syncIncludeVCS: Bool?
    var preferredMode: ConnectionMode?
    var lastConnectedAt: Date?
    var connectCount: Int?
}

struct CommandResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var combinedOutput: String {
        let out = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if err.isEmpty { return out }
        if out.isEmpty { return err }
        return "\(out)\n\(err)"
    }
}

// MARK: - Mutagen JSON Decoding

private struct MutagenSessionDTO: Decodable {
    struct StagingProgress: Decodable {
        let path: String?
        let receivedFiles: Int?
        let expectedFiles: Int?
        let totalReceivedSize: Int64?
        let expectedSize: Int64?
    }
    struct Endpoint: Decodable {
        let path: String?
        let connected: Bool?
        let files: Int?
        let totalFileSize: Int64?
        let stagingProgress: StagingProgress?
    }
    struct Conflict: Decodable {
        let root: String?
    }

    let name: String?
    let status: String?
    let paused: Bool?
    let lastError: String?
    let conflicts: [Conflict]?
    let alpha: Endpoint?
    let beta: Endpoint?
}

// MARK: - Rclone, Mutagen & System Service

enum RcloneService {
    static let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
    static let rcloneConfPath = "\(homeDir)/.config/rclone/rclone.conf"
    static let defaultMountRoot = "\(homeDir)/mnt"
    static let defaultSyncRoot = "\(homeDir)/sync"
    static let logDir = "\(homeDir)/.cache/rclone"
    static let vfsCacheDir = "\(homeDir)/Library/Caches/rclone"
    static let metaDir = "\(homeDir)/.config/sftp-mounter"
    static let metaFile = "\(metaDir)/meta.json"
    static let defaultSyncIgnores = "build/, install/, log/, node_modules/, .venv/, __pycache__/, .cache/, .DS_Store, ._*, *.pyc, *.bag, *.db3, *.mcap"
    static let heavyAssetIgnores = "*.STL, *.stl, *.dae, *.obj, *.pcd, *.ply, *.onnx, *.pt, *.pth, *.mp4"

    static func findBinary(_ name: String) -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        let whichRes = run(executable: "/usr/bin/which", arguments: [name], timeoutSeconds: 5)
        let found = whichRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return found.isEmpty ? nil : found
    }

    static func findRclone() -> String? { findBinary("rclone") }
    static func findMutagen() -> String? { findBinary("mutagen") }

    /// Concurrently drains stdout/stderr so >64KB outputs can never deadlock.
    static func run(
        executable: String,
        arguments: [String],
        extraEnv: [String: String] = [:],
        timeoutSeconds: Double = 30
    ) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        let extraPaths = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/sbin:/usr/sbin"
        env["PATH"] = extraPaths + (env["PATH"].map { ":\($0)" } ?? "")
        env["HOME"] = homeDir
        for (k, v) in extraEnv { env[k] = v }
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return CommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        final class Box: @unchecked Sendable {
            var data = Data()
        }
        let outBox = Box()
        let errBox = Box()
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let waitSem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in waitSem.signal() }

        if waitSem.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
            return CommandResult(exitCode: -2, stdout: "", stderr: "命令执行超时（\(Int(timeoutSeconds))秒）")
        }

        _ = readGroup.wait(timeout: .now() + 2)
        let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
        let stderr = String(data: errBox.data, encoding: .utf8) ?? ""
        return CommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }

    /// Zero-subprocess INI parser for ~/.config/rclone/rclone.conf (avoids spawning 91MB rclone binary every poll).
    static func readRcloneConfigDirect() -> [String: [String: String]] {
        guard let content = try? String(contentsOfFile: rcloneConfPath, encoding: .utf8) else {
            return [:]
        }
        var sections: [String: [String: String]] = [:]
        var currentSection: String?
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                currentSection = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if let sec = currentSection, sections[sec] == nil {
                    sections[sec] = [:]
                }
            } else if let sec = currentSection, let eq = line.firstIndex(of: "=") {
                let key = line[..<eq].trimmingCharacters(in: .whitespaces)
                let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                sections[sec]?[key] = val
            }
        }
        return sections
    }

    /// Zero-subprocess kernel mount inspection via macOS Darwin.getfsstat (~0.01ms vs spawning /sbin/mount).
    static func activeMountPaths() -> Set<String> {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        var stats = Array(repeating: statfs(), count: Int(count) + 4)
        let bufSize = Int32(stats.count * MemoryLayout<statfs>.stride)
        let actual = stats.withUnsafeMutableBufferPointer { ptr in
            getfsstat(ptr.baseAddress, bufSize, MNT_NOWAIT)
        }
        guard actual > 0 else { return [] }
        var mounted = Set<String>()
        for i in 0..<Int(actual) {
            var mnt = stats[i].f_mntonname
            let path = withUnsafePointer(to: &mnt) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                    String(cString: $0)
                }
            }
            if !path.isEmpty { mounted.insert(path) }
        }
        return mounted
    }

    /// Single fast pgrep lookup covering both rclone nfsmount and mutagen daemon (~4ms total).
    static func inspectManagedProcesses() -> (rcloneMounts: [(pid: Int32, command: String)], mutagenRunning: Bool) {
        let res = run(executable: "/usr/bin/pgrep", arguments: ["-fl", "rclone nfsmount|mutagen daemon run"], timeoutSeconds: 4)
        guard res.exitCode == 0 else { return ([], false) }
        var rcloneList: [(Int32, String)] = []
        var mutagenUp = false
        for line in res.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            let cmd = String(parts[1])
            if cmd.contains("rclone nfsmount") {
                rcloneList.append((pid, cmd))
            } else if cmd.contains("mutagen daemon run") {
                mutagenUp = true
            }
        }
        return (rcloneList, mutagenUp)
    }

    /// Reaps any orphan rclone nfsmount daemons whose mount path under ~/mnt/ is no longer mounted in kernel.
    private static func reapOrphanMountDaemons(
        liveRclone: [(pid: Int32, command: String)],
        mountedPaths: Set<String>
    ) {
        for proc in liveRclone {
            guard let range = proc.command.range(of: "\(defaultMountRoot)/") else { continue }
            let tail = proc.command[range.lowerBound...]
            let mountPath = String(tail.prefix { !$0.isWhitespace })
            if !mountPath.isEmpty && !mountedPaths.contains(mountPath) {
                kill(proc.pid, SIGTERM)
            }
        }
    }

    /// Non-blocking TCP probe (0 subprocesses, ~1ms on LAN).
    static func isTCPReachable(host: String, port: UInt16, timeoutSeconds: Double = 1.5) -> Bool {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_family = AF_UNSPEC

        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else {
            return false
        }
        defer { freeaddrinfo(res) }

        var ptr: UnsafeMutablePointer<addrinfo>? = first
        while let info = ptr {
            let sock = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if sock >= 0 {
                defer { close(sock) }
                let flags = fcntl(sock, F_GETFL, 0)
                _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)

                let conn = connect(sock, info.pointee.ai_addr, info.pointee.ai_addrlen)
                if conn == 0 { return true }
                if errno == EINPROGRESS {
                    var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
                    let polled = poll(&pfd, 1, Int32(timeoutSeconds * 1000))
                    if polled > 0 {
                        var soError: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(sock, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 && soError == 0 {
                            return true
                        }
                    }
                }
            }
            ptr = info.pointee.ai_next
        }
        return false
    }

    /// Probes multiple hosts concurrently so N offline hosts still finish within 1.5s total.
    static func probeReachabilityInParallel(_ targets: [(key: String, host: String, port: UInt16)]) -> [String: Bool] {
        guard !targets.isEmpty else { return [:] }
        final class MapBox: @unchecked Sendable {
            let lock = NSLock()
            var values: [String: Bool] = [:]
        }
        let box = MapBox()
        let group = DispatchGroup()
        for t in targets {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = isTCPReachable(host: t.host, port: t.port, timeoutSeconds: 1.5)
                box.lock.lock()
                box.values[t.key] = ok
                box.lock.unlock()
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + 2.5)
        return box.values
    }

    static func sendSystemNotification(title: String, message: String) {
        let safeTitle = title.replacingOccurrences(of: "\"", with: "\\\"")
        let safeMsg = message.replacingOccurrences(of: "\"", with: "\\\"")
        let script = "display notification \"\(safeMsg)\" with title \"\(safeTitle)\" sound name \"Submarine\""
        _ = run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeoutSeconds: 5)
    }

    // MARK: Metadata & History

    static func loadMeta() -> [String: ProfileMeta] {
        guard let data = FileManager.default.contents(atPath: metaFile) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([String: ProfileMeta].self, from: data) {
            return decoded
        }
        return (try? JSONDecoder().decode([String: ProfileMeta].self, from: data)) ?? [:]
    }

    static func saveMeta(_ meta: [String: ProfileMeta]) {
        try? FileManager.default.createDirectory(atPath: metaDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(meta) {
            try? data.write(to: URL(fileURLWithPath: metaFile), options: .atomic)
        }
    }

    static func recordConnection(name: String, mode: ConnectionMode, mountPath: String, remotePath: String, syncRemotePath: String? = nil) {
        var meta = loadMeta()
        var entry = meta[name] ?? ProfileMeta()
        entry.remotePath = remotePath
        entry.mountPath = mountPath
        if let sp = syncRemotePath { entry.syncRemotePath = sp }
        entry.syncLocalPath = entry.syncLocalPath ?? "\(defaultSyncRoot)/\(name)"
        entry.preferredMode = mode
        entry.lastConnectedAt = Date()
        entry.connectCount = (entry.connectCount ?? 0) + 1
        meta[name] = entry
        saveMeta(meta)
    }

    static func setPreferredMode(name: String, mode: ConnectionMode) {
        var meta = loadMeta()
        var entry = meta[name] ?? ProfileMeta()
        entry.preferredMode = mode
        meta[name] = entry
        saveMeta(meta)
    }

    static func updateSyncConfig(name: String, syncRemotePath: String, syncIgnores: String, includeVCS: Bool) {
        var meta = loadMeta()
        var entry = meta[name] ?? ProfileMeta()
        entry.syncRemotePath = syncRemotePath
        entry.syncLocalPath = entry.syncLocalPath ?? "\(defaultSyncRoot)/\(name)"
        entry.syncIgnores = syncIgnores
        entry.syncIncludeVCS = includeVCS
        entry.preferredMode = .sync
        meta[name] = entry
        saveMeta(meta)
    }

    static func syncSessionName(for profileName: String) -> String {
        let lower = profileName.lowercased()
        let allowed = CharacterSet.alphanumerics
        let mapped = lower.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let cleaned = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "sftpm-\(cleaned.isEmpty ? "host" : cleaned)"
    }

    static func activeSyncSessions(mutagenRunning: Bool) -> [String: SyncSessionInfo] {
        guard mutagenRunning, let mutagen = findMutagen() else { return [:] }
        let res = run(
            executable: mutagen,
            arguments: ["sync", "list", "--label-selector", "app=sftp-mounter", "--template", "{{json .}}"],
            timeoutSeconds: 6
        )
        guard res.exitCode == 0 else { return [:] }
        let trimmed = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let dtos = try? JSONDecoder().decode([MutagenSessionDTO].self, from: data) else {
            return [:]
        }

        var map: [String: SyncSessionInfo] = [:]
        for dto in dtos {
            guard let name = dto.name else { continue }
            let statusRaw = dto.status ?? ""
            let betaConnected = dto.beta?.connected ?? false
            let conflictCount = dto.conflicts?.count ?? 0
            let lastErr = (dto.lastError ?? "").isEmpty ? nil : dto.lastError

            let state: SyncState
            let text: String
            if !betaConnected || statusRaw.contains("connecting") || statusRaw.contains("disconnected") || statusRaw.contains("halted") {
                state = .disconnected
                text = lastErr != nil ? "连接中断" : "远端断开"
            } else if conflictCount > 0 {
                state = .conflict
                text = "有 \(conflictCount) 处冲突"
            } else if statusRaw == "watching" {
                state = .watching
                text = "已实时同步"
            } else {
                state = .syncing
                text = translateMutagenStatus(statusRaw)
            }

            // Extract live transfer progress if staging on alpha or beta
            var progress: SyncProgress?
            let activeStaging = dto.alpha?.stagingProgress ?? dto.beta?.stagingProgress
            if let sp = activeStaging {
                let expectedFiles = sp.expectedFiles ?? dto.beta?.files ?? 0
                let receivedFiles = sp.receivedFiles ?? 0
                let expectedBytes = dto.beta?.totalFileSize ?? sp.expectedSize ?? 0
                let receivedBytes = sp.totalReceivedSize ?? 0
                let currentFile = (sp.path as NSString?)?.lastPathComponent ?? ""
                if expectedFiles > 0 || expectedBytes > 0 {
                    progress = SyncProgress(
                        receivedFiles: receivedFiles,
                        expectedFiles: expectedFiles,
                        receivedBytes: receivedBytes,
                        expectedBytes: expectedBytes,
                        currentFile: currentFile
                    )
                }
            }

            let filesCount = max(dto.alpha?.files ?? 0, dto.beta?.files ?? 0)
            let totalBytes = max(dto.alpha?.totalFileSize ?? 0, dto.beta?.totalFileSize ?? 0)

            map[name] = SyncSessionInfo(
                state: state,
                statusText: text,
                remotePath: dto.beta?.path ?? "",
                localPath: dto.alpha?.path ?? "",
                filesCount: filesCount,
                totalBytes: totalBytes,
                conflictCount: conflictCount,
                lastError: lastErr,
                progress: progress
            )
        }
        return map
    }

    private static func translateMutagenStatus(_ raw: String) -> String {
        switch raw {
        case "scanning": return "正在扫描差异..."
        case "staging-alpha", "staging-beta": return "正在高速传输..."
        case "reconciling": return "正在比对变更..."
        case "transitioning": return "正在写入本地..."
        case "saving": return "正在保存索引..."
        default: return "同步中..."
        }
    }

    static func listProfiles(checkNetworkHealth: Bool = false) throws -> [SFTPProfile] {
        let raw = readRcloneConfigDirect()
        var meta = loadMeta()
        var metaDirty = false
        let mountedPaths = activeMountPaths()
        let procSnap = inspectManagedProcesses()
        reapOrphanMountDaemons(liveRclone: procSnap.rcloneMounts, mountedPaths: mountedPaths)
        let syncSessions = activeSyncSessions(mutagenRunning: procSnap.mutagenRunning)

        // Collect all active hosts to probe concurrently in a single parallel batch
        var probeTargets: [(key: String, host: String, port: UInt16)] = []
        if checkNetworkHealth {
            for (name, cfg) in raw where cfg["type"] == "sftp" {
                let host = cfg["host"] ?? ""
                guard !host.isEmpty else { continue }
                let port = UInt16(cfg["port"] ?? "22") ?? 22
                let mountPath = meta[name]?.mountPath ?? "\(defaultMountRoot)/\(name)"
                let isKernelMounted = mountedPaths.contains(mountPath) && procSnap.rcloneMounts.contains { $0.command.contains(mountPath) }
                let hasSync = syncSessions[syncSessionName(for: name)] != nil
                if isKernelMounted || hasSync {
                    probeTargets.append((name, host, port))
                }
            }
        }
        let reachability = checkNetworkHealth ? probeReachabilityInParallel(probeTargets) : [:]

        var profiles: [SFTPProfile] = []
        for (name, cfg) in raw {
            guard cfg["type"] == "sftp" else { continue }
            let host = cfg["host"] ?? ""
            let port = cfg["port"] ?? "22"
            let user = cfg["user"] ?? ""
            let entry = meta[name]
            let remotePath = entry?.remotePath ?? ""
            let mountPath = entry?.mountPath ?? "\(defaultMountRoot)/\(name)"
            let syncRemotePath = entry?.syncRemotePath ?? remotePath
            let syncLocalPath = entry?.syncLocalPath ?? "\(defaultSyncRoot)/\(name)"
            let syncIgnores = entry?.syncIgnores ?? defaultSyncIgnores
            let syncIncludeVCS = entry?.syncIncludeVCS ?? true
            let preferredMode = entry?.preferredMode ?? .mount
            let hasPassword = !(cfg["pass"] ?? "").isEmpty
            let hasKeyFile = !(cfg["key_file"] ?? "").isEmpty

            let inKernel = mountedPaths.contains(mountPath)
            let hasDaemon = procSnap.rcloneMounts.contains { $0.command.contains(mountPath) }
            let isReachable = reachability[name] ?? true

            let mountState: MountState
            var reason: String?
            if inKernel && hasDaemon {
                if checkNetworkHealth && !isReachable {
                    mountState = .disconnected
                    reason = "远端主机 \(host):\(port) 无法连接或已离线"
                } else {
                    mountState = .mounted
                }
            } else if inKernel && !hasDaemon {
                mountState = .disconnected
                reason = "本地挂载进程已退出（僵尸挂载）"
            } else {
                mountState = .unmounted
            }

            let sessionKey = syncSessionName(for: name)
            var syncInfo = syncSessions[sessionKey]
            if let existing = syncInfo, existing.state != .disconnected, checkNetworkHealth && !isReachable {
                syncInfo = SyncSessionInfo(
                    state: .disconnected,
                    statusText: "远端离线",
                    remotePath: existing.remotePath,
                    localPath: existing.localPath,
                    filesCount: existing.filesCount,
                    totalBytes: existing.totalBytes,
                    conflictCount: existing.conflictCount,
                    lastError: "远端主机 \(host):\(port) 无法连接或已离线",
                    progress: nil
                )
            }

            var lastConn = entry?.lastConnectedAt
            var count = entry?.connectCount ?? 0
            if (mountState == .mounted || syncInfo?.state == .watching) && lastConn == nil {
                lastConn = Date()
                count = max(count, 1)
                var updated = entry ?? ProfileMeta(remotePath: remotePath, mountPath: mountPath)
                updated.lastConnectedAt = lastConn
                updated.connectCount = count
                meta[name] = updated
                metaDirty = true
            }

            profiles.append(SFTPProfile(
                name: name,
                host: host,
                port: port,
                user: user,
                remotePath: remotePath,
                mountPath: mountPath,
                syncRemotePath: syncRemotePath,
                syncLocalPath: syncLocalPath,
                syncIgnores: syncIgnores,
                syncIncludeVCS: syncIncludeVCS,
                preferredMode: preferredMode,
                hasPassword: hasPassword,
                hasKeyFile: hasKeyFile,
                mountState: mountState,
                disconnectReason: reason,
                syncInfo: syncInfo,
                lastConnectedAt: lastConn,
                connectCount: count
            ))
        }

        if metaDirty { saveMeta(meta) }

        return profiles.sorted { lhs, rhs in
            let rank: (SFTPProfile) -> Int = { p in
                if p.hasAnyDisconnectAlert { return 0 }
                if p.hasAnyActiveConnection { return 1 }
                return 2
            }
            let lr = rank(lhs)
            let rr = rank(rhs)
            if lr != rr { return lr < rr }
            if let ld = lhs.lastConnectedAt, let rd = rhs.lastConnectedAt, ld != rd {
                return ld > rd
            }
            if lhs.lastConnectedAt != nil && rhs.lastConnectedAt == nil { return true }
            if lhs.lastConnectedAt == nil && rhs.lastConnectedAt != nil { return false }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    static func listRemoteTopDirectories(profileName: String) throws -> [String] {
        guard let rclone = findRclone() else { return [] }
        let res = run(
            executable: rclone,
            arguments: ["lsf", "\(profileName):", "--dirs-only", "--max-depth", "1", "--contimeout", "4s", "--timeout", "8s", "--retries", "1"],
            timeoutSeconds: 12
        )
        guard res.exitCode == 0 else {
            throw NSError(domain: "SFTPMounter", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "获取远端目录列表失败：\(simplifyRcloneError(res.combinedOutput))"
            ])
        }
        return res.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/ \r\n\t")) }
            .filter { !$0.isEmpty && !$0.hasPrefix(".") }
            .sorted()
    }

    static func sanitizeName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "._- "))
        return result.isEmpty ? "sftp_remote" : result
    }

    static func saveProfile(
        name: String,
        host: String,
        port: String,
        user: String,
        password: String,
        remotePath: String,
        preferredMode: ConnectionMode,
        isEditingExisting: Bool
    ) throws -> SFTPProfile {
        guard let rclone = findRclone() else {
            throw NSError(domain: "SFTPMounter", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "未找到 rclone，请先安装 brew install rclone"
            ])
        }

        let safeName = sanitizeName(name)
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPort = port.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "22" : port.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRemotePath = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)

        var args: [String]
        if isEditingExisting {
            args = [
                "config", "update", safeName,
                "host=\(cleanHost)",
                "port=\(cleanPort)",
                "user=\(cleanUser)"
            ]
            if !password.isEmpty { args.append("pass=\(password)") }
        } else {
            args = [
                "config", "create", safeName, "sftp",
                "host=\(cleanHost)",
                "port=\(cleanPort)",
                "user=\(cleanUser)",
                "known_hosts_file=none"
            ]
            if !password.isEmpty { args.append("pass=\(password)") }
        }

        let res = run(executable: rclone, arguments: args, timeoutSeconds: 15)
        guard res.exitCode == 0 else {
            throw NSError(domain: "SFTPMounter", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "保存配置失败：\(res.combinedOutput)"
            ])
        }

        var meta = loadMeta()
        var entry = meta[safeName] ?? ProfileMeta()
        entry.remotePath = cleanRemotePath
        entry.mountPath = entry.mountPath ?? "\(defaultMountRoot)/\(safeName)"
        entry.syncLocalPath = entry.syncLocalPath ?? "\(defaultSyncRoot)/\(safeName)"
        if !cleanRemotePath.isEmpty { entry.syncRemotePath = cleanRemotePath }
        entry.preferredMode = preferredMode
        meta[safeName] = entry
        saveMeta(meta)

        let profiles = try listProfiles()
        if let saved = profiles.first(where: { $0.name == safeName }) {
            return saved
        }
        return SFTPProfile(
            name: safeName,
            host: cleanHost,
            port: cleanPort,
            user: cleanUser,
            remotePath: cleanRemotePath,
            mountPath: entry.mountPath ?? "\(defaultMountRoot)/\(safeName)",
            syncRemotePath: entry.syncRemotePath ?? cleanRemotePath,
            syncLocalPath: entry.syncLocalPath ?? "\(defaultSyncRoot)/\(safeName)",
            syncIgnores: entry.syncIgnores ?? defaultSyncIgnores,
            syncIncludeVCS: entry.syncIncludeVCS ?? true,
            preferredMode: preferredMode,
            hasPassword: !password.isEmpty,
            hasKeyFile: false,
            mountState: .unmounted,
            disconnectReason: nil,
            syncInfo: nil,
            lastConnectedAt: entry.lastConnectedAt,
            connectCount: entry.connectCount ?? 0
        )
    }

    static func logFilePath(for name: String) -> String {
        "\(logDir)/\(name)-mount.log"
    }

    private static func rotateLogIfNeeded(_ path: String) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber,
              size.intValue > 1_048_576 else { return }
        try? "".write(toFile: path, atomically: true, encoding: .utf8)
    }

    private static func killDaemonsForMountPath(_ mountPath: String) {
        let initialPids = inspectManagedProcesses().rcloneMounts
            .filter { $0.command.contains(mountPath) }
            .map(\.pid)
        guard !initialPids.isEmpty else { return }
        for pid in initialPids { kill(pid, SIGTERM) }

        // Wait up to 1.2s for clean exit, then SIGKILL stubborn orphan
        for _ in 0..<8 {
            Thread.sleep(forTimeInterval: 0.15)
            let alive = inspectManagedProcesses().rcloneMounts.filter { $0.command.contains(mountPath) }
            if alive.isEmpty { return }
        }
        for proc in inspectManagedProcesses().rcloneMounts where proc.command.contains(mountPath) {
            kill(proc.pid, SIGKILL)
        }
    }

    // MARK: Mode A — SFTP Mount (rclone nfsmount)

    static func mount(profile: SFTPProfile) throws {
        guard let rclone = findRclone() else {
            throw NSError(domain: "SFTPMounter", code: 1, userInfo: [NSLocalizedDescriptionKey: "未找到 rclone"])
        }

        let inKernel = activeMountPaths().contains(profile.mountPath)
        let hasDaemon = inspectManagedProcesses().rcloneMounts.contains { $0.command.contains(profile.mountPath) }

        if inKernel && (!hasDaemon || profile.isMountDisconnected) {
            _ = run(executable: "/usr/sbin/diskutil", arguments: ["unmount", "force", profile.mountPath], timeoutSeconds: 10)
            killDaemonsForMountPath(profile.mountPath)
        } else if inKernel && hasDaemon {
            recordConnection(name: profile.name, mode: .mount, mountPath: profile.mountPath, remotePath: profile.remotePath)
            return
        } else if !inKernel && hasDaemon {
            killDaemonsForMountPath(profile.mountPath)
        }

        let remoteTarget = profile.remotePath.isEmpty ? "\(profile.name):" : "\(profile.name):\(profile.remotePath)"

        let probe = run(
            executable: rclone,
            arguments: ["lsf", remoteTarget, "--max-depth", "1", "--dirs-only", "--contimeout", "3s", "--timeout", "6s", "--retries", "1"],
            timeoutSeconds: 12
        )
        if probe.exitCode != 0 {
            throw NSError(domain: "SFTPMounter", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "连接远端失败：\(simplifyRcloneError(probe.combinedOutput))"
            ])
        }

        try FileManager.default.createDirectory(atPath: profile.mountPath, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)

        let logFile = logFilePath(for: profile.name)
        rotateLogIfNeeded(logFile)

        let mountRes = run(
            executable: rclone,
            arguments: [
                "nfsmount",
                remoteTarget,
                profile.mountPath,
                "--vfs-cache-mode", "full",
                "--vfs-cache-max-size", "1G",
                "--vfs-cache-max-age", "1h",
                "--vfs-write-back", "1s",
                "--vfs-fast-fingerprint",
                "--vfs-read-chunk-size", "4M",
                "--vfs-read-chunk-size-limit", "32M",
                "--no-checksum",
                "--dir-cache-time", "3m",
                "--attr-timeout", "5s",
                "--sftp-chunk-size", "255k",
                "--transfers", "8",
                "--checkers", "16",
                "--buffer-size", "4M",
                "--nfs-cache-handle-limit", "50000",
                "--daemon-timeout", "15s",
                "--vfs-case-insensitive=false",
                "--volname", profile.name,
                "--log-file", logFile,
                "--daemon",
                "--daemon-wait", "1s"
            ],
            extraEnv: [
                "GOGC": "40",
                "GOMEMLIMIT": "96MiB"
            ],
            timeoutSeconds: 15
        )

        if mountRes.exitCode != 0 {
            throw NSError(domain: "SFTPMounter", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "挂载命令失败：\(simplifyRcloneError(mountRes.combinedOutput))"
            ])
        }

        var mounted = activeMountPaths().contains(profile.mountPath)
        var tries = 0
        while !mounted && tries < 40 {
            Thread.sleep(forTimeInterval: 0.15)
            mounted = activeMountPaths().contains(profile.mountPath)
            tries += 1
        }

        if !mounted {
            let tailLog = (try? String(contentsOfFile: logFile, encoding: .utf8))?
                .components(separatedBy: .newlines)
                .suffix(5)
                .joined(separator: "\n") ?? ""
            throw NSError(domain: "SFTPMounter", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "未能检测到挂载点生效。\n\(tailLog)"
            ])
        }

        recordConnection(name: profile.name, mode: .mount, mountPath: profile.mountPath, remotePath: profile.remotePath)
    }

    static func unmount(profile: SFTPProfile, force: Bool = false) throws {
        if activeMountPaths().contains(profile.mountPath) {
            let res: CommandResult
            if force {
                res = run(executable: "/usr/sbin/diskutil", arguments: ["unmount", "force", profile.mountPath], timeoutSeconds: 15)
            } else {
                res = run(executable: "/sbin/umount", arguments: [profile.mountPath], timeoutSeconds: 15)
            }

            if res.exitCode != 0 && activeMountPaths().contains(profile.mountPath) {
                throw NSError(domain: "SFTPMounter", code: 7, userInfo: [
                    NSLocalizedDescriptionKey: res.combinedOutput.isEmpty ? "卸载失败，目录可能正被终端或访达占用" : res.combinedOutput
                ])
            }
        }
        killDaemonsForMountPath(profile.mountPath)
    }

    // MARK: Mode B — High-Speed Bidirectional Sync (Mutagen)

    private static func ensureSSHKeyAuth(profile: SFTPProfile) throws {
        let port = profile.port.isEmpty ? "22" : profile.port
        let testRes = run(
            executable: "/usr/bin/ssh",
            arguments: [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=4",
                "-o", "StrictHostKeyChecking=accept-new",
                "-p", port,
                "\(profile.user)@\(profile.host)",
                "true"
            ],
            timeoutSeconds: 10
        )
        if testRes.exitCode == 0 { return }

        let privKey = "\(homeDir)/.ssh/id_ed25519"
        let pubKey = "\(privKey).pub"
        if !FileManager.default.fileExists(atPath: pubKey) {
            try FileManager.default.createDirectory(atPath: "\(homeDir)/.ssh", withIntermediateDirectories: true)
            _ = run(executable: "/usr/bin/ssh-keygen", arguments: ["-t", "ed25519", "-N", "", "-f", privKey], timeoutSeconds: 10)
        }
        guard let pubKeyContent = try? String(contentsOfFile: pubKey, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !pubKeyContent.isEmpty else {
            throw NSError(domain: "SFTPMounter", code: 20, userInfo: [
                NSLocalizedDescriptionKey: "无法读取本机 SSH 公钥 \(pubKey)"
            ])
        }

        let cfg = readRcloneConfigDirect()
        guard let rclone = findRclone(),
              let obscured = cfg[profile.name]?["pass"], !obscured.isEmpty else {
            throw NSError(domain: "SFTPMounter", code: 22, userInfo: [
                NSLocalizedDescriptionKey: "高速同步依赖 SSH 免密通道，但当前主机既未配置 SSH 密钥也未保存密码。请编辑连接填入密码后重试。"
            ])
        }

        let revealed = run(executable: rclone, arguments: ["reveal", obscured], timeoutSeconds: 5)
        let plainPassword = revealed.stdout.trimmingCharacters(in: .newlines)
        guard revealed.exitCode == 0 && !plainPassword.isEmpty else {
            throw NSError(domain: "SFTPMounter", code: 23, userInfo: [
                NSLocalizedDescriptionKey: "无法解析已保存的登录密码，请重新编辑该连接后再试。"
            ])
        }

        let safePubKey = pubKeyContent.replacingOccurrences(of: "'", with: "'\\''")
        let remoteInstallCmd = "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && grep -qxF '\(safePubKey)' ~/.ssh/authorized_keys || printf '%s\\n' '\(safePubKey)' >> ~/.ssh/authorized_keys"

        let expectScript = """
        set timeout 12
        set pw $env(SFTPM_PW)
        spawn ssh -o StrictHostKeyChecking=accept-new -o PubkeyAuthentication=no -p \(port) \(profile.user)@\(profile.host) \(remoteInstallCmd)
        expect {
            -re "(?i)password:" { send -- "$pw\\r"; exp_continue }
            eof
        }
        lassign [wait] pid spawnid os_error_flag exit_status
        exit $exit_status
        """

        let installRes = run(
            executable: "/usr/bin/expect",
            arguments: ["-c", expectScript],
            extraEnv: ["SFTPM_PW": plainPassword],
            timeoutSeconds: 18
        )
        guard installRes.exitCode == 0 else {
            throw NSError(domain: "SFTPMounter", code: 24, userInfo: [
                NSLocalizedDescriptionKey: "自动部署 SSH 免密密钥失败，请确认主机在线且密码正确。"
            ])
        }

        let verifyRes = run(
            executable: "/usr/bin/ssh",
            arguments: [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=4",
                "-o", "StrictHostKeyChecking=accept-new",
                "-p", port,
                "\(profile.user)@\(profile.host)",
                "true"
            ],
            timeoutSeconds: 10
        )
        if verifyRes.exitCode != 0 {
            throw NSError(domain: "SFTPMounter", code: 25, userInfo: [
                NSLocalizedDescriptionKey: "远端主机未允许公钥登录（PubkeyAuthentication），请改用「SFTP 挂载」模式。"
            ])
        }
    }

    static func startSync(profile: SFTPProfile, remotePath: String, ignores: String, includeVCS: Bool) throws {
        guard let mutagen = findMutagen() else {
            throw NSError(domain: "SFTPMounter", code: 30, userInfo: [
                NSLocalizedDescriptionKey: "未找到 mutagen，请在终端执行 brew install mutagen-io/mutagen/mutagen"
            ])
        }

        let cleanRemote = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRemote.isEmpty else {
            throw NSError(domain: "SFTPMounter", code: 31, userInfo: [
                NSLocalizedDescriptionKey: "请指定要同步的远端项目目录。"
            ])
        }

        if let rclone = findRclone() {
            let probe = run(
                executable: rclone,
                arguments: ["lsf", "\(profile.name):\(cleanRemote)", "--max-depth", "1", "--dirs-only", "--contimeout", "3s", "--timeout", "6s", "--retries", "1"],
                timeoutSeconds: 12
            )
            if probe.exitCode != 0 {
                throw NSError(domain: "SFTPMounter", code: 32, userInfo: [
                    NSLocalizedDescriptionKey: "远端目录校验失败：\(simplifyRcloneError(probe.combinedOutput))"
                ])
            }
        }

        try ensureSSHKeyAuth(profile: profile)

        let startDaemon = run(executable: mutagen, arguments: ["daemon", "start"], timeoutSeconds: 10)
        guard startDaemon.exitCode == 0 else {
            throw NSError(domain: "SFTPMounter", code: 33, userInfo: [
                NSLocalizedDescriptionKey: "启动 Mutagen 服务失败：\(startDaemon.combinedOutput)"
            ])
        }

        let sessionName = syncSessionName(for: profile.name)
        _ = run(executable: mutagen, arguments: ["sync", "terminate", sessionName], timeoutSeconds: 8)

        try FileManager.default.createDirectory(atPath: profile.syncLocalPath, withIntermediateDirectories: true)

        let port = profile.port.isEmpty ? "22" : profile.port
        let betaURL = port == "22"
            ? "\(profile.user)@\(profile.host):\(cleanRemote)"
            : "\(profile.user)@\(profile.host):\(port):\(cleanRemote)"

        var args = [
            "sync", "create",
            "--name", sessionName,
            "--label", "app=sftp-mounter",
            "--label", "profile=\(profile.name)",
            "--mode", "two-way-safe",
            "--hash", "xxh128",
            "--compression", "zstandard",
            "--scan-mode", "accelerated",
            "--symlink-mode", "posix-raw",
            includeVCS ? "--no-ignore-vcs" : "--ignore-vcs"
        ]

        let ignoreItems = ignores
            .components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for pattern in ignoreItems {
            args.append(contentsOf: ["--ignore", pattern])
        }

        args.append(profile.syncLocalPath)
        args.append(betaURL)

        let createRes = run(executable: mutagen, arguments: args, timeoutSeconds: 25)
        guard createRes.exitCode == 0 else {
            throw NSError(domain: "SFTPMounter", code: 34, userInfo: [
                NSLocalizedDescriptionKey: "创建高速同步会话失败：\(createRes.combinedOutput)"
            ])
        }

        updateSyncConfig(name: profile.name, syncRemotePath: cleanRemote, syncIgnores: ignores, includeVCS: includeVCS)
        recordConnection(name: profile.name, mode: .sync, mountPath: profile.mountPath, remotePath: profile.remotePath, syncRemotePath: cleanRemote)
    }

    /// Non-blocking flush trigger (--skip-wait) so UI never freezes during large transfers.
    static func flushSync(profile: SFTPProfile) throws {
        guard let mutagen = findMutagen() else { return }
        let sessionName = syncSessionName(for: profile.name)
        let res = run(executable: mutagen, arguments: ["sync", "flush", "--skip-wait", sessionName], timeoutSeconds: 8)
        if res.exitCode != 0 {
            throw NSError(domain: "SFTPMounter", code: 35, userInfo: [
                NSLocalizedDescriptionKey: "触发同步失败：\(res.combinedOutput)"
            ])
        }
    }

    static func stopSync(profile: SFTPProfile) throws {
        guard let mutagen = findMutagen(), inspectManagedProcesses().mutagenRunning else { return }
        let sessionName = syncSessionName(for: profile.name)
        let res = run(executable: mutagen, arguments: ["sync", "terminate", sessionName], timeoutSeconds: 12)
        if res.exitCode != 0 && !res.combinedOutput.contains("unable to locate") {
            throw NSError(domain: "SFTPMounter", code: 36, userInfo: [
                NSLocalizedDescriptionKey: "停止同步失败：\(res.combinedOutput)"
            ])
        }

        let listRes = run(executable: mutagen, arguments: ["sync", "list", "--template", "{{json .}}"], timeoutSeconds: 5)
        if listRes.exitCode == 0, listRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "[]" {
            _ = run(executable: mutagen, arguments: ["daemon", "stop"], timeoutSeconds: 5)
        }
    }

    static func deleteLocalSyncCopy(profile: SFTPProfile) throws {
        guard !profile.isSyncActive else {
            throw NSError(domain: "SFTPMounter", code: 37, userInfo: [
                NSLocalizedDescriptionKey: "请先停止同步，再清理本地副本。"
            ])
        }
        let fm = FileManager.default
        guard profile.syncLocalPath.hasPrefix("\(defaultSyncRoot)/"),
              fm.fileExists(atPath: profile.syncLocalPath) else { return }
        try fm.removeItem(atPath: profile.syncLocalPath)
    }

    static func deleteProfile(_ profile: SFTPProfile) throws {
        if profile.mountState != .unmounted {
            try unmount(profile: profile, force: profile.isMountDisconnected)
        }
        if profile.isSyncActive {
            try stopSync(profile: profile)
        }
        guard let rclone = findRclone() else { return }
        let res = run(executable: rclone, arguments: ["config", "delete", profile.name], timeoutSeconds: 10)
        if res.exitCode != 0 {
            throw NSError(domain: "SFTPMounter", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "删除配置失败：\(res.combinedOutput)"
            ])
        }
        var meta = loadMeta()
        meta.removeValue(forKey: profile.name)
        saveMeta(meta)
    }

    // MARK: Disk & Cache Helpers

    static func directoryBytes(at path: String) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    static func vfsCacheBytes() -> Int64 { directoryBytes(at: vfsCacheDir) }

    static func formatBytes(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt.string(fromByteCount: bytes)
    }

    static func cleanSafeCache(activeMountedNames: Set<String>) -> (freedBytes: Int64, skippedActive: Int) {
        let before = vfsCacheBytes()
        let fm = FileManager.default
        var skipped = 0
        for sub in ["vfs", "vfsMeta"] {
            let dir = "\(vfsCacheDir)/\(sub)"
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items {
                if activeMountedNames.contains(item) {
                    if sub == "vfs" { skipped += 1 }
                    continue
                }
                try? fm.removeItem(atPath: "\(dir)/\(item)")
            }
        }
        let after = vfsCacheBytes()
        return (max(0, before - after), skipped)
    }

    static func simplifyRcloneError(_ raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if raw.contains("unable to authenticate") || raw.contains("no supported methods remain") {
            return "认证失败，请检查用户名、密码或 SSH 密钥是否正确。"
        }
        if raw.contains("connection refused") {
            return "连接被拒绝，请检查远端 IP 和 SSH 端口（默认 22）是否开启。"
        }
        if raw.contains("no route to host") || raw.contains("i/o timeout") || raw.contains("network is unreachable") {
            return "无法连接到目标主机，请检查局域网 IP 是否在线。"
        }
        if raw.contains("directory not found") || raw.contains("does not exist") {
            return "远端路径不存在，请检查填写的远端目录。"
        }
        return lines.last ?? raw
    }

    static func relativeTimeString(_ date: Date?) -> String {
        guard let date else { return "尚未连接" }
        let delta = Date().timeIntervalSince(date)
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(Int(delta / 60)) 分钟前" }
        let cal = Calendar.current
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        if cal.isDateInToday(date) { return "今天 \(tf.string(from: date))" }
        if cal.isDateInYesterday(date) { return "昨天 \(tf.string(from: date))" }
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df.string(from: date)
    }
}

// MARK: - ViewModel

@MainActor
final class AppViewModel: ObservableObject {
    @Published var profiles: [SFTPProfile] = []
    @Published var isBusy = false
    @Published var busyMessage = ""
    @Published var statusMessage: String?
    @Published var statusIsError = false
    @Published var forceUnmountTarget: SFTPProfile?
    @Published var failedLogPath: String?
    @Published var cacheSizeText = "计算中..."
    @Published var disconnectBannerText: String?

    // Sync directory picker sheet state
    @Published var syncSheetProfile: SFTPProfile?
    @Published var syncSheetRemotePath = ""
    @Published var syncSheetIgnores = RcloneService.defaultSyncIgnores
    @Published var syncSheetIncludeVCS = true
    @Published var syncSheetCandidateDirs: [String] = []
    @Published var syncSheetLoadingDirs = false

    // Confirm deleting local sync copy
    @Published var confirmDeleteLocalCopyProfile: SFTPProfile?

    // Form state
    @Published var formName = ""
    @Published var formHost = ""
    @Published var formPort = "22"
    @Published var formUser = ""
    @Published var formPassword = ""
    @Published var formRemotePath = ""
    @Published var formMode: ConnectionMode = .mount
    @Published var showPassword = false
    @Published var editingProfileName: String?

    private var knownHealthyKeys: Set<String> = []
    private var intentionalDisconnects: Set<String> = []
    private var monitorTask: Task<Void, Never>?

    var activeConnectionCount: Int {
        profiles.reduce(0) { acc, p in
            acc + (p.isMounted ? 1 : 0) + (p.isSyncActive ? 1 : 0)
        }
    }

    private var hasSyncInProgress: Bool {
        profiles.contains { $0.isSyncTransferring }
    }

    init() {
        refresh(checkNetwork: true)
        startAdaptiveMonitor()
    }

    deinit {
        monitorTask?.cancel()
    }

    /// Adaptive polling: 1.5s while Mutagen is actively transferring (live progress bar), 8s when steady, 0 work when idle.
    private func startAdaptiveMonitor() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                let fastMode = self?.hasSyncInProgress ?? false
                let intervalNs: UInt64 = fastMode ? 1_500_000_000 : 8_000_000_000
                try? await Task.sleep(nanoseconds: intervalNs)
                guard let self, !Task.isCancelled else { break }
                if !self.isBusy && (!self.knownHealthyKeys.isEmpty || self.hasSyncInProgress) {
                    tick += 1
                    // In fast 1.5s progress mode, only run TCP probes every 5th tick (~7.5s) to stay feather-light
                    let runNetworkProbe = !fastMode || (tick % 5 == 0)
                    self.refresh(checkNetwork: runNetworkProbe, isBackgroundCheck: true)
                }
            }
        }
    }

    func refresh(checkNetwork: Bool = true, isBackgroundCheck: Bool = false) {
        let prevHealthy = knownHealthyKeys
        let expected = intentionalDisconnects

        Task.detached {
            do {
                let list = try RcloneService.listProfiles(checkNetworkHealth: checkNetwork)
                let cacheFormatted = isBackgroundCheck ? nil : RcloneService.formatBytes(RcloneService.vfsCacheBytes())

                var nowHealthy = Set<String>()
                for p in list {
                    if p.isMounted { nowHealthy.insert("mount:\(p.name)") }
                    if p.isSyncHealthy { nowHealthy.insert("sync:\(p.name)") }
                }

                var dropped: [(label: String, reason: String)] = []
                for key in prevHealthy where !nowHealthy.contains(key) && !expected.contains(key) {
                    let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { continue }
                    let kind = parts[0]
                    let name = parts[1]
                    let prof = list.first(where: { $0.name == name })
                    if kind == "mount" {
                        dropped.append(("\(name)（SFTP挂载）", prof?.disconnectReason ?? "挂载连接已断开"))
                    } else {
                        dropped.append(("\(name)（高速同步）", prof?.syncInfo?.lastError ?? "远端同步通道已断开"))
                    }
                }

                if !dropped.isEmpty {
                    let names = dropped.map(\.label).joined(separator: "、")
                    let detail = dropped.count == 1 ? dropped[0].reason : "请打开 SFTP 挂载器查看并手动重新连接"
                    RcloneService.sendSystemNotification(
                        title: "远程连接已断开：\(names)",
                        message: detail
                    )
                }

                let droppedSnapshot = dropped
                let healthySnapshot = nowHealthy
                await MainActor.run {
                    self.profiles = list
                    self.knownHealthyKeys = healthySnapshot
                    self.intentionalDisconnects.subtract(healthySnapshot)
                    if let text = cacheFormatted { self.cacheSizeText = text }

                    if !droppedSnapshot.isEmpty {
                        let names = droppedSnapshot.map(\.label).joined(separator: "、")
                        let reason = droppedSnapshot.count == 1 ? "（\(droppedSnapshot[0].reason)）" : ""
                        self.disconnectBannerText = "\(names) 已断开\(reason)，需要时请在下方手动重新连接。"
                    }
                }
            } catch {
                if !isBackgroundCheck {
                    await MainActor.run {
                        self.showStatus(error.localizedDescription, isError: true)
                    }
                }
            }
        }
    }

    func switchMode(for profile: SFTPProfile, to mode: ConnectionMode) {
        Task.detached {
            RcloneService.setPreferredMode(name: profile.name, mode: mode)
            let updated = (try? RcloneService.listProfiles(checkNetworkHealth: false)) ?? []
            await MainActor.run { self.profiles = updated }
        }
    }

    func loadIntoForm(_ profile: SFTPProfile) {
        editingProfileName = profile.name
        formName = profile.name
        formHost = profile.host
        formPort = profile.port
        formUser = profile.user
        formPassword = ""
        formRemotePath = profile.preferredMode == .sync ? profile.syncRemotePath : profile.remotePath
        formMode = profile.preferredMode
        showStatus("正在编辑「\(profile.name)」，密码留空则保留原凭据。", isError: false)
    }

    func resetForm() {
        editingProfileName = nil
        formName = ""
        formHost = ""
        formPort = "22"
        formUser = ""
        formPassword = ""
        formRemotePath = ""
    }

    func saveAndConnect() {
        var parsedHost = formHost.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedUser = formUser.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedPort = formPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let remotePath = formRemotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = formName.trimmingCharacters(in: .whitespacesAndNewlines)

        if parsedHost.contains("@") {
            let parts = parsedHost.split(separator: "@", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                if parsedUser.isEmpty { parsedUser = parts[0] }
                parsedHost = parts[1]
            }
        }
        if parsedHost.contains(":"), !parsedHost.hasPrefix("[") {
            let parts = parsedHost.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2, Int(parts[1]) != nil {
                parsedHost = parts[0]
                parsedPort = parts[1]
            }
        }

        formHost = parsedHost
        formUser = parsedUser
        if !parsedPort.isEmpty { formPort = parsedPort }

        guard !parsedHost.isEmpty else {
            showStatus("请先填写远端主机 IP 或域名。", isError: true)
            return
        }
        guard !parsedUser.isEmpty else {
            showStatus("请先填写登录用户名。", isError: true)
            return
        }

        let targetName: String
        if let editing = editingProfileName {
            targetName = editing
        } else if !rawName.isEmpty {
            targetName = RcloneService.sanitizeName(rawName)
        } else {
            let suggested = parsedUser == "root" ? parsedHost : parsedUser
            targetName = RcloneService.sanitizeName(suggested)
        }

        let resolvedHost = parsedHost
        let resolvedUser = parsedUser
        let resolvedPort = parsedPort.isEmpty ? "22" : parsedPort
        let resolvedPassword = formPassword
        let chosenMode = formMode
        let isEditing = editingProfileName != nil

        intentionalDisconnects.insert("\(chosenMode.rawValue):\(targetName)")
        runBusy(
            chosenMode == .mount
                ? "正在连接 \(resolvedUser)@\(resolvedHost) 并挂载..."
                : "正在保存配置并准备高速同步...",
            logName: targetName
        ) {
            let profile = try RcloneService.saveProfile(
                name: targetName,
                host: resolvedHost,
                port: resolvedPort,
                user: resolvedUser,
                password: resolvedPassword,
                remotePath: remotePath,
                preferredMode: chosenMode,
                isEditingExisting: isEditing
            )

            if chosenMode == .mount {
                if profile.mountState != .unmounted {
                    try RcloneService.unmount(profile: profile, force: profile.isMountDisconnected)
                }
                try RcloneService.mount(profile: profile)
                let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
                let cacheText = RcloneService.formatBytes(RcloneService.vfsCacheBytes())
                await MainActor.run {
                    self.applyUpdatedList(updated, cacheText: cacheText)
                    self.intentionalDisconnects.remove("mount:\(targetName)")
                    self.disconnectBannerText = nil
                    self.resetForm()
                    self.showStatus("已挂载到 \(profile.mountPath)", isError: false)
                }
            } else {
                if remotePath.isEmpty {
                    let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
                    await MainActor.run {
                        self.profiles = updated
                        self.resetForm()
                        self.openSyncConfigSheet(for: profile)
                        self.showStatus("配置已保存，请选择要同步的远端项目目录。", isError: false)
                    }
                } else {
                    try RcloneService.startSync(
                        profile: profile,
                        remotePath: remotePath,
                        ignores: profile.syncIgnores,
                        includeVCS: profile.syncIncludeVCS
                    )
                    let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
                    await MainActor.run {
                        self.applyUpdatedList(updated)
                        self.intentionalDisconnects.remove("sync:\(targetName)")
                        self.disconnectBannerText = nil
                        self.resetForm()
                        self.showStatus("已启动高速本地同步：\(profile.syncLocalPath) ⇄ \(remotePath)", isError: false)
                    }
                }
            }
        }
    }

    func mount(_ profile: SFTPProfile) {
        let label = profile.isMountDisconnected ? "正在清理并重新挂载 \(profile.name)..." : "正在挂载 \(profile.name)..."
        intentionalDisconnects.insert("mount:\(profile.name)")
        runBusy(label, logName: profile.name) {
            try RcloneService.mount(profile: profile)
            let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
            let cacheText = RcloneService.formatBytes(RcloneService.vfsCacheBytes())
            await MainActor.run {
                self.applyUpdatedList(updated, cacheText: cacheText)
                self.intentionalDisconnects.remove("mount:\(profile.name)")
                if updated.allSatisfy({ !$0.hasAnyDisconnectAlert }) { self.disconnectBannerText = nil }
                self.showStatus("已挂载到 \(profile.mountPath)", isError: false)
            }
        }
    }

    func unmount(_ profile: SFTPProfile, force: Bool = false) {
        forceUnmountTarget = nil
        intentionalDisconnects.insert("mount:\(profile.name)")
        runBusy(force ? "正在强制卸载 \(profile.name)..." : "正在卸载 \(profile.name)...") {
            do {
                try RcloneService.unmount(profile: profile, force: force)
                let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
                let cacheText = RcloneService.formatBytes(RcloneService.vfsCacheBytes())
                await MainActor.run {
                    self.applyUpdatedList(updated, cacheText: cacheText)
                    if updated.allSatisfy({ !$0.hasAnyDisconnectAlert }) { self.disconnectBannerText = nil }
                    self.showStatus("已卸载 \(profile.name)（关联进程已彻底回收）", isError: false)
                }
            } catch {
                await MainActor.run {
                    if !force {
                        self.forceUnmountTarget = profile
                        self.showStatus("卸载失败（有终端或访达正占用目录）：关闭占用后重试，或点右侧「强制卸载」。", isError: true)
                    } else {
                        self.showStatus("强制卸载失败：\(error.localizedDescription)", isError: true)
                    }
                }
            }
        }
    }

    // MARK: High-Speed Sync Actions

    func openSyncConfigSheet(for profile: SFTPProfile) {
        syncSheetProfile = profile
        syncSheetRemotePath = profile.syncRemotePath
        syncSheetIgnores = profile.syncIgnores
        syncSheetIncludeVCS = profile.syncIncludeVCS
        syncSheetCandidateDirs = []
        syncSheetLoadingDirs = true
        let name = profile.name
        Task.detached {
            let dirs = (try? RcloneService.listRemoteTopDirectories(profileName: name)) ?? []
            await MainActor.run {
                if self.syncSheetProfile?.name == name {
                    self.syncSheetCandidateDirs = dirs
                    self.syncSheetLoadingDirs = false
                }
            }
        }
    }

    func appendHeavyAssetIgnores() {
        let existing = Set(syncSheetIgnores.components(separatedBy: CharacterSet(charactersIn: ",\n")).map { $0.trimmingCharacters(in: .whitespaces) })
        let extras = RcloneService.heavyAssetIgnores
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !existing.contains($0) }
        guard !extras.isEmpty else { return }
        let sep = syncSheetIgnores.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : ", "
        syncSheetIgnores += sep + extras.joined(separator: ", ")
    }

    func startSyncQuickOrPrompt(_ profile: SFTPProfile) {
        if profile.syncRemotePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            openSyncConfigSheet(for: profile)
        } else {
            startSync(profile: profile, remotePath: profile.syncRemotePath, ignores: profile.syncIgnores, includeVCS: profile.syncIncludeVCS)
        }
    }

    func confirmSyncSheet() {
        guard let profile = syncSheetProfile else { return }
        let path = syncSheetRemotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let ignores = syncSheetIgnores
        let includeVCS = syncSheetIncludeVCS
        guard !path.isEmpty else {
            showStatus("请先选择或填写要同步的远端项目目录。", isError: true)
            return
        }
        syncSheetProfile = nil
        startSync(profile: profile, remotePath: path, ignores: ignores, includeVCS: includeVCS)
    }

    func startSync(profile: SFTPProfile, remotePath: String, ignores: String, includeVCS: Bool) {
        intentionalDisconnects.insert("sync:\(profile.name)")
        runBusy("正在建立 \(profile.name) 高速双向同步（zstd 压缩）...") {
            try RcloneService.startSync(profile: profile, remotePath: remotePath, ignores: ignores, includeVCS: includeVCS)
            let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
            await MainActor.run {
                self.applyUpdatedList(updated)
                self.intentionalDisconnects.remove("sync:\(profile.name)")
                if updated.allSatisfy({ !$0.hasAnyDisconnectAlert }) { self.disconnectBannerText = nil }
                self.showStatus("高速同步已启动：\(profile.syncLocalPath) ⇄ \(remotePath)", isError: false)
            }
        }
    }

    func flushSync(_ profile: SFTPProfile) {
        Task.detached {
            do {
                try RcloneService.flushSync(profile: profile)
                let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
                await MainActor.run {
                    self.applyUpdatedList(updated)
                    self.showStatus("已触发 \(profile.name) 即时同步检查（后台进行，不阻塞界面）。", isError: false)
                }
            } catch {
                await MainActor.run {
                    self.showStatus(error.localizedDescription, isError: true)
                }
            }
        }
    }

    func stopSync(_ profile: SFTPProfile) {
        intentionalDisconnects.insert("sync:\(profile.name)")
        runBusy("正在停止 \(profile.name) 高速同步...") {
            try RcloneService.stopSync(profile: profile)
            let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
            await MainActor.run {
                self.applyUpdatedList(updated)
                if updated.allSatisfy({ !$0.hasAnyDisconnectAlert }) { self.disconnectBannerText = nil }
                self.showStatus("已停止 \(profile.name) 同步（本地副本保留在 \(profile.syncLocalPath)）。", isError: false)
            }
        }
    }

    func deleteLocalSyncCopy(_ profile: SFTPProfile) {
        runBusy("正在清理本地副本 \(profile.syncLocalPath)...") {
            try RcloneService.deleteLocalSyncCopy(profile: profile)
            let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
            await MainActor.run {
                self.applyUpdatedList(updated)
                self.showStatus("已清理本地副本 \(profile.syncLocalPath)（远端主机文件不受影响）。", isError: false)
            }
        }
    }

    func disconnectAll() {
        let targets = profiles.filter { $0.mountState != .unmounted || $0.isSyncActive }
        guard !targets.isEmpty else { return }
        for p in targets {
            intentionalDisconnects.insert("mount:\(p.name)")
            intentionalDisconnects.insert("sync:\(p.name)")
        }
        runBusy("正在断开全部 \(targets.count) 台主机...") {
            var failed: [String] = []
            for p in targets {
                if p.mountState != .unmounted {
                    do { try RcloneService.unmount(profile: p, force: p.isMountDisconnected) }
                    catch { failed.append("\(p.name)挂载") }
                }
                if p.isSyncActive {
                    do { try RcloneService.stopSync(profile: p) }
                    catch { failed.append("\(p.name)同步") }
                }
            }
            let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
            let cacheText = RcloneService.formatBytes(RcloneService.vfsCacheBytes())
            let failedList = failed
            await MainActor.run {
                self.applyUpdatedList(updated, cacheText: cacheText)
                self.disconnectBannerText = nil
                if failedList.isEmpty {
                    self.showStatus("已断开全部连接并释放后台进程。", isError: false)
                } else {
                    self.showStatus("以下项目未能断开：\(failedList.joined(separator: "、"))。", isError: true)
                }
            }
        }
    }

    func delete(_ profile: SFTPProfile) {
        intentionalDisconnects.insert("mount:\(profile.name)")
        intentionalDisconnects.insert("sync:\(profile.name)")
        runBusy("正在移除 \(profile.name)...") {
            try RcloneService.deleteProfile(profile)
            let updated = try RcloneService.listProfiles(checkNetworkHealth: false)
            await MainActor.run {
                self.applyUpdatedList(updated)
                if self.editingProfileName == profile.name { self.resetForm() }
                self.showStatus("已删除连接「\(profile.name)」", isError: false)
            }
        }
    }

    func cleanCache() {
        let activeNames = Set(profiles.filter { $0.isMounted }.map { $0.name })
        runBusy("正在清理空闲挂载缓存...") {
            let result = RcloneService.cleanSafeCache(activeMountedNames: activeNames)
            let remainText = RcloneService.formatBytes(RcloneService.vfsCacheBytes())
            let freedText = RcloneService.formatBytes(result.freedBytes)
            await MainActor.run {
                self.cacheSizeText = remainText
                if result.freedBytes > 0 {
                    self.showStatus("已清理空闲缓存 \(freedText)（已挂载主机缓存已安全跳过）。", isError: false)
                } else if result.skippedActive > 0 {
                    self.showStatus("没有可清理的空闲缓存；如需清空 \(remainText)，请先卸载对应主机再清理。", isError: false)
                } else {
                    self.showStatus("缓存目录已经是干净的。", isError: false)
                }
            }
        }
    }

    func openInFinder(path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func openInTerminal(path: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-a", "Terminal", path]
        try? task.run()
    }

    func copyPath(_ path: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(path, forType: .string)
        showStatus("已复制路径：\(path)", isError: false)
    }

    func openLogFile(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    private func applyUpdatedList(_ list: [SFTPProfile], cacheText: String? = nil) {
        self.profiles = list
        var healthy = Set<String>()
        for p in list {
            if p.isMounted { healthy.insert("mount:\(p.name)") }
            if p.isSyncHealthy { healthy.insert("sync:\(p.name)") }
        }
        self.knownHealthyKeys = healthy
        if let text = cacheText { self.cacheSizeText = text }
    }

    private func runBusy(_ message: String, logName: String? = nil, work: @escaping @Sendable () async throws -> Void) {
        isBusy = true
        busyMessage = message
        forceUnmountTarget = nil
        failedLogPath = nil
        let candidateLog = logName.map { RcloneService.logFilePath(for: $0) }
        Task.detached {
            do {
                try await work()
            } catch {
                await MainActor.run {
                    self.showStatus(error.localizedDescription, isError: true)
                    if let path = candidateLog, FileManager.default.fileExists(atPath: path) {
                        self.failedLogPath = path
                    }
                }
            }
            await MainActor.run {
                self.isBusy = false
                self.busyMessage = ""
            }
        }
    }

    func showStatus(_ msg: String, isError: Bool) {
        statusMessage = msg
        statusIsError = isError
    }
}

// MARK: - Views

struct ContentView: View {
    @StateObject private var vm = AppViewModel()

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            if let alertText = vm.disconnectBannerText {
                disconnectBanner(alertText)
            }
            Divider()
            HSplitView {
                savedListPane
                    .frame(minWidth: 400, idealWidth: 440)
                formPane
                    .frame(minWidth: 330, idealWidth: 360)
            }
            Divider()
            footerStatusBar
        }
        .frame(minWidth: 780, minHeight: 550)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !vm.isBusy { vm.refresh(checkNetwork: true) }
        }
        .sheet(item: $vm.syncSheetProfile) { profile in
            syncConfigSheet(profile)
        }
        .alert("清理本地同步副本？", isPresented: Binding(
            get: { vm.confirmDeleteLocalCopyProfile != nil },
            set: { if !$0 { vm.confirmDeleteLocalCopyProfile = nil } }
        )) {
            Button("取消", role: .cancel) { vm.confirmDeleteLocalCopyProfile = nil }
            Button("确认删除本地副本", role: .destructive) {
                if let target = vm.confirmDeleteLocalCopyProfile {
                    vm.confirmDeleteLocalCopyProfile = nil
                    vm.deleteLocalSyncCopy(target)
                }
            }
        } message: {
            if let target = vm.confirmDeleteLocalCopyProfile {
                Text("将删除 Mac 本地的 \(target.syncLocalPath) 以释放磁盘空间。远端主机上的文件完全不受影响。")
            }
        }
    }

    private func disconnectBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(.orange)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
            Button {
                vm.disconnectBannerText = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.14))
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive.connected.to.line.below.fill")
                .font(.system(size: 22))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("SFTP 挂载器")
                    .font(.headline)
                Text("双模式自由切换：SFTP 直接挂载（~/mnt/）或 Mutagen 毫秒级本地同步（~/sync/）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if vm.isBusy {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(vm.busyMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else if vm.activeConnectionCount >= 2 {
                Button {
                    vm.disconnectAll()
                } label: {
                    Label("全部断开", systemImage: "eject")
                }
            }
            Button {
                vm.refresh(checkNetwork: true)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("刷新实时连接状态")
            .disabled(vm.isBusy)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var savedListPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("连接历史与已保存主机（\(vm.profiles.count)）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    vm.resetForm()
                } label: {
                    Label("新建", systemImage: "plus")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            if vm.profiles.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "network")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("还没有历史连接记录")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("在右侧填写 IP、用户名和密码即可自动记住并连接")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(vm.profiles) { profile in
                            profileCard(profile)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    private func profileCard(_ profile: SFTPProfile) -> some View {
        let mode = profile.preferredMode
        let isModeActive = mode == .mount ? profile.isMounted : profile.isSyncHealthy
        let isModeBroken = mode == .mount ? profile.isMountDisconnected : profile.isSyncDisconnected
        let isModeConflict = mode == .sync && profile.syncInfo?.state == .conflict

        let dotColor: Color = isModeBroken ? .orange : (isModeConflict ? .yellow : (isModeActive ? (mode == .sync ? .blue : .green) : .gray.opacity(0.45)))
        let badgeText: String = {
            if mode == .mount {
                if profile.isMounted { return "SFTP 已挂载" }
                if profile.isMountDisconnected { return "挂载已断开" }
                return "未挂载"
            } else {
                if let info = profile.syncInfo { return info.statusText }
                return "未启动同步"
            }
        }()

        let activePath = mode == .mount ? profile.mountPath : profile.syncLocalPath
        let borderColor: Color = isModeBroken
            ? .orange.opacity(0.55)
            : (isModeActive ? dotColor.opacity(0.4) : .secondary.opacity(0.18))

        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 9, height: 9)
                Text(profile.name)
                    .font(.headline)
                Text(badgeText)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(dotColor.opacity(0.16))
                    .foregroundStyle((!isModeActive && !isModeBroken && !isModeConflict) ? Color.secondary : dotColor)
                    .clipShape(Capsule())

                if mode == .mount && profile.isSyncActive {
                    Text("同步中")
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.blue.opacity(0.14))
                        .foregroundStyle(.blue)
                        .clipShape(Capsule())
                } else if mode == .sync && profile.isMounted {
                    Text("已挂载")
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.green.opacity(0.14))
                        .foregroundStyle(.green)
                        .clipShape(Capsule())
                }

                Spacer()

                Button {
                    vm.loadIntoForm(profile)
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help("编辑此连接")
                .disabled(vm.isBusy)

                Button {
                    vm.delete(profile)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red.opacity(0.8))
                }
                .buttonStyle(.borderless)
                .help("删除此连接")
                .disabled(vm.isBusy)
            }

            Picker("", selection: Binding(
                get: { profile.preferredMode },
                set: { vm.switchMode(for: profile, to: $0) }
            )) {
                Text("SFTP 挂载").tag(ConnectionMode.mount)
                Text("高速本地同步（Agent推荐）").tag(ConnectionMode.sync)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .disabled(vm.isBusy)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    let displayRemote = mode == .mount
                        ? (profile.remotePath.isEmpty ? "~" : profile.remotePath)
                        : (profile.syncRemotePath.isEmpty ? "未选择项目目录" : profile.syncRemotePath)
                    Text("\(profile.user)@\(profile.host)\(profile.port == "22" ? "" : ":\(profile.port)") : \(displayRemote)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Spacer()
                    Text("\(RcloneService.relativeTimeString(profile.lastConnectedAt))\(profile.connectCount > 0 ? " · \(profile.connectCount)次" : "")")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Text("本地路径：\(activePath)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if mode == .sync, let info = profile.syncInfo {
                    if let prog = info.progress, info.state == .syncing {
                        VStack(alignment: .leading, spacing: 3) {
                            ProgressView(value: prog.fraction)
                                .progressViewStyle(.linear)
                                .tint(.blue)
                            HStack {
                                Text("\(prog.receivedFiles)/\(prog.expectedFiles) 文件 · \(RcloneService.formatBytes(prog.receivedBytes)) / \(RcloneService.formatBytes(prog.expectedBytes)) (\(Int(prog.fraction * 100))%)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.blue)
                                Spacer()
                                if !prog.currentFile.isEmpty {
                                    Text(prog.currentFile)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: 130, alignment: .trailing)
                                }
                            }
                        }
                        .padding(.top, 2)
                    } else if info.filesCount > 0 {
                        Text("已同步 \(info.filesCount) 个文件 · \(RcloneService.formatBytes(info.totalBytes)) · 本地 SSD 零延迟")
                            .font(.caption2)
                            .foregroundStyle(.blue.opacity(0.85))
                    }
                }

                if mode == .mount, let reason = profile.disconnectReason {
                    Text("异常提示：\(reason)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                } else if mode == .sync, let err = profile.syncInfo?.lastError, profile.isSyncDisconnected {
                    Text("异常提示：\(err)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            if mode == .mount {
                mountActionRow(profile)
            } else {
                syncActionRow(profile)
            }
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(borderColor, lineWidth: 1)
        )
    }

    private func mountActionRow(_ profile: SFTPProfile) -> some View {
        HStack(spacing: 8) {
            if profile.isMounted {
                Button {
                    vm.openInTerminal(path: profile.mountPath)
                } label: {
                    Label("终端", systemImage: "terminal")
                }
                .controlSize(.small)

                Button {
                    vm.openInFinder(path: profile.mountPath)
                } label: {
                    Label("访达", systemImage: "folder")
                }
                .controlSize(.small)

                Button {
                    vm.copyPath(profile.mountPath)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .controlSize(.small)
                .help("复制本地挂载路径")

                Spacer()

                Button("卸载") {
                    vm.unmount(profile)
                }
                .controlSize(.small)
                .disabled(vm.isBusy)
            } else {
                Button {
                    vm.mount(profile)
                } label: {
                    Label(profile.isMountDisconnected ? "重新挂载" : "一键挂载", systemImage: profile.isMountDisconnected ? "arrow.triangle.2.circlepath" : "externaldrive.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(profile.isMountDisconnected ? .orange : .accentColor)
                .controlSize(.small)
                .disabled(vm.isBusy)

                if profile.isMountDisconnected {
                    Button("清理残留挂载") {
                        vm.unmount(profile, force: true)
                    }
                    .controlSize(.small)
                    .disabled(vm.isBusy)
                }
                Spacer()
            }
        }
    }

    private func syncActionRow(_ profile: SFTPProfile) -> some View {
        HStack(spacing: 8) {
            if profile.isSyncActive {
                Button {
                    vm.openInTerminal(path: profile.syncLocalPath)
                } label: {
                    Label("终端", systemImage: "terminal")
                }
                .controlSize(.small)

                Button {
                    vm.openInFinder(path: profile.syncLocalPath)
                } label: {
                    Label("访达", systemImage: "folder")
                }
                .controlSize(.small)

                Button {
                    vm.copyPath(profile.syncLocalPath)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .controlSize(.small)
                .help("复制本地同步目录路径")

                if profile.isSyncDisconnected {
                    Button {
                        vm.startSyncQuickOrPrompt(profile)
                    } label: {
                        Label("重新连接", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(vm.isBusy)
                } else {
                    Button {
                        vm.flushSync(profile)
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .controlSize(.small)
                    .help("立即触发一次非阻塞双向同步")
                    .disabled(vm.isBusy)
                }

                Spacer()

                Button("停止同步") {
                    vm.stopSync(profile)
                }
                .controlSize(.small)
                .disabled(vm.isBusy)
            } else {
                Button {
                    vm.startSyncQuickOrPrompt(profile)
                } label: {
                    Label("启动高速同步", systemImage: "bolt.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(vm.isBusy)

                Button("选目录") {
                    vm.openSyncConfigSheet(for: profile)
                }
                .controlSize(.small)
                .disabled(vm.isBusy)

                if FileManager.default.fileExists(atPath: profile.syncLocalPath) {
                    Button {
                        vm.openInTerminal(path: profile.syncLocalPath)
                    } label: {
                        Image(systemName: "terminal")
                    }
                    .controlSize(.small)
                    .help("打开已保留的本地同步目录")

                    Spacer()

                    Button("删本地副本") {
                        vm.confirmDeleteLocalCopyProfile = profile
                    }
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
                    .disabled(vm.isBusy)
                    .help("仅删除 Mac 本地副本释放空间，不影响远端主机")
                } else {
                    Spacer()
                }
            }
        }
    }

    private func syncConfigSheet(_ profile: SFTPProfile) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "bolt.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("配置「\(profile.name)」高速本地同步")
                        .font(.headline)
                    Text("同步到本地真实目录 \(profile.syncLocalPath)，本机 Agent 读写 0 卡顿")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("选择远端项目目录（推荐仅同步代码工程，避免整个主目录）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                if vm.syncSheetLoadingDirs {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在读取远端目录列表...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if !vm.syncSheetCandidateDirs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(vm.syncSheetCandidateDirs, id: \.self) { dir in
                                Button(dir) {
                                    vm.syncSheetRemotePath = dir
                                }
                                .buttonStyle(.bordered)
                                .tint(vm.syncSheetRemotePath == dir ? .blue : .secondary)
                                .controlSize(.small)
                            }
                        }
                    }
                }

                TextField("例如 my_workspace 或 /home/ubuntu/project", text: $vm.syncSheetRemotePath)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("忽略规则（逗号分隔）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("+ 忽略 3D模型/权重/视频") {
                        vm.appendHeavyAssetIgnores()
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                }
                TextEditor(text: $vm.syncSheetIgnores)
                    .font(.caption.monospaced())
                    .frame(height: 62)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                Toggle("同步 .git 目录（关闭可显著提速首次同步并节省磁盘空间）", isOn: $vm.syncSheetIncludeVCS)
                    .font(.caption)
            }

            Text("已启用 zstandard 局域网高速压缩与 accelerated 增量扫描；首次启动会自动配置 SSH 公钥免密。")
                .font(.caption2)
                .foregroundStyle(.tertiary)

            HStack {
                Spacer()
                Button("取消") {
                    vm.syncSheetProfile = nil
                }
                .keyboardShortcut(.cancelAction)

                Button("开始高速同步") {
                    vm.confirmSyncSheet()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(vm.syncSheetRemotePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    private var formPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text(vm.editingProfileName == nil ? "新建 / 快速连接" : "编辑连接：\(vm.editingProfileName!)")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if vm.editingProfileName != nil {
                        Button("取消编辑") {
                            vm.resetForm()
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("默认连接模式")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: $vm.formMode) {
                        Text("SFTP 挂载").tag(ConnectionMode.mount)
                        Text("高速本地同步").tag(ConnectionMode.sync)
                    }
                    .pickerStyle(.segmented)
                    Text(vm.formMode == .mount
                         ? "零拷贝挂载到 ~/mnt/，适合浏览大文件或临时改脚本。"
                         : "毫秒级双向同步到 ~/sync/，本机 Agent 搜/改代码 100% 本地 SSD 速度且绝不卡死。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("局域网 IP / 主机（支持粘贴 user@ip:port）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("例如 sftp.example.com", text: $vm.formHost)
                                .textFieldStyle(.roundedBorder)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("端口")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("22", text: $vm.formPort)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 60)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("登录用户名")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("例如 ubuntu", text: $vm.formUser)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(vm.editingProfileName == nil ? "登录密码（留空尝试 SSH 密钥）" : "登录密码（留空保留原密码）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !vm.formUser.isEmpty {
                                Button("同用户名") {
                                    vm.formPassword = vm.formUser
                                }
                                .font(.caption2)
                                .buttonStyle(.borderless)
                            }
                        }
                        HStack(spacing: 6) {
                            if vm.showPassword {
                                TextField("输入密码", text: $vm.formPassword)
                                    .textFieldStyle(.roundedBorder)
                            } else {
                                SecureField("输入密码", text: $vm.formPassword)
                                    .textFieldStyle(.roundedBorder)
                            }
                            Button {
                                vm.showPassword.toggle()
                            } label: {
                                Image(systemName: vm.showPassword ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.borderless)
                            .help(vm.showPassword ? "隐藏密码" : "显示密码")
                        }
                    }

                    Divider().padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(vm.formMode == .mount ? "远端目录（选填，留空挂载用户主目录）" : "远端项目目录（留空则弹窗点选）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(vm.formMode == .mount ? "例如 my_workspace 或 /" : "例如 my_workspace", text: $vm.formRemotePath)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("本地名称（选填，默认按用户名命名）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("挂载到 ~/mnt/名称 或同步到 ~/sync/名称", text: $vm.formName)
                            .textFieldStyle(.roundedBorder)
                            .disabled(vm.editingProfileName != nil)
                    }
                }

                Button {
                    vm.saveAndConnect()
                } label: {
                    HStack {
                        Spacer()
                        Label(
                            vm.editingProfileName == nil
                                ? (vm.formMode == .mount ? "保存并立即挂载" : "保存并启动高速同步")
                                : (vm.formMode == .mount ? "更新并重新挂载" : "更新并启动高速同步"),
                            systemImage: vm.formMode == .mount ? "externaldrive.badge.plus" : "bolt.horizontal.circle.fill"
                        )
                        .font(.body.weight(.medium))
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(vm.isBusy)
                .keyboardShortcut(.return, modifiers: [.command])

                Text("纯内核级监测（零多余子进程），自动回收孤儿进程；仅手动连接，断线发系统通知。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
    }

    private var footerStatusBar: some View {
        HStack(spacing: 8) {
            if let msg = vm.statusMessage {
                Image(systemName: vm.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(vm.statusIsError ? .orange : .green)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(vm.statusIsError ? .primary : .secondary)
                    .lineLimit(2)
            } else {
                Text("挂载：~/mnt/  ·  同步：~/sync/")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let logPath = vm.failedLogPath {
                Button("查看日志") {
                    vm.openLogFile(logPath)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
            if let target = vm.forceUnmountTarget {
                Button("强制卸载") {
                    vm.unmount(target, force: true)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
            HStack(spacing: 4) {
                Text("挂载缓存：\(vm.cacheSizeText)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("清理") {
                    vm.cleanCache()
                }
                .controlSize(.mini)
                .buttonStyle(.borderless)
                .disabled(vm.isBusy)
                .help("安全清理已卸载主机的遗留本地挂载缓存")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - App Entry

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct SFTPMounterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup("SFTP 挂载器") {
            ContentView()
        }
        .defaultSize(width: 820, height: 560)
    }
}
