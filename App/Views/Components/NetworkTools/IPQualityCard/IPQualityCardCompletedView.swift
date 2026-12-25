//
//  IPQualityCardCompletedView.swift
//  Kairos
//
//  Created by SlippinDylan on 2026/01/07.
//

import SwiftUI

struct IPQualityCardCompletedView: View {
    let result: IPQualityResult

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            riskScoreBigCard
            basicInfoCard

            if let multiSource = result.multiSourceData, !multiSource.ipTypes.isEmpty {
                ipTypeTableCard(ipTypes: multiSource.ipTypes)
            }

            if let multiSource = result.multiSourceData, !multiSource.riskScores.isEmpty {
                riskScoreTableCard(riskScores: multiSource.riskScores)
            }

            if let multiSource = result.multiSourceData, !multiSource.riskFactors.isEmpty {
                riskFactorsTableCard(riskFactors: multiSource.riskFactors)
            }

            streamingServicesTableCard

            if let emailStatus = result.emailStatus {
                emailServiceCard(emailStatus: emailStatus)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Risk Score Big Card

    private var riskScoreBigCard: some View {
        VStack(spacing: 10) {
            Text("风险评分")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            if let multiSource = result.multiSourceData, !multiSource.riskScores.isEmpty {
                Text("\(result.riskScore)")
                    .font(.system(size: 64, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(riskLevelColor)

                Text(result.riskLevel.displayName)
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(riskLevelColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(riskLevelColor)
            } else {
                Text("未获取评分")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .modernCard()
    }

    private var riskLevelColor: Color {
        switch result.riskLevel {
        case .veryLow, .low: .green
        case .medium: .orange
        case .high, .veryHigh: .red
        }
    }

    // MARK: - Basic Info Card

    private var basicInfoCard: some View {
        sectionWrapper("基础信息", systemImage: "info.circle.fill", tint: .blue) {
            VStack(spacing: 0) {
                InfoRow(label: "IP 地址", value: result.ip).padding(.vertical, 8)
                rowDivider
                InfoRow(label: "IP 版本", value: "IPv\(result.ipVersion)").padding(.vertical, 8)
                if let asn = result.asn {
                    rowDivider
                    InfoRow(label: "ASN", value: asn).padding(.vertical, 8)
                }
                if let org = result.organization {
                    rowDivider
                    InfoRow(label: "组织", value: org).padding(.vertical, 8)
                }
                rowDivider
                InfoRow(label: "IP 类型", value: result.ipType.displayName).padding(.vertical, 8)
                if let country = result.country {
                    rowDivider
                    InfoRow(label: "国家", value: country).padding(.vertical, 8)
                }
                if let city = result.city {
                    rowDivider
                    InfoRow(label: "城市", value: city).padding(.vertical, 8)
                }
                if let timezone = result.timezone {
                    rowDivider
                    InfoRow(label: "时区", value: timezone).padding(.vertical, 8)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .modernCard()
        }
    }

    // MARK: - IP Type Table Card

    private func ipTypeTableCard(ipTypes: [DataSourceIPType]) -> some View {
        sectionWrapper("IP 类型对比", systemImage: "network", tint: .purple) {
            ModernDataTable(
                data: ipTypes,
                columns: [
                    TableColumn(title: "数据源", width: .flexible) { item in
                        AnyView(Text(item.source).font(.callout.weight(.medium)))
                    },
                    TableColumn(title: "使用类型", width: .flexible) { item in
                        AnyView(Text(item.usageType ?? "-").font(.callout))
                    },
                    TableColumn(title: "公司类型", width: .flexible) { item in
                        AnyView(Text(item.companyType ?? "-").font(.callout).foregroundStyle(.secondary))
                    }
                ]
            )
        }
    }

    // MARK: - Risk Score Table Card

    private func riskScoreTableCard(riskScores: [DataSourceRiskScore]) -> some View {
        sectionWrapper("风险评分对比", systemImage: "exclamationmark.shield.fill", tint: .orange) {
            ModernDataTable(
                data: riskScores,
                columns: [
                    TableColumn(title: "数据源", width: .flexible) { item in
                        AnyView(Text(item.source).font(.callout.weight(.medium)))
                    },
                    TableColumn(title: "评分", width: .fixed(90)) { item in
                        AnyView(
                            Text("\(item.score)")
                                .font(.callout.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(scoreColor(item.score))
                        )
                    },
                    TableColumn(title: "等级", width: .fixed(120), alignment: .trailing) { item in
                        AnyView(RiskLevelTag(level: item.level))
                    }
                ]
            )
        }
    }

    private func scoreColor(_ score: Int) -> Color {
        if score < 30 { return .green }
        if score < 70 { return .orange }
        return .red
    }

    // MARK: - Risk Factors Table Card

    private func riskFactorsTableCard(riskFactors: [DataSourceRiskFactors]) -> some View {
        sectionWrapper("风险因子对比", systemImage: "shield.checkered", tint: .red) {
            ModernDataTable(
                data: riskFactors,
                columns: [
                    TableColumn(title: "数据源", width: .flexible) { item in
                        AnyView(Text(item.source).font(.callout.weight(.medium)))
                    },
                    TableColumn(title: "地区", width: .fixed(56), alignment: .center) { item in
                        AnyView(
                            Text(item.region.map { GeoUtils.countryFlag(countryCode: $0) } ?? "-")
                                .font(.system(size: 16))
                        )
                    },
                    TableColumn(title: "代理", width: .fixed(62), alignment: .center) { item in
                        AnyView(BoolIndicator(value: item.isProxy))
                    },
                    TableColumn(title: "Tor", width: .fixed(56), alignment: .center) { item in
                        AnyView(BoolIndicator(value: item.isTor))
                    },
                    TableColumn(title: "VPN", width: .fixed(56), alignment: .center) { item in
                        AnyView(BoolIndicator(value: item.isVPN))
                    },
                    TableColumn(title: "机房", width: .fixed(78), alignment: .center) { item in
                        AnyView(BoolIndicator(value: item.isDatacenter))
                    },
                    TableColumn(title: "滥用", width: .fixed(62), alignment: .center) { item in
                        AnyView(BoolIndicator(value: item.isAbuser))
                    },
                    TableColumn(title: "机器人", width: .fixed(64), alignment: .center) { item in
                        AnyView(BoolIndicator(value: item.isBot))
                    }
                ]
            )
        }
    }

    // MARK: - Streaming Services Table Card

    private var streamingServicesTableCard: some View {
        sectionWrapper("流媒体及 AI 服务解锁检测", systemImage: "play.circle.fill", tint: .purple) {
            ModernDataTable(
                data: streamingServices,
                columns: [
                    TableColumn(title: "服务商", width: .flexible) { item in
                        AnyView(Text(item.name).font(.callout.weight(.medium)))
                    },
                    TableColumn(title: "状态", width: .fixed(110), alignment: .center) { item in
                        AnyView(
                            Text(item.status)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background((item.isAvailable ? Color.green : Color.red).opacity(0.14), in: Capsule())
                                .foregroundStyle(item.isAvailable ? .green : .red)
                        )
                    },
                    TableColumn(title: "地区", width: .fixed(64), alignment: .center) { item in
                        AnyView(Text(item.regionFlag).font(.system(size: 16)))
                    },
                    TableColumn(title: "方式", width: .fixed(100), alignment: .trailing) { item in
                        AnyView(Text(item.unlockType).font(.callout).foregroundStyle(.secondary))
                    }
                ]
            )
        }
    }

    private var streamingServices: [StreamingServiceRow] {
        var services: [StreamingServiceRow] = []

        if let tiktok = result.tiktok {
            services.append(StreamingServiceRow(
                name: "TikTok",
                status: tiktok.displayStatus,
                isAvailable: tiktok.available,
                regionFlag: tiktok.region.map { GeoUtils.countryFlag(countryCode: $0) } ?? "-",
                unlockType: tiktok.unlockType ?? "-"
            ))
        }
        if let disney = result.disney {
            services.append(StreamingServiceRow(
                name: "Disney+",
                status: disney.displayStatus,
                isAvailable: disney.available,
                regionFlag: disney.region.map { GeoUtils.countryFlag(countryCode: $0) } ?? "-",
                unlockType: disney.unlockType ?? "-"
            ))
        }
        if let netflix = result.netflix {
            services.append(StreamingServiceRow(
                name: "Netflix",
                status: netflix.displayStatus,
                isAvailable: netflix.available,
                regionFlag: netflix.region.map { GeoUtils.countryFlag(countryCode: $0) } ?? "-",
                unlockType: netflix.unlockType ?? "-"
            ))
        }
        if let youtube = result.youtube {
            services.append(StreamingServiceRow(
                name: "YouTube Premium",
                status: youtube.displayStatus,
                isAvailable: youtube.available,
                regionFlag: youtube.region.map { GeoUtils.countryFlag(countryCode: $0) } ?? "-",
                unlockType: youtube.unlockType ?? "-"
            ))
        }
        if let amazon = result.amazonPrime {
            services.append(StreamingServiceRow(
                name: "Amazon Prime",
                status: amazon.displayStatus,
                isAvailable: amazon.available,
                regionFlag: amazon.region.map { GeoUtils.countryFlag(countryCode: $0) } ?? "-",
                unlockType: amazon.unlockType ?? "-"
            ))
        }
        if let spotify = result.spotify {
            services.append(StreamingServiceRow(
                name: "Spotify",
                status: spotify.displayStatus,
                isAvailable: spotify.available,
                regionFlag: spotify.region.map { GeoUtils.countryFlag(countryCode: $0) } ?? "-",
                unlockType: spotify.unlockType ?? "-"
            ))
        }
        if let chatGPT = result.chatGPT {
            services.append(StreamingServiceRow(
                name: "ChatGPT",
                status: chatGPT.displayStatus,
                isAvailable: chatGPT.available,
                regionFlag: chatGPT.region.map { GeoUtils.countryFlag(countryCode: $0) } ?? "-",
                unlockType: chatGPT.unlockType ?? "-"
            ))
        }

        return services
    }

    // MARK: - Email Service Card

    private func emailServiceCard(emailStatus: EmailStatus) -> some View {
        sectionWrapper("邮件服务", systemImage: "envelope.fill", tint: .blue) {
            VStack(spacing: 0) {
                HStack {
                    Text("端口 25")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    statusPill(
                        text: emailStatus.port25Open ? L10n.string("开放") : L10n.string("关闭"),
                        isPositive: emailStatus.port25Open
                    )
                }
                .padding(.vertical, 9)

                rowDivider

                HStack {
                    Text("SMTP 连接")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    statusPill(
                        text: emailStatus.smtpConnectable ? L10n.string("正常") : L10n.string("无法连接"),
                        isPositive: emailStatus.smtpConnectable
                    )
                }
                .padding(.vertical, 9)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .modernCard()
        }
    }

    // MARK: - Helpers

    private func sectionWrapper<Content: View>(
        _ title: LocalizedStringKey,
        systemImage: String,
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusPill(text: String, isPositive: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: isPositive ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.caption)
            Text(text)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(isPositive ? .green : .red)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background((isPositive ? Color.green : Color.red).opacity(0.14), in: Capsule())
    }

    private var rowDivider: some View {
        Divider().overlay(Color.primary.opacity(0.05))
    }
}

private extension View {
    func modernCard() -> some View {
        background(Color(nsColor: .quaternarySystemFill), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            }
    }
}

// MARK: - Streaming Service Row

private struct StreamingServiceRow {
    let name: String
    let status: String
    let isAvailable: Bool
    let regionFlag: String
    let unlockType: String
}

// MARK: - Modern Full-Width Data Table

private struct ModernDataTable<T>: View {
    let data: [T]
    let columns: [TableColumn<T>]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow
            Divider().overlay(Color.primary.opacity(0.07))

            ForEach(Array(data.enumerated()), id: \.offset) { index, item in
                dataRow(item: item, index: index)
                if index < data.count - 1 {
                    Divider()
                        .padding(.horizontal, 14)
                        .overlay(Color.primary.opacity(0.04))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .modernCard()
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                Text(L10n.string(column.title))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .columnFrame(column.width, alignment: column.alignment)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
            }
        }
        .background(Color.primary.opacity(0.035))
    }

    private func dataRow(item: T, index: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                column.content(item)
                    .columnFrame(column.width, alignment: column.alignment)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
            }
        }
        .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.02))
    }
}

private extension View {
    @ViewBuilder
    func columnFrame(_ width: ColumnWidth, alignment: Alignment) -> some View {
        switch width {
        case .fixed(let value):
            frame(width: value, alignment: alignment)
        case .flexible:
            frame(maxWidth: .infinity, alignment: alignment)
        }
    }
}

private struct TableColumn<T> {
    let title: String
    let width: ColumnWidth
    let alignment: Alignment
    let content: (T) -> AnyView

    init(
        title: String,
        width: ColumnWidth = .flexible,
        alignment: Alignment = .leading,
        content: @escaping (T) -> AnyView
    ) {
        self.title = title
        self.width = width
        self.alignment = alignment
        self.content = content
    }
}

private enum ColumnWidth {
    case fixed(CGFloat)
    case flexible
}

private struct BoolIndicator: View {
    let value: Bool?

    var body: some View {
        Group {
            if let value {
                Image(systemName: value ? "xmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(value ? .red : .green)
            } else {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 14))
    }
}

private struct RiskLevelTag: View {
    let level: String

    var body: some View {
        Text(level)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(tagColor.opacity(0.15), in: Capsule())
            .foregroundStyle(tagColor)
    }

    private var tagColor: Color {
        let lowercased = level.lowercased()
        if lowercased.contains("low") || lowercased.contains("低") {
            return .green
        } else if lowercased.contains("medium") || lowercased.contains("中") {
            return .orange
        } else if lowercased.contains("high") || lowercased.contains("高") {
            return .red
        } else {
            return .secondary
        }
    }
}
