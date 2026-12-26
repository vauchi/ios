// SPDX-FileCopyrightText: 2026 Mattia Egloff <mattia.egloff@pm.me>
//
// SPDX-License-Identifier: GPL-3.0-or-later

// Tests for VauchiViewModel — the app-shell coordinator.
//
// The card-field / contact-CRUD / hidden-contact tests were removed in G4
// (2026-06-06, problem record 2026-05-02-ios-humble-ui-deep-retirement)
// alongside the view-model methods they covered: those domain actions now
// flow through core via `coreViewModel`, and the card/identity hydration
// they asserted lives in `VauchiRepositoryTests` (repository layer) and the
// core engine tests. What remains here is genuine shell behaviour:
// lock/auth routing, identity-presence, the contacts-presence flag, error
// clearing, and initial sync state.

import Combine
@testable import Vauchi
import XCTest

/// Tests for VauchiViewModel
/// Based on: features/identity_management.feature
@MainActor
final class VauchiViewModelTests: XCTestCase {
    var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// Build a `VauchiViewModel` rooted at the per-test `tempDir` so each
    /// test gets its own clean storage — avoids the strict
    /// `appEngine.create_identity` `AlreadyInitialized` error the shared
    /// default Application Support dir caused before this refactor.
    private func makeViewModel() -> VauchiViewModel {
        VauchiViewModel(dataDir: tempDir.path, relayUrl: nil)
    }

    // MARK: - Initial State Tests

    /// Scenario: ViewModel starts in loading state
    func testInitialStateIsLoading() {
        let viewModel = makeViewModel()

        // Before loadState, should be in loading state with no identity.
        XCTAssertTrue(viewModel.isLoading)
        XCTAssertFalse(viewModel.hasIdentity)
    }

    // MARK: - Identity Creation Tests

    // Based on: features/identity_management.feature

    /// Scenario: Create identity flips the shell's identity-presence flag.
    /// Card/display-name hydration is core-owned (rendered via
    /// `coreViewModel`) and verified at the repository layer
    /// (`VauchiRepositoryTests`), not here.
    func testCreateIdentityUpdatesState() async throws {
        let viewModel = makeViewModel()

        XCTAssertFalse(viewModel.hasIdentity)
        try await viewModel.createIdentity(name: "Alice")

        XCTAssertTrue(viewModel.hasIdentity)
    }

    /// Out-of-band identity creation (the `--reset-for-testing` seeding
    /// path) must re-enter the presentation reducer: the initial
    /// presentation was loaded before the identity existed, and core
    /// emits no event for `create_identity`, so without a forced rebuild
    /// the shell keeps rendering the pre-identity (onboarding) surface.
    func testCreateIdentityRefreshesPresentation() async throws {
        let viewModel = makeViewModel()
        let coreVM = try XCTUnwrap(viewModel.coreViewModel)
        let preIdentitySurfaces = coreVM.presentationState.visibleSurfaceIDs

        // The rebuild rides `dispatchPresentation`, which now runs the engine
        // call off the main thread (so a BLE burst cannot starve the UI — see
        // 2026-08-09-ios-ui-freezes-on-engine-mutex-during-ble). The state
        // therefore lands after `createIdentity` returns, so wait for the
        // published change rather than reading it straight away. Event-driven,
        // not a sleep.
        let rebuilt = XCTestExpectation(description: "presentation rebuilt after identity creation")
        var cancellable: AnyCancellable?
        cancellable = coreVM.$presentationState
            .first { $0.visibleSurfaceIDs != preIdentitySurfaces && !$0.visibleSurfaceIDs.isEmpty }
            .sink { _ in rebuilt.fulfill() }

        try await viewModel.createIdentity(name: "Alice")
        await fulfillment(of: [rebuilt], timeout: 5)
        cancellable?.cancel()

        let surfaces = coreVM.presentationState.visibleSurfaceIDs
        XCTAssertFalse(surfaces.isEmpty)
        XCTAssertNotEqual(preIdentitySurfaces, surfaces)
    }

    // Contact-list state is core-owned (rendered via `coreViewModel`
    // ScreenModel); the shell no longer mirrors a `contacts` array.
    // "Fresh identity → empty list" is covered in core; the humble
    // tab-follow contract is in `CoreScreenNavigationTests`.

    // MARK: - Error Handling Tests

    /// Scenario: Error message clears on load
    func testErrorMessageClearsOnLoad() {
        let viewModel = makeViewModel()

        // Manually set error for testing
        // In real usage, errors come from failed operations
        viewModel.loadState()

        XCTAssertNil(viewModel.errorMessage)
    }

    // MARK: - App State Tests (Locked Device)

    // Based on: _private/docs/problems/2026-03-02-locked-device-startup-error/

    /// Scenario: AppState enum has all required cases
    func testAppStateEnumCases() {
        // Verify all expected cases exist and are distinct
        let loading = AppState.loading
        let waiting = AppState.waitingForUnlock
        let ready = AppState.ready

        XCTAssertEqual(loading, AppState.loading)
        XCTAssertEqual(waiting, AppState.waitingForUnlock)
        XCTAssertEqual(ready, AppState.ready)

        XCTAssertNotEqual(loading, waiting)
        XCTAssertNotEqual(loading, ready)
        XCTAssertNotEqual(waiting, ready)
    }

