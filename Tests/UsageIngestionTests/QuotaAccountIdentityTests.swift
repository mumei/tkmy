import Foundation
import Testing
import UsageDomain
@testable import UsageIngestion

@Test func claudeIdentityAcceptsPersonalAndOrganizationSchemasAndIgnoresExtraKeys() throws {
    let personal = try #require(ClaudeAccountRateLimitProvider.account(from: Data(#"{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","email":"same@example.com","orgId":null,"orgName":null,"subscriptionType":"max","analyticsDisabled":true,"configDirectory":"ignored","accessToken":"never persist"}"#.utf8)))
    #expect(personal.organizationID == nil)
    let missing = try #require(ClaudeAccountRateLimitProvider.account(from: Data(#"{"loggedIn":true,"authMethod":"claude.ai","email":"same@example.com"}"#.utf8)))
    #expect(missing.id == personal.id)
    let org = try #require(ClaudeAccountRateLimitProvider.account(from: Data(#"{"loggedIn":true,"authMethod":"claude.ai","email":"same@example.com","orgId":"org-a","orgName":"Team","subscriptionType":"team"}"#.utf8)))
    #expect(org.id != personal.id)
    #expect(!String(decoding: try JSONEncoder().encode(personal), as: UTF8.self).contains("never persist"))
    #expect(org.id == QuotaAccount(source: .claudeCode, email: org.email, organizationID: "org-a", organizationName: "Renamed", subscriptionType: "enterprise").id)
    #expect(org.id != QuotaAccount(source: .claudeCode, email: "other@example.com", organizationID: "org-a").id)
}

