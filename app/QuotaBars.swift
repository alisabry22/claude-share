// Quota bars: a progress-bar row for menus, a compact gauge for the menu bar,
// and a Start at Login toggle backed by a LaunchAgent.

import AppKit

enum QuotaColors {
    /// Green when plenty is left, orange when getting low, red when nearly out.
    static func color(forLeftFraction fraction: Double) -> NSColor {
        switch fraction {
        case ..<0.15: return .systemRed
        case ..<0.4: return .systemOrange
        default: return .systemGreen
        }
    }
}

/// One menu row: a title and value on top, a filled bar underneath.
final class QuotaBarView: NSView {
    private static let width: CGFloat = 360
    private static let height: CGFloat = 36
    private static let horizontalInset: CGFloat = 32
    private static let barHeight: CGFloat = 6

    private let leftFraction: Double?

    init(title: String, leftFraction: Double?, detail: String) {
        self.leftFraction = leftFraction.map { min(max($0, 0), 1) }
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))

        let titleLabel = Self.label(title, color: .labelColor)
        let detailLabel = Self.label(detail, color: .secondaryLabelColor)
        detailLabel.alignment = .right
        let textWidth = Self.width - Self.horizontalInset - 14
        titleLabel.frame = NSRect(x: Self.horizontalInset, y: 16, width: textWidth * 0.48, height: 16)
        detailLabel.frame = NSRect(x: Self.horizontalInset + textWidth * 0.48, y: 16, width: textWidth * 0.52, height: 16)
        addSubview(titleLabel)
        addSubview(detailLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x: Self.horizontalInset, y: 6, width: bounds.width - Self.horizontalInset - 14, height: Self.barHeight)
        NSColor.tertiaryLabelColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()

        guard let leftFraction else { return }
        var fill = track
        fill.size.width = max(track.width * leftFraction, leftFraction > 0 ? Self.barHeight : 0)
        QuotaColors.color(forLeftFraction: leftFraction).setFill()
        NSBezierPath(roundedRect: fill, xRadius: 3, yRadius: 3).fill()
    }

    private static func label(_ text: String, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .menuFont(ofSize: 12)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    static func menuItem(title: String, leftFraction: Double?, detail: String) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = QuotaBarView(title: title, leftFraction: leftFraction, detail: detail)
        return item
    }
}

/// Menu bar image: the app's symbol followed by up to two stacked mini bars.
enum StatusGauge {
    static func image(symbolName: String, accessibilityDescription: String, leftFractions: [Double]) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription) else {
            return nil
        }
        let bars = Array(leftFractions.prefix(2))
        guard !bars.isEmpty else {
            symbol.isTemplate = true
            return symbol
        }

        let symbolSize = NSSize(width: 16, height: 16)
        let barWidth: CGFloat = 22
        let barHeight: CGFloat = 4
        let size = NSSize(width: symbolSize.width + 4 + barWidth, height: 16)
        let image = NSImage(size: size, flipped: false) { _ in
            let tinted = symbol.copy() as! NSImage
            tinted.isTemplate = true
            NSColor.labelColor.set()
            tinted.draw(in: NSRect(origin: .zero, size: symbolSize))
            NSRect(origin: .zero, size: symbolSize).fill(using: .sourceAtop)

            let totalBarsHeight = CGFloat(bars.count) * barHeight + CGFloat(bars.count - 1) * 3
            var y = (size.height + totalBarsHeight) / 2 - barHeight
            for fraction in bars {
                let clamped = min(max(fraction, 0), 1)
                let track = NSRect(x: symbolSize.width + 4, y: y, width: barWidth, height: barHeight)
                NSColor.labelColor.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
                var fill = track
                fill.size.width = max(barWidth * clamped, clamped > 0 ? barHeight : 0)
                QuotaColors.color(forLeftFraction: clamped).setFill()
                NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
                y -= barHeight + 3
            }
            return true
        }
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}

/// Start at Login, as a LaunchAgent that opens this app bundle wherever it lives.
struct LoginItem {
    let label: String

    private var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    func setEnabled(_ enabled: Bool) throws {
        guard enabled else {
            if isEnabled { try FileManager.default.removeItem(at: plistURL) }
            return
        }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-a", Bundle.main.bundlePath],
            "RunAtLoad": true,
        ]
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: plistURL, options: .atomic)
    }
}

/// The right-hand text of a quota row: "42% left · resets in 3h 5m", "Full", ...
enum QuotaText {
    static func detail(leftPct: Double, resetsAt: Double?, hasReset: Bool, now: Date = Date()) -> String {
        if hasReset || leftPct >= 99.5 {
            return "Full"
        }
        var text = "\(Int(leftPct.rounded()))% left"
        if let resetsAt {
            text += " · resets \(resetText(resetsAt, now: now))"
        }
        return text
    }

    /// "in 45m" / "in 3h 5m" within a day, otherwise a weekday and time.
    static func resetText(_ epochSeconds: Double, now: Date = Date()) -> String {
        let seconds = Int(epochSeconds - now.timeIntervalSince1970)
        if seconds <= 60 {
            return "now"
        }
        if seconds < 24 * 3600 {
            let hours = seconds / 3600
            let minutes = (seconds % 3600) / 60
            return hours > 0 ? "in \(hours)h \(minutes)m" : "in \(minutes)m"
        }
        return weekdayFormatter.string(from: Date(timeIntervalSince1970: epochSeconds))
    }

    private static let weekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE HH:mm"
        return formatter
    }()
}
