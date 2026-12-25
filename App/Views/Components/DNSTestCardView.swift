//
//  DNSTestCardView.swift
//  Kairos
//
//  Created by SlippinDylan on 2026/01/06.
//

import SwiftUI

struct DNSTestCardView: View {
    @State private var viewModel = DNSTestViewModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let stats = viewModel.overallStatistics {
                HStack(spacing: 10) {
                    if let average = stats.averageTime,
                       let minimum = stats.minTime,
                       let maximum = stats.maxTime {
                        CompactStatisticCard(
                            title: "平均耗时",
                            value: String(format: "%.2f", average),
                            unit: "ms",
                            color: colorForTime(average)
                        )
                        CompactStatisticCard(
                            title: "最快",
                            value: "\(minimum)",
                            unit: "ms",
                            color: .green
                        )
                        CompactStatisticCard(
                            title: "最慢",
                            value: "\(maximum)",
                            unit: "ms",
                            color: .red
                        )
                    } else {
                        Text("无有效结果")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }

                    CompactStatisticCard(
                        title: "成功率",
                        value: String(format: "%.0f", stats.successRate * 100),
                        unit: "%",
                        color: stats.successRate >= 0.8 ? .green : .orange
                    )
                }
            }

            if viewModel.results.isEmpty {
                ToolAlertBanner(
                    style: .warning,
                    message: L10n.string("测试失败，未获取到任何结果")
                )
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Text("域名")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("平均耗时")
                            .frame(width: 100, alignment: .trailing)
                        Text("最快")
                            .frame(width: 82, alignment: .trailing)
                        Text("最慢")
                            .frame(width: 82, alignment: .trailing)
                        Text("成功率")
                            .frame(width: 86, alignment: .trailing)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.035))

                    Divider().overlay(Color.primary.opacity(0.07))

                    ForEach(Array(viewModel.results.enumerated()), id: \.element.id) { index, result in
                        HStack(spacing: 0) {
                            Text(result.domain)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            metricCell(
                                value: result.successCount > 0 ? result.formattedAverageTime : nil,
                                color: colorForTime(result.averageTime)
                            )
                            .frame(width: 100, alignment: .trailing)

                            metricCell(
                                value: result.successCount > 0 ? "\(result.minTime)" : nil,
                                color: .green
                            )
                            .frame(width: 82, alignment: .trailing)

                            metricCell(
                                value: result.successCount > 0 ? "\(result.maxTime)" : nil,
                                color: .red
                            )
                            .frame(width: 82, alignment: .trailing)

                            let rateColor: Color = result.successRate >= 0.8 ? .green : .orange
                            Text(String(format: "%.0f%%", result.successRate * 100))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(rateColor)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 2)
                                .background(rateColor.opacity(0.14), in: Capsule())
                                .frame(width: 86, alignment: .trailing)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.02))

                        if index < viewModel.results.count - 1 {
                            Divider()
                                .padding(.horizontal, 14)
                                .overlay(Color.primary.opacity(0.04))
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .background(Color(nsColor: .quaternarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func metricCell(value: String?, color: Color) -> some View {
        if let value {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(color)
                Text("ms")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("—")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
    }

    private func colorForTime(_ time: Double) -> Color {
        if time < 30 { return .green }
        if time < 80 { return .orange }
        return .red
    }
}

struct CompactStatisticCard: View {
    let title: String
    let value: String
    let unit: String
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            Text(L10n.string(title))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(color)
                Text(L10n.string(unit))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .background(Color(nsColor: .quaternarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
        }
    }
}
