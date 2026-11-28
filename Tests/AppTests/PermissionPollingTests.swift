import Foundation
import Testing
@testable import Vitrin

@Suite struct PermissionPollingTests {
    @Test func pollingNeverStopsSoARevokedPermissionIsNoticed() {
        let waiting = PermissionManager.pollInterval(onboardingVisible: false, accessibilityGranted: false)
        let onboarding = PermissionManager.pollInterval(onboardingVisible: true, accessibilityGranted: true)
        let granted = PermissionManager.pollInterval(onboardingVisible: false, accessibilityGranted: true)
        #expect(waiting == 1 && onboarding == 1)
        #expect(granted > waiting && granted <= 10 && granted.isFinite)
    }
}
