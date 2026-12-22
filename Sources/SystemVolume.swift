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

    private(set) var value: Float = 0.5
    private var observer: NSKeyValueObservation?
    private var pollTimer: Timer?

    private var slider: UISlider? {
        if let direct = volumeView.subviews.compactMap({ $0 as? UISlider }).first {
            return direct
        }
        return Self.findSlider(in: volumeView)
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
        // driving hardware volume; the SwiftUI host makes it invisible.
        volumeView.alpha = 1
        volumeView.isUserInteractionEnabled = false
        value = min(max(AVAudioSession.sharedInstance().outputVolume, 0), 1)

        observer = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let next = change.newValue else { return }
            DispatchQueue.main.async {
                self?.update(next)
            }
        }

        // KVO on outputVolume only fires reliably while our own audio session
        // is active, so hardware volume buttons were missed while another app
        // (Apple Music) owned playback. A light main-runloop poll catches every
        // change regardless of who changed the volume.
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.update(AVAudioSession.sharedInstance().outputVolume)
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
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
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
