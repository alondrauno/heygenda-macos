import Foundation

/// What the open space's plan allows for task attachments (shared lists spec V2.1 §3.9; AL1-SPEC-0014 T18), from
/// `GET /v1/task-files/limits`. The server decides and refuses uploads either way; this shapes the UI. `local`: no
/// account, files stay on this device as before. Same rules as Windows `AttachmentAccess` and Android.
public enum AttachmentAccess: String, Sendable, Codable, Equatable {
    case local, available, recovery, unavailable

    /// Shown where files would be added when the plan has none (the same words as the Web, Windows and Android apps).
    public static let planNote = "Attachments are part of Personal and Friends & Family. Your tasks and lists are not affected."

    /// Files can be added without an account and on a plan with attachments; recovery keeps existing files only.
    public var canAdd: Bool { self == .local || self == .available }

    /// Files added on another device can be downloaded (a paid plan, or the read-only recovery period).
    public var canDownload: Bool { self == .available || self == .recovery }

    /// The `attachments` value of the limits answer; nil when absent or unknown.
    public static func parse(_ value: String?) -> AttachmentAccess? {
        switch value {
        case "available": return .available
        case "recovery": return .recovery
        case "unavailable": return .unavailable
        default: return nil
        }
    }
}

/// The task-file limits of a space (`GET /v1/task-files/limits`), or the local defaults without an account.
public struct TaskFileLimits: Sendable, Codable, Equatable {
    public var access: AttachmentAccess
    /// Largest file accepted.
    public var maxFileBytes: Int
    /// Files per task; nil = no limit (local files without an account, as before).
    public var maxPerTask: Int?
    /// Task-file storage of the space (0 = unlimited) and what is used.
    public var quotaBytes: Int64
    public var spaceUsedBytes: Int64

    public init(access: AttachmentAccess, maxFileBytes: Int = FileSniffer.maxTaskFileBytes, maxPerTask: Int? = nil,
                quotaBytes: Int64 = 0, spaceUsedBytes: Int64 = 0) {
        self.access = access; self.maxFileBytes = maxFileBytes; self.maxPerTask = maxPerTask
        self.quotaBytes = quotaBytes; self.spaceUsedBytes = spaceUsedBytes
    }

    /// No account: local files work as they always did.
    public static let local = TaskFileLimits(access: .local)

    /// Defaults while signed in and the server's answer is not known yet (product defaults, spec §7.3): files can be
    /// added; the server still refuses what its plan does not allow.
    public static let signedInDefault = TaskFileLimits(access: .available, maxPerTask: 10)

    /// Reads the server's answer; unknown or missing values keep the signed-in defaults.
    public init(json: JSONObject) {
        let d = TaskFileLimits.signedInDefault
        access = AttachmentAccess.parse(json.string("attachments")) ?? d.access
        maxFileBytes = json.int("max_file_bytes").flatMap { $0 > 0 ? Int($0) : nil } ?? d.maxFileBytes
        maxPerTask = json.int("max_per_task").flatMap { $0 > 0 ? Int($0) : nil } ?? d.maxPerTask
        quotaBytes = max(0, json.int("quota_bytes") ?? 0)
        spaceUsedBytes = max(0, json.int("space_used_bytes") ?? 0)
    }

    /// Why a file of `bytes` cannot be added to a task that has `existing` files, or nil when it can.
    public func refusal(bytes: Int, existing: Int, fileName: String) -> String? {
        if !access.canAdd { return AttachmentAccess.planNote }
        if let maxPerTask, existing >= maxPerTask { return "A task can have at most \(maxPerTask) files. \(fileName) was not attached." }
        if bytes > maxFileBytes { return "\(fileName) is larger than \(Format.bytes(Int64(maxFileBytes))), the most a file can be." }
        if quotaBytes > 0, spaceUsedBytes + Int64(bytes) > quotaBytes {
            return "There is no room left for files in this space (\(Format.bytes(quotaBytes))). \(fileName) was not attached."
        }
        return nil
    }
}

public extension APIClient {
    /// The space's task-file limits and whether its plan includes attachments (any member may ask).
    func taskFileLimits(tenant: String) async throws -> TaskFileLimits {
        TaskFileLimits(json: try await call("GET", "/v1/task-files/limits", tenant: tenant))
    }
}
