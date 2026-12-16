import Network
import AppKit
import Vision

enum ClipboardActions {
    static func image(_ types: [ClipboardStoredType]) -> Data? {
        types.first { ["public.png", "public.tiff", "public.jpeg", "public.heic", "org.webmproject.webp"].contains($0.type) }?.data
    }

    static func recognize(_ data: Data) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(data: data).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        return String(text.prefix(100_000))
    }

    static func suggestions(_ value: String) -> [(String, String)] {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count < 256 * 1024 else { return [] }
        var actions: [(String, String)] = []
        if let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
            for (label, options) in [("格式化 JSON", JSONSerialization.WritingOptions.prettyPrinted), ("压缩 JSON", [])] {
                if let bytes = try? JSONSerialization.data(withJSONObject: object, options: options) {
                    actions.append((label, String(decoding: bytes, as: UTF8.self)))
                }
            }
            if let encoded = try? JSONEncoder().encode(text) { actions.append(("JSON 转义", String(decoding: encoded, as: UTF8.self))) }
        }
        if var components = URLComponents(string: text), ["http","https"].contains(components.scheme), let host = components.host {
            actions.append(("复制域名", host))
            let filtered = components.queryItems?.filter { !$0.name.lowercased().hasPrefix("utm_") && !["fbclid","gclid"].contains($0.name.lowercased()) }
            components.queryItems = filtered?.isEmpty == true ? nil : filtered
            if let clean = components.string, clean != text { actions.append(("移除跟踪参数", clean)) }
        }
        if [10, 13].contains(text.count), let n = Int64(text) {
            let date = Date(timeIntervalSince1970: Double(n) / (text.count == 13 ? 1000 : 1))
            actions.append(("转换本地日期", date.formatted(date: .numeric, time: .standard)))
            actions.append(("转换 UTC 时间", ISO8601DateFormatter().string(from: date)))
        }
        if UUID(uuidString: text) != nil { actions.append(("生成新 UUID", UUID().uuidString)) }
        if let data = Data(base64Encoded: text), let decoded = String(data: data, encoding: .utf8) { actions.append(("Base64 解码", decoded)) }
        actions.append(("Base64 编码", Data(value.utf8).base64EncodedString()))
        return actions
    }
}

extension ClipboardHistoryWindowController {
    func extendMenu(_ menu: NSMenu, item: ClipboardHistoryItem) {
        let text = item.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        menu.addAction("收藏并分组…") { [weak self] in
            guard let value = MacDialog.input("收藏分组", fields: [("组名", item.group ?? "")])?.first else { return }
            self?.controller.annotate(item, group: String(value.prefix(50)))
        }
        if !text.isEmpty {
            let actions = NSMenu()
            for pair in ClipboardActions.suggestions(text) {
                actions.addAction(pair.0) { FileTools.copy(pair.1) }
            }
            if let url = URL(string: text), ["http", "https"].contains(url.scheme), url.host != nil {
                actions.addAction("在浏览器中打开") { NSWorkspace.shared.open(url) }
            }
            if let port = ControlCenterRoute.portNumber(text),
               let url = URL(string: "macassistant://open?page=ports&port=\(port)") {
                actions.addAction("查询本机端口 \(port)") { NSWorkspace.shared.open(url) }
            }
            if let ip = IPv4Address(text) {
                actions.addAction("查看 IP 地址") { MacDialog.message(ip.debugDescription, ip.isLoopback ? "本机回环地址" : "IPv4 地址") }
            }
            menu.addItem(withTitle: "文本操作 · 复制结果", action: nil, keyEquivalent: "").submenu = actions
        }
        if let path = item.metadata.sourcePaths.first ?? (text.hasPrefix("/") ? text : nil) {
            let url = URL(fileURLWithPath: path)
            menu.addAction("在 Finder 定位") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            menu.addAction("在终端打开目录") {
                let folder = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
                if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                    NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                }
            }
        }
        if controller.contentKind(for: item) == .image {
            menu.addAction("识别图片文字…") { [weak self] in self?.controller.recognize(item) }
            menu.addAction("保存或压缩图片…") { [weak self] in self?.controller.saveImage(item) }
        }
        menu.addAction(controller.queue.contains(item.id) ? "从粘贴队列移除" : "加入粘贴队列") { [weak self] in
            guard let self else { return }
            if self.controller.queue.contains(item.id) { self.controller.queue.removeAll { $0 == item.id } }
            else { self.controller.queue.append(item.id) }
        }
    }
}
