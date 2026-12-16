import AppKit
import UniformTypeIdentifiers

extension ArchiveBrowserWindowController {
    nonisolated func buildTree(from entries: [ArchiveBrowserEntry], sortMode: SortMode) -> [Node] {
        let root = Node(name: "", path: "")
        var directories: [String: Node] = ["": root]

        for entry in entries.sorted(by: { compareEntries($0, $1, sortMode: sortMode) }) {
            let normalized = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !normalized.isEmpty else { continue }
            let components = normalized.split(separator: "/").map(String.init)
            var current = root
            var currentPath = ""

            for (index, component) in components.enumerated() {
                currentPath = currentPath.isEmpty ? component : "\(currentPath)/\(component)"
                let isLast = index == components.count - 1
                if isLast {
                    let node = directories[currentPath] ?? Node(name: component, path: currentPath, entry: entry)
                    node.entry = entry
                    if !current.children.contains(where: { $0 === node }) {
                        current.children.append(node)
                    }
                    if entry.isDirectory {
                        directories[currentPath] = node
                    }
                } else {
                    let node = directories[currentPath] ?? Node(name: component, path: currentPath)
                    directories[currentPath] = node
                    if !current.children.contains(where: { $0 === node }) {
                        current.children.append(node)
                    }
                    current = node
                }
            }
        }

        return sortedNodes(root.children, sortMode: sortMode)
    }

    nonisolated private func sortedNodes(_ nodes: [Node], sortMode: SortMode) -> [Node] {
        return nodes.sorted(by: { compareNodes($0, $1, sortMode: sortMode) }).map { node in
            node.children = sortedNodes(node.children, sortMode: sortMode)
            return node
        }
    }

    func applyFilter() {
        guard !isLoadingEntries else {
            return
        }
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            visibleNodes = entriesForSelectedDirectory()
                .filter { entryMatchesFilter($0) }
                .filter { $0.path.localizedCaseInsensitiveContains(query) || $0.displayName.localizedCaseInsensitiveContains(query) }
                .sorted(by: compareEntries)
                .map { Node(name: $0.displayName, path: $0.path, entry: $0) }
        } else {
            let scopedNodes = sortedNodes(nodesForSelectedDirectory(), sortMode: sortMode)
            switch filterMode {
            case .all:
                visibleNodes = scopedNodes
            case .files:
                visibleNodes = entriesForSelectedDirectory()
                    .filter { !$0.isDirectory }
                    .sorted(by: compareEntries)
                    .map { Node(name: $0.displayName, path: $0.path, entry: $0) }
            case .folders:
                visibleNodes = flattenedDirectories(in: scopedNodes).sorted(by: compareNodes)
            }
        }
        outlineView.reloadData()
        if isExpanded {
            expandAll()
        }
        updateSelectionState()
    }

    private func entryMatchesFilter(_ entry: ArchiveBrowserEntry) -> Bool {
        switch filterMode {
        case .all:
            return true
        case .files:
            return !entry.isDirectory
        case .folders:
            return entry.isDirectory
        }
    }

    func refreshSidebar() {
        if let selectedDirectoryPath, !selectedDirectoryPath.isEmpty, node(forPath: selectedDirectoryPath, in: rootNodes) == nil {
            self.selectedDirectoryPath = nil
        }

        let root = Node(name: archiveURL.lastPathComponent, path: "")
        root.children = rootNodes
        sidebarRootNode = root
        sidebarOutlineView.reloadData()
        sidebarOutlineView.expandItem(root)

        let selectedNode: Node? = {
            guard let selectedDirectoryPath, !selectedDirectoryPath.isEmpty else { return root }
            return node(forPath: selectedDirectoryPath, in: rootNodes) ?? root
        }()
        if let selectedNode {
            let row = sidebarOutlineView.row(forItem: selectedNode)
            if row >= 0 {
                sidebarOutlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
        }
    }

    private func nodesForSelectedDirectory() -> [Node] {
        guard let selectedDirectoryPath, !selectedDirectoryPath.isEmpty else {
            return rootNodes
        }
        return node(forPath: selectedDirectoryPath, in: rootNodes)?.children ?? []
    }

    private func entriesForSelectedDirectory() -> [ArchiveBrowserEntry] {
        guard let selectedDirectoryPath, !selectedDirectoryPath.isEmpty else {
            return entries
        }
        let prefix = selectedDirectoryPath.hasSuffix("/") ? selectedDirectoryPath : "\(selectedDirectoryPath)/"
        return entries.filter { $0.path.hasPrefix(prefix) }
    }

    func directoryChildren(of node: Node) -> [Node] {
        node.children.filter(\.isDirectory)
    }

    func node(forPath path: String, in nodes: [Node]) -> Node? {
        for node in nodes {
            if node.path == path {
                return node
            }
            if let found = self.node(forPath: path, in: node.children) {
                return found
            }
        }
        return nil
    }

    func flattenedDirectories(in nodes: [Node]) -> [Node] {
        var result: [Node] = []
        for node in nodes {
            if node.isDirectory {
                result.append(Node(name: node.name, path: node.path, entry: node.entry))
                result += flattenedDirectories(in: node.children)
            }
        }
        return result
    }

    private func compareNodes(_ left: Node, _ right: Node) -> Bool {
        compareNodes(left, right, sortMode: sortMode)
    }

    nonisolated private func compareNodes(_ left: Node, _ right: Node, sortMode: SortMode) -> Bool {
        if left.isDirectory != right.isDirectory {
            return left.isDirectory && !right.isDirectory
        }
        if let leftEntry = left.entry, let rightEntry = right.entry {
            return compareEntries(leftEntry, rightEntry, sortMode: sortMode)
        }
        return left.name.localizedStandardCompare(right.name) == .orderedAscending
    }

    private func compareEntries(_ left: ArchiveBrowserEntry, _ right: ArchiveBrowserEntry) -> Bool {
        compareEntries(left, right, sortMode: sortMode)
    }

    nonisolated private func compareEntries(_ left: ArchiveBrowserEntry, _ right: ArchiveBrowserEntry, sortMode: SortMode) -> Bool {
        if left.isDirectory != right.isDirectory {
            return left.isDirectory && !right.isDirectory
        }
        switch sortMode {
        case .name:
            return left.path.localizedStandardCompare(right.path) == .orderedAscending
        case .size:
            return (left.size ?? -1, left.path) < (right.size ?? -1, right.path)
        case .modified:
            return (left.modifiedAt ?? .distantPast, left.path) < (right.modifiedAt ?? .distantPast, right.path)
        case .kind:
            let leftKind = kindTitle(for: left)
            let rightKind = kindTitle(for: right)
            if leftKind != rightKind {
                return leftKind.localizedStandardCompare(rightKind) == .orderedAscending
            }
            return left.path.localizedStandardCompare(right.path) == .orderedAscending
        }
    }
}
