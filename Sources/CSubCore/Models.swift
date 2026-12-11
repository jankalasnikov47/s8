import Foundation

/// The tool an account signs in to. Each tool has its own selected account.
public enum Provider: String, Codable, CaseIterable, Sendable {
    /// Claude Code, signed in with a Claude subscription. Folder: `CLAUDE_CONFIG_DIR`.
    case claude
    /// OpenAI's Codex CLI, signed in with a ChatGPT subscription. Folder: `CODEX_HOME`.
    case codex
    /// Google's Antigravity CLI (`agy`), signed in with a Google account (Google AI Pro or Ultra, or
    /// a Google Cloud project). It keeps one sign-in for the whole Mac: see `Antigravity.swift`.
    case antigravity

    /// The name the app shows for the provider: the subscription, as on the tab (Claude, ChatGPT).
    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "ChatGPT"
        case .antigravity: return "Antigravity"
        }
    }

    /// The command line tool the account is used with.
    public var toolName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity CLI"
        }
    }

    /// The executable the launcher stands in for (Antigravity has no launcher: it is `agy` itself).
    public var binaryName: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .antigravity: return "agy"
        }
    }

    /// Each account signs in once in a folder of its own, and a switch only says which folder new
    /// sessions start with, so the launchers, project pins and the rules apply (Claude Code, Codex).
    /// Antigravity keeps one sign-in for the whole Mac instead: a switch signs `agy` in again in
    /// the browser, for every `agy` session at once, and none of those apply.
    public var keepsAccountsInFolders: Bool { self != .antigravity }
}

public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var configDir: String
    public var provider: Provider
    public var chainedStatusLineCommand: String?
    public var createdAt: Date

    public init(
        id: String,
        name: String,
        configDir: String,
        provider: Provider = .claude,
        chainedStatusLineCommand: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.configDir = configDir
        self.provider = provider
        self.chainedStatusLineCommand = chainedStatusLineCommand
        self.createdAt = createdAt
    }

    /// Profiles written before OpenAI support have no `provider`: they are Claude accounts.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        configDir = try c.decode(String.self, forKey: .configDir)
        provider = try c.decodeIfPresent(Provider.self, forKey: .provider) ?? .claude
        chainedStatusLineCommand = try c.decodeIfPresent(String.self, forKey: .chainedStatusLineCommand)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
    }
}

public struct ProfilesFile: Codable, Equatable, Sendable {
    public var version: Int
    public var profiles: [Profile]

    public init(version: Int = 1, profiles: [Profile] = []) {
        self.version = version
        self.profiles = profiles
    }
}

public struct RateWindow: Codable, Equatable, Sendable {
    public var usedPercentage: Double
    public var resetsAt: Date?

    public init(usedPercentage: Double, resetsAt: Date?) {
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
    }
}

public struct ScopedRateWindow: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name.lowercased() }
    public var name: String
    public var usedPercentage: Double
    public var resetsAt: Date?
    /// The window's length when it is not a weekly model limit: Antigravity's model groups have a
    /// 5-hour window as well as a weekly one. Nil: weekly, like Claude Code's Fable limit.
    public var windowMinutes: Int?

    public init(name: String, usedPercentage: Double, resetsAt: Date?, windowMinutes: Int? = nil) {
        self.name = name
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
    }
}

public struct ProfileUsage: Codable, Equatable, Sendable {
    public var fiveHour: RateWindow?
    public var sevenDay: RateWindow?
    public var scopedLimits: [ScopedRateWindow]?
    /// The reading lists every limit the account has (Claude Code's `limits`), so a window it
    /// leaves out does not apply to the account. Nil: a missing window is simply unread.
    public var isComplete: Bool?
    /// What the 5-hour and weekly windows are the limits of, when the account has several: the
    /// model group Antigravity counts them for ("Gemini Pro"). Nil: the account's own limits.
    public var windowsLabel: String?
    public var updatedAt: Date

    public init(
        fiveHour: RateWindow? = nil,
        sevenDay: RateWindow? = nil,
        scopedLimits: [ScopedRateWindow]? = nil,
        isComplete: Bool? = nil,
        windowsLabel: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.scopedLimits = scopedLimits
        self.isComplete = isComplete
        self.windowsLabel = windowsLabel
        self.updatedAt = updatedAt
    }
}

