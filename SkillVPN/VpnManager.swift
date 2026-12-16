import Foundation
import NetworkExtension

final class VpnManager {
    static let shared = VpnManager()
    private var manager: NETunnelProviderManager?
    var onStatusChange: ((NEVPNStatus) -> Void)?

    private var tunnelBundleId: String {
        return (Bundle.main.bundleIdentifier ?? "com.skillvpn.app") + ".tunnel"
    }

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(statusDidChange),
            name: .NEVPNStatusDidChange,
            object: nil
        )
    }

    var currentStatus: NEVPNStatus {
        return manager?.connection.status ?? .disconnected
    }

    @objc private func statusDidChange() {
        onStatusChange?(currentStatus)
        }

    func loadManager(completion: @escaping (NETunnelProviderManager?) -> Void) {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            guard let self = self else { return }
            if let existing = managers?.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == self.tunnelBundleId
            }) ?? managers?.first {
                self.manager = existing
                completion(existing)
            } else {
                let fresh = NETunnelProviderManager()
                self.manager = fresh
                completion(fresh)
            }
        }
    }

    func connect(
        xrayJson: String,
        dns: String,
        mtu: Int,
        serverName: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        loadManager { [weak self] mgr in
            guard let self = self, let mgr = mgr else {
                completion(.failure(NSError(domain: "SkillVPN", code: 1, userInfo: [NSLocalizedDescriptionKey: "Не удалось создать VPN-профиль"])))
                return
            }

            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = self.tunnelBundleId
            proto.serverAddress = serverName.isEmpty ? "SKILL VPN" : serverName
            proto.providerConfiguration = [
                "xrayJson": xrayJson,
                "dns": dns,
                "mtu": mtu
            ]

            mgr.protocolConfiguration = proto
            mgr.localizedDescription = "SKILL VPN"
            mgr.isEnabled = true

            mgr.saveToPreferences { saveError in
                if let saveError = saveError {
                    completion(.failure(saveError))
                    return
                }
                mgr.loadFromPreferences { loadError in
                    if let loadError = loadError {
                        completion(.failure(loadError))
                        return
                    }
                    do {
                        try mgr.connection.startVPNTunnel()
                        completion(.success(()))
                    } catch {
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    func disconnect() {
        manager?.connection.stopVPNTunnel()
    }

    func requestLogs(completion: @escaping (String) -> Void) {
        guard let session = manager?.connection as? NETunnelProviderSession,
              session.status == .connected || session.status == .connecting else {
            completion("Туннель не запущен. Подключитесь к серверу, чтобы увидеть лог Xray.")
            return
        }
        guard let data = "logs".data(using: .utf8) else {
            completion("Ошибка запроса логов.")
            return
        }
        do {
            try session.sendProviderMessage(data) { resp in
                if let resp = resp, let text = String(data: resp, encoding: .utf8), !text.isEmpty {
                    completion(text)
                } else {
                    completion("Лог пока пуст.")
                }
            }
        } catch {
            completion("Не удалось получить лог: \(error.localizedDescription)")
        }
    }
}
