import UIKit

/// The app is portrait only, except while a video is open. The app delegate asks `OrientationManager.mask`
/// which orientations are allowed right now.
enum OrientationManager {
    static var mask: UIInterfaceOrientationMask = .portrait

    /// Allow `mask` and, when `rotateTo` is given, turn the screen that way right now.
    static func set(_ newMask: UIInterfaceOrientationMask, rotateTo: UIInterfaceOrientationMask? = nil) {
        mask = newMask
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }

        // Every view controller in the stack has to re-read the allowed orientations.
        var controller = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene.windows.first?.rootViewController
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }

        if let rotateTo {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: rotateTo)) { error in
                print("[Videos] rotation request failed: \(error)")
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationManager.mask
    }
}
