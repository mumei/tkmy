import Foundation

public struct PricingCatalog: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let effectiveDate: String
    public let provenance: [PricingProvenance]
    public let models: [ModelPricing]

    public init(
        schemaVersion: Int,
        effectiveDate: String,
        provenance: [PricingProvenance],
        models: [ModelPricing]
    ) {
        self.schemaVersion = schemaVersion
        self.effectiveDate = effectiveDate
        self.provenance = provenance
        self.models = models
    }

    public static func decode(from data: Data, decoder: JSONDecoder = JSONDecoder()) throws -> PricingCatalog {
        try decoder.decode(PricingCatalog.self, from: data)
    }

    public static func bundled() throws -> PricingCatalog {
        guard let url = packagedCatalogURL
            ?? Bundle.module.url(forResource: "model-pricing", withExtension: "json") else {
            throw PricingCatalogError.bundledCatalogMissing
        }
        return try decode(from: Data(contentsOf: url))
    }

    /// SwiftPM looks for resource bundles beside the executable, while a
    /// packaged macOS app stores them in Contents/Resources. Check the app's
    /// standard resource directory before falling back to SwiftPM's accessor.
    private static var packagedCatalogURL: URL? {
        packagedCatalogURL(in: Bundle.main.resourceURL)
    }

    static func packagedCatalogURL(in resources: URL?) -> URL? {
        guard let resources else { return nil }
        let url = resources
            .appendingPathComponent("TKMY_UsagePricing.bundle", isDirectory: true)
            .appendingPathComponent("model-pricing.json", isDirectory: false)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func validated() throws -> PricingCatalog {
        guard schemaVersion == 1 else {
            throw PricingCatalogError.unsupportedSchemaVersion(schemaVersion)
        }

        let dateFormatter = Self.pricingDateFormatter()
        var names = Set<String>()
        for model in models {
            guard !model.canonicalName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PricingCatalogError.emptyModelName
            }
            _ = try model.resolvedPricePeriods(using: dateFormatter)
            for name in [model.canonicalName] + model.aliases {
                let normalized = Self.normalize(name)
                guard !normalized.isEmpty else { throw PricingCatalogError.emptyAlias(model.canonicalName) }
                guard names.insert(normalized).inserted else {
                    throw PricingCatalogError.duplicateModelOrAlias(name)
                }
            }
        }
        return self
    }

    public func pricing(for modelName: String) -> ModelPricing? {
        let requested = Self.normalize(modelName)
        let requestedWithoutSnapshot = Self.removingSnapshotDate(from: requested)
        return models.first { model in
            let names = [model.canonicalName] + model.aliases
            return names.contains {
                let candidate = Self.normalize($0)
                return candidate == requested || Self.removingSnapshotDate(from: candidate) == requestedWithoutSnapshot
            }
        }
    }

    static func normalize(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func pricingDateFormatter() -> DateFormatter {
        // Published dates are day-granular. Use UTC independently of the report's display timezone.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    static func removingSnapshotDate(from name: String) -> String {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        if let last = parts.last, last.count == 8, last.allSatisfy(\.isNumber) {
            return parts.dropLast().joined(separator: "-")
        }
        if parts.count >= 4 {
            let tail = parts.suffix(3)
            if tail[tail.startIndex].count == 4,
               tail[tail.index(after: tail.startIndex)].count == 2,
               tail[tail.index(tail.startIndex, offsetBy: 2)].count == 2,
               tail.joined().allSatisfy(\.isNumber) {
                return parts.dropLast(3).joined(separator: "-")
            }
        }
        return name
    }
}

public struct PricingProvenance: Codable, Equatable, Sendable {
    public let provider: String
    public let url: String
    public let retrievedAt: String
    public let note: String

    public init(provider: String, url: String, retrievedAt: String, note: String) {
        self.provider = provider
        self.url = url
        self.retrievedAt = retrievedAt
        self.note = note
    }
}

public struct ModelPricing: Codable, Equatable, Sendable {
    public let canonicalName: String
    public let aliases: [String]
    public let rates: TokenRates
    public let effectiveFrom: String?
    public let longContextRates: TokenRates?
    public let previousRates: [DatedTokenRates]?

