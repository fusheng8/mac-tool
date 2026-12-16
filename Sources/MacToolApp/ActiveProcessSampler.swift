import Darwin
import Foundation

struct ActiveProcess {
    let pid: pid_t
    let name: String
    let cpu: Double
    let memory: UInt64
}

/// Confined to the system overview queue. A PID may be reused between samples.
final class ActiveProcessSampler: @unchecked Sendable {
    private let sampleLock = NSLock()
    private struct Baseline {
        let start: UInt64
        let cpu: UInt64
    }
    private var previous: [pid_t: Baseline] = [:]
    private var lastTime: TimeInterval?
    private var generation: Int?

    func sample(generation: Int, now: TimeInterval) -> [ActiveProcess]? {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        let elapsed = now - (lastTime ?? now)
        if generation != self.generation || elapsed > 12 || elapsed <= 0 {
            previous.removeAll()
        } else if elapsed < (ProcessInfo.processInfo.isLowPowerModeEnabled ? 5 : 2.8) {
            return nil
        }
        self.generation = generation
        lastTime = now
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { previous.removeAll(); return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 128)
        let length = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        var next: [pid_t: Baseline] = [:]
        var top: [ActiveProcess] = []
        let size = Int32(MemoryLayout<proc_taskallinfo>.size)
        for pid in pids.prefix(max(0, Int(length))) where pid > 0 {
            var info = proc_taskallinfo()
            guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size else { continue }
            let cpu = info.ptinfo.pti_total_user &+ info.ptinfo.pti_total_system
            let start = info.pbsd.pbi_start_tvsec &* 1_000_000 &+ info.pbsd.pbi_start_tvusec
            next[pid] = Baseline(start: start, cpu: cpu)
            guard let old = previous[pid], old.start == start, cpu >= old.cpu else { continue }
            let percent = Double(cpu - old.cpu) / elapsed / 1e7
            if top.count == 3, let last = top.last, percent <= last.cpu { continue }
            let name = withUnsafeBytes(of: info.pbsd.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            top.append(ActiveProcess(pid: pid, name: name.isEmpty ? "PID \(pid)" : name,
                                     cpu: percent, memory: info.ptinfo.pti_resident_size))
            top.sort { $0.cpu > $1.cpu }
            if top.count > 3 { top.removeLast() }
        }
        previous = next
        return top
    }
}