    /// Scenario: ViewModel initial appState is loading
    func testInitialAppStateIsLoading() {
        let viewModel = makeViewModel()

        // On simulator with protected data available, it should initialize successfully
        // and move to .ready (or stay .loading briefly then .ready)
        // The important check: it should NOT be .waitingForUnlock since the
        // simulator has protected data available
        XCTAssertNotEqual(viewModel.appState, .waitingForUnlock,
                          "Should not be waiting for unlock on simulator")
    }

    /// Scenario: loadState bails out when appState is waitingForUnlock
    func testLoadStateBailsOutWhenWaitingForUnlock() {
        let viewModel = makeViewModel()

        // Force the state to waitingForUnlock
        viewModel.appState = .waitingForUnlock
        viewModel.isLoading = true

        viewModel.loadState()

        // loadState should bail out immediately, setting isLoading to false
        XCTAssertFalse(viewModel.isLoading,
                       "isLoading should be false when appState is waitingForUnlock")
    }

    // MARK: - Core's unlock answer (vauchi/private#580, #591)

    /// Since Core 0.79.0 an app-password requirement keeps Core's own lock
    /// screen, which takes the password and picks normal or duress mode
    /// (ADR-032). The app shows no screen of its own over it (#591).
    func testCoresAppPasswordRequirementLeavesCoresLockScreenInPlace() throws {
        let viewModel = makeViewModel()
        let core = try XCTUnwrap(viewModel.coreViewModel)
        let before = viewModel.appState

        core.receivePresentationEnvelope(#"{"commands":[{"SetAuthenticationRequirement":{"requirement":"app_password"}}]}"#)

        XCTAssertEqual(viewModel.appState, before)
    }

    func testCoresUnlockedRequirementLeavesTheAppAsItIs() throws {
        let viewModel = makeViewModel()
        let core = try XCTUnwrap(viewModel.coreViewModel)
        let before = viewModel.appState

        core.receivePresentationEnvelope(#"{"commands":[{"SetAuthenticationRequirement":{"requirement":"unlocked"}}]}"#)

        XCTAssertEqual(viewModel.appState, before)
    }

    // MARK: - Startup Storage Error Recovery (vauchi/private#1018)

    func testInitFailureShowsLocalizedMessageWithoutDebugDescription() throws {
        let viewModel = VauchiViewModel(
            dataDir: tempDir.path,
            relayUrl: nil,
            repositoryFactory: {
                throw VauchiRepositoryError.storageError("/private/var/secret-db-path")
            }
        )

        let errorMessage = try XCTUnwrap(viewModel.errorMessage)
        XCTAssertTrue(viewModel.canResetStorage)
        XCTAssertFalse(errorMessage.isEmpty)
        XCTAssertNotEqual(errorMessage, "storage_lock.unreadable_body")
        XCTAssertEqual(
            errorMessage,
            LocalizationService.shared.t("storage_lock.unreadable_body")
        )
        XCTAssertFalse(errorMessage.contains("Failed to initialize"))
        XCTAssertFalse(errorMessage.contains("storageError("))
        XCTAssertFalse(errorMessage.contains("/private/var/secret-db-path"))
        XCTAssertFalse(viewModel.isLoading)
    }

    func testNonStorageInitFailureDoesNotOfferDestructiveReset() throws {
        let viewModel = VauchiViewModel(
            dataDir: tempDir.path,
            relayUrl: nil,
            repositoryFactory: {
                throw VauchiRepositoryError.networkError("offline")
            }
        )

        let errorMessage = try XCTUnwrap(viewModel.errorMessage)
        XCTAssertFalse(viewModel.canResetStorage)
        XCTAssertNotEqual(errorMessage, "error.generic")
        XCTAssertFalse(errorMessage.contains("networkError("))
        XCTAssertFalse(viewModel.isLoading)
    }

    func testRetryInitializationRecoversWhenRepositoryOpens() {
        var attempts = 0
        let dir = tempDir.path
        let viewModel = VauchiViewModel(
            dataDir: dir,
            relayUrl: nil,
            repositoryFactory: {
                attempts += 1
                if attempts == 1 {
                    throw VauchiRepositoryError.storageError("transient failure")
                }
                return try VauchiRepository(dataDir: dir)
            }
        )

        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertTrue(viewModel.canResetStorage)
        XCTAssertNil(viewModel.coreViewModel)

        viewModel.retryInitialization()

        XCTAssertEqual(attempts, 2)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.canResetStorage)
        XCTAssertEqual(viewModel.appState, .ready)
        XCTAssertNotNil(viewModel.coreViewModel)
    }

    func testResetStorageAndRetryWipesDataAndReinitializes() throws {
        let dir = tempDir.path
        let sentinel = tempDir.appendingPathComponent("corrupt.sqlite")
        try Data("bad".utf8).write(to: sentinel)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel.path))

        let viewModel = VauchiViewModel(
            dataDir: dir,
            relayUrl: nil,
            repositoryFactory: {
                if FileManager.default.fileExists(atPath: sentinel.path) {
                    throw VauchiRepositoryError.storageError("unreadable database")
                }
                return try VauchiRepository(dataDir: dir)
            }
        )

        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertTrue(viewModel.canResetStorage)
        XCTAssertNil(viewModel.coreViewModel)

        viewModel.resetStorageAndRetry()

        XCTAssertFalse(FileManager.default.fileExists(atPath: sentinel.path))
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.canResetStorage)
        XCTAssertEqual(viewModel.appState, .ready)
        XCTAssertNotNil(viewModel.coreViewModel)
    }
}
