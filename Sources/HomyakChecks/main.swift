import Foundation
import ClipboardModule
import HomyakCore
import Darwin
import LayoutModule

var checkCount = 0
var failureCount = 0

func check(_ condition: @autoclosure () throws -> Bool, _ message: String = "", file: StaticString = #fileID, line: UInt = #line) {
    checkCount += 1
    do {
        if try condition() { return }
    } catch {}
    failureCount += 1
    print("FAIL \(file):\(line) \(message)")
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #fileID, line: UInt = #line) {
    check(actual == expected, file: file, line: line)
}

struct CheckFailure: Error {}

func require<T>(_ value: T?) throws -> T {
    guard let value else { throw CheckFailure() }
    return value
}

func expectThrows<E: Error & Equatable>(_ expected: E, _ body: () throws -> Void, file: StaticString = #fileID, line: UInt = #line) {
    do { try body(); check(false, file: file, line: line) }
    catch let error as E { check(error == expected, file: file, line: line) }
    catch { check(false, file: file, line: line) }
}

func makeStore() throws -> ClipStore {
    try ClipStore(path: ":memory:", cipher: HistoryCipher(key: Data(repeating: 7, count: 32)))
}

@MainActor let videoSuites: [(String, @MainActor () throws -> Void)] = [
    ("video", videoChecks),
    ("space hold", spaceHoldChecks),
    ("layout space hold", layoutSpaceHoldChecks),
    ("voice aura", voiceAuraChecks),
    ("video settings", videoSettingsChecks),
    ("video history", videoHistoryChecks),
    ("video recorder", videoRecorderChecks),
    ("video selection", videoSelectionChecks),
    ("video workflow", videoWorkflowChecks),
    ("video status item", videoStatusItemChecks),
]

