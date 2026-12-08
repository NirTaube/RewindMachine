import AVFoundation
import AppKit
import SwiftUI

/// A bare `AVPlayerLayer` (hardware accelerated, no stock controls) so our own
/// transport and timeline sit on top.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class PlayerLayerView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.clear.cgColor // the stage well shows through the letterbox
        layer = playerLayer
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
