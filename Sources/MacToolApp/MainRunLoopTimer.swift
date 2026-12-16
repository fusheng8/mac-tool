import Foundation

/// Timers installed on RunLoop.main invoke the target on the main actor.
@MainActor
final class MainRunLoopTimer: NSObject {
    private let action: (Timer) -> Void

    private init(action: @escaping (Timer) -> Void) { self.action = action }
    @objc private func fire(_ timer: Timer) { action(timer) }

    // A run loop retains repeating timers. Stop on the main thread if the
    // AppKit owner disappeared without receiving a window-close notification.
    static func make(owner: AnyObject, timeInterval: TimeInterval, repeats: Bool,
                     action: @escaping @MainActor (Timer) -> Void) -> Timer {
        make(timeInterval: timeInterval, repeats: repeats) { [weak owner] timer in
            guard owner != nil else { timer.invalidate(); return }
            action(timer)
        }
    }

    static func make(timeInterval: TimeInterval, repeats: Bool, action: @escaping @MainActor (Timer) -> Void) -> Timer {
        Timer(timeInterval: timeInterval, target: MainRunLoopTimer(action: action),
              selector: #selector(fire(_:)), userInfo: nil, repeats: repeats)
    }
}