public struct UsageFile: Codable, Equatable, Sendable {
    public var version: Int
    public var profiles: [String: ProfileUsage]

    public init(version: Int = 1, profiles: [String: ProfileUsage] = [:]) {
        self.version = version
        self.profiles = profiles
    }
}

public struct EffectiveWindow: Codable, Equatable, Sendable {
    public var usedPercentage: Double
    public var remainingPercentage: Double
    public var resetsAt: Date?
    public var isExpired: Bool
    public var isKnown: Bool

    public init(
        usedPercentage: Double,
        resetsAt: Date?,
        isExpired: Bool,
        isKnown: Bool
    ) {
        let clamped = max(0.0, usedPercentage)
        self.usedPercentage = clamped
        self.remainingPercentage = max(0.0, 100.0 - clamped)
        self.resetsAt = resetsAt
        self.isExpired = isExpired
        self.isKnown = isKnown
    }
}

public struct EffectiveScopedWindow: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name.lowercased() }
    public var name: String
    public var window: EffectiveWindow
    /// See `ScopedRateWindow.windowMinutes`; nil is a weekly limit.
    public var windowMinutes: Int?

    /// A weekly limit gets the week's pace, a burn-down and a reminder before it resets; a 5-hour
    /// one (an Antigravity model group's) does not.
    public var isWeekly: Bool { windowMinutes.map { $0 >= 6 * 24 * 60 } ?? true }

    public init(name: String, window: EffectiveWindow, windowMinutes: Int? = nil) {
        self.name = name
        self.window = window
        self.windowMinutes = windowMinutes
    }
}

/// Which quota scope is evaluated when picking or checking an account.
public enum UsageScope: String, Codable, Equatable, Sendable {
    /// Regular models (5-hour and weekly windows).
    case regular
    /// Fable sessions (5-hour, weekly, and Fable's own scoped weekly limit).
    case fable
}

public struct ProfileSnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: String { profile.id }
    public var profile: Profile
    public var isActive: Bool
    public var isRecommended: Bool
    /// Neither the 5-hour nor the weekly regular window is at the threshold.
    public var isAvailable: Bool
    /// Regular windows and Fable's scoped model limit (if known) are all under the threshold.
    public var isFableAvailable: Bool
    /// Every limit the account has is read (see `ProfileSelector.isConfirmed`): the 5-hour and
    /// weekly windows both, or all the windows a complete reading lists.
    public var isConfirmed: Bool
    public var isSignedIn: Bool
    public var accountEmail: String?
    /// The subscription plan, when the tool reports one (Codex: "Plus", "Pro").
    public var plan: String?
    public var fiveHour: EffectiveWindow
    public var sevenDay: EffectiveWindow
    public var scopedLimits: [EffectiveScopedWindow]
    public var remainingHeadroom: Double
    public var lastUpdatedAt: Date?
    /// Claude Code's own limit resets for this Claude account, as far as it keeps them on disk.
    public var limitResets: LimitResets?
    /// See `ProfileUsage.windowsLabel`: the model group the 5-hour and weekly windows belong to.
    public var windowsLabel: String?

    /// Fable's scoped weekly limit, when Claude Code reported one.
    public var fableWindow: EffectiveScopedWindow? {
        scopedLimits.first { $0.name.lowercased().contains("fable") }
    }

    /// The account has no 5-hour limit: its reading is complete and lists none (some Claude plans
    /// have only weekly limits, like ChatGPT's Pro Lite). Not the same as a window never read.
    public var hasNoFiveHourLimit: Bool {
        !fiveHour.isKnown && isConfirmed
    }

    /// True when Fable's own limit is exhausted while regular quota (5h + 7d) still has headroom.
    public var isFableOnlyOut: Bool {
        isAvailable && !isFableAvailable
    }

    public init(
        profile: Profile,
        isActive: Bool,
        isRecommended: Bool,
        isAvailable: Bool,
        isFableAvailable: Bool? = nil,
        isConfirmed: Bool = true,
        isSignedIn: Bool = true,
        accountEmail: String? = nil,
        plan: String? = nil,
        fiveHour: EffectiveWindow,
        sevenDay: EffectiveWindow,
        scopedLimits: [EffectiveScopedWindow] = [],
        lastUpdatedAt: Date?
    ) {
        self.profile = profile
        self.isActive = isActive
        self.isRecommended = isRecommended
        self.isAvailable = isAvailable
        self.isFableAvailable = isFableAvailable ?? isAvailable
        self.isConfirmed = isConfirmed
        self.isSignedIn = isSignedIn
        self.accountEmail = accountEmail
        self.plan = plan
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.scopedLimits = scopedLimits
        // Tightest regular window with a reading; Fable has its own model route so exhausting Fable
        // does not hide remaining regular quota for Opus, Sonnet or Haiku.
        self.remainingHeadroom = [fiveHour, sevenDay]
            .filter(\.isKnown)
            .map(\.remainingPercentage)
            .min() ?? 100
        self.lastUpdatedAt = lastUpdatedAt
    }
}

