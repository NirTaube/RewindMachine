import AVFoundation
import AppKit
import RewindCore
import SwiftUI

/// A bare `AVPlayerLayer` (hardware accelerated, no stock controls) so our own
/// transport and timeline sit on top.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    /// The previewed clip's titles, captions and pictures, drawn over the video in sync.
    var overlay: LayerOverlay?

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.overlay = overlay
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
        if view.overlay != overlay { view.overlay = overlay }
    }
}

/// What the preview draws over the player: a clip's layers, placed at its In on the
/// source's timeline.
struct LayerOverlay: Equatable {
    var layers: [Layer]
    var inPoint: CMTime
    var duration: CMTime
    var theme: ClipTheme?
}

final class PlayerLayerView: NSView {
    let playerLayer = AVPlayerLayer()
    /// Follows the player item's time, so layers show at the same moments as on export.
    private var synced: AVSynchronizedLayer?

    var overlay: LayerOverlay? {
        didSet { rebuildOverlay() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.clear.cgColor // the stage well shows through the letterbox
        layer = playerLayer
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        rebuildOverlay()
    }

    private var builtFor: (LayerOverlay, CGRect)?

    /// Rebuilt when the layers or the video's on-screen rect change (not per frame).
    private func rebuildOverlay() {
        let rect = playerLayer.videoRect
        guard let overlay, !overlay.layers.isEmpty, let item = playerLayer.player?.currentItem,
              rect.width > 1, rect.height > 1 else {
            synced?.removeFromSuperlayer()
            synced = nil
            builtFor = nil
            return
        }
        if let builtFor, builtFor.0 == overlay, builtFor.1 == rect, synced?.playerItem === item { return }
        synced?.removeFromSuperlayer()
        let layer = AVSynchronizedLayer(playerItem: item)
        layer.frame = rect
        let start = overlay.inPoint.seconds
        layer.addSublayer(LayerRenderer.overlay(
            for: overlay.layers, duration: overlay.duration, size: rect.size,
            begin: start > 0 ? start : AVCoreAnimationBeginTimeAtZero,
            look: overlay.theme?.look ?? .rewind,
            scale: window?.backingScaleFactor ?? 2))
        playerLayer.addSublayer(layer)
        synced = layer
        builtFor = (overlay, rect)
    }
}
