import Charts
import SwiftUI

struct StatsView: View {
    @EnvironmentObject private var solveStore: SolveStore

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    LazyVGrid(columns: columns, spacing: 12) {
                        statCard(
                            title: "BEST SINGLE",
                            value: solveStore.bestSingle.map(SolveRecord.formatDuration) ?? "—",
                            accent: .green
                        )
                        statCard(
                            title: "SESSION MEAN",
                            value: solveStore.sessionMean.map(SolveRecord.formatDuration) ?? "—",
                            accent: .white
                        )
                        statCard(
                            title: "BEST AO5",
                            value: solveStore.bestAo(5).map(SolveRecord.formatDuration) ?? "—",
                            accent: .cyan
                        )
                        statCard(
                            title: "BEST AO12",
                            value: solveStore.bestAo(12).map(SolveRecord.formatDuration) ?? "—",
                            accent: .cyan
                        )
                        statCard(
                            title: "AVG TPS",
                            value: solveStore.averageTPS.map { String(format: "%.2f", $0) } ?? "—",
                            accent: .orange
                        )
                        statCard(
                            title: "AVG SAVED",
                            value: solveStore.averageMovesSaved.map { String(format: "%.1f moves", $0) } ?? "—",
                            accent: .purple
                        )
                    }

                    trendChartCard
                }
                .padding(16)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Stats")
        }
    }

    private func statCard(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(.title2, design: .monospaced).weight(.bold))
                .foregroundColor(accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var trendChartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Time Trend")
                    .font(.headline)
                Spacer()
                Text("\(solveStore.solves.count) solves")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if solveStore.solves.isEmpty {
                Text("Complete solves to view your time & TPS progression.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                let chronological = Array(solveStore.solves.reversed())
                Chart {
                    ForEach(Array(chronological.enumerated()), id: \.element.id) { idx, solve in
                        LineMark(
                            x: .value("Solve", idx + 1),
                            y: .value("Time (s)", solve.duration)
                        )
                        .foregroundStyle(.cyan)
                        .interpolationMethod(.catmullRom)

                        PointMark(
                            x: .value("Solve", idx + 1),
                            y: .value("Time (s)", solve.duration)
                        )
                        .foregroundStyle(.white)
                    }
                }
                .frame(height: 180)
                .chartXAxisLabel("Solve #")
                .chartYAxisLabel("Seconds")
            }
        }
        .padding(16)
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }
}
