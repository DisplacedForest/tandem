import Foundation
import Security
import LocalAuthentication

final class NativeOtherAppKeychain: @unchecked Sendable {
    enum Answer { case allow, deny }
    var items: [String: String] = [:]
    var foreign: Set<String> = []
    var answer = Answer.allow
    var asked: [String] = []
    var interaction = true

    private func account(_ query: CFDictionary) -> String { (query as! [String: Any])[kSecAttrAccount as String] as? String ?? "" }

    private func quiet(_ query: CFDictionary) -> Bool {
        let context = (query as! [String: Any])[kSecUseAuthenticationContext as String] as? LAContext
        return context?.interactionNotAllowed == true || !interaction
    }

    private func reach(_ query: CFDictionary) -> OSStatus {
        let name = account(query)
        guard items[name] != nil else { return errSecItemNotFound }
        guard foreign.contains(name) else { return errSecSuccess }
        if quiet(query) { return errSecInteractionNotAllowed }
        asked.append(name)
        return answer == .allow ? errSecSuccess : errSecAuthFailed
    }

    var store: KeychainNativeCredentialStore {
        var operations = NativeKeychainOperations()
        operations.interactionAllowed = { (errSecSuccess, self.interaction) }
        operations.setInteraction = { self.interaction = $0; return errSecSuccess }
        operations.read = { query, result in
            let status = self.reach(query)
            guard status == errSecSuccess else { return status }
            result?.pointee = Data((self.items[self.account(query)] ?? "").utf8) as CFData
            return errSecSuccess
        }
        operations.update = { query, attributes in
            let status = self.reach(query)
            guard status == errSecSuccess else { return status }
            guard let data = (attributes as! [String: Any])[kSecValueData as String] as? Data else { return errSecParam }
            self.items[self.account(query)] = String(decoding: data, as: UTF8.self)
            return errSecSuccess
        }
        operations.add = { item, _ in
            let name = self.account(item)
            guard self.items[name] == nil else { return errSecDuplicateItem }
            guard let data = (item as! [String: Any])[kSecValueData as String] as? Data else { return errSecParam }
            self.items[name] = String(decoding: data, as: UTF8.self)
            return errSecSuccess
        }
        operations.delete = { query in
            let name = self.account(query)
            guard self.items.removeValue(forKey: name) != nil else { return errSecItemNotFound }
            self.foreign.remove(name)
            return errSecSuccess
        }
        operations.refreshLabel = { _ in errSecSuccess }
        return KeychainNativeCredentialStore(operations: operations)
    }

    func list(_ name: String) -> Set<String> {
        guard let value = items[name], let ids = try? JSONDecoder().decode(Set<String>.self, from: Data(value.utf8)) else { return [] }
        return ids
    }
}