@Test func claudeIdentityFailsClosedForWrongTypesAndNonSubscriptionAuth() {
    for value in [
        #"{"loggedIn":1,"authMethod":"claude.ai","email":"a@b.c"}"#,
        #"{"loggedIn":false,"authMethod":"claude.ai","email":"a@b.c"}"#,
        #"{"loggedIn":true,"authMethod":"api_key","email":"a@b.c"}"#,
        #"{"loggedIn":true,"authMethod":"claude.ai","email":null}"#,
        #"{"loggedIn":true,"authMethod":"claude.ai","email":" "}"#,
        #"{"loggedIn":true,"authMethod":"claude.ai","email":"a@b.c","apiProvider":"bedrock"}"#,
        #"{"loggedIn":true,"authMethod":"claude.ai","email":"a@b.c","apiProvider":null}"#,
        #"{"loggedIn":true,"authMethod":"claude.ai","email":"a@b.c","orgId":" "}"#,
        #"{"loggedIn":true,"authMethod":"claude.ai","email":"a@b.c","orgId":5}"#,
        #"{"loggedIn":true,"authMethod":"claude.ai","email":"a@b.c","orgName":false}"#,
        #"{"loggedIn":true,"authMethod":"claude.ai","email":"a@b.c","subscriptionType":[]}"#,
    ] { #expect(ClaudeAccountRateLimitProvider.account(from: Data(value.utf8)) == nil) }
}

@Test func codexIdentityUsesPublicEmailWithoutPlanDerivedLimits() throws {
    let value = #"{"id":3,"result":{"account":{"type":"chatgpt","email":"a@b.c","planType":"plus","extra":"ignored"}}}"#
    let account = try #require(CodexAccountRateLimitProvider.account(from: Data(value.utf8)))
    #expect(account.source == .codex)
    #expect(account.organizationID == nil)
    #expect(account.id == QuotaAccount(source: .codex, email: "a@b.c", subscriptionType: "pro").id)
    #expect(account.id != QuotaAccount(source: .claudeCode, email: "a@b.c").id)
    for invalid in [#"{"result":{"account":null}}"#, #"{"result":{"account":{"type":"apiKey","email":"a@b.c"}}}"#, #"{"result":{"account":{"type":"chatgpt","email":false}}}"#] {
        #expect(CodexAccountRateLimitProvider.account(from: Data(invalid.utf8)) == nil)
    }
}

@Test(arguments: [
    "initial-notification", "notification-after-baseline", "identity-change",
    "switch-and-return", "different-session", "invalid-identity", "duplicate-baseline", "timeout",
    "quota-before-baseline", "quota-before-request",
    "confirmation-before-quota", "confirmation-before-request",
])
func codexProviderRequiresStableVerifiedIdentity(mode: String) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("fake-codex")
    let state = directory.appendingPathComponent("first-session-complete")
    let script = """
    #!/bin/sh
    read init
    echo '{"id":1,"result":{}}'
    read notification
    read before
    case "$before" in *'"refreshToken":false'*) ;; *) exit 1;; esac
    updated='{"method":"account/updated","params":{"authMode":"chatgpt","planType":"plus"}}'
    baseline='{"id":3,"result":{"account":{"type":"chatgpt","email":"a@example.com","planType":"plus"}}}'
    limits='{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":37,"windowDurationMins":10080},"secondary":null}}}'
    confirmation='{"id":4,"result":{"account":{"type":"chatgpt","email":"a@example.com","planType":"plus"}}}'
    if [ -f "$TKMY_TEST_STATE" ]; then
      echo '{"id":3,"result":{"account":{"type":"chatgpt","email":"b@example.com","planType":"plus"}}}'
      exit 0
    fi
    case "$TKMY_TEST_MODE" in
      initial-notification) printf '%s\\n' "$updated" "$baseline";;
      notification-after-baseline) printf '%s\\n' "$baseline" "$updated";;
      invalid-identity) echo '{"id":3,"result":{"account":null}}';;
      duplicate-baseline) printf '%s\\n' "$baseline" "$updated" "$baseline";;
      quota-before-baseline) printf '%s\\n' "$limits" "$baseline";;
      quota-before-request) printf '%s\\n' "$baseline" "$limits";;
      *) echo "$baseline";;
    esac
    read quota || exit 0
    if [ "$TKMY_TEST_MODE" = "timeout" ]; then exec sleep 10; fi
    if [ "$TKMY_TEST_MODE" = "switch-and-return" ]; then
      printf '%s\\n' '{"method":"account/updated","params":{"authMode":"chatgpt","planType":"pro"}}' "$updated"
    fi
    case "$TKMY_TEST_MODE" in
      quota-before-baseline|quota-before-request) ;;
      confirmation-before-quota) printf '%s\\n' "$confirmation" "$limits";;
      confirmation-before-request) printf '%s\\n' "$limits" "$confirmation";;
      *) echo "$limits";;
    esac
    read after || exit 0
    case "$TKMY_TEST_MODE" in
      identity-change) echo '{"id":4,"result":{"account":{"type":"chatgpt","email":"b@example.com","planType":"plus"}}}';;
      different-session) touch "$TKMY_TEST_STATE"; echo "$confirmation";;
      confirmation-before-quota|confirmation-before-request) ;;
      *) echo "$confirmation";;
    esac
    """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    let provider = CodexAccountRateLimitProvider(
        executableURL: executable,
        environment: ["PATH": "/bin:/usr/bin", "TKMY_TEST_MODE": mode, "TKMY_TEST_STATE": state.path],
        timeout: mode == "timeout" ? 1 : 3
    )
    let startedAt = Date()
    let result = await provider.fetchIdentified()
    if mode == "initial-notification" {
        let identified = try #require(result)
        #expect(identified.snapshots.count == 1)
        let snapshot = try #require(identified.snapshots.first)
        #expect(snapshot.windowMinutes == 10_080)
        #expect(snapshot.remainingPercent == 63)
        #expect(snapshot.quotaAccountID == identified.account.id)
    } else {
        #expect(result == nil)
        if mode == "timeout" {
            #expect(Date().timeIntervalSince(startedAt) < 6)
        }
    }
}

