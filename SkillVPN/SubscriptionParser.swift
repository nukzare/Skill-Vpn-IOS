import Foundation

struct ServerItem {
    let id: Int
    let name: String
    let meta: String
    let country: String
    let targets: [(String, Int)]
    let config: [String: Any]

    func toPublicDict() -> [String: Any] {
        return [
            "id": id,
            "name": name,
            "meta": meta,
            "country": country
        ]
    }
}

enum SubscriptionParser {
    static func tryDecodeBase64(_ input: String) -> String {
        let cleaned = input.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !cleaned.isEmpty else { return "" }
        let std = cleaned.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = std.count % 4
        let padded = rem == 0 ? std : std + String(repeating: "=", count: 4 - rem)
        if let data = Data(base64Encoded: padded), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return ""
    }

    static func decodeHeader(_ raw: String?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return "" }
        var val = raw
        if val.lowercased().hasPrefix("base64:") {
            let dec = tryDecodeBase64(String(val.dropFirst(7)))
            if !dec.isEmpty { return dec.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        if val.contains("%"), let unq = val.removingPercentEncoding {
            val = unq
        }
        if let latin = val.data(using: .isoLatin1), let utf8 = String(data: latin, encoding: .utf8) {
            if utf8.unicodeScalars.contains(where: { $0.value >= 0x0400 && $0.value <= 0x04FF }) {
                return utf8.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return val
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 МБ" }
        let gb = Double(bytes) / 1073741824.0
        if gb >= 1.0 {
            return gb < 100.0 ? String(format: "%.1f ГБ", gb) : "\(Int(gb.rounded())) ГБ"
        }
        let mb = Double(bytes) / 1048576.0
        return "\(Int(mb.rounded())) МБ"
    }

    static func parseMeta(headers: [AnyHashable: Any]) -> [String: Any] {
        var lower: [String: String] = [:]
        for (k, v) in headers {
            lower[String(describing: k).lowercased()] = String(describing: v)
        }

        let title = decodeHeader(lower["profile-title"]).isEmpty ? "SKILL VPN" : decodeHeader(lower["profile-title"])
        let announce = decodeHeader(lower["announce"])

        var usedBytes: Int64 = 0
        var totalBytes: Int64 = 0
        var expireTs: Int64 = 0

        let userinfo = lower["subscription-userinfo"] ?? ""
        if !userinfo.isEmpty {
            var parts: [String: Int64] = [:]
            for chunk in userinfo.split(separator: ";") {
                let kv = chunk.split(separator: "=", maxSplits: 1)
                if kv.count == 2 {
                    let key = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
                    let valStr = kv[1].trimmingCharacters(in: .whitespaces)
                    if let d = Double(valStr) {
                        parts[key] = Int64(d)
                    }
                }
            }
            usedBytes = (parts["upload"] ?? 0) + (parts["download"] ?? 0)
            totalBytes = parts["total"] ?? 0
            expireTs = parts["expire"] ?? 0
        }

        let expireText: String
        if expireTs > 0 {
            let df = DateFormatter()
            df.dateFormat = "dd.MM.yyyy"
            expireText = df.string(from: Date(timeIntervalSince1970: TimeInterval(expireTs)))
        } else {
            expireText = "Бессрочно"
        }

        let trafficText: String
        let trafficPercent: Double
        if totalBytes > 0 {
            trafficText = "\(formatBytes(usedBytes)) / \(formatBytes(totalBytes))"
            trafficPercent = min(100.0, (Double(usedBytes) / Double(totalBytes)) * 100.0)
        } else {
            trafficText = "\(formatBytes(usedBytes)) / ∞"
            trafficPercent = 0.0
        }

        var devicesText = ""
        let hwidUsed = lower["x-hwid-count"] ?? lower["x-devices-used"] ?? lower["x-device-count"]
        let hwidLimit = lower["x-hwid-limit"] ?? lower["hwid-limit"] ?? lower["x-devices-limit"]
        if let u = hwidUsed, let l = hwidLimit, !u.isEmpty, !l.isEmpty {
            devicesText = "\(u) / \(l)"
        } else if !announce.isEmpty {
            if let regex = try? NSRegularExpression(pattern: "устройств[а-я]*\\s*[:\\-]?\\s*(\\d+\\s*/\\s*\\d+|\\d+)", options: .caseInsensitive) {
                let ns = announce as NSString
                if let m = regex.firstMatch(in: announce, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 {
                    devicesText = ns.substring(with: m.range(at: 1))
                        .replacingOccurrences(of: " ", with: "")
                        .replacingOccurrences(of: "/", with: " / ")
                }
            }
        }
        if devicesText.isEmpty { devicesText = "—" }

        let dfNow = DateFormatter()
        dfNow.dateFormat = "dd.MM.yyyy HH:mm"

        return [
            "title": title,
            "announce": announce,
            "used_bytes": usedBytes,
            "total_bytes": totalBytes,
            "traffic_text": trafficText,
            "traffic_percent": trafficPercent,
            "expire_text": expireText,
            "devices_text": devicesText,
            "updated_at": dfNow.string(from: Date()),
            "has_meta": !userinfo.isEmpty || !announce.isEmpty
        ]
    }

    static func isDummyOutbound(_ out: [String: Any]) -> Bool {
        guard let st = out["settings"] as? [String: Any] else { return false }
        for key in ["vnext", "servers"] {
            if let arr = st[key] as? [[String: Any]] {
                for item in arr {
                    let addr = (item["address"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                    if addr == "127.0.0.1" || addr == "0.0.0.0" || addr == "localhost" {
                        return true
                    }
                }
            }
        }
        return false
    }

    static func detectCountry(_ name: String) -> String {
        let low = " " + name.lowercased() + " "
        if low.contains("авто") || low.contains("auto") { return "auto" }
        let map: [(String, [String])] = [
            ("de", ["герман", "germany", "frankfurt", "berlin", "🇩🇪", " de "]),
            ("pl", ["польш", "poland", "warsaw", "🇵🇱", " pl "]),
            ("nl", ["нидерланд", "netherlands", "amsterdam", "голланд", "🇳🇱", " nl "]),
            ("us", ["сша", "usa", "united states", "america", "🇺🇸"]),
            ("fi", ["финлянд", "finland", "helsinki", "🇫🇮"]),
            ("gb", ["великобрит", "лондон", "uk", "london", "🇬🇧"]),
            ("fr", ["франц", "france", "paris", "🇫🇷"]),
            ("se", ["швец", "sweden", "stockholm", "🇸🇪"]),
            ("tr", ["турц", "turkey", "istanbul", "🇹🇷"])
        ]
        for (code, words) in map {
            if words.contains(where: { low.contains($0) }) { return code }
        }
        return "globe"
    }

    static func extractInfo(cfg: [String: Any], label: String) -> (String, [(String, Int)]) {
        let outbounds = (cfg["outbounds"] as? [[String: Any]]) ?? []
        let proxyOuts = outbounds.filter { o in
            let p = (o["protocol"] as? String ?? "").lowercased()
            return p != "freedom" && p != "blackhole" && p != "dns" && !isDummyOutbound(o)
        }

        var targets: [(String, Int)] = []
        for o in proxyOuts {
            if let st = o["settings"] as? [String: Any] {
                for key in ["vnext", "servers"] {
                    if let arr = st[key] as? [[String: Any]] {
                        for item in arr {
                            if let addr = item["address"] as? String, let port = item["port"] as? Int {
                                targets.append((addr, port))
                            }
                        }
                    }
                }
            }
        }

        if let first = proxyOuts.first {
            let proto = (first["protocol"] as? String ?? "VLESS").uppercased()
            let stream = (first["streamSettings"] as? [String: Any]) ?? [:]
            let net = (stream["network"] as? String ?? "TCP").uppercased()
            let sec = (stream["security"] as? String ?? "NONE").uppercased()
            return ("\(proto) / \(net) / \(sec) / \(label)", targets)
        }
        return ("AUTO / XRAY / \(label)", targets)
    }

    static func parseVlessURI(_ uri: String, id: Int) -> ServerItem? {
        guard let comp = URLComponents(string: uri.trimmingCharacters(in: .whitespacesAndNewlines)),
              comp.scheme?.lowercased() == "vless",
              let host = comp.host,
              let uuid = comp.user,
              host != "127.0.0.1", host != "0.0.0.0", host != "localhost" else {
            return nil
        }
        let port = comp.port ?? 443
        let rawName = comp.fragment?.removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? "Сервер #\(id + 1)" : rawName

        var qs: [String: String] = [:]
        for item in comp.queryItems ?? [] {
            qs[item.name] = item.value ?? ""
        }

        let netType = (qs["type"] ?? "tcp").lowercased()
        let security = (qs["security"] ?? "none").lowercased()
        let flow = qs["flow"] ?? ""
        let encryption = (qs["encryption"] ?? "").isEmpty ? "none" : (qs["encryption"] ?? "none")

        var user: [String: Any] = ["id": uuid, "encryption": encryption]
        if !flow.isEmpty { user["flow"] = flow }

        let xrayNet = (netType == "xhttp" || netType == "splithttp") ? "xhttp" : netType
        var stream: [String: Any] = ["network": xrayNet, "security": security]

        if security == "reality" {
            stream["realitySettings"] = [
                "serverName": qs["sni"] ?? "",
                "fingerprint": (qs["fp"] ?? "").isEmpty ? "chrome" : qs["fp"]!,
                "publicKey": qs["pbk"] ?? "",
                "shortId": qs["sid"] ?? "",
                "spiderX": (qs["spx"] ?? "").isEmpty ? "/" : qs["spx"]!
            ]
        } else if security == "tls" {
            var tls: [String: Any] = [
                "serverName": (qs["sni"] ?? "").isEmpty ? host : qs["sni"]!,
                "fingerprint": (qs["fp"] ?? "").isEmpty ? "chrome" : qs["fp"]!
            ]
            if let alpn = qs["alpn"], !alpn.isEmpty {
                tls["alpn"] = alpn.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }
            stream["tlsSettings"] = tls
        }

        if xrayNet == "grpc" {
            stream["grpcSettings"] = [
                "serviceName": qs["serviceName"] ?? "",
                "multiMode": (qs["mode"] ?? "") == "multi"
            ]
        } else if xrayNet == "xhttp" {
            var xhttp: [String: Any] = [
                "path": (qs["path"] ?? "").isEmpty ? "/" : qs["path"]!,
                "mode": (qs["mode"] ?? "").isEmpty ? "auto" : qs["mode"]!
            ]
            if let h = qs["host"], !h.isEmpty { xhttp["host"] = h }
            if let ex = qs["extra"], let exData = ex.data(using: .utf8),
               let exObj = try? JSONSerialization.jsonObject(with: exData) {
                xhttp["extra"] = exObj
            }
            stream["xhttpSettings"] = xhttp
        } else if xrayNet == "ws" {
            var ws: [String: Any] = ["path": (qs["path"] ?? "").isEmpty ? "/" : qs["path"]!]
            if let h = qs["host"], !h.isEmpty { ws["headers"] = ["Host": h] }
            stream["wsSettings"] = ws
        } else if xrayNet == "httpupgrade" {
            var hu: [String: Any] = ["path": (qs["path"] ?? "").isEmpty ? "/" : qs["path"]!]
            if let h = qs["host"], !h.isEmpty { hu["host"] = h }
            stream["httpupgradeSettings"] = hu
        }

        let cfg: [String: Any] = [
            "remarks": name,
            "outbounds": [[
                "tag": "proxy",
                "protocol": "vless",
                "settings": ["vnext": [["address": host, "port": port, "users": [user]]]],
                "streamSettings": stream
            ]]
        ]
        let (meta, targets) = extractInfo(cfg: cfg, label: "URI")
        return ServerItem(id: id, name: name, meta: meta, country: detectCountry(name), targets: targets, config: cfg)
    }

    static func parseServers(rawText: String) -> [ServerItem] {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }

        let candidates = [text, tryDecodeBase64(text)]

        for cand in candidates where !cand.isEmpty {
            let trimmed = cand.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
               let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {

                var parsed: [ServerItem] = []

                if let arr = obj as? [[String: Any]] {
                    for cfg in arr {
                        let routing = (cfg["routing"] as? [String: Any]) ?? [:]
                        let hasBalancers = !((routing["balancers"] as? [Any]) ?? []).isEmpty
                        let outbounds = (cfg["outbounds"] as? [[String: Any]]) ?? []
                        let proxyOuts = outbounds.filter { o in
                            let p = (o["protocol"] as? String ?? "").lowercased()
                            return p != "freedom" && p != "blackhole" && p != "dns" && !isDummyOutbound(o)
                        }
                        if proxyOuts.isEmpty && !hasBalancers { continue }
                        let name = (cfg["remarks"] as? String)
                            ?? (cfg["tag"] as? String)
                            ?? (proxyOuts.first?["tag"] as? String)
                            ?? "Сервер #\(parsed.count + 1)"
                        let (meta, targets) = extractInfo(cfg: cfg, label: "JSON")
                        parsed.append(ServerItem(id: parsed.count, name: name, meta: meta, country: detectCountry(name), targets: targets, config: cfg))
                    }
                } else if let dict = obj as? [String: Any] {
                    let routing = (dict["routing"] as? [String: Any]) ?? [:]
                    let hasBalancers = !((routing["balancers"] as? [Any]) ?? []).isEmpty
                    if hasBalancers {
                        let name = (dict["remarks"] as? String) ?? "Авто"
                        let (meta, targets) = extractInfo(cfg: dict, label: "JSON")
                        parsed.append(ServerItem(id: 0, name: name, meta: meta, country: detectCountry(name), targets: targets, config: dict))
                    } else {
                        let outbounds = (dict["outbounds"] as? [[String: Any]]) ?? []
                        let proxyOuts = outbounds.filter { o in
                            let p = (o["protocol"] as? String ?? "").lowercased()
                            return p != "freedom" && p != "blackhole" && p != "dns" && !isDummyOutbound(o)
                        }
                        for o in proxyOuts {
                            let name = (o["tag"] as? String) ?? "Сервер #\(parsed.count + 1)"
                            let singleCfg: [String: Any] = ["remarks": name, "outbounds": [o]]
                            let (meta, targets) = extractInfo(cfg: singleCfg, label: "JSON")
                            parsed.append(ServerItem(id: parsed.count, name: name, meta: meta, country: detectCountry(name), targets: targets, config: singleCfg))
                        }
                    }
                }
                if !parsed.isEmpty { return parsed }
            }
        }

        for cand in candidates where cand.contains("vless://") {
            var parsed: [ServerItem] = []
            for line in cand.components(separatedBy: .newlines) {
                let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if s.lowercased().hasPrefix("vless://"), let item = parseVlessURI(s, id: parsed.count) {
                    parsed.append(item)
                }
            }
            if !parsed.isEmpty { return parsed }
        }

        return []
    }

    static func buildXrayConfig(rawCfg: [String: Any], dnsServer: String, sniffing: Bool, logLevel: String) throws -> String {
        let sniffObj: [String: Any] = [
            "enabled": sniffing,
            "destOverride": ["http", "tls", "quic"]
        ]
        let inbounds: [[String: Any]] = [[
            "tag": "socks",
            "port": 10808,
            "listen": "127.0.0.1",
            "protocol": "socks",
            "settings": ["udp": true],
            "sniffing": sniffObj
        ]]

        let routing = (rawCfg["routing"] as? [String: Any]) ?? [:]
        let hasBalancers = !((routing["balancers"] as? [Any]) ?? []).isEmpty

        let finalDict: [String: Any]
        if hasBalancers {
            var cfg = rawCfg
            cfg["log"] = ["loglevel": logLevel]
            cfg["inbounds"] = inbounds
            if cfg["dns"] == nil {
                cfg["dns"] = ["servers": [dnsServer, "8.8.8.8"]]
            }
            finalDict = cfg
        } else {
            let outbounds = (rawCfg["outbounds"] as? [[String: Any]]) ?? []
            guard var proxyOut = outbounds.first(where: { o in
                let p = (o["protocol"] as? String ?? "").lowercased()
                return p != "freedom" && p != "blackhole" && p != "dns" && !isDummyOutbound(o)
            }) else {
                throw NSError(domain: "SkillVPN", code: 10, userInfo: [NSLocalizedDescriptionKey: "В этом пункте нет рабочего сервера"])
            }
            proxyOut["tag"] = "proxy"
            finalDict = [
                "log": ["loglevel": logLevel],
                "dns": ["servers": [dnsServer, "8.8.8.8"]],
                "inbounds": inbounds,
                "outbounds": [
                    proxyOut,
                    ["tag": "direct", "protocol": "freedom"],
                    ["tag": "block", "protocol": "blackhole"]
                ],
                "routing": [
                    "domainStrategy": "AsIs",
                    "rules": [
                        [
                            "type": "field",
                            "ip": ["127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"],
                            "outboundTag": "direct"
                        ],
                        [
                            "type": "field",
                            "inboundTag": ["socks"],
                            "outboundTag": "proxy"
                        ]
                    ]
                ]
            ]
        }

        let data = try JSONSerialization.data(withJSONObject: finalDict)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
