import HeyGendaKit
import Foundation

// Task files and the space's plan (AL1-SPEC-0014 T18; shared lists spec V2.1 §3.9). The plan is read from
// `GET /v1/task-files/limits` whenever the account or the space changes, with or without Cloud Sync (a Free space
// cannot sync, and its tasks must not offer files the server would refuse). `unavailable` and `recovery` hide every way
// to add a file and show the same neutral note; files already on a task stay openable (and downloadable in recovery).
// Without an account, files stay on this device as before. Same behaviour as Windows `23caa5b` and Android `36a2f97`.

public extension AppModel {
    /// Whether files can be added to tasks here.
    var canAddFiles: Bool { fileLimits.access.canAdd }

    /// Asks the server what the space's plan allows. A failure keeps the last answer known for this space (or the
    /// signed-in defaults); the server still refuses what the plan does not include.
    func refreshFileLimits() async {
        guard api.signedIn, let tenant = api.session?.tenantId else {
            fileLimits = api.signedIn ? .signedInDefault : .local
            return
        }
        if fileLimits.access == .local { fileLimits = cachedFileLimits() }
        guard let fresh = try? await api.taskFileLimits(tenant: tenant), api.session?.tenantId == tenant else { return }
        fileLimits = fresh
        if let data = try? JSONEncoder().encode(fresh) { prefs.set(data, forKey: Self.fileLimitsKey(tenant)) }
    }

    /// Adds files to a task within the plan and limits; each refusal is said plainly and nothing else changes.
    func attachFiles(_ files: [(data: Data, name: String)], to taskId: String) {
        for file in files {
            attempt { _ = try workspace.attach(file.data, fileName: file.name, to: taskId, limits: fileLimits) }
        }
    }

    internal func cachedFileLimits() -> TaskFileLimits {
        guard api.signedIn else { return .local }
        guard let tenant = api.session?.tenantId, let data = prefs.data(forKey: Self.fileLimitsKey(tenant)),
              let known = try? JSONDecoder().decode(TaskFileLimits.self, from: data) else { return .signedInDefault }
        return known
    }

    internal static func fileLimitsKey(_ tenant: String) -> String { "taskFileLimits." + tenant }
}
