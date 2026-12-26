import Foundation

/// Threshold/deadband configuration for grid and battery power flow.
///
/// Sign conventions:
/// - Grid/wire power: positive = import (buying), negative = export (selling).
/// - Battery power: positive = discharge, negative = charge.
/// - All thresholds are positive deadbands; values inside the band are treated as 0 W.
public struct PowerFlowThresholds: Equatable, Sendable {
    public var gridImportW: Double
    public var gridExportW: Double
    public var batteryChargeW: Double
    public var batteryDischargeW: Double

    public static let standard = PowerFlowThresholds()

    public init(
        gridImportW: Double = 150.0,
        gridExportW: Double = 150.0,
        batteryChargeW: Double = 200.0,
        batteryDischargeW: Double = 200.0
    ) {
        self.gridImportW = gridImportW
        self.gridExportW = gridExportW
        self.batteryChargeW = batteryChargeW
        self.batteryDischargeW = batteryDischargeW
    }

    public init(config: AppConfig) {
        self.init(
            gridImportW: config.gridImportThresholdW,
            gridExportW: config.gridExportThresholdW,
            batteryChargeW: config.batteryChargeThresholdW,
            batteryDischargeW: config.batteryDischargeThresholdW
        )
    }

    // MARK: - Deadband calculations

    /// Returns effective grid power respecting separate import (+) and export (-) deadbands.
    /// Values between the thresholds (or nil power) become 0.0 (balanced).
    public func effectiveGridPower(wirePowerW: Double?) -> Double {
        guard let wire = wirePowerW else { return 0.0 }
        if wire >= gridImportW || wire <= -gridExportW {
            return wire
        }
        return 0.0
    }

    /// Returns effective battery power respecting separate charge (-) and discharge (+) deadbands.
    /// Values between the thresholds (or nil power) become 0.0 (idle).
    public func effectiveBatteryPower(batteryPowerW: Double?) -> Double {
        guard let batt = batteryPowerW else { return 0.0 }
        if batt >= batteryDischargeW || batt <= -batteryChargeW {
            return batt
        }
        return 0.0
    }

    /// Battery is charging when reported charge power reaches the charge threshold, or when
    /// signed battery power is at or below the negative charge threshold.
    public func isCharging(chargePowerW: Double?, batteryPowerW: Double?) -> Bool {
        if let charge = chargePowerW, charge >= batteryChargeW { return true }
        if let batt = batteryPowerW, batt <= -batteryChargeW { return true }
        return false
    }

    /// Battery is discharging when reported discharge power reaches the discharge threshold, or
    /// when signed battery power is at or above the positive discharge threshold.
    public func isDischarging(dischargePowerW: Double?, batteryPowerW: Double?) -> Bool {
        if let discharge = dischargePowerW, discharge >= batteryDischargeW { return true }
        if let batt = batteryPowerW, batt >= batteryDischargeW { return true }
        return false
    }

    /// Grid power is selling (exporting) when it is at or below negative export threshold.
    public func isSellingToGrid(wirePowerW: Double?) -> Bool {
        guard let wire = wirePowerW else { return false }
        return wire <= -gridExportW
    }

    /// Grid power is buying (importing) when it is at or above the positive import threshold.
    public func isBuyingFromGrid(wirePowerW: Double?) -> Bool {
        guard let wire = wirePowerW else { return false }
        return wire >= gridImportW
    }

    /// Resolves the displayed grid direction from effective grid power.
    /// Selling takes precedence over buying when both predicates match (zero thresholds).
    public func gridDirection(effectiveGridPowerW: Double) -> GridDirection {
        if isSellingToGrid(wirePowerW: effectiveGridPowerW) { return .selling }
        if isBuyingFromGrid(wirePowerW: effectiveGridPowerW) { return .buying }
        return .balanced
    }

    /// Resolves the displayed battery state; charging takes precedence over discharging.
    public func batteryState(chargePowerW: Double?, dischargePowerW: Double?, batteryPowerW: Double?) -> BatteryFlowState {
        if isCharging(chargePowerW: chargePowerW, batteryPowerW: batteryPowerW) { return .charging }
        if isDischarging(dischargePowerW: dischargePowerW, batteryPowerW: batteryPowerW) { return .discharging }
        return .idle
    }
}

public enum GridDirection: String, Equatable, Sendable {
    case buying
    case selling
    case balanced
}

public enum BatteryFlowState: String, Equatable, Sendable {
    case charging
    case discharging
    case idle
}

/// Semantic tint shared by status cards, the flow diagram, and labels.
/// Views map these to SwiftUI colors without re-deriving state.
public enum PowerFlowTint: String, Equatable, Sendable {
    case green
    case blue
    case orange
    case secondary
}

