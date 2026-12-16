import SwiftUI

@main
struct CubeTrackApp: App {
    @StateObject private var solveStore = SolveStore()

    var body: some Scene {
        WindowGroup {
            TabView {
                TrackView()
                    .tabItem {
                        Label("Track", systemImage: "camera.viewfinder")
                    }

                SolvesListView()
                    .tabItem {
                        Label("Solves", systemImage: "list.bullet.rectangle")
                    }

                StatsView()
                    .tabItem {
                        Label("Stats", systemImage: "chart.xyaxis.line")
                    }
            }
            .tint(.cyan)
            .preferredColorScheme(.dark)
            .environmentObject(solveStore)
        }
    }
}