@MainActor
enum NativeMCPKeychainApprovalSelftest {
    typealias Disk = NativeMCPLaunchSelftest.Disk
    static let id = NativeMCPAddressBookSelftest.id
    static let address = NativeMCPAddressBookSelftest.address
    static let earlier = ["0a1b2c3d-1111-4222-8333-944455556666", "0a1b2c3d-7777-4888-8999-a00011112222"]
    static let token = "synthetic-approval-token"

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NativeToolError.failed(message) }
    }

    static func row(_ extra: [String: Any] = [:]) -> [String: Any] {
        NativeMCPAddressBookSelftest.row(address, ["authentication": "bearer"].merging(extra) { $1 })
    }

    static func list(_ ids: [String]) -> String { String(decoding: (try? JSONEncoder().encode(ids.sorted())) ?? Data(), as: UTF8.self) }

    static func leftovers() -> NativeOtherAppKeychain {
        let keychain = NativeOtherAppKeychain()
        keychain.items = [NativeMCPAddressBook.holders: list(earlier), NativeMCPTokenKeeper.holders: list(earlier)]
        for old in earlier { keychain.items[NativeMCPAddressBook.account(old)] = "http://earlier.local:9000/private_" + old }
        keychain.foreign = Set(keychain.items.keys)
        return keychain
    }

    static func installed() -> (Disk, NativeOtherAppKeychain) {
        let keychain = NativeOtherAppKeychain()
        let saved = String(decoding: (try? JSONSerialization.data(withJSONObject: ["endpoint": address, "token": token])) ?? Data(), as: UTF8.self)
        keychain.items = [NativeMCPAddressBook.holders: list([id]), NativeMCPAddressBook.account(id): address,
                          NativeMCPTokenKeeper.holders: list([id]), NativeMCPTokenKeeper.account(id): saved]
        keychain.foreign = Set(keychain.items.keys)
        let disk = Disk(["native_mcp_servers": [row(["url": "http://house.local", "address_saved": true])], "other": "kept"])
        return (disk, keychain)
    }

    static func open(_ disk: Disk, _ keychain: NativeOtherAppKeychain) throws -> (NativeMCPManager, ConfigStore) {
        let keys = keychain.store
        let connection = NativeMCPChangesConnection([NativeMCPChangesSelftest.tool("look", readOnly: true)])
        let rows = NativeMCPAddressBook(store: keys).resolved(disk.contents["native_mcp_servers"] as? [[String: Any]] ?? [])
        let (servers, failure) = NativeMCPServerConfiguration.load(["native_mcp_servers": rows])
        try check(failure == nil, "The service loads: \(failure ?? "")")
        let manager = NativeMCPManager(servers: servers, authenticatedFactory: { _, _ in connection }, tokens: keys, prunesTokens: true,
                                       reconnectDelays: [.milliseconds(5), .milliseconds(20)])
        let config = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents }, nativeMCP: manager, cleansRetiredKeys: true, writeConfiguration: {
            if disk.broken { throw NativeMCPTransportError.network }
            disk.contents = $0
        })
        return (manager, config)
    }

    static func message(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch { return IntegrationsText.message(error) }
    }

    static func run() async throws {
        try await installs()
        try await declines()
        try await connects()
        try await removes()
        print("NATIVE MCP KEYCHAIN APPROVAL SELFTEST OK")
    }

    static func installs() async throws {
        let disk = Disk(["other": "kept"]), keychain = leftovers()
        let before = keychain.items
        let (_, config) = try open(disk, keychain)
        try await Task.sleep(for: .milliseconds(40))
        try check(keychain.asked.isEmpty && keychain.items == before && keychain.interaction, "Opening the app never asks about items another app identifier saved, and leaves them alone")
        try config.addNativeMCPServer(row())
        try check(keychain.asked.contains(NativeMCPAddressBook.holders), "Installing lets macOS ask about the saved list")
        try check(keychain.items[NativeMCPAddressBook.account(id)] == address, "After approval the address is saved in the keychain")
        try check(keychain.list(NativeMCPAddressBook.holders) == [id] && earlier.allSatisfy { keychain.items[NativeMCPAddressBook.account($0)] == nil },
                  "The saved list holds the new service, and addresses of services that are gone are cleared as after any change")
        try check(keychain.list(NativeMCPTokenKeeper.holders) == Set(earlier), "Installing leaves the token list alone")
        let saved = NativeMCPAddressBookSelftest.saved(disk)
        try check(saved["url"] as? String == "http://house.local" && saved["address_saved"] as? Bool == true && disk.contents["other"] as? String == "kept",
                  "After approval the service is installed")
        try check(config.nativeMCP.servers.first?.configuration.endpoint.absoluteString == address && keychain.interaction, "The installed service keeps its whole address")
        keychain.asked = []
        let tag = config.nativeMCP.servers.first?.configuration.ruleTag ?? ""
        try check(config.setNativeMCPPermission(NativeServiceSetting(tag: tag, toolID: nil, allowed: true)) && keychain.asked.isEmpty,
                  "Saving a permission, which also happens without a click, is saved and never asks")
    }

    static func declines() async throws {
        let disk = Disk(["other": "kept"]), keychain = leftovers()
        let before = keychain.items
        let (_, config) = try open(disk, keychain)
        keychain.answer = .deny
        let shown = message { try config.addNativeMCPServer(row()) }
        try check(shown == "The service's address couldn't be saved in your keychain, so nothing was changed. Try again.", "Declining shows the line that was already there: \(shown ?? "none")")
        try check(!keychain.asked.isEmpty && keychain.items == before, "Declining leaves the keychain as it was")
        try check(disk.contents["native_mcp_servers"] == nil && config.nativeMCP.servers.isEmpty, "Declining installs nothing")
    }

    static func connects() async throws {
        let (disk, keychain) = installed()
        let (manager, config) = try open(disk, keychain)
        try await Task.sleep(for: .milliseconds(60))
        try check(keychain.asked.isEmpty && manager.servers.first?.connected != true, "Opening the app and reconnecting on its own never ask")
        keychain.answer = .deny
        await manager.connect(id)
        try check(!keychain.asked.isEmpty && manager.servers.first?.connected != true && keychain.items[NativeMCPTokenKeeper.account(id)] != nil,
                  "Declining on Connect leaves the service as it was")
        keychain.answer = .allow
        keychain.asked = []
        await manager.connect(id)
        try check(keychain.asked.contains(NativeMCPAddressBook.account(id)) && keychain.asked.contains(NativeMCPTokenKeeper.account(id)), "Connect lets macOS ask about the address and the token")
        try check(manager.servers.first?.connected == true && manager.servers.first?.configuration.endpoint.absoluteString == address, "After approval Connect connects with the saved token")
        keychain.asked = []
        await manager.disconnect(id)
        try check(keychain.items[NativeMCPTokenKeeper.account(id)] == nil && !keychain.list(NativeMCPTokenKeeper.holders).contains(id), "Disconnect removes the token and its entry in the saved list")
        try check(keychain.asked.contains(NativeMCPTokenKeeper.holders), "Disconnect lets macOS ask about the saved list")
        await manager.connect(id, token: token)
        try check(manager.servers.first?.connected == true && keychain.items[NativeMCPTokenKeeper.account(id)] != nil && keychain.list(NativeMCPTokenKeeper.holders).contains(id),
                  "Connecting with a token saves it again")
        try check(config.nativeMCPServerRows.count == 1, "The service stays installed through Connect and Disconnect")
    }

    static func removes() async throws {
        let (disk, keychain) = installed()
        let (manager, config) = try open(disk, keychain)
        let before = keychain.items, written = disk.contents
        keychain.answer = .deny
        let shown = message { try config.removeNativeMCPServer(id: id) }
        try check(shown == "The saved token couldn't be read from your keychain, so nothing was changed. Disconnect the service first, then try again.", "Declining on Remove shows the line that was already there: \(shown ?? "none")")
        try check(keychain.items == before && NSDictionary(dictionary: disk.contents).isEqual(to: written) && manager.servers.count == 1, "Declining on Remove changes nothing")
        keychain.answer = .allow
        keychain.asked = []
        try config.removeNativeMCPServer(id: id)
        try check(keychain.asked.contains(NativeMCPTokenKeeper.account(id)), "Remove lets macOS ask about the token")
        try check(keychain.items[NativeMCPTokenKeeper.account(id)] == nil && keychain.items[NativeMCPAddressBook.account(id)] == nil, "After approval Remove takes the token and the address out of the keychain")
        try check(disk.contents["native_mcp_servers"] == nil && manager.servers.isEmpty, "After approval the service is removed")
    }
}
