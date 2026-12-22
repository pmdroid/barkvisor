import Foundation
import GRDB

public struct User: Codable, Sendable, FetchableRecord, PersistableRecord, TableRecord {
    public static let databaseTableName = "users"

    public var id: String
    public var username: String
    public var password: String // empty string = no password set yet (requires setup)
    public var createdAt: String
    /// `admin` or `inference`. Existing Homes default admin (M012).
    public var role: String

    public enum Columns {
        public static let id = Column(CodingKeys.id)
        public static let username = Column(CodingKeys.username)
        public static let password = Column(CodingKeys.password)
        public static let createdAt = Column(CodingKeys.createdAt)
        public static let role = Column(CodingKeys.role)
    }

    public init(
        id: String,
        username: String,
        password: String,
        createdAt: String,
        role: String = UserRole.admin.rawValue,
    ) {
        self.id = id
        self.username = username
        self.password = password
        self.createdAt = createdAt
        self.role = role
    }

    public var userRole: UserRole {
        UserRolePolicy.parseStored(role)
    }

    public var hasPassword: Bool {
        !password.isEmpty
    }

    public static func hasProvisionedAdmin(_ db: Database) throws -> Bool {
        if try User.filter(User.Columns.password != "").fetchCount(db) > 0 {
            return true
        }
        if try PasskeyCredential.fetchCount(db) > 0 {
            return true
        }
        return try fetchAdminWithoutPasskey(db) != nil
    }

    public static func fetchProvisionedAdmin(_ db: Database) throws -> User? {
        if let user = try User.filter(User.Columns.password != "").order(User.Columns.createdAt.asc).fetchOne(db) {
            return user
        }
        guard let passkey = try PasskeyCredential.order(PasskeyCredential.Columns.createdAt.asc).fetchOne(db) else {
            return try fetchAdminWithoutPasskey(db)
        }
        return try User.fetchOne(db, key: passkey.userId)
    }

    static let withoutPasskeyKey = "setup.finished_without_passkey"

    /// Setup can finish where no passkey works. That person signs in with one-time codes until
    /// they add a passkey, and counts as the admin from then on.
    public static func finishSetupWithoutPasskey(_ user: User, db: Database) throws {
        try AppSetting(key: withoutPasskeyKey, value: user.id).save(db, onConflict: .replace)
    }

    private static func fetchAdminWithoutPasskey(_ db: Database) throws -> User? {
        guard let id = try AppSetting.fetchOne(db, key: withoutPasskeyKey)?.value else { return nil }
        return try User.fetchOne(db, key: id)
    }

    /// The person setup is for. Has no password or passkey until they add one.
    public static func ensureSetupAdmin(_ db: Database) throws -> User {
        if let existing = try User.filter(User.Columns.username == "admin").fetchOne(db) {
            return existing
        }
        if let existing = try User.fetchOne(db) {
            return existing
        }
        let user = User(
            id: UUID().uuidString,
            username: "admin",
            password: "",
            createdAt: iso8601.string(from: Date()),
            role: UserRolePolicy.roleForNewUser(existingUserCount: 0).rawValue,
        )
        try user.insert(db)
        return user
    }
}
