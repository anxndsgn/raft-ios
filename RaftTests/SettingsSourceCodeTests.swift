import Foundation
import Testing
@testable import Raft

@Suite struct SettingsSourceCodeTests {
    @Test func sourceCodeDestinationPointsToPublicRepositoryWithoutTwoStepRefresh() {
        let destination = SettingsWebDestination.sourceCode
        #expect(destination.url.absoluteString == "https://github.com/anxndsgn/raft-ios")
        #expect(destination.refreshesTwoStepOnDismiss == false)
    }

    @Test func accountAndTwoStepDestinationsRefreshTwoStepOnDismiss() {
        let accountURL = URL(string: "https://raft.example.com/settings/account")!
        let twoStepURL = URL(string: "https://raft.example.com/settings/account#two-step")!
        #expect(SettingsWebDestination.accountSettings(accountURL).url == accountURL)
        #expect(SettingsWebDestination.accountSettings(accountURL).refreshesTwoStepOnDismiss == true)
        #expect(SettingsWebDestination.twoStepVerification(twoStepURL).url == twoStepURL)
        #expect(SettingsWebDestination.twoStepVerification(twoStepURL).refreshesTwoStepOnDismiss == true)
    }

    @Test func settingsRowLabelTrailingSymbolDefaultsToChevronAndSupportsExternalArrow() {
        let defaultRow = SettingsRowLabel(systemImage: "envelope", title: "Send feedback")
        #expect(defaultRow.trailingSymbol == "chevron.right")

        let sourceRow = SettingsRowLabel(
            systemImage: "chevron.left.forwardslash.chevron.right",
            title: "Source code",
            value: "GitHub",
            trailingSymbol: "arrow.up.right"
        )
        #expect(sourceRow.trailingSymbol == "arrow.up.right")
        #expect(sourceRow.value == "GitHub")
        #expect(sourceRow.valueMono == false)
    }

    @Test func localizedStringsMatchApprovedCopyInEnglishAndSimplifiedChinese() throws {
        let appBundle = Bundle(for: BundleProbe.self)
        let bundle = Bundle.main.path(forResource: "zh-Hans", ofType: "lproj") != nil ? Bundle.main : appBundle

        let enPath = try #require(bundle.path(forResource: "en", ofType: "lproj"))
        let zhPath = try #require(bundle.path(forResource: "zh-Hans", ofType: "lproj"))
        let enBundle = try #require(Bundle(path: enPath))
        let zhBundle = try #require(Bundle(path: zhPath))

        #expect(NSLocalizedString("ios_settings_source_code", bundle: enBundle, value: "", comment: "") == "Source code")
        #expect(NSLocalizedString("ios_settings_source_code", bundle: zhBundle, value: "", comment: "") == "源代码")
        #expect(NSLocalizedString("ios_settings_source_code_hint_a11y", bundle: enBundle, value: "", comment: "") == "Opens the Rafto repository in a browser")
        #expect(NSLocalizedString("ios_settings_source_code_hint_a11y", bundle: zhBundle, value: "", comment: "") == "在浏览器中打开 Rafto 仓库")
    }
}

private final class BundleProbe {}
