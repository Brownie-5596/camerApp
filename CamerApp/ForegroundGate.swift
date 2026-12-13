import Foundation
import UIKit

/// iOS doesn't let an app use the GPU once it's in the background, and Core Image renders on the
/// GPU, so a picture rendered then fails or comes out blank. Stacking work that finishes after the
/// user leaves the app waits here before rendering, and completes when the app is back in front.
final class ForegroundGate {
    static let shared = ForegroundGate()

    private let condition = NSCondition()
    private var inForeground = true

    /// Create at launch (the app is in the foreground then) so every transition is seen.
    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.update(false)
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            self?.update(true)
        }
    }

    private func update(_ foreground: Bool) {
        condition.lock()
        inForeground = foreground
        condition.broadcast()
        condition.unlock()
    }

    /// Blocks the calling thread until the app is in the foreground. Never call it on the main thread.
    func waitUntilForeground() {
        condition.lock()
        while !inForeground { condition.wait() }
        condition.unlock()
    }
}
