import Foundation

struct LicenseValidationResponse: Codable {
    let id: String
    let status: String
    let key: String
    let activation: LicenseActivation?
}

struct LicenseActivation: Codable {
    let id: String
    let label: String
}

struct LicenseActivationResponse: Codable {
    let id: String
    let license_key_id: String
    let label: String
}

enum LicenseStatus {
    case valid
    case invalid(String)
    case error(String)
}

@MainActor
final class LicenseService {
    static let shared = LicenseService()

    /// 라이선스를 판 Polar 조직. 2027년 1월에 DiskPangPang 전용 조직으로 옮겼고,
    /// 그 전에 판 키는 기존 조직(Unlimiting Studio)에만 있으므로 둘 다 찾는다.
    private let organizationIds = [
        "3f0705ba-d665-4da6-ab8e-322f999ac9a8",
        "4f4403a6-7515-4a25-a081-ff41be227676",
    ]
    private let polarVersion = "2026-10"
    private let validateURL = "https://api.polar.sh/v1/customer-portal/license-keys/validate"
    private let activateURL = "https://api.polar.sh/v1/customer-portal/license-keys/activate"

    private let licenseKeyKey = "diskpangpang_license_key"
    private let activationIdKey = "diskpangpang_activation_id"

    var storedLicenseKey: String? {
        UserDefaults.standard.string(forKey: licenseKeyKey)
    }

    var storedActivationId: String? {
        UserDefaults.standard.string(forKey: activationIdKey)
    }

    var isActivated: Bool {
        storedLicenseKey != nil && storedActivationId != nil
    }

    func activate(key: String) async -> LicenseStatus {
        // First validate the key
        let (validateResult, organizationId) = await findLicense(key: key)
        guard case .valid = validateResult, let organizationId else {
            return validateResult
        }

        // Activate on this device
        let label = Host.current().localizedName ?? "Mac"
        guard let url = URL(string: activateURL) else {
            return .error("잘못된 URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(polarVersion, forHTTPHeaderField: "Polar-Version")

        let body: [String: Any] = [
            "key": key,
            "organization_id": organizationId,
            "label": label
        ]

        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .error("서버 응답 오류")
            }

            if httpResponse.statusCode == 200 {
                let activation = try JSONDecoder().decode(LicenseActivationResponse.self, from: data)
                UserDefaults.standard.set(key, forKey: licenseKeyKey)
                UserDefaults.standard.set(activation.id, forKey: activationIdKey)
                return .valid
            } else if httpResponse.statusCode == 403 {
                return .invalid("활성화 한도 초과 (최대 3대)")
            } else {
                return .invalid("활성화 실패 (코드: \(httpResponse.statusCode))")
            }
        } catch {
            return .error("네트워크 오류: \(error.localizedDescription)")
        }
    }

    func validate(key: String) async -> LicenseStatus {
        await findLicense(key: key).status
    }

    /// 키가 있는 조직을 찾아 상태와 함께 돌려준다. 404(그 조직에 없는 키)일 때만 다음 조직을 본다.
    private func findLicense(key: String) async -> (status: LicenseStatus, organizationId: String?) {
        for organizationId in organizationIds {
            if let status = await validate(key: key, organizationId: organizationId) {
                return (status, organizationId)
            }
        }
        return (.invalid("유효하지 않은 라이선스 키입니다"), nil)
    }

    /// 그 조직에 없는 키면 nil이다.
    private func validate(key: String, organizationId: String) async -> LicenseStatus? {
        guard let url = URL(string: validateURL) else {
            return .error("잘못된 URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(polarVersion, forHTTPHeaderField: "Polar-Version")

        var body: [String: Any] = [
            "key": key,
            "organization_id": organizationId
        ]

        if let activationId = storedActivationId {
            body["activation_id"] = activationId
        }

        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .error("서버 응답 오류")
            }

            if httpResponse.statusCode == 200 {
                let result = try JSONDecoder().decode(LicenseValidationResponse.self, from: data)
                if result.status == "granted" {
                    return .valid
                } else {
                    return .invalid("라이선스가 비활성화 상태입니다 (\(result.status))")
                }
            } else if httpResponse.statusCode == 404 {
                return nil
            } else {
                return .invalid("검증 실패 (코드: \(httpResponse.statusCode))")
            }
        } catch {
            // Offline grace: if previously activated, allow usage
            if isActivated {
                return .valid
            }
            return .error("네트워크 오류: \(error.localizedDescription)")
        }
    }

    func revalidateStoredKey() async -> LicenseStatus {
        guard let key = storedLicenseKey else {
            return .invalid("저장된 라이선스 없음")
        }
        return await validate(key: key)
    }

    func clearLicense() {
        UserDefaults.standard.removeObject(forKey: licenseKeyKey)
        UserDefaults.standard.removeObject(forKey: activationIdKey)
    }
}
