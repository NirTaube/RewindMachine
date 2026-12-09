@preconcurrency import AVFoundation
import CoreText
import Foundation
import ImageIO
import QuartzCore

/// Turns a clip's layers into one Core Animation tree. Export renders it with
/// `AVVideoCompositionCoreAnimationTool`; the app's preview puts the same tree in an
/// `AVSynchronizedLayer` over the player, so what you see is what you export.
///
/// Geometry is in points of `size` with the origin at the bottom left (Core Animation on
/// the Mac). Sizes scale with the frame's height, so the tree can be built for a 4K
/// export or a small preview alike.
public enum LayerRenderer {
    /// - Parameters:
    ///   - duration: the clip's length; layer times are relative to its start.
    ///   - begin: where the clip's start is on the layer's timeline: `AVCoreAnimationBeginTimeAtZero`
    ///     for export, the clip's In (in seconds) for a preview synced to the source.
    ///   - scale: backing scale for crisp text in the preview.
    public static func overlay(for layers: [Layer], duration: CMTime, size: CGSize, begin: CFTimeInterval,
                               look: ClipLook = .rewind, scale: CGFloat = 1) -> CALayer {
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: size)
        root.masksToBounds = true
        let total = duration.seconds
        guard total > 0, size.width > 0, size.height > 0 else { return root }
        let timing = Timing(total: total, begin: begin)

