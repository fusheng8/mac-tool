import Foundation

struct ToolArrangement: Codable, Equatable {
    static let routes: [ControlCenterRoute] = [.clipboard, .ports, .archive, .displays, .finder, .uninstall]
    private(set) var order = routes
    var pinned: Set<ControlCenterRoute> = []
    var hidden: Set<ControlCenterRoute> = []
    var recent: [ControlCenterRoute] = []
    var visible: [ControlCenterRoute] {
        let shown = order.filter { !hidden.contains($0) }
        return shown.filter(pinned.contains) + shown.filter { !pinned.contains($0) }
    }
    mutating func record(_ route: ControlCenterRoute) {
        guard order.contains(route) else { return }
        recent = Array(([route] + recent.filter { $0 != route }).prefix(3))
    }
    mutating func move(_ source: ControlCenterRoute, to target: ControlCenterRoute) {
        var arrangement = visible
        guard let from = arrangement.firstIndex(of: source), let to = arrangement.firstIndex(of: target), from != to else { return }
        if pinned.contains(target) { pinned.insert(source) } else { pinned.remove(source) }
        arrangement.remove(at: from)
        arrangement.insert(source, at: to)
        order = arrangement + order.filter(hidden.contains)
    }
    private static let key = "tools.arrangement"
    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(Self.self, from: data),
              settings.order.count == routes.count, Set(settings.order) == Set(routes) else { return Self() }
        return settings
    }
    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
