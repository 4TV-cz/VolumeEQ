import Testing
@testable import VolumeEQ

/// What the menu bar panel's device pickers offer (`MixerModel.listed`).
@Suite struct DevicePickerTests {
    struct Device { let uid: String }
    let devices = ["speakers", "teams", "rc505"].map(Device.init)

    @Test func hiddenDevicesAreLeftOut() {
        let listed = MixerModel.listed(devices, uid: \.uid, hidden: ["teams"], keeping: "speakers")
        #expect(listed.map(\.uid) == ["speakers", "rc505"])
    }

    @Test func theDeviceInUseIsListedEvenWhenHidden() {
        let listed = MixerModel.listed(devices, uid: \.uid, hidden: ["teams", "rc505"], keeping: "teams")
        #expect(listed.map(\.uid) == ["speakers", "teams"])
    }

    @Test func nothingHiddenListsEverything() {
        #expect(MixerModel.listed(devices, uid: \.uid, hidden: [], keeping: nil).count == 3)
    }
}
