import AppKit
import ServiceManagement
import UpdateSupport
import UsageDomain
import UsageUI
import XCTest
@testable import TKMYApp

final class StatusItemRecoveryTests: XCTestCase {
    @MainActor
    func testCodexOnlyWithNoCurrentQuotaStillHasAClickableFallback() throws {
        try withCodexOnlyStatusItems { _, _, codex, claude in
            waitForStatusItems { codex.statusItem.isVisible && !claude.statusItem.isVisible }

            let button = try XCTUnwrap(codex.statusItem.button)
            XCTAssertTrue(button.title.contains("Codex"), button.title)
            XCTAssertTrue(button.title.contains("—"), button.title)
            XCTAssertFalse(button.title.contains("0%"), button.title)
            XCTAssertNotNil(button.image)
            XCTAssertTrue(button.isEnabled)
            XCTAssertTrue(button.target === codex)
            XCTAssertNotNil(button.action)
        }
    }

    @MainActor
    func testRestoreReshowsAndRedrawsOnlyTheEnabledProvider() throws {
        try withCodexOnlyStatusItems { defaults, settings, codex, claude in
            waitForStatusItems { codex.statusItem.isVisible && !claude.statusItem.isVisible }
            let button = try XCTUnwrap(codex.statusItem.button)
            let title = button.title
            let tooltip = try XCTUnwrap(button.toolTip)
            XCTAssertTrue(title.contains("—"), title)

            button.title = ""
            button.toolTip = nil
            button.image = nil
            codex.statusItem.isVisible = false
            XCTAssertFalse(codex.statusItem.isVisible)
            XCTAssertTrue(settings.showsCodexMenu)

            codex.restoreMenuBarItem()
            claude.restoreMenuBarItem()

            XCTAssertTrue(codex.statusItem.isVisible)
            XCTAssertFalse(claude.statusItem.isVisible)
            let restored = try XCTUnwrap(codex.statusItem.button)
            XCTAssertEqual(restored.title, title)
            XCTAssertEqual(restored.toolTip, tooltip)
            XCTAssertNotNil(restored.image)
            XCTAssertTrue(settings.showsCodexMenu)
            XCTAssertFalse(settings.showsClaudeMenu)
            XCTAssertEqual(defaults.object(forKey: "showsCodexMenu") as? Bool, true)
            XCTAssertEqual(defaults.object(forKey: "showsClaudeMenu") as? Bool, false)
        }
    }

    @MainActor
    func testSettingsTogglesSynchronizeStatusItemsAndProtectTheLastProvider() throws {
        try withCodexOnlyStatusItems { defaults, settings, codex, claude in
            waitForStatusItems { codex.statusItem.isVisible && !claude.statusItem.isVisible }

            settings.setMenuVisible(false, for: .codex)
            XCTAssertNotNil(settings.menuVisibilityError)
            XCTAssertTrue(settings.showsCodexMenu)
            XCTAssertTrue(defaults.bool(forKey: "showsCodexMenu"))
            XCTAssertTrue(codex.statusItem.isVisible)

            settings.setMenuVisible(true, for: .claudeCode)
            waitForStatusItems { codex.statusItem.isVisible && claude.statusItem.isVisible }

            settings.setMenuVisible(false, for: .codex)
            waitForStatusItems { !codex.statusItem.isVisible && claude.statusItem.isVisible }

            XCTAssertNil(settings.menuVisibilityError)
            XCTAssertFalse(defaults.bool(forKey: "showsCodexMenu"))
            XCTAssertTrue(defaults.bool(forKey: "showsClaudeMenu"))
            let reloaded = AppSettings(defaults: defaults, loginService: InactiveLoginService())
            XCTAssertFalse(reloaded.showsCodexMenu)
            XCTAssertTrue(reloaded.showsClaudeMenu)
        }
    }

    func testRestoreMenuBarSettingsLabelsInEnglishAndJapanese() {
        XCTAssertEqual(L10n.text("settings_title", language: .english), "TKMY Settings")
        XCTAssertEqual(L10n.text("menubar", language: .english), "Menu Bar")
        XCTAssertEqual(L10n.text("restore_menu_bar_items", language: .english), "Restore Menu Bar Items")
        XCTAssertEqual(L10n.text("settings_title", language: .japanese), "TKMY 設定")
        XCTAssertEqual(L10n.text("menubar", language: .japanese), "メニューバー")
        XCTAssertEqual(L10n.text("restore_menu_bar_items", language: .japanese), "メニューバー表示を復元")
    }

    private struct InactiveLoginService: LaunchAtLoginService {
        var status: SMAppService.Status { .notRegistered }
        func register() throws { XCTFail("Unexpected login item registration") }
        func unregister() throws { XCTFail("Unexpected login item removal") }
    }

    @MainActor
    private func withCodexOnlyStatusItems(
        _ test: (UserDefaults, AppSettings, StatusItemController, StatusItemController) throws -> Void
    ) throws {
        _ = NSApplication.shared
        let suite = "TKMYStatusItemRecoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "showsCodexMenu")
        defaults.set(false, forKey: "showsClaudeMenu")
        defaults.set(true, forKey: "showsMenuLabel")
        defaults.set(true, forKey: "showsRemainingPercentage")
        defaults.set(false, forKey: "opensDetailsOnHover")
        defaults.set(MenuMeterStyle.coloredSegments.rawValue, forKey: "menuMeterStyle")

        let settings = AppSettings(defaults: defaults, loginService: InactiveLoginService())
        let updates = UpdateController(bundle: Bundle(for: StatusItemRecoveryTests.self))
        let codex = makeStatusItem(for: .codex, settings: settings, updates: updates)
        let claude = makeStatusItem(for: .claudeCode, settings: settings, updates: updates)
        defer {
            for controller in [codex, claude] {
                controller.close()
                NSStatusBar.system.removeStatusItem(controller.statusItem)
            }
        }
        try test(defaults, settings, codex, claude)
    }

    @MainActor
    private func makeStatusItem(
        for source: UsageSource, settings: AppSettings, updates: UpdateController
    ) -> StatusItemController {
        let model = SourceUsageViewModel(source: source)
        model.apply(.ready(SourceUsageSnapshot(
            source: source, dailyUsage: [], usageLimit: nil, usageLimitHistory: []
        )))
        return StatusItemController(
            viewModel: model, updateController: updates, settings: settings,
            openSettings: { _ in }, statusItemsDidChange: {}, closeOtherPopovers: { _ in }
        )
    }

    @MainActor
    private func waitForStatusItems(
        file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(1)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), "Status item visibility did not settle", file: file, line: line)
    }
}