public struct SelectionResult: Codable, Equatable, Sendable {
    public var selectedProfileId: String?
    public var selectedProfileName: String?
    public var reason: String
    public var thresholdPercent: Double
    public var nextResetProfileId: String?
    public var nextResetAt: Date?
    public var rankedAvailableIds: [String]
    public var cappedIds: [String]

    public init(
        selectedProfileId: String?,
        selectedProfileName: String?,
        reason: String,
        thresholdPercent: Double,
        nextResetProfileId: String?,
        nextResetAt: Date?,
        rankedAvailableIds: [String],
        cappedIds: [String]
    ) {
        self.selectedProfileId = selectedProfileId
        self.selectedProfileName = selectedProfileName
        self.reason = reason
        self.thresholdPercent = thresholdPercent
        self.nextResetProfileId = nextResetProfileId
        self.nextResetAt = nextResetAt
        self.rankedAvailableIds = rankedAvailableIds
        self.cappedIds = cappedIds
    }
}

public enum CSubError: Error, LocalizedError, Equatable, Sendable {
    case invalidProfileName(String)
    case profileAlreadyExists(String)
    case profileNotFound(String)
    case noProfilesConfigured
    case noAvailableProfile(String)
    case unsafePurgePath(String)
    case realClaudeNotFound
    case realCodexNotFound
    case realAgyNotFound
    /// Antigravity keeps one sign-in per Mac: an account is used by signing `agy` in again.
    case needsAntigravitySignIn(String)
    case ioError(String)
    case invalidJSON(String)

    public var errorDescription: String? {
        switch self {
        case .invalidProfileName(let name):
            return "Invalid profile name '\(name)'. Use letters, numbers, dots, underscores, or hyphens."
        case .profileAlreadyExists(let id):
            return "Profile '\(id)' already exists."
        case .profileNotFound(let id):
            return "Profile '\(id)' not found."
        case .noProfilesConfigured:
            return "No profiles configured. Add one with: csub add <name>"
        case .noAvailableProfile(let detail):
            return detail
        case .unsafePurgePath(let path):
            return "Refusing to purge '\(path)' because it is outside the managed ~/.claude-profiles or ~/.codex-profiles directory."
        case .realClaudeNotFound:
            return "Could not locate the real unmodified 'claude' binary on PATH or in standard locations."
        case .realCodexNotFound:
            return "Could not locate the real unmodified 'codex' binary on PATH or in standard locations. Install Codex first: https://developers.openai.com/codex/cli"
        case .realAgyNotFound:
            return "Could not locate the Antigravity CLI ('agy') on PATH or in standard locations. Install it first: https://antigravity.google/docs/install"
        case .needsAntigravitySignIn(let id):
            return "agy keeps one sign-in per Mac, so using '\(id)' means signing agy out and in again with that Google account. Run in a terminal: csub switch \(id)"
        case .ioError(let message):
            return message
        case .invalidJSON(let message):
            return "Invalid JSON: \(message)"
        }
    }
}

public enum CSubJSON {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
