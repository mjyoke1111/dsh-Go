import CryptoKit
import Flutter
import Security
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let channelName = "io.github.mjyoke1111.dsh_feather/runtime"
  private static let keychainService = "io.github.mjyoke1111.dshFeather.secrets"
  private static let keychainAccount = "master-aes256-gcm-v1"
  private static let encPrefix = "enc:v1:"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "encryptSecret":
        guard let args = call.arguments as? [String: Any],
              let plaintext = args["plaintext"] as? String else {
          result(FlutterError(code: "INVALID_ARGS", message: "Missing plaintext", details: nil))
          return
        }
        do {
          result(try Self.encryptSecret(plaintext))
        } catch {
          result(FlutterError(code: "KEYSTORE_ERROR", message: error.localizedDescription, details: nil))
        }
      case "decryptSecret":
        guard let args = call.arguments as? [String: Any],
              let ciphertext = args["ciphertext"] as? String else {
          result(FlutterError(code: "INVALID_ARGS", message: "Missing ciphertext", details: nil))
          return
        }
        result(Self.decryptSecret(ciphertext))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func loadExistingMasterKey() throws -> SymmetricKey? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecSuccess {
      guard let data = item as? Data, data.count == 32 else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
      }
      return SymmetricKey(data: data)
    }
    if status == errSecItemNotFound {
      return nil
    }
    throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
  }

  private static func loadOrCreateMasterKey(allowRetry: Bool = true) throws -> SymmetricKey {
    if let existing = try loadExistingMasterKey() {
      return existing
    }

    let key = SymmetricKey(size: .bits256)
    let keyData = key.withUnsafeBytes { Data($0) }
    let addQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
      kSecValueData as String: keyData,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    if addStatus == errSecDuplicateItem && allowRetry {
      return try loadOrCreateMasterKey(allowRetry: false)
    }
    guard addStatus == errSecSuccess else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(addStatus))
    }
    return key
  }

  private static func encryptSecret(_ plaintext: String) throws -> String {
    let key = try loadOrCreateMasterKey()
    let sealed = try AES.GCM.seal(Data(plaintext.utf8), using: key)
    guard let combined = sealed.combined else {
      throw NSError(domain: "DSHFeatherCrypto", code: -1)
    }
    return encPrefix + combined.base64EncodedString()
  }

  private static func decryptSecret(_ payload: String) -> String? {
    guard payload.hasPrefix(encPrefix) else { return payload }
    let encoded = String(payload.dropFirst(encPrefix.count))
    guard let combined = Data(base64Encoded: encoded),
          let key = try? loadExistingMasterKey(),
          let sealedBox = try? AES.GCM.SealedBox(combined: combined),
          let plain = try? AES.GCM.open(sealedBox, using: key) else {
      return nil
    }
    return String(data: plain, encoding: .utf8)
  }
}
