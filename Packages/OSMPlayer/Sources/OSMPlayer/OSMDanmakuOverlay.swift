#if canImport(UIKit)
@preconcurrency import DanmakuKit
import OSMCore
import SwiftUI
import UIKit

/// The danmaku over the picture, drawn by DanmakuKit.
public struct OSMDanmakuOverlay: UIViewRepresentable {
    private let danmaku: OSMDanmaku
    private let moment: OSMDanmakuCanvas.Moment
    private let duration: TimeInterval
    private let themeColor: Color

    public init(
        danmaku: OSMDanmaku, time: TimeInterval, duration: TimeInterval, isPlaying: Bool, rate: Float, themeColor: Color
    ) {
        self.danmaku = danmaku
        self.themeColor = themeColor
        self.duration = duration
        moment = .init(time: time, isPlaying: isPlaying, rate: rate)
    }

    public func makeUIView(context: Context) -> OSMDanmakuCanvas { OSMDanmakuCanvas() }

    public func updateUIView(_ canvas: OSMDanmakuCanvas, context: Context) {
        canvas.themeColor = UIColor(themeColor)
        canvas.show(danmaku.timeline, settings: danmaku.settings, at: moment)
        danmaku.load(around: moment.time, duration: duration)
    }
}

/// Follows the playback clock: sends off the comments that are due, and lays the picture out anew after a jump, a
/// rotation or a change of the settings, with every comment where it would be by now.
public final class OSMDanmakuCanvas: UIView {
    struct Moment {
        var time: TimeInterval = 0
        var isPlaying = false
        var rate: Float = 1
    }

    /// The clock moves in smaller steps than this, even at double speed.
    private static let longestStep: TimeInterval = 2.5

    var themeColor = UIColor.white
    private let danmakuView = DanmakuView(frame: .zero)
    private var timeline = OSMDanmakuTimeline()
    private var settings = OSMDanmakuSettings()
    private var moment = Moment()
    private var font = UIFont.systemFont(ofSize: 0)

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        addSubview(danmakuView)
        apply(settings)
        // The system drops running animations in the background.
        NotificationCenter.default.addObserver(
            self, selector: #selector(layOut), name: UIApplication.willEnterForegroundNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override public func layoutSubviews() {
        super.layoutSubviews()
        let isResized = danmakuView.frame != bounds
        // The room for a status bar that comes and goes with the controls is kept, or every tap would shuffle the rows.
        let top = isResized ? safeAreaInsets.top : max(danmakuView.paddingTop, safeAreaInsets.top)
        guard isResized || danmakuView.paddingTop != top else { return }
        // Pausing would stop the animation of a rotation half way and leave the rows on top of each other.
        UIView.performWithoutAnimation {
            danmakuView.frame = bounds
            danmakuView.paddingTop = top
            danmakuView.layoutIfNeeded()
            layOut()
        }
    }

    func show(_ newTimeline: OSMDanmakuTimeline, settings newSettings: OSMDanmakuSettings, at newMoment: Moment) {
        let previous = moment
        var isStale = false
        if newSettings != settings {
            // The opacity alone changes nothing about where they are.
            var comparable = newSettings
            comparable.opacity = settings.opacity
            isStale = comparable != settings
            settings = newSettings
            apply(newSettings)
        }
        if newTimeline.comments.count != timeline.comments.count {
            let visible = previous.time - settings.displayTime
            isStale = isStale || newTimeline.comments(after: visible, through: previous.time).count
                != timeline.comments(after: visible, through: previous.time).count
            timeline = newTimeline
        }
        moment = newMoment
        followPlayback()

        if isStale || moment.time < previous.time - 0.5 || moment.time > previous.time + Self.longestStep {
            layOut()
        } else if moment.time < previous.time {
            // A correction of the clock; what has been sent off stays.
            moment.time = previous.time
        } else {
            for comment in timeline.comments(after: previous.time, through: moment.time) where isShown(comment) {
                danmakuView.shoot(danmaku: model(comment))
            }
        }
    }

    private func apply(_ settings: OSMDanmakuSettings) {
        alpha = settings.opacity
        font = .systemFont(ofSize: settings.fontSize, weight: .semibold)
        danmakuView.trackHeight = OSMDanmakuModel.height(font)
        danmakuView.displayArea = settings.area
    }

    private func followPlayback() {
        if moment.isPlaying {
            if danmakuView.playingSpeed != moment.rate {
                danmakuView.playingSpeed = moment.rate
                // DanmakuKit starts them again a moment later, also if playback has been paused in between.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.followPlayback() }
            }
            danmakuView.play()
        } else {
            danmakuView.pause()
        }
    }

    @objc private func layOut() {
        danmakuView.clean()
        let displayTime = settings.displayTime
        for comment in timeline.comments(after: moment.time - displayTime, through: moment.time) where isShown(comment) {
            danmakuView.sync(danmaku: model(comment), at: Float((moment.time - comment.time) / displayTime))
        }
    }

    private func isShown(_ comment: OSMDanmakuComment) -> Bool { comment.isShown(density: settings.density) }

    private func model(_ comment: OSMDanmakuComment) -> OSMDanmakuModel {
        OSMDanmakuModel(
            comment, font: font, themeColor: settings.usesThemeColor ? themeColor : nil, displayTime: settings.displayTime
        )
    }
}

private final class OSMDanmakuModel: DanmakuCellModel {
    private static let outline: CGFloat = 2.4

    static func height(_ font: UIFont) -> CGFloat { ceil(font.lineHeight + outline) + 2 }

    let cellClass: DanmakuCell.Type = OSMDanmakuCell.self
    let identifier = UUID().uuidString
    let size: CGSize
    let displayTime: Double
    let type: DanmakuCellType
    var track: UInt?
    private let fill: NSAttributedString
    private let stroke: NSAttributedString

    init(_ comment: OSMDanmakuComment, font: UIFont, themeColor: UIColor?, displayTime: TimeInterval) {
        let color = themeColor ?? UIColor(
            red: CGFloat(comment.color >> 16 & 0xFF) / 255,
            green: CGFloat(comment.color >> 8 & 0xFF) / 255,
            blue: CGFloat(comment.color & 0xFF) / 255,
            alpha: 1
        )
        fill = NSAttributedString(string: comment.text, attributes: [.font: font, .foregroundColor: color])
        stroke = NSAttributedString(string: comment.text, attributes: [
            .font: font,
            .strokeColor: UIColor.black.withAlphaComponent(0.75),
            .strokeWidth: Self.outline / font.pointSize * 100
        ])
        size = CGSize(width: ceil(fill.size().width + Self.outline), height: Self.height(font))
        self.displayTime = displayTime
        type = switch comment.mode {
        case 4: .bottom
        case 5: .top
        default: .floating
        }
    }

    func isEqual(to cellModel: any DanmakuCellModel) -> Bool { identifier == cellModel.identifier }

    func draw() {
        let origin = CGPoint(x: Self.outline / 2, y: Self.outline / 2)
        stroke.draw(at: origin)
        fill.draw(at: origin)
    }
}

private final class OSMDanmakuCell: DanmakuCell {
    required init(frame: CGRect) {
        super.init(frame: frame)
        // Drawing elsewhere would leave the main actor that views belong to.
        displayAsync = false
        // DanmakuKit would draw them on black.
        isOpaque = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func displaying(_ context: CGContext, _ size: CGSize, _ isCancelled: Bool) {
        (model as? OSMDanmakuModel)?.draw()
    }
}
#endif
