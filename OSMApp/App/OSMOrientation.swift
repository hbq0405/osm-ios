import UIKit

/// Turns the screen to landscape on request, also while the system's portrait orientation lock is on.
@MainActor
enum OSMOrientation {
    /// Whether videos open in landscape. Kept on this device only.
    static let startsInLandscapeKey = "osm.ios.player.startsInLandscape"

    fileprivate static var forcesLandscape = false

    static func enterLandscape() {
        forcesLandscape = true
        request(.landscape)
    }

    /// Back to portrait, after which the device decides again.
    static func leaveLandscape() {
        forcesLandscape = false
        request(.portrait)
    }

    /// Undoes `enterLandscape` once the player is gone; does nothing if the device was turned by hand.
    static func endForcedLandscape() {
        if forcesLandscape { leaveLandscape() }
    }

    private static func request(_ orientations: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first else { return }
        for window in scene.windows {
            var controller = window.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations))
    }
}

final class OSMAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        // Limited to landscape while forced, or the system would turn back as soon as a sheet opens.
        if OSMOrientation.forcesLandscape { return .landscape }
        return UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }
}
