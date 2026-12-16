import SwiftUI

struct SolvesListView: View {
    @EnvironmentObject private var solveStore: SolveStore
    @State private var selectedSolve: SolveRecord?
    @State private var sortByFastest = false

    private var displayedSolves: [SolveRecord] {
        if sortByFastest {
            return solveStore.solves.sorted { $0.duration < $1.duration }
        }
        return solveStore.solves
    }

    var body: some View {
        NavigationStack {
            Group {
                if solveStore.solves.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "cube")
                            .font(.system(size: 44))
                            .foregroundColor(.secondary)
                        Text("No Solves Yet")
                            .font(.headline)
                        Text("Complete a tracked solve on the Track tab to see your replay, step optimization, and TPS breakdown.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(displayedSolves) { solve in
                                Button {
                                    selectedSolve = solve
                                } label: {
                                    solveCard(solve)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        solveStore.delete(id: solve.id)
                                    } label: {
                                        Label("Delete Solve", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .padding(16)
                    }
                    .background(Color.black)
                }
            }
            .navigationTitle("Solves")
            .toolbar {
                if !solveStore.solves.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            sortByFastest.toggle()
                        } label: {
                            Image(systemName: sortByFastest ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down.circle")
                                .foregroundColor(.cyan)
                        }
                    }
                }
            }
            .sheet(item: $selectedSolve) { solve in
                SolveDetailView(solve: solve)
            }
        }
    }

    private func solveCard(_ solve: SolveRecord) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(solve.formattedTime)
                    .font(.system(.title2, design: .monospaced).weight(.bold))
                    .foregroundColor(.white)
                Text(solve.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Spacer()

            HStack(spacing: 14) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "%.1f", solve.averageTPS))
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .foregroundColor(.cyan)
                    Text("TPS")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(solve.rawMoveCount)")
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .foregroundColor(.white)
                    Text("MOVES")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                if solve.movesSaved > 0 {
                    Text("-\(solve.movesSaved)")
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.green)
                        .clipShape(Capsule())
                }
            }

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(16)
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }
}