/// Single derived representation of threshold-filtered grid and battery power flow.
///
/// Built from an optional `StationSnapshot` plus `PowerFlowThresholds` (or `AppConfig`).
/// A nil snapshot (or missing power fields) produces 0 W effective power and the same
/// balanced/idle statuses the views previously derived with nil coalescing.
public struct PowerFlowPresentation: Equatable, Sendable {
    public let snapshot: StationSnapshot?
    public let thresholds: PowerFlowThresholds
    public let effectiveGridPowerW: Double
    public let effectiveBatteryPowerW: Double
    public let gridDirection: GridDirection
    public let batteryState: BatteryFlowState

    public init(snapshot: StationSnapshot?, thresholds: PowerFlowThresholds = .standard) {
        let effectiveGrid = thresholds.effectiveGridPower(wirePowerW: snapshot?.wirePowerW)
        let effectiveBattery = thresholds.effectiveBatteryPower(batteryPowerW: snapshot?.batteryPowerW)
        let direction = thresholds.gridDirection(effectiveGridPowerW: effectiveGrid)
        let state = thresholds.batteryState(
            chargePowerW: snapshot?.chargePowerW,
            dischargePowerW: snapshot?.dischargePowerW,
            batteryPowerW: snapshot?.batteryPowerW
        )

        self.snapshot = snapshot
        self.thresholds = thresholds
        self.effectiveGridPowerW = effectiveGrid
        self.effectiveBatteryPowerW = effectiveBattery
        self.gridDirection = direction
        self.batteryState = state
    }

    public init(snapshot: StationSnapshot?, config: AppConfig) {
        self.init(snapshot: snapshot, thresholds: PowerFlowThresholds(config: config))
    }

    // MARK: - State flags

    public var isSellingToGrid: Bool { gridDirection == .selling }
    public var isBuyingFromGrid: Bool { gridDirection == .buying }
    public var isGridFlowActive: Bool { gridDirection != .balanced }

    public var isCharging: Bool { batteryState == .charging }
    public var isDischarging: Bool { batteryState == .discharging }
    public var isBatteryFlowActive: Bool { batteryState != .idle }

    // MARK: - Status labels, tint, icon semantics

    public var gridStatusLabel: String {
        switch gridDirection {
        case .selling:
            return "Şebekeye Satış"
        case .buying:
            return "Şebekeden Alış"
        case .balanced:
            return "Dengeli (0 W)"
        }
    }

    public var gridDiagramStatusLabel: String {
        switch gridDirection {
        case .selling:
            return "Satış"
        case .buying:
            return "Alış"
        case .balanced:
            return "Dengeli (0 W)"
        }
    }

    public var gridEmoji: String {
        switch gridDirection {
        case .selling:
            return "⚡️↗"
        case .buying:
            return "⚡️↘"
        case .balanced:
            return "⚡️"
        }
    }

    public var gridTint: PowerFlowTint {
        switch gridDirection {
        case .selling:
            return .green
        case .buying:
            return .blue
        case .balanced:
            return .secondary
        }
    }

    public var batteryStatusLabel: String {
        switch batteryState {
        case .charging:
            return "Şarj Ediliyor"
        case .discharging:
            return "Deşarj Oluyor"
        case .idle:
            return "Durağan (0 W)"
        }
    }

    public var batteryDiagramStatusLabel: String {
        switch batteryState {
        case .charging:
            return "Şarj"
        case .discharging:
            return "Deşarj"
        case .idle:
            return "Beklemede"
        }
    }

    public var batteryEmoji: String {
        isCharging ? "⚡️🔋" : "🔋"
    }

    public var batteryTint: PowerFlowTint {
        switch batteryState {
        case .charging:
            return .green
        case .discharging:
            return .orange
        case .idle:
            return .secondary
        }
    }

    /// SF Symbol used by the dashboard/popover battery power card.
    public var batteryStatusIconName: String {
        switch batteryState {
        case .charging:
            return "arrow.down.forward"
        case .discharging:
            return "arrow.up.forward"
        case .idle:
            return "pause.fill"
        }
    }

    /// SF Symbol used by the flow diagram and battery gauge for the battery node.
    public var batteryDiagramIconName: String {
        isCharging ? "battery.100percent.bolt" : "battery.75percent"
    }

    // MARK: - Menu bar summary text

    /// Builds the menu-bar summary string shared by the live label and settings preview.
    /// Callers format solar/SOC/home/grid values for their surface (the settings preview
    /// substitutes placeholder telemetry when values are missing).
    public func menuBarLabelText(
        mode: MenuBarDisplayMode,
        solar: String,
        soc: String,
        home: String,
        grid: String
    ) -> String {
        switch mode {
        case .solarAndBattery:
            return "☀️ \(solar)  \(batteryEmoji) \(soc)"
        case .solarOnly:
            return "☀️ \(solar)"
        case .fullSummary:
            return "☀️ \(solar)  \(batteryEmoji) \(soc)  🏠 \(home)  \(gridEmoji) \(grid)"
        case .iconOnly:
            return "☀️"
        }
    }
}