@Test(arguments: [true, false])
func codexCollectorOrdersResponsesAndNotificationsInTheSameChunk(notificationFirst: Bool) throws {
    let collector = CodexRateLimitOutputCollector()
    collector.expectResponse(for: 3)
    let updated = #"{"method":"account/updated"}"#
    let response = #"{"id":3,"result":{}}"#
    let lines = notificationFirst ? [updated, response] : [response, updated]
    collector.append(Data((lines.joined(separator: "\n") + "\n").utf8))

    let baseline = try #require(collector.wait(for: 3, until: .now() + 1))
    #expect(collector.isStable(since: baseline) == notificationFirst)
}

@Test(arguments: [true, false])
func codexCollectorRejectsQuotaBeforeItsRequestEvenWhenTheBaselineIsInTheSameChunk(quotaFirst: Bool) {
    let collector = CodexRateLimitOutputCollector()
    collector.expectResponse(for: 3)
    let baseline = #"{"id":3,"result":{}}"#
    let quota = #"{"id":2,"result":{}}"#
    let lines = quotaFirst ? [quota, baseline] : [baseline, quota]
    collector.append(Data((lines.joined(separator: "\n") + "\n").utf8))

    collector.expectResponse(for: 2)
    #expect(collector.wait(for: 3, until: .now() + 1) == nil)
    #expect(collector.wait(for: 2, until: .now() + 1) == nil)
}

@Test func codexCollectorRejectsDuplicateResponsesEvenAfterReadingTheBaseline() throws {
    let collector = CodexRateLimitOutputCollector()
    collector.expectResponse(for: 3)
    let response = Data("{\"id\":3,\"result\":{}}\n".utf8)
    collector.append(response)
    let baseline = try #require(collector.wait(for: 3, until: .now() + 1))
    collector.append(response)
    #expect(!collector.isStable(since: baseline))
    #expect(collector.wait(for: 3, until: .now() + 1) == nil)
}

@Test func codexCollectorRejectsResponsesAfterTheDeadline() {
    let collector = CodexRateLimitOutputCollector()
    collector.expectResponse(for: 3)
    let deadline = DispatchTime.now()
    collector.append(Data("{\"id\":3,\"result\":{}}\n".utf8))
    #expect(collector.wait(for: 3, until: deadline) == nil)
}

@Test func codexCollectorRejectsAnOversizedStreamEvenWithAnEarlierResponse() throws {
    let collector = CodexRateLimitOutputCollector()
    collector.expectResponse(for: 3)
    collector.append(Data("{\"id\":3,\"result\":{}}\n".utf8))
    let baseline = try #require(collector.wait(for: 3, until: .now() + 1))
    collector.append(Data(repeating: 0x20, count: 1_048_576))
    #expect(!collector.isStable(since: baseline))
}

@Test func claudeProviderDiscardsQuotaWhenAuthStatusChangesAndParsesMultilineJSON() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("fake-claude")
    let state = directory.appendingPathComponent("fake-state").path
    let script = """
    #!/bin/sh
    if [ "$1" = "auth" ]; then
      email='a@example.com'
      if [ -f "$TKMY_TEST_STATE" ]; then email='b@example.com'; fi
      echo '{'
      echo '"loggedIn":true,"authMethod":"claude.ai",'
      echo "\\"email\\":\\"$email\\",\\"orgId\\":null,\\"orgName\\":null}"
      exit 0
    fi
    if [ "$1" = "--version" ]; then echo '2.1.289 (Claude Code)'; exit 0; fi
    read init
    echo '{"type":"control_response","response":{"subtype":"success","request_id":"tkmy-init","response":{"account":{"email":"a@example.com","apiProvider":"firstParty"}}}}'
    read quota
    touch "$TKMY_TEST_STATE"
    echo '{"type":"control_response","response":{"subtype":"success","request_id":"tkmy-usage","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":0,"resets_at":"2030-01-01T00:00:00Z"}}}}}'
    exec sleep 10
    """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    let provider = ClaudeAccountRateLimitProvider(executableURL: executable, environment: ["PATH": "/bin:/usr/bin", "TKMY_TEST_STATE": state], timeout: 2)
    #expect(await provider.identity()?.email == "a@example.com")
    #expect(await provider.fetch() == .unavailable)
    #expect(await provider.identity()?.email == "b@example.com")
}
