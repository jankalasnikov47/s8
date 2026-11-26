import Foundation
import Darwin

/// A `claude` process the shim started, and the account it started on.
public struct RunningSession: Codable, Equatable, Sendable {
    public let pid: Int32
    public let profileId: String
    public let startedAt: Date
    /// Started in a pinned project: it stays on that account after a switch and a restart.
    public var isPinned: Bool = false
    /// The folder it started in (launchers since the handoff; older notes have none).
    public var cwd: String? = nil
}

/// Reads the notes the shim leaves in `~/.config/csub/sessions/<pid>`.
///
/// A running session keeps the account it started with, so after a switch these notes are
/// the only way to tell the user which sessions have not moved yet.
public enum SessionRegistry {
    /// Lists live sessions and deletes the notes of processes that have exited.
    public static func running(paths: CSubPaths = .live()) -> [RunningSession] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: paths.sessionsDir.path) else {
            return []
        }

        var sessions: [RunningSession] = []
        for name in names {
            let url = paths.sessionsDir.appendingPathComponent(name)
            guard let pid = Int32(name), pid > 0,
                  let noted = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                  let started = processStartTime(pid),
                  // A pid reused by a later process started after the note was written.
                  started <= noted.addingTimeInterval(5),
                  // "<profile id>\n<pinned or empty>\n<folder>\n"; older launchers wrote fewer lines.
                  let lines = (try? String(contentsOf: url, encoding: .utf8))?
                    .split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }),
                  let profileId = lines.first, !profileId.isEmpty else {
                try? fm.removeItem(at: url)
                continue
            }
            let all = (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\n") ?? []
            let folder = all.count > 2 ? all[2].trimmingCharacters(in: .whitespaces) : ""
            sessions.append(RunningSession(pid: pid, profileId: profileId, startedAt: started,
                                           isPinned: all.count > 1 && all[1] == "pinned", cwd: folder.isEmpty ? nil : folder))
        }
        return sessions.sorted { $0.startedAt < $1.startedAt }
    }

    public static func countsByProfile(paths: CSubPaths = .live()) -> [String: Int] {
        running(paths: paths).reduce(into: [:]) { $0[$1.profileId, default: 0] += 1 }
    }

    static func processStartTime(_ pid: Int32) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0,
              size > 0,
              info.kp_proc.p_pid == pid else {
            return nil
        }
        let started = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000)
    }
}
