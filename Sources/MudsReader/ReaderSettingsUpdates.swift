import AppKit

extension ReaderApp {
    func refreshVisibleSettings(structureChanged: Bool = false) {
        guard let settings, settings.isVisible else { return }
        settingsModel.sync(from: self)
        if structureChanged {
            resizeSettingsPanelToFit()
        }
    }
}
