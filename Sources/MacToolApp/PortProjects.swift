import Foundation

struct PortProject: Codable, Equatable {
    var project: String
    var note: String
    var label: String { [project, note].filter { !$0.isEmpty }.joined(separator: " · ") }
}

enum PortChanges {
    static func summary(_ old: [PortUsage], _ new: [PortUsage]) -> String {
        let group: (PortUsage) -> String = { "\($0.protocolName) \($0.port)" }
        let before = Dictionary(grouping: old, by: group)
        let after = Dictionary(grouping: new, by: group)
        let keys = Set(before.keys).union(after.keys)
        return keys.sorted().compactMap { key -> String? in
            guard let a = before[key] else { return "新增 " + key }
            guard let b = after[key] else { return "释放 " + key }
            return Set(a) == Set(b) ? nil : "变更 " + key
        }.joined(separator: "，")
    }

    static func verification(_ usage: PortUsage, after: [PortUsage]) -> String {
        let now = after.filter { $0.protocolName == usage.protocolName && $0.port == usage.port }
        let label = "\(usage.protocolName) \(usage.port)"
        if now.isEmpty { return label + " 已释放" }
        if usage.processIdentity != nil, now.contains(where: { $0.pid == usage.pid && $0.processIdentity == usage.processIdentity }) {
            return label + " 仍在监听"
        }
        if now.contains(where: { $0.pid == usage.pid && $0.processIdentity == nil }) { return label + " 进程身份未知" }
        return label + " 已由其他进程占用"
    }
}
