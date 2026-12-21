import UIKit

// The control owns its drawing clock only while visible.
final class VoiceWave: UIControl {
    enum Phase { case idle, connecting, listening, finishing }
    var phase = Phase.idle { didSet { setNeedsDisplay() } }
    var level: CGFloat = 0
    let caption = UILabel()
    private var clock: Timer?
    private let cyan = UIColor(red: 0.21, green: 0.96, blue: 1, alpha: 1)
    private let violet = UIColor(red: 0.78, green: 0.48, blue: 1, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.045, green: 0.055, blue: 0.13, alpha: 1)
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityTraits = .button
        caption.font = .systemFont(ofSize: 15, weight: .semibold)
        caption.textColor = .white
        caption.textAlignment = .center
        caption.adjustsFontSizeToFitWidth = true
        caption.minimumScaleFactor = 0.75
        addSubview(caption)
        NotificationCenter.default.addObserver(self, selector: #selector(updateClock),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isHidden: Bool { didSet { updateClock() } }
    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.78 : 1 } }
    override func didMoveToWindow() { super.didMoveToWindow(); updateClock() }
    override func layoutSubviews() {
        super.layoutSubviews()
        caption.frame = CGRect(x: 8, y: bounds.height - 37, width: bounds.width - 16, height: 24)
        setNeedsDisplay()
    }
    deinit { clock?.invalidate() }
    @objc private func updateClock() {
        clock?.invalidate()
        clock = nil
        setNeedsDisplay()
        guard window != nil, isEnabled, !isHidden, !UIAccessibility.isReduceMotionEnabled else { return }
        clock = Timer.scheduledTimer(withTimeInterval: 1.0/24, repeats: true) { [weak self] _ in
            self?.setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 0 else { return }
        let w = bounds.width, center = CGPoint(x: w/2, y: (bounds.height - 25)/2)
        let t: CGFloat = UIAccessibility.isReduceMotionEnabled ? 0 : CACurrentMediaTime()
        let waiting = phase == .connecting || phase == .finishing
        let teal = UIColor(red: 0.22, green: 1, blue: 0.78, alpha: 1)
        let ink = phase == .connecting ? UIColor.lightGray : teal
        let palette = waiting ? [ink, ink, ink] : [cyan, UIColor.systemBlue, violet]
        let space = CGColorSpaceCreateDeviceRGB()
        let glow = CGGradient(colorsSpace: space, colors: [
            palette[1].withAlphaComponent(0.36).cgColor,
            palette[1].withAlphaComponent(0).cgColor] as CFArray, locations: nil)!
        ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0,
                               endCenter: center, endRadius: 110, options: [])
        let gradient = CGGradient(colorsSpace: space, colors: palette.map { $0.cgColor } as CFArray, locations: nil)!
        let active = phase == .listening
        let amplitude: CGFloat = active ? 12 + 28 * level : (waiting ? 5 : 17)
        ctx.setLineCap(.round)
        for strand in 0..<9 {
            let offset = CGFloat(strand) * 0.29
            ctx.saveGState()
            ctx.setAlpha(strand == 4 ? 1 : 0.23)
            ctx.setLineWidth(strand == 4 ? 2.4 : 1.1)
            for i in 0...150 {
                let x = CGFloat(i)/150
                let envelope = sin(.pi * x) * (0.78 + 0.22 * cos(15*x - t*2))
                let speed: CGFloat = active ? 5 : 1.5
                let wave = sin(x*21 - t*speed + offset) + 0.32*cos(x*39 + t*2 + offset)
                let y = center.y + amplitude * envelope * wave
                let point = CGPoint(x: 12 + x*(w-24), y: y)
                if i == 0 { ctx.move(to: point) } else { ctx.addLine(to: point) }
            }
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: 0), options: [])
            ctx.restoreGState()
        }
        let radius: CGFloat = active ? 21 : 27
        ctx.setShadow(offset: .zero, blur: 16, color: palette[0].withAlphaComponent(0.48).cgColor)
        ctx.setFillColor(UIColor(red: 0.09, green: 0.12, blue: 0.25, alpha: 1).cgColor)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi*2, clockwise: false)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor((waiting ? ink : .white).withAlphaComponent(0.34).cgColor)
        ctx.setLineWidth(1.3)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi*2, clockwise: false)
        ctx.strokePath()
        if waiting {
            let angle = t.truncatingRemainder(dividingBy: 2 * .pi) * 4
            ctx.setStrokeColor(ink.cgColor)
            ctx.setLineWidth(3)
            ctx.addArc(center: center, radius: radius, startAngle: angle, endAngle: angle + 4, clockwise: false)
            ctx.strokePath()
        }
        let symbol: String
        switch phase {
        case .idle: symbol = "mic.fill"
        case .connecting: symbol = "xmark"
        case .listening: symbol = "stop.fill"
        case .finishing: symbol = "waveform"
        }
        let size: CGFloat = phase == .idle ? 24 : 16
        let icon = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))?.withTintColor(.white, renderingMode: .alwaysOriginal)
        if let icon { icon.draw(at: CGPoint(x: center.x-icon.size.width/2, y: center.y-icon.size.height/2)) }
    }
}
