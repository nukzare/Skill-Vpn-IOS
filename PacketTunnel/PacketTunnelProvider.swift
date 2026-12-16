import Foundation
import NetworkExtension
import LibXray
import Tun2SocksKit

class PacketTunnelProvider: NEPacketTunnelProvider {
    private let socksPort = 10808
    private var logLines: [String] = []
    private let logLock = NSLock()

    private func addLog(_ text: String) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let line = "[\(df.string(from: Date()))] \(text)"
        logLock.lock()
        logLines.append(line)
        if logLines.count > 120 { logLines.removeFirst(logLines.count - 120) }
        logLock.unlock()
    }

    private func invokeLibXray(method: String, payload: [String: Any]? = nil) -> (ok: Bool, error: String) {
        var req: [String: Any] = [
            "apiVersion": 3,
            "method": method
        ]
        if let payload = payload {
            req["payload"] = payload
        }
        guard let data = try? JSONSerialization.data(withJSONObject: req),
              let reqStr = String(data: data, encoding: .utf8) else {
            return (false, "Ошибка сериализации запроса LibXray")
        }

        let respStr: String
        #if LIBXRAY_CGO
        respStr = reqStr.withCString { cStr in
            guard let ptr = CGoInvoke(UnsafeMutablePointer(mutating: cStr)) else { return "" }
            defer { CGoFree(ptr) }
            return String(cString: ptr)
        }
        #else
        respStr = LibXrayInvoke(reqStr)
        #endif

        guard let respData = respStr.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: respData) as? [String: Any] else {
            return (false, "Пустой ответ LibXray: \(respStr)")
        }
        let ok = (json["success"] as? Bool) ?? false
        let err = (json["error"] as? String) ?? ""
        return (ok, err)
    }

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        guard let proto = protocolConfiguration as? NETunnelProviderProtocol,
              let conf = proto.providerConfiguration,
              let xrayJson = conf["xrayJson"] as? String else {
            let err = NSError(domain: "SkillVPN", code: 1, userInfo: [NSLocalizedDescriptionKey: "Конфиг Xray не передан"])
            completionHandler(err)
            return
        }

        let dnsServer = (conf["dns"] as? String) ?? "1.1.1.1"
        let mtuValue = (conf["mtu"] as? Int) ?? 1500

        addLog("Запуск Xray ядра...")
        let startRes = invokeLibXray(method: "runXray", payload: ["xrayJson": xrayJson])
        if !startRes.ok {
            addLog("Ошибка Xray: \(startRes.error)")
            let err = NSError(domain: "SkillVPN", code: 2, userInfo: [NSLocalizedDescriptionKey: "Xray: \(startRes.error)"])
            completionHandler(err)
            return
        }
        addLog("Xray запущен на SOCKS5 127.0.0.1:\(socksPort)")

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.mtu = NSNumber(value: mtuValue)

        let ipv4 = NEIPv4Settings(addresses: ["172.18.0.1"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        ipv4.excludedRoutes = [
            NEIPv4Route(destinationAddress: "127.0.0.0", subnetMask: "255.0.0.0"),
            NEIPv4Route(destinationAddress: "10.0.0.0", subnetMask: "255.0.0.0"),
            NEIPv4Route(destinationAddress: "172.16.0.0", subnetMask: "255.240.0.0"),
            NEIPv4Route(destinationAddress: "192.168.0.0", subnetMask: "255.255.0.0")
        ]
        settings.ipv4Settings = ipv4

        let dns = NEDNSSettings(servers: [dnsServer, "8.8.8.8"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns

        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                self.addLog("Ошибка сетевых настроек: \(error.localizedDescription)")
                _ = self.invokeLibXray(method: "stopXray")
                completionHandler(error)
                return
            }

            let yaml = [
                "tunnel:",
                "  mtu: \(mtuValue)",
                "socks5:",
                "  port: \(self.socksPort)",
                "  address: 127.0.0.1",
                "  udp: 'udp'",
                "misc:",
                "  task-stack-size: 24576",
                "  tcp-buffer-size: 4096",
                "  max-session-count: 512",
                "  connect-timeout: 5000",
                "  read-write-timeout: 60000",
                "  log-file: stderr",
                "  log-level: error",
                "  limit-nofile: 65535"
            ].joined(separator: "\n")

            self.addLog("Запуск Tun2Socks (MTU \(mtuValue), DNS \(dnsServer))...")
            Socks5Tunnel.run(withConfig: .string(content: yaml)) { code in
                self.addLog("Tun2Socks завершён с кодом \(code)")
            }
            self.addLog("Туннель активен")
            completionHandler(nil)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        addLog("Остановка туннеля...")
        Socks5Tunnel.quit()
        _ = invokeLibXray(method: "stopXray")
        addLog("Туннель остановлен")
        completionHandler()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        let cmd = String(data: messageData, encoding: .utf8) ?? ""
        if cmd == "logs" {
            logLock.lock()
            let text = logLines.joined(separator: "\n")
            logLock.unlock()
            completionHandler?(text.data(using: .utf8))
        } else {
            completionHandler?(nil)
        }
    }
}
