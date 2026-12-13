import Foundation
import Testing

import SupportKit

/// The switches that keep Apple's photo importer from claiming phones. Tests talk to a scratch
/// preferences domain and a made-up launchd label, so nothing of Apple's is touched.
@Suite struct PhotoImportClaimingTests {
    private let claiming = PhotoImportClaiming(
        domain: "com.dparksports.maccopy.testing",
        daemonLabel: "com.example.photoimporter"
    )

    @Test func theAutoGrabSwitchRoundTrips() {
        defer { claiming.setClaimsAtPlugIn(true) }
        #expect(claiming.claimsAtPlugIn)    // the system default, before anything is written

        claiming.setClaimsAtPlugIn(false)
        #expect(!claiming.claimsAtPlugIn)

        claiming.setClaimsAtPlugIn(true)
        #expect(claiming.claimsAtPlugIn)
        // Switched back on means the setting was removed, not written as false.
        let stored = CFPreferencesCopyAppValue("disableHotPlug" as CFString, "com.dparksports.maccopy.testing" as CFString)
        #expect(stored == nil)
    }

    @Test func parsingLaunchctlDisabledListings() {
        let listing = """
        		disabled services = {
        		"com.apple.ManagedClientAgent.enrollagent" => disabled
        		"com.apple.Siri.agent" => disabled
        		"com.apple.ptpcamerad" => disabled
        	}
        """
        #expect(PhotoImportClaiming.parseDisabled(listing, label: "com.apple.ptpcamerad"))
        #expect(PhotoImportClaiming.parseDisabled(listing, label: "com.apple.Siri.agent"))
        #expect(!PhotoImportClaiming.parseDisabled(listing, label: "com.example.photoimporter"))

        let empty = """
        	disabled services = {
        	}
        """
        #expect(!PhotoImportClaiming.parseDisabled(empty, label: "com.apple.ptpcamerad"))
    }

    @Test func namingThePhotoImporter() {
        let daemon = DeviceHolder(pid: 431, processName: "ptpcamerad")
        #expect(daemon.isApplePhotoImporter)
        #expect(daemon.displayName == "Apple's photo-import service")

        let legacy = DeviceHolder(pid: 432, processName: "PTPCamera")
        #expect(legacy.isApplePhotoImporter)
        #expect(legacy.displayName == "Image Capture")

        let unrelated = DeviceHolder(pid: 433, processName: "Zune")
        #expect(!unrelated.isApplePhotoImporter)
        #expect(unrelated.displayName == "Zune")
    }
}
