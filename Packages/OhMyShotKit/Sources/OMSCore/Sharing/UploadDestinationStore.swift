import Foundation
import Observation

/// The destinations the user set up and which one is chosen by default, kept in the app's defaults.
///
/// Only what is not secret is saved there, as JSON. Secrets go to the `SecretStore` under the destination's
/// id, and are removed with the destination.
@MainActor
@Observable
public final class UploadDestinationStore {
    public private(set) var destinations: [UploadDestination]

    /// The destination used when a share does not name one. Always one of `destinations`, or nil when empty.
    public private(set) var defaultDestinationID: UUID? {
        didSet { defaults.set(defaultDestinationID?.uuidString, forKey: Key.defaultDestinationID) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public let secrets: any SecretStore
    @ObservationIgnored private var pendingMigrations: [UUID: UploadDestination] = [:]

    private enum Key {
        static let destinations = "uploadDestinations"
        static let defaultDestinationID = "uploadDefaultDestinationID"
    }

    public init(defaults: UserDefaults = .standard, secrets: any SecretStore) {
        self.defaults = defaults
        self.secrets = secrets
        let saved = defaults.data(forKey: Key.destinations)
            .flatMap { try? JSONDecoder().decode([UploadDestination].self, from: $0) } ?? []
        destinations = saved
        let chosen = defaults.string(forKey: Key.defaultDestinationID).flatMap(UUID.init(uuidString:))
        defaultDestinationID = saved.contains { $0.id == chosen } ? chosen : saved.first?.id
        var migrated = false
        for index in destinations.indices {
            let clean = Self.separatingQuery(in: destinations[index])
            guard clean.destination != destinations[index] else { continue }
            do {
                for (field, value) in clean.secrets { try secrets.setSecret(value, field: field, of: clean.destination.id) }
                migrated = true
            } catch {
                // Keep only the existing legacy record until the Keychain accepts it. The uploader sees only the clean address.
                pendingMigrations[clean.destination.id] = destinations[index]
            }
            destinations[index] = clean.destination
        }
        if migrated { persist() }
    }

    public var defaultDestination: UploadDestination? {
        destinations.first { $0.id == defaultDestinationID }
    }

    public func destination(id: UUID) -> UploadDestination? {
        destinations.first { $0.id == id }
    }

    /// Adds a destination, or replaces the one with the same id, and stores its secrets.
    ///
    /// - Parameter secrets: Field name to value (see `SecretField`). A field left out keeps the value it
    ///   has, so a form that shows saved secrets as dots need not send them back; one that no longer
    ///   belongs to the destination is removed. The first destination becomes the default.
    /// - Throws: `SecretStoreError` if the Keychain refuses; the destination is then not saved.
    public func save(_ destination: UploadDestination, secrets values: [String: String] = [:]) throws {
        let clean = Self.separatingQuery(in: destination)
        let destination = clean.destination
        let embedded = pendingMigrations[destination.id].map(Self.separatingQuery)?.secrets ?? [:]
        let values = embedded.merging(clean.secrets) { _, edited in edited }.merging(values) { _, typed in typed }
        try validate(destination, secrets: values)
        try updateSecrets(values, of: destination)
        if let index = destinations.firstIndex(where: { $0.id == destination.id }) {
            destinations[index] = destination
        } else {
            destinations.append(destination)
        }
        if defaultDestinationID == nil { defaultDestinationID = destination.id }
        pendingMigrations[destination.id] = nil
        persist()
    }

    private func validate(_ destination: UploadDestination, secrets values: [String: String]) throws {
        switch destination.configuration {
        case .s3(let settings):
            guard destination.storageIdentity != nil, settings.publicBaseURL.map({ UploadAddress.base($0) != nil }) ?? true else {
                throw UploadError.invalidConfiguration(String(localized: "Enter the endpoint, such as https://s3.example.com.", bundle: .module))
            }
        case .webDAV(let settings):
            try validateWebDAV(settings, of: destination, password: values[SecretField.webDAVPassword])
        case .customHTTP(let settings):
            guard let url = UploadAddress.http(settings.requestURL), url.fragment == nil else {
                throw UploadError.invalidConfiguration(String(localized: "the request URL isn’t an http or https address", bundle: .module))
            }
        }
    }

    private func validateWebDAV(_ settings: WebDAVSettings, of destination: UploadDestination, password: String?) throws {
        guard destination.storageIdentity != nil, settings.publicBaseURL.map({ UploadAddress.base($0) != nil }) ?? true else {
            throw UploadError.invalidConfiguration(String(localized: "Enter the folder’s address, starting with http:// or https://.", bundle: .module))
        }
        if case .webDAV(let old)? = self.destination(id: destination.id)?.configuration,
           UploadAddress.origin(old.baseURL) != UploadAddress.origin(settings.baseURL),
           password?.isEmpty != false {
            throw UploadError.secretMissing(field: SecretField.webDAVPassword)
        }
    }

    private func updateSecrets(_ values: [String: String], of destination: UploadDestination) throws {
        let kept = Set(destination.secretFields)
        for (field, value) in values where kept.contains(field) {
            try saveSecret(value, field: field, of: destination)
        }
        guard let old = self.destination(id: destination.id) else { return }
        secrets.removeSecrets(old.secretFields.filter { !kept.contains($0) }, of: destination.id)
        if case .webDAV = old.configuration, !kept.contains(SecretField.webDAVPassword) {
            secrets.removeSecret(StoredWebDAVPassword.field, of: destination.id)
        }
    }

    private func saveSecret(_ value: String, field: String, of destination: UploadDestination) throws {
        if field == SecretField.webDAVPassword, case .webDAV(let settings) = destination.configuration,
           let origin = UploadAddress.origin(settings.baseURL) {
            try StoredWebDAVPassword(origin: origin, password: value).save(id: destination.id, to: secrets)
        } else {
            try secrets.setSecret(value, field: field, of: destination.id)
        }
    }

    /// Adds a destination read from a ShareX file, with the secrets that came with it.
    public func add(_ imported: ImportedUploader) throws {
        try save(imported.destination, secrets: imported.secrets)
    }

    public func remove(id: UUID) {
        guard let destination = destination(id: id) else { return }
        secrets.removeSecrets(destination.secretFields, of: id)
        if case .webDAV = destination.configuration { secrets.removeSecret(StoredWebDAVPassword.field, of: id) }
        destinations.removeAll { $0.id == id }
        if defaultDestinationID == id { defaultDestinationID = destinations.first?.id }
        pendingMigrations[id] = nil
        persist()
    }

    public func setDefault(id: UUID) {
        guard destinations.contains(where: { $0.id == id }) else { return }
        defaultDestinationID = id
    }

    public enum MoveDirection: Sendable {
        case up
        case down
    }

    public func move(fromOffsets source: IndexSet, toOffset target: Int) {
        let valid = IndexSet(source.filter { destinations.indices.contains($0) })
        guard !valid.isEmpty else { return }
        var list = destinations
        let moving = valid.sorted().map { list[$0] }
        for index in valid.sorted(by: >) { list.remove(at: index) }
        let shift = valid.filter { $0 < target }.count
        list.insert(contentsOf: moving, at: max(0, min(list.count, target - shift)))
        destinations = list
        persist()
    }

    /// Moves a single destination one step up or down and persists the new order.
    @discardableResult
    public func move(id: UUID, direction: MoveDirection) -> Bool {
        guard let index = destinations.firstIndex(where: { $0.id == id }) else { return false }
        let target: Int = switch direction {
        case .up: index - 1
        case .down: index + 1
        }
        guard destinations.indices.contains(target) else { return false }
        destinations.swapAt(index, target)
        persist()
        return true
    }

    /// Whether a secret is saved, without reading its value into the interface.
    public func hasSecret(_ field: String, of destination: UploadDestination) -> Bool {
        if field == SecretField.webDAVPassword, case .webDAV(let settings) = destination.configuration {
            guard let origin = UploadAddress.origin(settings.baseURL) else { return false }
            return StoredWebDAVPassword.read(at: origin, id: destination.id, from: secrets) != nil
        }
        return secrets.secret(field, of: destination.id) != nil
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(destinations.map { pendingMigrations[$0.id] ?? $0 }), forKey: Key.destinations)
    }

    private static func separatingQuery(in destination: UploadDestination) -> (destination: UploadDestination, secrets: [String: String]) {
        guard case .customHTTP(var settings) = destination.configuration else { return (destination, [:]) }
        let query = UploadAddress.splitQuery(settings.requestURL)
        guard query.address != settings.requestURL else { return (destination, [:]) }
        let inline = query.parameters.filter { !settings.parameterNames.contains($0.key) }
        settings.requestURL = query.address
        settings.parameterNames += inline.keys.sorted()
        var clean = destination
        clean.configuration = .customHTTP(settings)
        return (clean, Dictionary(uniqueKeysWithValues: inline.map { (SecretField.parameter($0.key), $0.value) }))
    }
}
