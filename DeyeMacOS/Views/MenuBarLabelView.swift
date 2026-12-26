import SwiftUI

public struct MenuBarLabelView: View {
    @ObservedObject var appState: AppState

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        let thresholds = appState.powerFlowPresentation.thresholds
        return Group {
            if !appState.isLoggedIn {
                Text("☀️ Deye")
            } else if let snapshot = appState.snapshot {
                content(for: snapshot)
            } else if appState.isLoading {
                Text("☀️ Deye...")
            } else {
                Text("☀️ Deye")
            }
        }
        .id("menubar_label_\(appState.menuBarDisplayMode.rawValue)_\(thresholds.gridImportW)_\(thresholds.gridExportW)_\(thresholds.batteryChargeW)_\(thresholds.batteryDischargeW)_\(appState.snapshot?.fetchedAtEpochMs ?? 0)")
    }

    @ViewBuilder
    private func content(for snapshot: StationSnapshot) -> some View {
        let solar = Formatters.compactPower(snapshot.generationPowerW)
        let soc = Formatters.percentage(snapshot.batterySocPercent)
        let home = Formatters.compactPower(snapshot.consumptionPowerW)
        let presentation = appState.powerFlowPresentation
        let grid = Formatters.compactPower(abs(presentation.effectiveGridPowerW))

        Text(presentation.menuBarLabelText(
            mode: appState.menuBarDisplayMode,
            solar: solar,
            soc: soc,
            home: home,
            grid: grid
        ))
    }
}