        for layer in layers {
            let range = layer.range(in: duration)
            guard range.duration > .zero else { continue }
            let from = range.start.seconds, to = range.end.seconds
            switch layer.content {
            case let .text(text, style, placement):
                let built = textCard(text, style: style, placement: placement, size: size, look: look, scale: scale)
                timing.show(built, from: from, to: to, fade: style == .title ? 0.25 : 0.15)
                root.addSublayer(built)
            case let .captions(cues, style):
                for cue in cues {
                    let s = max(from, cue.start.time.seconds), e = min(to, cue.end.time.seconds)
                    guard e > s else { continue }
                    let built = caption(cue, style: style, size: size, look: look, scale: scale, timing: timing)
                    timing.show(built, from: s, to: e, fade: 0)
                    root.addSublayer(built)
                }
            case let .image(path, placement, width, opacity):
                guard let built = image(path, placement: placement, width: width, size: size) else { continue }
                built.opacity = Float(min(1, max(0, opacity)))
                timing.show(built, from: from, to: to, fade: 0.2, peak: built.opacity)
                root.addSublayer(built)
            }
        }
        return root
    }

    // MARK: Timing

    struct Timing {
        let total: Double
        let begin: CFTimeInterval

        /// Hidden except between `from` and `to` (seconds into the clip), with a fade.
        func show(_ layer: CALayer, from: Double, to: Double, fade: Double, peak: Float = 1) {
            layer.opacity = 0
            let a = CAKeyframeAnimation(keyPath: "opacity")
            let f = min(max(0, from / total), 1), t = min(max(f, to / total), 1)
            if fade > 0, (to - from) > fade * 2.5 {
                let e = fade / total
                a.values = [0, 0, peak, peak, 0, 0]
                a.keyTimes = [0, f, f + e, t - e, t, 1].map { NSNumber(value: $0) }
                a.calculationMode = .linear
            } else {
                // Discrete: n values, n + 1 key times. Captions switch on the frame.
                a.values = [0, peak, 0]
                a.keyTimes = [0, f, t, 1].map { NSNumber(value: $0) }
                a.calculationMode = .discrete
            }
            a.beginTime = begin
            a.duration = total
            a.isRemovedOnCompletion = false
            a.fillMode = .both
            layer.add(a, forKey: "visible")
        }
    }

    // MARK: Text

    static func attributed(_ string: String, font: CTFont, color: CGColor, align: CTTextAlignment,
                           stroke: CGColor? = nil) -> NSAttributedString {
        var alignment = align
        let paragraph = withUnsafeBytes(of: &alignment) { raw -> CTParagraphStyle in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size,
                                                  value: raw.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ]
        if let stroke {
            attrs[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = stroke
            attrs[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = -4.0 // fill and outline
        }
        return NSAttributedString(string: string, attributes: attrs)
    }

    /// The size `text` needs when it may be at most `width` wide.
    static func measure(_ text: NSAttributedString, width: CGFloat) -> CGSize {
        let setter = CTFramesetterCreateWithAttributedString(text)
        let s = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                             CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        return CGSize(width: ceil(s.width) + 2, height: ceil(s.height) + 2)
    }

    static func textLayer(_ text: NSAttributedString, size: CGSize, scale: CGFloat) -> CATextLayer {
        let layer = CATextLayer()
        layer.string = text
        layer.isWrapped = true
        layer.contentsScale = scale
        layer.frame = CGRect(origin: .zero, size: size)
        // Draw now: the export renderer (AVVideoCompositionCoreAnimationTool) never asks a
        // CATextLayer to display, so without this exported text comes out blank.
        layer.display()
        return layer
    }

    /// A rect of `content` placed on a frame of `size`, inside title-safe margins.
    static func place(_ content: CGSize, _ placement: Placement, in size: CGSize, margin: CGFloat) -> CGRect {
        let x: CGFloat, y: CGFloat
        switch placement {
        case .topLeft, .bottomLeft: x = margin
        case .topRight, .bottomRight: x = size.width - margin - content.width
        default: x = (size.width - content.width) / 2
        }
        switch placement {
        case .top, .topLeft, .topRight: y = size.height - margin - content.height
        case .center: y = (size.height - content.height) / 2
        default: y = margin
        }
        return CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: content)
    }

    static func textCard(_ text: String, style: Layer.TextStyle, placement: Placement, size: CGSize,
                         look: ClipLook, scale: CGFloat) -> CALayer {
        let h = size.height, margin = h * 0.06
        switch style {
        case .title:
            let string = attributed(look.uppercaseTitles ? text.uppercased() : text, font: look.font(h * 0.085, heavy: true),
                                    color: look.text, align: .center)
            let box = measure(string, width: size.width * 0.84)
            let layer = textLayer(string, size: box, scale: scale)
            layer.frame = place(box, placement, in: size, margin: margin)
            layer.shadowColor = look.shadow
            layer.shadowOpacity = 1
            layer.shadowRadius = h * 0.012
            layer.shadowOffset = CGSize(width: 0, height: -h * 0.004)
            return layer
        case .lowerThird, .callout:
            let lower = style == .lowerThird
            let string = attributed(text, font: look.font(h * (lower ? 0.042 : 0.036), heavy: lower),
                                    color: look.text, align: .left)
            let pad = h * (lower ? 0.022 : 0.016), bar = lower ? h * 0.008 : 0
            let textSize = measure(string, width: size.width * 0.6)
            let card = CGSize(width: textSize.width + pad * 2 + bar, height: textSize.height + pad * 2)
            let container = CALayer()
            container.frame = place(card, placement, in: size, margin: margin)
            container.backgroundColor = look.box
            container.cornerRadius = lower ? h * 0.008 : card.height / 2
            if lower {
                let accent = CAGradientLayer()
                accent.colors = [look.accent, look.accentEnd]
                accent.frame = CGRect(x: 0, y: 0, width: bar, height: card.height)
                container.addSublayer(accent)
                container.masksToBounds = true
            }
            let label = textLayer(string, size: textSize, scale: scale)
            label.frame.origin = CGPoint(x: bar + pad, y: pad)
            container.addSublayer(label)
            return container
        }
    }

    // MARK: Captions

    static func caption(_ cue: CaptionCue, style: Layer.CaptionStyle, size: CGSize, look: ClipLook,
                        scale: CGFloat, timing: Timing) -> CALayer {
        let h = size.height
        let width = size.width * 0.84
        let heavy = style != .classic
        let font = look.font(h * (style == .bold ? 0.066 : 0.05), heavy: heavy)
        let words = cue.words.map { style == .bold ? $0.text.uppercased() : $0.text }
        let stroke: CGColor? = style == .bold ? CGColor(gray: 0, alpha: 1) : nil

        func line(highlighting upTo: Int?) -> NSAttributedString {
            let out = NSMutableAttributedString()
            for (i, w) in words.enumerated() {
                let lit = upTo.map { i <= $0 } ?? (style == .bold)
                let color = lit && style != .classic ? look.highlight : look.text
                out.append(attributed((i == 0 ? "" : " ") + w, font: font, color: color, align: .center, stroke: stroke))
            }
            return out
        }

        let plain = line(highlighting: style == .karaoke ? -1 : nil)
        let textSize = measure(plain, width: width)
        // A box needs more room at the sides than above and below, or the words touch its edge.
        let padY = style == .classic ? h * 0.014 : 0, padX = style == .classic ? h * 0.026 : 0
        let container = CALayer()
        let card = CGSize(width: textSize.width + padX * 2, height: textSize.height + padY * 2)
        container.frame = place(card, .bottom, in: size, margin: h * 0.07)
        if style == .classic {
            container.backgroundColor = look.box
            container.cornerRadius = h * 0.008
        } else {
            container.shadowColor = look.shadow
            container.shadowOpacity = 1
            container.shadowRadius = h * 0.008
        }

        if style == .karaoke, !cue.words.isEmpty {
            // One layer per spoken word, each showing the line lit up to that word.
            let base = textLayer(plain, size: textSize, scale: scale)
            base.frame.origin = CGPoint(x: padX, y: padY)
            container.addSublayer(base)
            for i in cue.words.indices {
                let s = cue.words[i].start.time.seconds
                let e = i + 1 < cue.words.count ? cue.words[i + 1].start.time.seconds : cue.end.time.seconds
                guard e > s else { continue }
                let lit = textLayer(line(highlighting: i), size: textSize, scale: scale)
                lit.frame.origin = CGPoint(x: padX, y: padY)
                timing.show(lit, from: s, to: e, fade: 0)
                container.addSublayer(lit)
            }
        } else {
            let label = textLayer(plain, size: textSize, scale: scale)
            label.frame.origin = CGPoint(x: padX, y: padY)
            container.addSublayer(label)
        }
        return container
    }

    // MARK: Pictures

    static func image(_ path: String, placement: Placement, width: Double, size: CGSize) -> CALayer? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let picture = CGImageSourceCreateImageAtIndex(source, 0, nil),
              picture.width > 0 else { return nil }
        let w = size.width * min(1, max(0.05, width))
        let fit = CGSize(width: w, height: w * CGFloat(picture.height) / CGFloat(picture.width))
        let layer = CALayer()
        layer.contents = picture
        layer.contentsGravity = .resizeAspect
        layer.frame = place(fit, placement, in: size, margin: size.height * 0.04)
        return layer
    }
}
