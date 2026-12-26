// SPDX-FileCopyrightText: 2026 Mattia Egloff <mattia.egloff@pm.me>
//
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct ContentView: View {
    @EnvironmentObject var viewModel: VauchiViewModel
    @ObservedObject private var localizationService = LocalizationService.shared
    @State private var showResetConfirmation = false

    var body: some View {
        Group {
            switch viewModel.appState {
            case .waitingForUnlock:
                WaitingForUnlockView()
            default:
                applicationBody
            }
        }
        .onAppear {
            viewModel.loadState()
        }
        .alert(viewModel.alertTitle, isPresented: $viewModel.showAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.alertMessage)
        }
        .corePendingFilePick(viewModel.coreViewModel)
    }

    @ViewBuilder
    private var applicationBody: some View {
        if let error = viewModel.errorMessage {
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 50))
                    .foregroundColor(Color(uiColor: .systemRed))
                    .accessibilityHidden(true)
                Text(localizationService.t(
                    viewModel.canResetStorage ? "storage_lock.unreadable_title" : "error.generic"
                ))
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(error)
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary)
                Button(localizationService.t("storage_lock.try_again")) {
                    viewModel.retryInitialization()
                }
                .buttonStyle(.borderedProminent)
                if viewModel.canResetStorage {
                    Button(localizationService.t("storage_lock.start_over"), role: .destructive) {
                        showResetConfirmation = true
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding()
            .alert(
                localizationService.t("storage_lock.confirm_title"),
                isPresented: $showResetConfirmation
            ) {
                Button(localizationService.t("action.cancel"), role: .cancel) {}
                Button(localizationService.t("storage_lock.confirm_start_over"), role: .destructive) {
                    viewModel.resetStorageAndRetry()
                }
            } message: {
                Text(localizationService.t("storage_lock.confirm_body"))
            }
        } else if viewModel.isLoading {
            LoadingView()
        } else if let coreViewModel = viewModel.coreViewModel {
            PresentationHostView(viewModel: coreViewModel)
                .refreshable {
                    guard let surfaceID = coreViewModel.presentationState.activeSurfaceID else { return }
                    coreViewModel.activateAndDispatch(
                        surfaceID: surfaceID,
                        event: .refreshRequested(surfaceID: surfaceID)
                    )
                }
        } else {
            LoadingView()
        }
    }
}

struct LoadingView: View {
    var body: some View {
        VStack {
            ProgressView()
            Text(LocalizationService.shared.t("sync.syncing"))
                .foregroundColor(.secondary)
                .padding(.top)
        }
    }
}
