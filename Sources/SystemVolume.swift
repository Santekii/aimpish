import Foundation
import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// Bridges the app's custom volume swipe / HUD to the real device volume.
/// `MPVolumeView` is the only public way to change the system output volume;
/// the controller keeps one live instance inside the view tree (see
/// `SystemVolumeView`) and observes `AVAudioSession.outputVolume` so hardware
/// button presses are reflected too.
final class SystemVolumeController: NSObject {
    static let shared = SystemVolumeController()

    let volumeView = MPVolumeView(frame: CGRect(x: -200, y: -200, width: 32, height: 32))

    /// Called on the main thread whenever the system volume changes (hardware
    /// buttons or our own `set`).
    var onChange: ((Float) -> Void)?

    /// Called on every light poll with the current volume. Lets the app react
    /// to "playing while volume is already zero" even without a change event.
    var onTick: ((Float) -> Void)?

    private(set) var value: Float = 0.5
    private var observer: NSKeyValueObservation?
    private var sliderObserver: NSKeyValueObservation?
    private weak var observedSlider: UISlider?
    private var pollTimer: Timer?

    private var slider: UISlider? {
        if let direct = volumeView.subviews.compactMap({ $0 as? UISlider }).first {
            return direct
        }
        return Self.findSlider(in: volumeView)
    }

    /// System volume as reported by the system volume slider (reliable for
    /// hardware buttons and Control Center), falling back to AVAudioSession.
    private func resolvedVolume() -> Float {
        if let slider { return slider.value }
        return AVAudioSession.sharedInstance().outputVolume
    }

    private func observeSliderIfNeeded() {
        guard let slider else { return }
        if observedSlider !== slider {
            observedSlider = slider
            sliderObserver = slider.observe(\.value, options: [.new]) { [weak self] _, change in
                guard let next = change.newValue else { return }
                DispatchQueue.main.async { self?.update(next) }
            }
            update(slider.value)
        }
    }

    func prime() {
        volumeView.layoutIfNeeded()
        observeSliderIfNeeded()
    }

    private static func findSlider(in view: UIView) -> UISlider? {
        for subview in view.subviews {
            if let slider = subview as? UISlider { return slider }
            if let nested = findSlider(in: subview) { return nested }
        }
        return nil
    }

    private override init() {
        super.init()
        volumeView.showsRouteButton = false
        volumeView.showsVolumeSlider = true
        // Keep the system control "visible" (alpha > 0) so MPVolumeView keeps
        // driving hardware volume; the SwiftUI host makes it invisible and
        // non-interactive.
        volumeView.alpha = 1
        volumeView.isUserInteractionEnabled = true
        value = min(max(AVAudioSession.sharedInstance().outputVolume, 0), 1)

        observer = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let next = change.newValue else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                // The MPVolumeView slider is the primary source; the session
                // reading is only a fallback when the slider is unavailable.
                if self.slider == nil { self.update(next) }
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refreshVolume),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )

        // Hardware volume buttons change the MPVolumeView slider (and
        // AVAudioSession.outputVolume). Observe the slider directly and also
        // poll both lightly, so zero/greater-than-zero is noticed regardless
        // of how the volume was changed or which player currently plays.
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.observeSliderIfNeeded()
            let current = self.resolvedVolume()
            self.update(current)
            self.onTick?(current)
        }
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    @objc private func refreshVolume() {
        observeSliderIfNeeded()
        update(resolvedVolume())
    }

    private func update(_ next: Float) {
        let clamped = min(max(next, 0), 1)
        guard abs(clamped - value) > 0.0005 else { return }
        value = clamped
        onChange?(clamped)
    }

    func set(_ next: Float) {
        let clamped = min(max(next, 0), 1)
        value = clamped
        onChange?(clamped)
        apply(clamped, attempt: 0)
    }

    private func apply(_ target: Float, attempt: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.volumeView.layoutIfNeeded()
            if let slider = self.slider {
                slider.value = target
                slider.sendActions(for: .touchUpInside)
            } else if attempt < 20 {
                // The hidden MPVolumeView may not have created its UISlider
                // yet on the very first runloop turn after launch.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    self?.apply(target, attempt: attempt + 1)
                }
            }
        }
    }
}

/// Invisible host that keeps the `MPVolumeView` alive in the window.
struct SystemVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = SystemVolumeController.shared.volumeView
        view.showsRouteButton = false
        view.showsVolumeSlider = true
        view.tintColor = .clear
        DispatchQueue.main.async {
            SystemVolumeController.shared.prime()
        }
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