MainActor.assumeIsolated {
    let focusedSuites: [String: [(String, @MainActor () throws -> Void)]] = [
        "--layout-retyped-letter-checks": [
            ("retyped letter", { try layoutRetypedLetterChecks(table: LayoutTable()) }),
            ("press and hold", { try layoutPressAndHoldChecks(table: LayoutTable()) }),
            ("key repeat", layoutRepeatDiagnosticChecks)
        ],
        "--layout-shape-checks": [("shape diagnostics", { try layoutShapeChecks(table: LayoutTable()) })],
        "--layout-shape-neighbor-checks": [("shape neighbors", {
            let table = try LayoutTable()
            try layoutEarlySwitchChecks(table: table)
            try layoutMixedPrefixChecks(table: table)
            try layoutPairChecks(table: table)
            try layoutQuoteChecks(table: table)
            try layoutSourceChecks(table: table)
            try layoutResetChecks(table: table)
        })],
        "--layout-held-delivery-checks": [("held delivery", { try layoutHeldDeliveryChecks(table: LayoutTable()) })],
        "--layout-delivery-neighbor-checks": [("delivery neighbors", {
            let table = try LayoutTable()
            try layoutRunChecks(table: table)
            try layoutUndoRaceChecks(table: table)
            try layoutManualTailChecks(table: table)
            try layoutCorrectionChecks(table: table)
            try layoutBoundaryChecks(table: table)
            try layoutTypoChecks(table: table)
            try layoutSafetyChecks(table: table)
            layoutQueueChecks()
            layoutDiagnosticsChecks()
        })],
        "--history-key-file-checks": [("history key file", historyKeyFileChecks)],
        "--update-now-checks": [("update now", updateNowChecks), ("update settings", updateSettingsChecks)],
        "--settings-help-checks": [("settings help", settingsHelpChecks)],
        "--settings-selection-checks": [("settings selection", settingsSelectionChecks), ("settings review", settingsReviewChecks)],
        "--settings-frame-checks": [("settings frames", settingsFrameChecks)],
        "--lifecycle-checks": [("lifecycle", lifecycleChecks)],
        "--history-search-checks": [("history tabs", historyTabChecks), ("history preview", historyPreviewChecks)],
        "--focused-paste-checks": [("focused paste", focusedPasteChecks), ("paste protection", pasteProtection), ("settings", settingsDefaultsAndNotification)],
        "--history-nearby-checks": [("history nearby", historyNearbyChecks)],
        "--whats-new-checks": [("whats new", whatsNewChecks)],
        "--clipboard-snippet-checks": [("hotkeys", reviewHotkeyRegressions), ("snippet conflicts", reviewSnippetSaveConflicts), ("snippets", snippetChecks)]
    ]
    if let flag = CommandLine.arguments.dropFirst().first(where: { focusedSuites[$0] != nil }), let suites = focusedSuites[flag] {
        for (name, body) in suites { do { try body() } catch { check(false, "\(name): \(error)") } }
        print("\(checkCount) проверок, \(failureCount) упало")
        exit(failureCount == 0 ? 0 : 1)
    }
    if CommandLine.arguments.dropFirst().first == "--video-checks" {
        for (name, body) in videoSuites {
            do { try body() } catch { check(false, "\(name): \(error)") }
        }
        print("\(checkCount) проверок, \(failureCount) упало")
        exit(failureCount == 0 ? 0 : 1)
    }
    if CommandLine.arguments.dropFirst().first == "--layout-typo-checks" {
        do { try layoutTypoChecks(table: LayoutTable()) }
        catch { check(false, "Layout typo: \(error)") }
        print("\(checkCount) проверок, \(failureCount) упало")
        exit(failureCount == 0 ? 0 : 1)
    }
    if CommandLine.arguments.dropFirst().first == "--layout-neighbor-checks" {
        for (name, body) in [("layout", layoutChecks), ("layout learning", layoutLearningChecks), ("layout keyboard safety", layoutKeyboardSafetyChecks)] {
            do { try body() } catch { check(false, "\(name): \(error)") }
        }
        print("\(checkCount) проверок, \(failureCount) упало")
        exit(failureCount == 0 ? 0 : 1)
    }
    if CommandLine.arguments.dropFirst().first == "--layout-case-cycle-checks" {
        do { try layoutCaseCycleChecks(table: LayoutTable()) }
        catch { check(false, "Case cycle: \(error)") }
        print("\(checkCount) проверок, \(failureCount) упало")
        exit(failureCount == 0 ? 0 : 1)
    }
    if CommandLine.arguments.dropFirst().first == "--layout-manual-tail-checks" {
        do { try layoutManualTailChecks(table: LayoutTable()) }
        catch { check(false, "Manual punctuation tail: \(error)") }
        print("\(checkCount) проверок, \(failureCount) упало")
        exit(failureCount == 0 ? 0 : 1)
    }
    if CommandLine.arguments.dropFirst().first == "--module-toggle-checks" {
        do { try moduleToggleChecks() }
        catch { check(false, "Выключатели частей: \(error)") }
        print("\(checkCount) проверок, \(failureCount) упало")
        exit(failureCount == 0 ? 0 : 1)
    }
    if CommandLine.arguments.dropFirst().first == "--installed-layout-checks" {
        do { try layoutInstalledChecks() }
        catch { check(false, "Раскладки: \(error)") }
        print("\(checkCount) проверок, \(failureCount) упало")
        exit(failureCount == 0 ? 0 : 1)
    }
    if CommandLine.arguments.dropFirst().first == "--brath-launcher-checks" {
        do { try brathLauncherChecks() }
        catch { check(false, "Запуск Brath: \(error)") }
        print("\(checkCount) проверок, \(failureCount) упало")
        exit(failureCount == 0 ? 0 : 1)
    }
    if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--brath-sheet" {
        do { try brathSheet(path: CommandLine.arguments[2]); exit(0) }
        catch { print("Лист Brath: \(error)"); exit(1) }
    }
    if CommandLine.arguments.dropFirst().first == "--brath-measure-glow" {
        do { try brathArtChecks(); try brathMeasureGlow(); exit(failureCount == 0 ? 0 : 1) }
        catch { print("Проверка свечения Brath: \(error)"); exit(1) }
    }
    if CommandLine.arguments.dropFirst().first == "--early-switch-benchmark" {
        do { try layoutEarlySwitchBenchmark(live: CommandLine.arguments.contains("--live")); exit(0) }
        catch { print("early switch benchmark: \(error)"); exit(1) }
    }
    if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--layout-letters-benchmark" {
        do { try layoutLetterBenchmark(CommandLine.arguments[2]); exit(0) }
        catch { print("layout benchmark: \(error)"); exit(1) }
    }
    let tests: [(String, @MainActor () throws -> Void)] = [
        ("history key file", historyKeyFileChecks),
        ("whats new", whatsNewChecks),
        ("module toggles", moduleToggleChecks),
        ("Запуск и завершение Brath", brathLauncherChecks),
        ("Программа и выглядывание Brath", brathDirectorChecks),
        ("Спрайты и форма Brath", brathArtChecks),
        ("события Brath", brathEventChecks),
        ("ограничение очереди Brath", brathEventBackpressureChecks),
        ("точки событий Brath", brathEventIntegrationChecks),
        ("отложенный снимок Brath", brathDelayedScreenshotChecks),
        ("расписание и реакции Brath", brathCoreChecks),
        ("границы реакций и расписания Brath", brathCoreBoundaryChecks),
        ("main stalls and large copies", mainStallChecks),
        ("export ownership and history shutdown", exportOwnershipAndHistoryShutdownChecks),
        ("update now", updateNowChecks), ("update settings", updateSettingsChecks),
        ("updates", updateChecks),
        ("modal shutdown and launch lifecycle", lifecycleChecks),
        ("review selection", reviewSelectionRegressions), ("review watcher", reviewWatcherRegressions), ("selection history capture", selectionHistoryCaptureChecks), ("review hotkeys", reviewHotkeyRegressions), ("review snippet save conflicts", reviewSnippetSaveConflicts),
        ("copyless secret merge", copyLessSecretMergeChecks), ("copyless future secrets", copyLessFutureSecretChecks), ("copyless unknown content", copyLessUnknownContentChecks),
        ("copyless archive merge", copyLessArchiveMergeChecks), ("copyless dates", copyLessDateChecks), ("copyless discarded secrets", copyLessDiscardedSecretChecks),
        ("copyless content", copyLessContentChecks), ("copyless protections", copyLessProtectionChecks),
        ("copyless format and prune", copyLessFormatAndPruneChecks), ("copyless cleanup", copyLessCleanupChecks),
        ("copyless unknown layout", copyLessUnknownLayoutChecks), ("copyless pin collisions", copyLessPinCollisionChecks),
        ("screenshots", screenshotChecks), ("settings review", settingsReviewChecks), ("settings selection", settingsSelectionChecks), ("settings help", settingsHelpChecks),
        ("установленные раскладки", layoutInstalledChecks),
        ("layout typo", { try layoutTypoChecks(table: LayoutTable()) }), ("layout learning", layoutLearningChecks), ("layout", layoutChecks), ("layout selection", layoutSelectionChecks), ("layout queue", layoutQueueChecks), ("layout keyboard safety", layoutKeyboardSafetyChecks),
        ("round5 secret representations", round5SecretRepresentations), ("round5 secret duplicate", round5SecretDuplicate),
        ("round4 deletion paths", round4DeletionPaths), ("round4 busy deletion", round4BusyDeletion), ("round4 guards", round4Guards), ("round4 snapshots", round4Snapshots), ("round4 duplicates", round4Duplicates), ("round4 physical deletion", round4PhysicalDeletion),
        ("focused paste", focusedPasteChecks),
        ("history panel", historyPanelChecks),
        ("history interactions", historyInteractionChecks),
        ("history nearby", historyNearbyChecks),
        ("history retention", historyRetentionChecks),
        ("history tabs", historyTabChecks),
        ("history capsule tabs and opaque background", historyCapsuleTabChecks),
        ("history usage", historyUsageChecks),
        ("history presentation", historyPresentationChecks),
        ("actions", actionChecks), ("snippets", snippetChecks), ("snippet search", snippetSearchChecks),
        ("markers", {
            for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword", "de.petermaurer.TransientPasteboardType", "local.pult.own"] { sensitiveMarkers(marker: marker) }
        }),
        ("excluded", excludedAndOrdinary), ("classification", classification),
        ("selection", representationSelection), ("files", filePathsAndPrimaryLimit),
        ("upsert", upsertAndOrdering), ("representations", representationsAndCascade),
        ("prune", pruningAndClearing), ("sql", sqlTextAndUnicode),
        ("filter", filteringAndSorting), ("settings", settingsDefaultsAndNotification), ("hotkey conflicts", hotkeyConflictChecks),
        ("pin shortcut", pinShortcutChecks), ("secrets", secretPatterns), ("encryption", encryptionChecks),
        ("paste protection", pasteProtection), ("budget", historyBudget),
        ("expiry", secretExpiry), ("bounded reading", boundedReading),
        ("encrypted database", encryptedDatabase),
        ("migration and expired pin", migrationAndExpiredPin),
        ("resume migration cleanup", resumedMigrationCleanup),
        ("busy migration cleanup", busyMigrationCleanup),
        ("encryption context and wrong key", encryptionContextAndWrongKey)
    ]
    for (name, body) in tests + videoSuites {
        do { try body() }
        catch { check(false, "\(name): unexpected error") }
    }
}
print("\(checkCount) проверок, \(failureCount) упало")
exit(failureCount == 0 ? 0 : 1)