    public init(
        canonicalName: String, aliases: [String] = [], rates: TokenRates,
        effectiveFrom: String? = nil, longContextRates: TokenRates? = nil,
        previousRates: [DatedTokenRates]? = nil
    ) {
        self.canonicalName = canonicalName
        self.aliases = aliases
        self.rates = rates
        self.effectiveFrom = effectiveFrom
        self.longContextRates = longContextRates
        self.previousRates = previousRates
    }

    private func priceDate(_ date: String?, using formatter: DateFormatter) throws -> Date? {
        guard let date else { return nil }
        guard let parsed = formatter.date(from: date), formatter.string(from: parsed) == date else {
            throw PricingCatalogError.invalidPricePeriod(canonicalName)
        }
        return parsed
    }

    func resolvedPricePeriods(using formatter: DateFormatter) throws -> [ResolvedPricePeriod] {
        var periods: [ResolvedPricePeriod] = []
        func append(from: String?, until: String?, rates: TokenRates, longRates: TokenRates?) throws {
            let start = try priceDate(from, using: formatter)
            let end = try priceDate(until, using: formatter)
            if let start, let end, start >= end {
                throw PricingCatalogError.invalidPricePeriod(canonicalName)
            }
            if let previous = periods.last {
                guard let start, let previousEnd = previous.end, previousEnd <= start else {
                    throw PricingCatalogError.invalidPricePeriod(canonicalName)
                }
            }
            if (rates.allRates + (longRates?.allRates ?? [])).contains(where: { $0 < 0 }) {
                throw PricingCatalogError.negativeRate(canonicalName)
            }
            periods.append(ResolvedPricePeriod(start: start, end: end, rates: rates, longContextRates: longRates))
        }
        for period in previousRates ?? [] {
            try append(from: period.effectiveFrom, until: period.effectiveUntil,
                       rates: period.rates, longRates: period.longContextRates)
        }
        try append(from: effectiveFrom, until: nil, rates: rates, longRates: longContextRates)
        return periods
    }
}

/// A published historical price period, with inclusive start and exclusive end dates in UTC.
public struct DatedTokenRates: Codable, Equatable, Sendable {
    public let effectiveFrom: String
    public let effectiveUntil: String
    public let rates: TokenRates
    public let longContextRates: TokenRates?

    public init(effectiveFrom: String, effectiveUntil: String, rates: TokenRates, longContextRates: TokenRates? = nil) {
        self.effectiveFrom = effectiveFrom
        self.effectiveUntil = effectiveUntil
        self.rates = rates
        self.longContextRates = longContextRates
    }
}

struct ResolvedPricePeriod: Sendable {
    let start: Date?
    let end: Date?
    let rates: TokenRates
    let longContextRates: TokenRates?

    func contains(_ date: Date) -> Bool {
        (start.map { date >= $0 } ?? true) && (end.map { date < $0 } ?? true)
    }
}

/// Rates are integer micro-USD per one million tokens.
/// This representation keeps the catalog lossless for prices expressed in USD / 1M tokens.
public struct TokenRates: Codable, Equatable, Sendable {
    public let input: Int64
    public let output: Int64
    /// Nil when the source does not publish a price for this cache-write duration.
    public let cacheCreate5m: Int64?
    public let cacheCreate1h: Int64?
    public let cacheRead: Int64

    public init(
        input: Int64,
        output: Int64,
        cacheCreate5m: Int64? = nil,
        cacheCreate1h: Int64? = nil,
        cacheRead: Int64
    ) {
        self.input = input
        self.output = output
        self.cacheCreate5m = cacheCreate5m
        self.cacheCreate1h = cacheCreate1h
        self.cacheRead = cacheRead
    }

    var allRates: [Int64] { [input, output, cacheCreate5m, cacheCreate1h, cacheRead].compactMap { $0 } }
}

public enum PricingCatalogError: Error, Equatable {
    case bundledCatalogMissing
    case unsupportedSchemaVersion(Int)
    case emptyModelName
    case emptyAlias(String)
    case duplicateModelOrAlias(String)
    case negativeRate(String)
    case invalidPricePeriod(String)
}
