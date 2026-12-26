import SwiftUI

public struct PowerFlowDiagram: View {
    public let presentation: PowerFlowPresentation

    public init(presentation: PowerFlowPresentation) {
        self.presentation = presentation
    }

    private var snapshot: StationSnapshot? { presentation.snapshot }
    private var pvPower: Double { snapshot?.generationPowerW ?? 0 }
    private var homePower: Double { snapshot?.consumptionPowerW ?? 0 }
    private var effectiveGrid: Double { presentation.effectiveGridPowerW }
    private var effectiveBatt: Double { presentation.effectiveBatteryPowerW }
    private var isCharging: Bool { presentation.isCharging }
    private var isDischarging: Bool { presentation.isDischarging }
    private var soc: Double { snapshot?.batterySocPercent ?? 0 }

    public var body: some View {
        VStack(spacing: 16) {
            // Top: Solar PV
            flowNode(
                title: "Güneş (PV)",
                value: Formatters.power(pvPower),
                icon: "sun.max.fill",
                color: .orange,
                isActive: pvPower > 10
            )

            // Connection Arrow down from PV to Inverter
            flowArrow(direction: .down, isActive: pvPower > 10, color: .orange)

            // Middle row: Grid <--> Inverter <--> Home
            HStack(spacing: 20) {
                // Left: Grid
                let isSelling = presentation.isSellingToGrid
                let isBuying = presentation.isBuyingFromGrid
                flowNode(
                    title: "Şebeke",
                    value: Formatters.power(abs(effectiveGrid)),
                    icon: "bolt.fill",
                    color: presentation.gridTint.color,
                    statusText: presentation.gridDiagramStatusLabel,
                    isActive: presentation.isGridFlowActive
                )

                // Arrow Grid <-> Inverter
                flowArrow(
                    direction: isSelling ? .left : (isBuying ? .right : .none),
                    isActive: presentation.isGridFlowActive,
                    color: isSelling ? .green : .blue
                )

                // Center: Deye Inverter Hub
                VStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .frame(width: 58, height: 58)
                            .shadow(color: Color.black.opacity(0.1), radius: 4, x: 0, y: 2)
                            .overlay {
                                Circle().stroke(Color.primary.opacity(0.12), lineWidth: 1.5)
                            }

                        Image(systemName: "powerplug.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(Color.accentColor)
                    }

                    Text("İnvertör")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .foregroundStyle(.secondary)
                }

                // Arrow Inverter -> Home
                flowArrow(direction: .right, isActive: homePower > 10, color: .purple)

                // Right: Home
                flowNode(
                    title: "Ev",
                    value: Formatters.power(homePower),
                    icon: "house.fill",
                    color: .purple,
                    isActive: homePower > 10
                )
            }

            // Connection Arrow Inverter <-> Battery
            flowArrow(
                direction: presentation.isCharging ? .down : (presentation.isDischarging ? .up : .none),
                isActive: presentation.isBatteryFlowActive,
                color: presentation.isCharging ? .green : .orange
            )

            // Bottom: Battery
            flowNode(
                title: "Batarya",
                value: presentation.isBatteryFlowActive ? "\(Formatters.power(abs(effectiveBatt))) (\(Formatters.percentage(soc)))" : "Durağan (\(Formatters.percentage(soc)))",
                icon: presentation.batteryDiagramIconName,
                color: soc > 50 ? .green : (soc > 20 ? .orange : .red),
                statusText: presentation.batteryDiagramStatusLabel,
                isActive: presentation.isBatteryFlowActive
            )
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.5))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
        }
    }

    private func flowNode(
        title: String,
        value: String,
        icon: String,
        color: Color,
        statusText: String? = nil,
        isActive: Bool
    ) -> some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .fill(color.opacity(isActive ? 0.2 : 0.08))
                    .frame(width: 44, height: 44)
                    .overlay {
                        Circle()
                            .stroke(color.opacity(isActive ? 0.8 : 0.2), lineWidth: 1.5)
                    }

                Image(systemName: icon)
                    .font(.system(size: 20))
                    .foregroundStyle(isActive ? color : .secondary)
            }

            Text(title)
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)

            Text(value)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)

            if let st = statusText {
                Text(st)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(color.opacity(0.12))
                    .clipShape(Capsule())
            }
        }
        .frame(minWidth: 100)
    }

    private enum ArrowDir { case down, up, right, left, none }

    private func flowArrow(direction: ArrowDir, isActive: Bool, color: Color) -> some View {
        Group {
            switch direction {
            case .down:
                Image(systemName: "arrow.down")
            case .up:
                Image(systemName: "arrow.up")
            case .right:
                Image(systemName: "arrow.right")
            case .left:
                Image(systemName: "arrow.left")
            case .none:
                Image(systemName: "circle.fill")
                    .font(.system(size: 4))
            }
        }
        .font(.system(size: 14, weight: .bold))
        .foregroundStyle(isActive ? color : Color.secondary.opacity(0.3))
        .opacity(isActive ? 1.0 : 0.4)
    }
}

extension PowerFlowTint {
    var color: Color {
        switch self {
        case .green:
            return .green
        case .blue:
            return .blue
        case .orange:
            return .orange
        case .secondary:
            return .secondary
        }
    }
}
