import Foundation

/// Playback geometry is an overlay on the accepted source catalog, never a
/// rewrite of the video or its original T11 provenance. Points use source-pixel
/// coordinates with a top-left origin. Lift anchors refer to the stable hanging
/// interval, so playback must start at loopStart for an immediate drag.
struct AnimationPlaybackProfile {
    let scale: Double
    let foot: CGPoint
    let neck: CGPoint
    let loopStart: Double
    let loopEnd: Double
    let sleepStart: Double?
    let wakeStart: Double?

    static func forShot(_ shot: AnimationCatalog.Shot) -> Self {
        var scale = shot.scale
        var foot = CGPoint(x: shot.foot[0], y: shot.foot[1])
        var neck = CGPoint(x: shot.foot[0], y: shot.size[1] * 0.25)
        var loopStart = 0.0
        var loopEnd = max(0.05, shot.duration - 1.0 / 60.0)
        var sleepStart: Double?
        var wakeStart: Double?

        // Head-size matching uses pupil spacing and cheek-width checks, rather
        // than full-body height: lifting naturally extends the posture.
        switch shot.id {
        case "S03":
            foot = CGPoint(x: 555, y: 758); neck = CGPoint(x: 567, y: 150)
        case "S05":
            scale = 0.153; foot = CGPoint(x: 513, y: 737); neck = CGPoint(x: 527, y: 213)
        case "S06":
            scale = 0.242; foot = CGPoint(x: 543, y: 660); neck = CGPoint(x: 546, y: 134)
            loopStart = 4.0; loopEnd = 5.0
        case "S11":
            foot = CGPoint(x: 550, y: 747); neck = CGPoint(x: 558, y: 169)
        case "S13":
            scale = 0.1819; foot = CGPoint(x: 564, y: 775); neck = CGPoint(x: 579, y: 171)
        case "S14":
            scale = 0.282; foot = CGPoint(x: 552, y: 711); neck = CGPoint(x: 551, y: 31)
            loopStart = 4.0; loopEnd = 5.0
        case "S20":
            foot = CGPoint(x: 525, y: 729); neck = CGPoint(x: 541, y: 230)
        case "S22":
            scale = 0.209; foot = CGPoint(x: 514, y: 785); neck = CGPoint(x: 534, y: 192)
        case "S23":
            scale = 0.354; foot = CGPoint(x: 559, y: 690); neck = CGPoint(x: 552, y: 103)
            loopStart = 4.0; loopEnd = 5.0
        case "S04", "S12", "S21":
            loopEnd = 5.0
        case "S09", "S17", "S26":
            // Native decoded samples at 4.0, 4.5, 5.0, 5.5 and 6.0 seconds
            // are asleep. Opening eyes begins at 6.5–7.0 seconds.
            sleepStart = 4.0; loopStart = 4.0; loopEnd = 6.0; wakeStart = 6.0
        default: break
        }

        return Self(scale: scale, foot: foot, neck: neck,
                    loopStart: loopStart, loopEnd: min(loopEnd, shot.duration),
                    sleepStart: sleepStart, wakeStart: wakeStart)
    }
}
