import SwiftUI

@main
struct InstinctWatchApp: App {
    @State private var store = WatchStore()
    @Environment(\.scenePhase) private var phase
    @State private var confirmRide = false
    @State private var showCapture = false
    @State private var showAsks = false

    var body: some Scene {
        WindowGroup {
            Group {
                if store.isPaired {
                    #if DEBUG
                    // Design checks: `-demo -deadlines` opens the list directly.
                    if CommandLine.arguments.contains("-deadlines") { NavigationStack { DeadlinesView() } } else {
                        NavigationStack { HomeView(confirmRide: $confirmRide) }.tint(store.accent)
                    }
                    #else
                    NavigationStack { HomeView(confirmRide: $confirmRide) }.tint(store.accent)
                    #endif
                } else {
                    PairView()
                }
            }
            // A new accent from the phone redraws every screen (most colours are read when a view draws).
            .id(store.themeTick)
            .sheet(isPresented: $showCapture) { NavigationStack { CaptureView() }.environment(store) }
            .sheet(isPresented: $showAsks) { NavigationStack { AsksView() }.environment(store) }
            .environment(store)
            // Modern by default (SF on black); the Notebook style keeps serif type on dark paper.
            .fontDesign(Theme.design)
            .tint(store.accent)
            .preferredColorScheme(.dark)
            .background(Paper.bg)
            #if DEBUG
            .task { if CommandLine.arguments.contains("-demo") { store.loadDemo() } }
            #endif
            .onChange(of: phase, initial: true) { _, p in
                guard !store.isDemo else { return }
                guard store.isPaired else { return store.startPairing() }
                if p == .active { store.startPolling() } else { store.stopPolling() }
            }
            .onChange(of: store.isPaired) { _, paired in
                if paired { store.stopPairing(); if !store.isDemo { store.startPolling() } }
            }
            // Tapping the "Get me home" complication opens straight to the confirmation.
            .onOpenURL { url in
                // Opening a link can only show the confirmation, never send on its own; skip if a ride is already open.
                guard store.isPaired else { return }
                switch url.host() {
                case "ride": if !(store.glance?.ride?.open ?? false) { confirmRide = true }
                case "capture": showCapture = true
                case "asks": showAsks = true
                default: break
                }
            }
        }
    }
}
