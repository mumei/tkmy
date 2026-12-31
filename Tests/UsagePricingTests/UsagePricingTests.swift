import XCTest
import UsageDomain
@testable import UsagePricing

final class UsagePricingTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_750_000_000)

    func testPackagedCatalogResolvesFromMacOSResourcesDirectory() throws {
        let resources = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let catalog = resources
            .appendingPathComponent("TKMY_UsagePricing.bundle", isDirectory: true)
            .appendingPathComponent("model-pricing.json", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: resources) }

        try FileManager.default.createDirectory(
            at: catalog.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: catalog)

        XCTAssertEqual(PricingCatalog.packagedCatalogURL(in: resources), catalog)
    }

    func testSourceCostTakesPriorityOverUnknownModelAndCatalog() throws {
        let calculator = try makeCalculator()
        let event = makeEvent(model: "not-in-catalog", sourceCost: 42, tokens: .init(input: 9_000_000))

        XCTAssertEqual(try calculator.price(event), EventPrice(costMicrosUSD: 42, basis: .sourceReported))
    }

    func testCatalogPricesEveryTokenCategoryAndRoundsOnce() throws {
        let calculator = try makeCalculator()
        let event = makeEvent(
            model: "model-a",
            tokens: .init(input: 1_000_000, cacheCreate5m: 1_000_000, cacheCreate1h: 1_000_000, cacheRead: 1_000_000, output: 1_000_000)
        )

        let price = try calculator.price(event)
        XCTAssertEqual(price.costMicrosUSD, 15_000_000)
        XCTAssertEqual(price.basis, .catalog(canonicalModel: "model-a"))
    }

    func testAliasLookupIsCaseAndWhitespaceInsensitive() throws {
        let calculator = try makeCalculator()
        let price = try calculator.price(makeEvent(model: "  ALIAS-A  ", tokens: .init(input: 500_000)))

        XCTAssertEqual(price.costMicrosUSD, 500_000)
        XCTAssertEqual(price.basis, .catalog(canonicalModel: "model-a"))
    }

    func testDatedModelSnapshotResolvesToReviewedFamily() throws {
        let catalog = try PricingCatalog.bundled().validated()
        let calculator = try UsagePriceCalculator(catalog: catalog)
        XCTAssertEqual(
            catalog.pricing(for: "claude-sonnet-4-6-20260715")?.canonicalName,
            "claude-sonnet-4-6"
        )
        XCTAssertEqual(
            catalog.pricing(for: "gpt-5.4-mini-2026-03-17")?.canonicalName,
            "gpt-5.4-mini"
        )
        XCTAssertEqual(
            calculator.pricing(for: "  CLAUDE-SONNET-4-6-20260715  ")?.canonicalName,
            "claude-sonnet-4-6"
        )
        XCTAssertEqual(
            calculator.pricing(for: "gpt-5.4-mini-2026-03-17")?.canonicalName,
            "gpt-5.4-mini"
        )
    }

    func testUnknownModelIsNilRatherThanZero() throws {
        let calculator = try makeCalculator()
        let price = try calculator.price(makeEvent(model: "future-model", tokens: .init(output: 10)))

        XCTAssertNil(price.costMicrosUSD)
        XCTAssertEqual(price.basis, .unknownModel(requestedModel: "future-model"))
        XCTAssertTrue(price.hasUnknownCost)
    }

    func testNoTokensHasKnownZeroCostWithoutModel() throws {
        let calculator = try makeCalculator()
        XCTAssertEqual(
            try calculator.price(makeEvent(model: nil, tokens: .zero)),
            EventPrice(costMicrosUSD: 0, basis: .noBillableTokens)
        )
    }

    func testDailyUsageSeparatesSourcesAndCountsUnknownEvents() throws {
        let calculator = try makeCalculator()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3_600)!
        let events = [
            makeEvent(key: "a", source: .codex, model: "model-a", tokens: .init(input: 1_000_000)),
            makeEvent(key: "b", source: .codex, model: "unknown", tokens: .init(output: 50)),
            makeEvent(key: "c", source: .claudeCode, model: nil, sourceCost: 70, tokens: .init(output: 3)),
        ]

        let days = try calculator.dailyUsage(events: events, calendar: calendar)
        XCTAssertEqual(days.count, 2)
        let codex = try XCTUnwrap(days.first { $0.source == .codex })
        XCTAssertEqual(codex.tokens, TokenBreakdown(input: 1_000_000, output: 50))
        XCTAssertEqual(codex.knownCostMicrosUSD, 1_000_000)
        XCTAssertEqual(codex.unknownCostEventCount, 1)
        let claude = try XCTUnwrap(days.first { $0.source == .claudeCode })
        XCTAssertEqual(claude.knownCostMicrosUSD, 70)
        XCTAssertEqual(claude.unknownCostEventCount, 0)
        XCTAssertEqual(codex.day, calendar.startOfDay(for: day))
    }

    func testDailyModelUsageCanonicalizesAliasesAndKeepsUnknownModelBucket() throws {
        let calculator = try makeCalculator()
        let events = [
            makeEvent(key: "a", source: .codex, model: "model-a", tokens: .init(input: 10)),
            makeEvent(key: "b", source: .codex, model: " alias-a ", tokens: .init(output: 5)),
            makeEvent(key: "c", source: .codex, model: nil, tokens: .init(input: 3)),
        ]

        let usage = try calculator.dailyModelUsage(events: events, calendar: .current)
        XCTAssertEqual(usage.count, 2)
        XCTAssertEqual(usage.first { $0.model == "model-a" }?.tokens, .init(input: 10, output: 5))
        XCTAssertEqual(usage.first { $0.model == nil }?.tokens.total, 3)
    }

    func testIncrementalReportMatchesArrayAggregation() throws {
        let calculator = try makeCalculator()
        let events = [
            makeEvent(key: "a", source: .codex, model: "model-a", tokens: .init(input: 10)),
            makeEvent(key: "b", source: .codex, model: "unknown", tokens: .init(output: 5)),
            makeEvent(key: "c", source: .claudeCode, model: nil, sourceCost: 9, tokens: .init(cacheRead: 3)),
        ]
        var report = UsageReportAccumulator(calendar: .current)
        for event in events {
            try report.add(event, calculator: calculator)
        }

        XCTAssertEqual(report.dailyUsage, try calculator.dailyUsage(events: events, calendar: .current))
        XCTAssertEqual(report.dailyModelUsage, try calculator.dailyModelUsage(events: events, calendar: .current))
    }

    func testReportCanReuseCompletedDaysAndRebuildChangedTail() throws {
        let calculator = try makeCalculator()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let firstDay = calendar.startOfDay(for: day)
        let secondDay = calendar.date(byAdding: .day, value: 1, to: firstDay)!
        let original = [
            makeEvent(key: "first", model: "model-a", tokens: .init(input: 10), occurredAt: firstDay),
            makeEvent(key: "old-tail", model: "model-a", tokens: .init(output: 20), occurredAt: secondDay),
        ]
        var initial = UsageReportAccumulator(calendar: calendar)
        for event in original { try initial.add(event, calculator: calculator) }

        var refreshed = UsageReportAccumulator(
            calendar: calendar,
            reusing: initial.dailyUsage,
            dailyModelUsage: initial.dailyModelUsage,
            before: secondDay
        )
        let replacementTail = makeEvent(
            key: "new-tail",
            model: "alias-a",
            tokens: .init(output: 5),
            occurredAt: secondDay
        )
        try refreshed.add(replacementTail, calculator: calculator)

        var expected = UsageReportAccumulator(calendar: calendar)
        try expected.add(original[0], calculator: calculator)
        try expected.add(replacementTail, calculator: calculator)
        XCTAssertEqual(refreshed.dailyUsage, expected.dailyUsage)
        XCTAssertEqual(refreshed.dailyModelUsage, expected.dailyModelUsage)
    }

    func testCatalogJSONLoadingAndValidation() throws {
        let data = try JSONEncoder().encode(makeCatalog())
        let decoded = try PricingCatalog.decode(from: data).validated()
        XCTAssertEqual(decoded.pricing(for: "alias-a")?.canonicalName, "model-a")
    }

    func testBundledCatalogHasProvenanceAndRepresentativeModels() throws {
        let catalog = try PricingCatalog.bundled().validated()
        XCTAssertFalse(catalog.provenance.isEmpty)
        XCTAssertNotNil(catalog.pricing(for: "gpt-5-codex"))
        XCTAssertNotNil(catalog.pricing(for: "claude-sonnet-4-6"))
        XCTAssertNil(catalog.pricing(for: "claude-sonnet-4"))
    }

    func testBundledCatalogCoversCurrentCodexModelFamilies() throws {
        let catalog = try PricingCatalog.bundled().validated()
        for model in [
            "gpt-5.4", "gpt-5.4-mini", "gpt-5.5", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna",
            "gpt-6-astra", "gpt-6-sol", "gpt-6.1-sol", "gpt-6-luna", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.3-astra",
        ] {
            XCTAssertNotNil(catalog.pricing(for: model), "Missing reviewed pricing for \(model)")
        }
        XCTAssertNil(catalog.pricing(for: "gpt-5.3-codex-spark"))
    }

    func testBundledCatalogPricesAstraSolAndLunaByModelAndDate() throws {
        let calculator = try UsagePriceCalculator(catalog: PricingCatalog.bundled().validated())
        let tokens = TokenBreakdown(input: 10_000, cacheRead: 40_000, output: 50_000)
        let observedAt = try utcDay("2026-10-01")
        let cases: [(model: String, canonical: String, cost: Int64)] = [
            ("gpt-6-astra", "gpt-6-astra", 2_640_000),
            ("gpt-5.6-2026-09-01", "gpt-5.6-sol", 1_056_000),
            ("gpt-6-sol", "gpt-6-sol", 528_000),
            ("gpt-6.1-sol", "gpt-6.1-sol", 524_000),
            ("gpt-6-luna", "gpt-6-luna", 26_400),
        ]
        for testCase in cases {
            let event = makeEvent(model: testCase.model, tokens: tokens, occurredAt: observedAt)
            XCTAssertEqual(try calculator.price(event), EventPrice(
                costMicrosUSD: testCase.cost, basis: .catalog(canonicalModel: testCase.canonical)
            ))
        }
        XCTAssertEqual(calculator.pricing(for: "gpt-6.1-sol-2026-09-30")?.canonicalName, "gpt-6.1-sol")
        XCTAssertNil(calculator.pricing(for: "gpt-6.1-sol-high"))
    }

    func testLongContextUsesInputAndCacheReadAndChargesTheWholeEvent() throws {
        let calculator = try UsagePriceCalculator.bundled()
        let observedAt = try utcDay("2026-12-31")
        let cases: [(model: String, shortCost: Int64, longCost: Int64)] = [
            ("gpt-6.3-astra", 2_028_800, 3_857_601),
            ("gpt-6.2-astra", 2_028_800, 3_857_601),
            ("gpt-6.2-sol", 507_200, 964_400),
            ("gpt-6.1-sol", 507_200, 964_400),
        ]
        for testCase in cases {
            for cacheRead: Int64 in [71_999, 72_000, 72_001] {
                let tokens = TokenBreakdown(input: 200_000, cacheRead: cacheRead, output: 10_000, reasoningOutput: 5_000)
                let event = makeEvent(model: testCase.model, tokens: tokens, occurredAt: observedAt)
                XCTAssertEqual(try calculator.price(event).costMicrosUSD,
                               cacheRead > 72_000 ? testCase.longCost : testCase.shortCost, testCase.model)
            }
        }
    }

    func testNewOfficialRatesStartAtTheAPIReleaseDate() throws {
        let calculator = try UsagePriceCalculator.bundled()
        let cases: [(model: String, day: String, cost: Int64)] = [
            ("gpt-6.2-astra", "2026-11-17", 80_000),
            ("gpt-6.2-sol", "2026-11-17", 20_000),
            ("gpt-6.3-astra", "2026-12-11", 80_000),
        ]
        let tokens = TokenBreakdown(input: 10_000)
        for testCase in cases {
            let start = try utcDay(testCase.day)
            let before = makeEvent(model: testCase.model, tokens: tokens, occurredAt: start.addingTimeInterval(-1))
            XCTAssertEqual(try calculator.price(before), EventPrice(
                costMicrosUSD: nil, basis: .unknownRate(canonicalModel: testCase.model)
            ))
            let atStart = makeEvent(model: testCase.model, tokens: tokens, occurredAt: start)
            XCTAssertEqual(try calculator.price(atStart).costMicrosUSD, testCase.cost)
        }
    }

    func testHistoricalFivePointSixPricesAndUncertainBoundary() throws {
        let calculator = try UsagePriceCalculator.bundled()
        let cases: [(model: String, day: String, shortCost: Int64?)] = [
            ("gpt-5.6-terra", "2026-07-29", 25_000),
            ("gpt-5.6-terra", "2026-07-30", 20_000),
            ("gpt-5.6-luna", "2026-07-29", 10_000),
            ("gpt-5.6-luna", "2026-07-30", 2_000),
            ("gpt-5.6", "2026-08-20", 50_000),
            ("gpt-5.6", "2026-08-21", 40_000),
            ("gpt-5.6", "2026-11-29", 40_000),
            ("gpt-5.6", "2026-11-30", nil),
            ("gpt-5.6", "2026-12-01", 50_000),
        ]
        for testCase in cases {
            let event = makeEvent(model: testCase.model, tokens: .init(input: 10_000), occurredAt: try utcDay(testCase.day))
            XCTAssertEqual(try calculator.price(event).costMicrosUSD, testCase.shortCost, testCase.day)
        }
        let earlyLong = makeEvent(model: "gpt-5.6", tokens: .init(input: 272_001), occurredAt: try utcDay("2026-08-20"))
        XCTAssertNil(try calculator.price(earlyLong).costMicrosUSD)
        let promoLong = makeEvent(model: "gpt-5.6", tokens: .init(input: 272_001), occurredAt: try utcDay("2026-08-21"))
        XCTAssertEqual(try calculator.price(promoLong).costMicrosUSD, 2_176_008)
    }

    func testAutoReviewRemainsUnknownWithoutARecordedCost() throws {
        let calculator = try UsagePriceCalculator.bundled()
        let observedAt = try utcDay("2026-12-31")
        let tokens = TokenBreakdown(input: 100)
        let unknown = makeEvent(model: "codex-auto-review", tokens: tokens, occurredAt: observedAt)
        XCTAssertEqual(try calculator.price(unknown), EventPrice(
            costMicrosUSD: nil, basis: .unknownModel(requestedModel: "codex-auto-review")
        ))
        let recorded = makeEvent(model: "codex-auto-review", sourceCost: 0, tokens: tokens, occurredAt: observedAt)
        XCTAssertEqual(try calculator.price(recorded), EventPrice(costMicrosUSD: 0, basis: .sourceReported))
    }

    func testRecordedPriceOverridesOtherUnknownOrEstimatedRates() throws {
        let calculator = try UsagePriceCalculator.bundled()
        let model = "gpt-6.3-astra"
        let observedAt = try utcDay("2026-12-31")
        let unsupportedCacheWrite = makeEvent(model: model, tokens: .init(cacheCreate5m: 1), occurredAt: observedAt)
        XCTAssertEqual(try calculator.price(unsupportedCacheWrite), EventPrice(
            costMicrosUSD: nil, basis: .unknownRate(canonicalModel: model)
        ))
        for date in [try utcDay("2026-12-10"), observedAt] {
            let recorded = makeEvent(
                model: model, sourceCost: 9, tokens: .init(input: 300_000, cacheCreate5m: 1), occurredAt: date
            )
            XCTAssertEqual(try calculator.price(recorded), EventPrice(costMicrosUSD: 9, basis: .sourceReported))
        }
    }

    func testDecemberThirtyFirstSyntheticTotalsMatchTheEstimateAndUnknownCount() throws {
        var jst = Calendar(identifier: .gregorian)
        jst.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let observedAt = try utcDay("2026-12-31")
        // Synthetic row splits preserve the reported aggregates and long-context classification.
        let groups: [(model: String, rows: Int, input: Int64, output: Int64, cacheRead: Int64)] = [
            ("gpt-6.3-astra", 12, 127_831, 3_124, 1_344_780),
            ("gpt-6.2-sol", 4, 344_669, 982, 1_023_379),
            ("gpt-6.1-sol", 7, 149_789, 656, 890_877),
            ("codex-auto-review", 3, 114_060, 492, 58_489),
        ]
        let events = groups.flatMap { group in
            (0..<group.rows).map { index in
                func share(_ total: Int64) -> Int64 {
                    let rows = Int64(group.rows)
                    return total / rows + (Int64(index) < total % rows ? 1 : 0)
                }
                // Preserve the original 6.1 Sol price after rounding once per event.
                let cacheRead = group.model == "gpt-6.1-sol" ? (index < 6 ? 127_271 : 127_251) : share(group.cacheRead)
                return makeEvent(key: "\(group.model)-\(index)", model: group.model, tokens: .init(
                    input: share(group.input), cacheRead: cacheRead, output: share(group.output)
                ), occurredAt: observedAt)
            }
        }

        let oldCatalog = PricingCatalog(schemaVersion: 1, effectiveDate: "2026-09-30", provenance: [], models: [
            ModelPricing(canonicalName: "gpt-6.1-sol", rates: .init(input: 2_000_000, output: 10_000_000, cacheRead: 100_000)),
        ])
        let before = try UsagePriceCalculator(catalog: oldCatalog).dailyUsage(events: events, calendar: jst)
        XCTAssertEqual(before.first?.knownCostMicrosUSD, 395_225)
        XCTAssertEqual(before.first?.unknownCostEventCount, 19)

        let calculator = try UsagePriceCalculator.bundled()
        var report = UsageReportAccumulator(calendar: jst)
        for event in events { try report.add(event, calculator: calculator) }
        XCTAssertEqual(report.dailyUsage, try calculator.dailyUsage(events: events, calendar: jst))
        XCTAssertEqual(report.dailyUsage.first?.tokens, .init(input: 736_349, cacheRead: 3_317_525, output: 5_254))
        XCTAssertEqual(report.dailyUsage.first?.knownCostMicrosUSD, 3_678_827)
        XCTAssertEqual(report.dailyUsage.first?.unknownCostEventCount, 3)
    }

    func testBundledCatalogPricesNewClaudeFamiliesAcrossTokenCategories() throws {
        let calculator = try UsagePriceCalculator(catalog: PricingCatalog.bundled().validated())
        let allCategories = TokenBreakdown(
            input: 10_000,
            cacheCreate5m: 20_000,
            cacheCreate1h: 30_000,
            cacheRead: 40_000,
            output: 50_000
        )
        let cases: [(model: String, canonical: String, cost: Int64)] = [
            ("claude-fable-5.1-20260901", "claude-fable-5-1", 3_460_000),
            ("mythos-5.1", "claude-mythos-5-1", 3_460_000),
            ("fable-5", "claude-fable-5", 3_490_000),
            ("claude-mythos-5", "claude-mythos-5", 3_490_000),
            ("opus-5", "claude-opus-5", 1_745_000),
            ("claude-opus-5.5", "claude-opus-5-5", 1_388_000),
            ("claude-opus-4.8", "claude-opus-4-8", 1_745_000),
            ("opus-4.7", "claude-opus-4-7", 1_745_000),
            ("opus-4.6", "claude-opus-4-6", 1_745_000),
            ("opus-4.5", "claude-opus-4-5", 1_745_000),
            ("sonnet-5-2026-09-02", "claude-sonnet-5", 698_000),
            ("haiku-4.5", "claude-haiku-4-5", 349_000),
        ]

        for testCase in cases {
            let price = try calculator.price(makeEvent(model: testCase.model, tokens: allCategories))
            XCTAssertEqual(price.costMicrosUSD, testCase.cost, testCase.model)
            XCTAssertEqual(price.basis, .catalog(canonicalModel: testCase.canonical), testCase.model)
        }
    }

    func testFableAndMythosFivePointOneCacheReadIsDiscountedFromFive() throws {
        let calculator = try UsagePriceCalculator(catalog: PricingCatalog.bundled().validated())
        let cacheRead = TokenBreakdown(cacheRead: 1_000_000)

        XCTAssertEqual(try calculator.price(makeEvent(model: "fable-5.1", tokens: cacheRead)).costMicrosUSD, 250_000)
        XCTAssertEqual(try calculator.price(makeEvent(model: "fable-5", tokens: cacheRead)).costMicrosUSD, 1_000_000)
        XCTAssertEqual(try calculator.price(makeEvent(model: "mythos-5.1", tokens: cacheRead)).costMicrosUSD, 250_000)
        XCTAssertEqual(try calculator.price(makeEvent(model: "mythos-5", tokens: cacheRead)).costMicrosUSD, 1_000_000)
    }

    func testBundledCatalogEffectiveDateReflectsReviewedPricing() throws {
        let catalog = try PricingCatalog.bundled().validated()
        XCTAssertEqual(catalog.effectiveDate, "2026-12-11")
    }

    func testDuplicateAliasIsRejected() {
        let duplicate = ModelPricing(canonicalName: "model-b", aliases: ["alias-a"], rates: makeRates())
        let catalog = PricingCatalog(
            schemaVersion: 1,
            effectiveDate: "2025-01-01",
            provenance: [],
            models: makeCatalog().models + [duplicate]
        )
        XCTAssertThrowsError(try UsagePriceCalculator(catalog: catalog)) {
            XCTAssertEqual($0 as? PricingCatalogError, .duplicateModelOrAlias("alias-a"))
        }
    }

    func testOverlappingOrInvalidPricePeriodsAreRejected() {
        let rates = makeRates()
        for start in ["2026-01-15", "2026-02-30"] {
            let historical = DatedTokenRates(effectiveFrom: "2026-01-01", effectiveUntil: "2026-02-01", rates: rates)
            let model = ModelPricing(canonicalName: "model-a", rates: rates, effectiveFrom: start, previousRates: [historical])
            let catalog = PricingCatalog(schemaVersion: 1, effectiveDate: "2026-02-01", provenance: [], models: [model])
            XCTAssertThrowsError(try UsagePriceCalculator(catalog: catalog)) {
                XCTAssertEqual($0 as? PricingCatalogError, .invalidPricePeriod("model-a"))
            }
        }
    }

    func testNegativeTokenCountRejected() throws {
        let calculator = try makeCalculator()
        XCTAssertThrowsError(try calculator.price(makeEvent(model: "model-a", tokens: .init(input: -1)))) {
            XCTAssertEqual($0 as? UsagePricingError, .negativeTokenCount("event"))
        }
    }

    func testDailyTokenOverflowIsReportedInsteadOfTrapping() throws {
        let calculator = try makeCalculator()
        let events = [
            makeEvent(key: "max", model: "model-a", sourceCost: 1, tokens: .init(input: .max)),
            makeEvent(key: "one", model: "model-a", sourceCost: 1, tokens: .init(input: 1)),
        ]
        XCTAssertThrowsError(try calculator.dailyUsage(events: events, calendar: .current)) {
            XCTAssertEqual($0 as? UsagePricingError, .tokenCountOverflow)
        }
    }

    func testCatalogCostOverflowIsReportedInsteadOfTrapping() throws {
        let calculator = try makeCalculator()
        XCTAssertThrowsError(
            try calculator.price(makeEvent(model: "model-a", tokens: .init(input: .max)))
        ) {
            XCTAssertEqual($0 as? UsagePricingError, .costOverflow)
        }
    }

    private func makeCalculator() throws -> UsagePriceCalculator {
        try UsagePriceCalculator(catalog: makeCatalog())
    }

    private func makeCatalog() -> PricingCatalog {
        PricingCatalog(
            schemaVersion: 1,
            effectiveDate: "2025-01-01",
            provenance: [],
            models: [ModelPricing(canonicalName: "model-a", aliases: ["alias-a"], rates: makeRates())]
        )
    }

    private func makeRates() -> TokenRates {
        TokenRates(input: 1_000_000, output: 2_000_000, cacheCreate5m: 3_000_000, cacheCreate1h: 4_000_000, cacheRead: 5_000_000)
    }

    private func utcDay(_ day: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: "\(day)T00:00:00Z"))
    }

    private func makeEvent(
        key: String = "event",
        source: UsageSource = .codex,
        model: String?,
        sourceCost: Int64? = nil,
        tokens: TokenBreakdown,
        occurredAt: Date? = nil
    ) -> NormalizedUsageEvent {
        NormalizedUsageEvent(
            eventKey: key,
            source: source,
            occurredAt: occurredAt ?? day,
            tokens: tokens,
            model: model,
            sourceCostMicrosUSD: sourceCost,
            originPathHash: "path"
        )
    }
}
