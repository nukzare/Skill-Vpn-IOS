import UIKit
import WebKit
import Network
import NetworkExtension

final class ViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
    private var webView: WKWebView!
    private var servers: [ServerItem] = []
    private var selectedId: Int = 0
    private var subMeta: [String: Any] = [
        "title": "SKILL VPN",
        "announce": "",
        "traffic_text": "—",
        "traffic_percent": 0,
        "expire_text": "—",
        "devices_text": "—",
        "updated_at": ""
    ]
    private var settings: [String: Any] = [
        "sub_url": "",
        "dns": "1.1.1.1",
        "mtu": 1500,
        "sniffing": true,
        "auto_update_hours": 3,
        "log_level": "warning",
        "theme": "dark",
        "accent": "#7c3aed",
        "glass": false,
        "click_effect": "none",
        "atmosphere": "none"
    ]

    private let settingsKey = "skill_vpn_settings_v1"
    private let hwid: String = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
    private var isLightTheme: Bool = false

    override var preferredStatusBarStyle: UIStatusBarStyle {
        return isLightTheme ? .darkContent : .lightContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        loadSavedSettings()

        view.backgroundColor = isLightTheme
            ? UIColor(red: 0.953, green: 0.961, blue: 0.980, alpha: 1.0)
            : UIColor(red: 0.043, green: 0.043, blue: 0.071, alpha: 1.0)

        let config = WKWebViewConfiguration()
        let contentController = WKUserContentController()
        contentController.add(self, name: "skillvpn")
        config.userContentController = contentController
        config.allowsInlineMediaPlayback = true

        webView = WKWebView(frame: view.bounds, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = self
        view.addSubview(webView)

        VpnManager.shared.onStatusChange = { [weak self] status in
            DispatchQueue.main.async {
                self?.pushVpnStatusToJS(status)
            }
        }
        VpnManager.shared.loadManager { [weak self] _ in
            DispatchQueue.main.async {
                self?.pushVpnStatusToJS(VpnManager.shared.currentStatus)
            }
        }

        if let url = Bundle.main.url(forResource: "ui", withExtension: "html")
            ?? Bundle.main.url(forResource: "ui", withExtension: "html", subdirectory: "Web") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    private func loadSavedSettings() {
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in dict {
                settings[k] = v
            }
        }
        isLightTheme = (settings["theme"] as? String) == "light"
    }

    private func persistSettings() {
        if let data = try? JSONSerialization.data(withJSONObject: settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
        isLightTheme = (settings["theme"] as? String) == "light"
        DispatchQueue.main.async {
            self.view.backgroundColor = self.isLightTheme
                ? UIColor(red: 0.953, green: 0.961, blue: 0.980, alpha: 1.0)
                : UIColor(red: 0.043, green: 0.043, blue: 0.071, alpha: 1.0)
            self.setNeedsStatusBarAppearanceUpdate()
        }
    }

    private func statusString(_ status: NEVPNStatus) -> String {
        switch status {
        case .connected: return "connected"
        case .connecting, .reasserting: return "connecting"
        case .disconnecting: return "disconnecting"
        default: return "disconnected"
        }
    }

    private func pushVpnStatusToJS(_ status: NEVPNStatus) {
        let st = statusString(status)
        let js = "window.onNativeVpnStatus && window.onNativeVpnStatus('\(st)');"
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    private func resolveJS(callId: Int, payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async {
            self.webView?.evaluateJavaScript("window.__iosResolve(\(callId), \(json));", completionHandler: nil)
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let callId = body["id"] as? Int,
              let method = body["method"] as? String else { return }
        let args = (body["args"] as? [Any]) ?? []

        switch method {
        case "init_app":
            handleInitApp(callId: callId)
        case "load_subscription":
            let url = (args.first as? String) ?? ""
            handleLoadSubscription(url: url, callId: callId)
        case "save_settings":
            if let newSet = args.first as? [String: Any] {
                for (k, v) in newSet { settings[k] = v }
                persistSettings()
            }
            resolveJS(callId: callId, payload: ["ok": true, "settings": settings])
        case "connect":
            let sid = (args.first as? Int) ?? selectedId
            handleConnect(serverId: sid, callId: callId)
        case "disconnect":
            VpnManager.shared.disconnect()
            resolveJS(callId: callId, payload: ["ok": true])
        case "ping_all_servers":
            handlePingAll(callId: callId)
        case "ping_selected":
            let sid = (args.first as? Int) ?? selectedId
            handlePingSelected(serverId: sid, callId: callId)
        case "get_logs":
            VpnManager.shared.requestLogs { text in
                self.resolveJS(callId: callId, payload: ["ok": true, "logs": text])
            }
        case "open_url":
            if let urlStr = args.first as? String, let url = URL(string: urlStr) {
                DispatchQueue.main.async {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                }
            }
            resolveJS(callId: callId, payload: ["ok": true])
        default:
            resolveJS(callId: callId, payload: ["ok": false, "error": "Неизвестный метод"])
        }
    }

    private func handleInitApp(callId: Int) {
        let subUrl = (settings["sub_url"] as? String) ?? ""
        let connected = VpnManager.shared.currentStatus == .connected
        if subUrl.isEmpty {
            resolveJS(callId: callId, payload: [
                "settings": settings,
                "servers": [],
                "meta": subMeta,
                "connected": connected,
                "status": statusString(VpnManager.shared.currentStatus)
            ])
            return
        }
        fetchSubscription(url: subUrl) { result in
            switch result {
            case .success(let (srvs, meta)):
                self.servers = srvs
                self.subMeta = meta
                self.resolveJS(callId: callId, payload: [
                    "settings": self.settings,
                    "servers": srvs.map { $0.toPublicDict() },
                    "meta": meta,
                    "connected": VpnManager.shared.currentStatus == .connected,
                    "status": self.statusString(VpnManager.shared.currentStatus)
                ])
            case .failure:
                self.resolveJS(callId: callId, payload: [
                    "settings": self.settings,
                    "servers": [],
                    "meta": self.subMeta,
                    "connected": VpnManager.shared.currentStatus == .connected,
                    "status": self.statusString(VpnManager.shared.currentStatus)
                ])
            }
        }
    }

    private func handleLoadSubscription(url: String, callId: Int) {
        let target = url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ((settings["sub_url"] as? String) ?? "")
            : url.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !target.isEmpty else {
            resolveJS(callId: callId, payload: ["ok": false, "error": "Вставьте ссылку подписки"])
            return
        }

        fetchSubscription(url: target) { result in
            switch result {
            case .success(let (srvs, meta)):
                self.servers = srvs
                self.subMeta = meta
                self.settings["sub_url"] = target
                self.persistSettings()
                if self.selectedId >= srvs.count { self.selectedId = 0 }
                self.resolveJS(callId: callId, payload: [
                    "ok": true,
                    "servers": srvs.map { $0.toPublicDict() },
                    "meta": meta
                ])
            case .failure(let err):
                self.resolveJS(callId: callId, payload: [
                    "ok": false,
                    "error": err.localizedDescription
                ])
            }
        }
    }

    private func clientHeaders(extra: [String: String] = [:]) -> [String: String] {
        var h: [String: String] = [
            "User-Agent": "Happ/4.0.0",
            "X-Hwid": hwid,
            "X-Device-OS": "iOS",
            "X-Ver-OS": UIDevice.current.systemVersion,
            "X-Device-Model": "iPhone"
        ]
        for (k, v) in extra { h[k] = v }
        return h
    }

    private func fetchSubscription(url: String, completion: @escaping (Result<([ServerItem], [String: Any]), Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
            let baseUrl = stripped.hasSuffix("/json") ? String(stripped.dropLast(5)) : stripped
            let jsonUrl = baseUrl + "/json"

            let attempts: [(String, [String: String])] = [
                (jsonUrl, self.clientHeaders(extra: ["Accept": "application/json"])),
                (jsonUrl, ["User-Agent": "Mozilla/5.0", "Accept": "application/json"]),
                (baseUrl, self.clientHeaders()),
                (baseUrl, ["User-Agent": "v2rayN/7.0"])
            ]

            var foundServers: [ServerItem] = []
            var foundMeta: [String: Any]? = nil
            var lastError = "Нет ответа от сервера"

            let sessionCfg = URLSessionConfiguration.ephemeral
            sessionCfg.timeoutIntervalForRequest = 14
            let session = URLSession(configuration: sessionCfg)

            for (uStr, headers) in attempts {
                guard let u = URL(string: uStr) else { continue }
                var req = URLRequest(url: u)
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }

                let sem = DispatchSemaphore(value: 0)
                var respData: Data?
                var httpResp: HTTPURLResponse?
                var reqErr: Error?

                session.dataTask(with: req) { d, r, e in
                    respData = d
                    httpResp = r as? HTTPURLResponse
                    reqErr = e
                    sem.signal()
                }.resume()
                sem.wait()

                if let reqErr = reqErr {
                    lastError = reqErr.localizedDescription
                    continue
                }
                guard let http = httpResp, http.statusCode == 200,
                      let data = respData,
                      let text = String(data: data, encoding: .utf8) else {
                    lastError = "HTTP \(httpResp?.statusCode ?? 0)"
                    continue
                }

                let meta = SubscriptionParser.parseMeta(headers: http.allHeaderFields)
                if (meta["has_meta"] as? Bool) == true && foundMeta == nil {
                    foundMeta = meta
                }

                let srvs = SubscriptionParser.parseServers(rawText: text)
                if !srvs.isEmpty {
                    foundServers = srvs
                    if foundMeta == nil { foundMeta = meta }
                    break
                }
                lastError = "Неизвестный формат ответа"
            }

            if foundServers.isEmpty {
                completion(.failure(NSError(domain: "SkillVPN", code: 20, userInfo: [NSLocalizedDescriptionKey: "Не удалось загрузить: \(lastError)"])))
                return
            }

            if (foundMeta?["has_meta"] as? Bool) != true, let u = URL(string: baseUrl) {
                var req = URLRequest(url: u)
                for (k, v) in self.clientHeaders() { req.setValue(v, forHTTPHeaderField: k) }
                let sem = DispatchSemaphore(value: 0)
                session.dataTask(with: req) { _, r, _ in
                    if let http = r as? HTTPURLResponse, http.statusCode == 200 {
                        let extraMeta = SubscriptionParser.parseMeta(headers: http.allHeaderFields)
                        if (extraMeta["has_meta"] as? Bool) == true {
                            foundMeta = extraMeta
                        }
                    }
                    sem.signal()
                }.resume()
                sem.wait()
            }

            completion(.success((foundServers, foundMeta ?? self.subMeta)))
        }
    }

    private func handleConnect(serverId: Int, callId: Int) {
        guard !servers.isEmpty else {
            resolveJS(callId: callId, payload: ["ok": false, "error": "Сначала добавьте подписку"])
            return
        }
        let srv = servers.first(where: { $0.id == serverId }) ?? servers[0]
        selectedId = srv.id

        let dns = (settings["dns"] as? String) ?? "1.1.1.1"
        let mtu = (settings["mtu"] as? Int) ?? 1500
        let sniffing = (settings["sniffing"] as? Bool) ?? true
        let logLevel = (settings["log_level"] as? String) ?? "warning"

        do {
            let xrayJson = try SubscriptionParser.buildXrayConfig(
                rawCfg: srv.config,
                dnsServer: dns,
                sniffing: sniffing,
                logLevel: logLevel
            )
            VpnManager.shared.connect(xrayJson: xrayJson, dns: dns, mtu: mtu, serverName: srv.name) { result in
                switch result {
                case .success:
                    self.resolveJS(callId: callId, payload: ["ok": true, "server_name": srv.name])
                case .failure(let err):
                    self.resolveJS(callId: callId, payload: ["ok": false, "error": err.localizedDescription])
                }
            }
        } catch {
            resolveJS(callId: callId, payload: ["ok": false, "error": error.localizedDescription])
        }
    }

    private func tcpPing(host: String, port: Int, timeout: TimeInterval = 2.5, completion: @escaping (Int) -> Void) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            completion(-1)
            return
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "skillvpn.ping.\(UUID().uuidString)")
        let start = CFAbsoluteTimeGetCurrent()
        let lock = NSLock()
        var done = false

        func finish(_ ms: Int) {
            lock.lock()
            if done {
                lock.unlock()
                return
            }
            done = true
            lock.unlock()
            conn.cancel()
            completion(ms)
        }

        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                let ms = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0))
                finish(ms)
            case .failed, .cancelled:
                finish(-1)
            default:
                break
            }
        }

        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) {
            finish(-1)
        }
    }

    private func pingServer(_ srv: ServerItem, completion: @escaping (Int) -> Void) {
        let targets = Array(srv.targets.prefix(3))
        guard !targets.isEmpty else {
            completion(-1)
            return
        }
        let group = DispatchGroup()
        let lock = NSLock()
        var best = -1
        for (host, port) in targets {
            group.enter()
            tcpPing(host: host, port: port) { ms in
                if ms > 0 {
                    lock.lock()
                    if best == -1 || ms < best { best = ms }
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .global(qos: .userInitiated)) {
            completion(best)
        }
    }

    private func handlePingAll(callId: Int) {
        guard !servers.isEmpty else {
            resolveJS(callId: callId, payload: ["ok": false, "pings": [:]])
            return
        }
        let group = DispatchGroup()
        let lock = NSLock()
        var results: [String: Int] = [:]

        for s in servers {
            group.enter()
            pingServer(s) { ms in
                lock.lock()
                results["\(s.id)"] = ms
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) {
            self.resolveJS(callId: callId, payload: ["ok": true, "pings": results])
        }
    }

    private func handlePingSelected(serverId: Int, callId: Int) {
        if VpnManager.shared.currentStatus == .connected,
           let url = URL(string: "http://cp.cloudflare.com/generate_204") {
            let start = CFAbsoluteTimeGetCurrent()
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 5
            URLSession(configuration: cfg).dataTask(with: url) { _, resp, err in
                if err == nil && resp != nil {
                    let ms = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0))
                    self.resolveJS(callId: callId, payload: ["ok": true, "ms": ms])
                } else {
                    self.resolveJS(callId: callId, payload: ["ok": false, "ms": -1])
                }
            }.resume()
            return
        }

        guard let srv = servers.first(where: { $0.id == serverId }) else {
            resolveJS(callId: callId, payload: ["ok": false, "ms": -1])
            return
        }
        pingServer(srv) { ms in
            self.resolveJS(callId: callId, payload: ["ok": ms > 0, "ms": ms])
        }
    }
}
