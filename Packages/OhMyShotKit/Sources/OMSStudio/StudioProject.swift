import CoreGraphics
import Foundation
import OMSCore

/// How a Studio recording is filmed again: everything the Studio window sets, kept in the recording's
/// project beside the telemetry so it can be set again later.
nonisolated public struct StudioProject: Codable, Equatable, Sendable {
    public enum Background: Codable, Equatable, Sendable {
        /// One of the built-in gradients, by name: the annotation editor's backgrounds.
        case gradient(String)
        /// A plain color, sRGB from 0 to 1.
        case color(red: Double, green: Double, blue: Double)
        /// A picture the person chose, kept in the project's folder under this name (`StudioBackgroundPicture`), so
        /// it goes wherever the project goes.
        case picture(String)
        /// The recording itself as it plays, blurred until only its colors are left.
        case blur
    }

    /// The movie's shape: the recording's own with the background around it, or a fixed one.
    public enum Aspect: String, Codable, CaseIterable, Sendable {
        case auto
        case widescreen
        case standard
        case square
        case vertical

        /// Width over height, or nil for the recording's own.
        public var ratio: Double? {
            switch self {
            case .auto: nil
            case .widescreen: 16.0 / 9
            case .standard: 4.0 / 3
            case .square: 1
            case .vertical: 9.0 / 16
            }
        }
    }

    /// How closely the movie is encoded: a smaller file or a sharper picture. Standard is the quality the
    /// recording itself is made at.
    public enum Quality: String, Codable, CaseIterable, Sendable {
        case smaller
        case standard
        case best
    }

    /// A stretch of the movie drawn larger, following the pointer or held on a spot of the recording.
    public struct Zoom: Codable, Equatable, Identifiable, Sendable {
        /// A place in the recording, as fractions of its width and its height from its top-left corner: the same
        /// place whatever the movie's size, shape, padding, or layout.
        public struct Spot: Codable, Equatable, Sendable {
            public var x: Double
            public var y: Double

            public init(x: Double, y: Double) {
                self.x = x
                self.y = y
            }

            /// The spot kept inside the recording.
            public var clamped: Spot {
                Spot(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
            }
        }

        public var id: UUID
        /// Seconds into the recording; the zoom eases in from `start` and out until `end`.
        public var start: Double
        public var end: Double
        /// How much larger the picture is drawn: 2 shows a quarter of it.
        public var scale: Double
        /// Placed from clicks and typing, rather than by hand.
        public var isAutomatic: Bool
        /// Where the camera holds while zoomed, whatever the pointer does; nil follows the pointer, as every zoom
        /// did before one could be aimed.
        public var target: Spot?

        public init(id: UUID = UUID(), start: Double, end: Double, scale: Double, isAutomatic: Bool, target: Spot? = nil) {
            self.id = id
            self.start = start
            self.end = end
            self.scale = scale
            self.isAutomatic = isAutomatic
            self.target = target
        }

        private enum CodingKeys: String, CodingKey {
            case id, start, end, scale, isAutomatic, target
        }

        /// A zoom saved before it could be aimed follows the pointer, and so does one whose spot this version
        /// can't read, rather than losing the project.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            start = try container.decode(Double.self, forKey: .start)
            end = try container.decode(Double.self, forKey: .end)
            scale = try container.decode(Double.self, forKey: .scale)
            isAutomatic = try container.decode(Bool.self, forKey: .isAutomatic)
            target = (try? container.decodeIfPresent(Spot.self, forKey: .target)) ?? nil
        }
    }

    public struct RedactionMask: Codable, Equatable, Identifiable, Sendable {
        public enum Style: String, Codable, CaseIterable, Sendable { case blur, pixelate, solid }

        public struct Color: Codable, Equatable, Sendable {
            public var red: Double
            public var green: Double
            public var blue: Double

            public init(red: Double, green: Double, blue: Double) {
                self.red = red
                self.green = green
                self.blue = blue
            }

            public static let black = Color(red: 0, green: 0, blue: 0)
        }

        public var id: UUID
        public var start: Double
        public var end: Double
        /// Normalized source coordinates with the origin at the top left, before cropping or zooming.
        public var rect: CGRect
        public var style: Style
        public var strength: Double
        public var color: Color

        public init(
            id: UUID = UUID(), start: Double, end: Double, rect: CGRect, style: Style = .solid, strength: Double = 0.7, color: Color = .black
        ) {
            self.id = id
            self.start = start
            self.end = end
            self.rect = rect
            self.style = style
            self.strength = strength
            self.color = color
        }

        func normalized(duration: Double) -> Self? {
            guard duration.isFinite, duration > 0, start.isFinite, end.isFinite,
                  rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite, rect.size.height.isFinite else { return nil }
            var mask = self
            mask.start = max(0, start)
            mask.end = min(duration, end)
            mask.rect = rect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard mask.end > mask.start, !mask.rect.isEmpty else { return nil }
            func unit(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 1 }
            mask.strength = unit(strength)
            mask.color = Color(red: unit(color.red), green: unit(color.green), blue: unit(color.blue))
            return mask
        }

        func isActive(at time: Double) -> Bool { start <= time && time < end }
    }

    /// How a click shows: a ring that widens as it fades, or ripples that spread one after another.
    public enum ClickEffect: String, Codable, CaseIterable, Sendable {
        case ring
        case ripple
    }

    /// The color of a click's effect: the user's accent, as the rings shown while recording take it, or one of
    /// the system's colors.
    public enum ClickColor: String, Codable, CaseIterable, Sendable {
        case accent
        case red
        case orange
        case yellow
        case green
        case blue
        case purple
        case white

        /// The color in sRGB from 0 to 1; nil for the accent, which is the user's to choose.
        public var rgb: (red: Double, green: Double, blue: Double)? {
            switch self {
            case .accent: nil
            case .red: (1, 0.231, 0.188)
            case .orange: (1, 0.584, 0)
            case .yellow: (1, 0.8, 0)
            case .green: (0.204, 0.78, 0.349)
            case .blue: (0, 0.478, 1)
            case .purple: (0.686, 0.322, 0.871)
            case .white: (1, 1, 1)
            }
        }
    }

    /// How the cursor is drawn again.
    public struct Cursor: Codable, Equatable, Sendable {
        /// What is drawn for the pointer.
        public enum Style: String, Codable, CaseIterable, Sendable {
            /// The cursor as the system showed it: an arrow, an I-beam over text, a hand over a link.
            case recorded
            /// An arrow at every moment, drawn sharp at any size, where the system showed another cursor.
            case arrow
            /// The cursor as recorded, with a soft circle of light under it.
            case highlight
        }

        /// Its size against what it was on screen.
        public var size: Double
        /// How much its path is smoothed, from 0 (as recorded) to 1.
        public var smoothing: Double
        /// It fades away after the pointer rests, and back when it moves.
        public var hidesWhenIdle: Bool
        /// It fades away while typing, as the system hides it, and back when the pointer moves or clicks.
        public var hidesWhileTyping: Bool
        /// An effect where each click lands.
        public var showsClicks: Bool
        public var style: Style
        /// Which effect, while clicks show.
        public var clickEffect: ClickEffect
        public var clickColor: ClickColor

        public init(
            size: Double = 1.5, smoothing: Double = 0.5, hidesWhenIdle: Bool = true, hidesWhileTyping: Bool = true, showsClicks: Bool = true,
            style: Style = .recorded, clickEffect: ClickEffect = .ring, clickColor: ClickColor = .accent
        ) {
            self.size = size
            self.smoothing = smoothing
            self.hidesWhenIdle = hidesWhenIdle
            self.hidesWhileTyping = hidesWhileTyping
            self.showsClicks = showsClicks
            self.style = style
            self.clickEffect = clickEffect
            self.clickColor = clickColor
        }

        private enum CodingKeys: String, CodingKey {
            case size, smoothing, hidesWhenIdle, hidesWhileTyping, showsClicks, style, clickEffect, clickColor
        }

        /// A cursor saved before a setting existed takes its default.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Cursor()
            size = try container.decodeIfPresent(Double.self, forKey: .size) ?? defaults.size
            smoothing = try container.decodeIfPresent(Double.self, forKey: .smoothing) ?? defaults.smoothing
            hidesWhenIdle = try container.decodeIfPresent(Bool.self, forKey: .hidesWhenIdle) ?? defaults.hidesWhenIdle
            hidesWhileTyping = try container.decodeIfPresent(Bool.self, forKey: .hidesWhileTyping) ?? defaults.hidesWhileTyping
            showsClicks = try container.decodeIfPresent(Bool.self, forKey: .showsClicks) ?? defaults.showsClicks
            // A name from a newer version, unknown here, takes the default rather than losing the project.
            style = (try? container.decodeIfPresent(Style.self, forKey: .style)) ?? defaults.style
            clickEffect = (try? container.decodeIfPresent(ClickEffect.self, forKey: .clickEffect)) ?? defaults.clickEffect
            clickColor = (try? container.decodeIfPresent(ClickColor.self, forKey: .clickColor)) ?? defaults.clickColor
        }
    }

    /// How the camera recorded beside the recording is shown: in a bubble in a corner of the recording, never
    /// zoomed with it, as it sat on screen.
    public struct Camera: Codable, Equatable, Sendable {
        public enum Shape: String, Codable, CaseIterable, Sendable {
            case circle
            case roundedSquare
        }

        public enum Corner: String, Codable, CaseIterable, Sendable {
            case bottomLeft
            case bottomRight
            case topLeft
            case topRight
        }

        /// How the camera and the recording share the movie.
        public enum Layout: String, Codable, CaseIterable, Sendable {
            /// The camera in a bubble in a corner of the recording, as it sat on screen.
            case pictureInPicture
            /// The recording and the camera's own picture side by side, the movie wider for it.
            case sideBySide
            /// The camera fills the movie, where the recording was.
            case cameraOnly
            /// The recording alone: the camera hidden.
            case screenOnly
        }

        /// Which side of the recording the camera's picture takes in the side-by-side layout.
        public enum Side: String, Codable, CaseIterable, Sendable {
            case left
            case right
        }

        /// What the camera shows behind the person.
        public enum Background: String, Codable, CaseIterable, Sendable {
            /// The room as it was filmed.
            case original
            /// The room blurred, the person sharp.
            case blur
            /// No room: the person alone, on whatever is behind the camera's picture.
            case cutout
        }

        /// The layout of the movie where no stretch of the timeline says otherwise.
        public var layout: Layout
        public var shape: Shape
        /// The bubble's side in the recording's points: the recording bar's sizes, 120, 180, or 260.
        public var size: Double
        public var corner: Corner
        /// As a mirror shows it, as people expect to see themselves.
        public var mirrored: Bool
        public var side: Side
        public var background: Background
        /// The times the camera filled what was recorded are stretches of their own (`cameraSegments`), no
        /// longer read from the recording. False until Studio makes them so, as it opens a project.
        public var recordedFillsAreSegments: Bool

        /// Whether the camera shows at all: every layout but screen only. Hiding it is choosing screen only,
        /// and showing it again brings back the bubble.
        public var isShown: Bool {
            get { layout != .screenOnly }
            set {
                if newValue { if layout == .screenOnly { layout = .pictureInPicture } } else { layout = .screenOnly }
            }
        }

        /// - Parameter layout: how the camera is shown; nil takes the bubble, or screen only without `isShown`.
        public init(
            isShown: Bool = true, shape: Shape = .circle, size: Double = 180, corner: Corner = .bottomLeft, mirrored: Bool = true,
            layout: Layout? = nil, side: Side = .right, background: Background = .original, recordedFillsAreSegments: Bool = false
        ) {
            self.layout = layout ?? (isShown ? .pictureInPicture : .screenOnly)
            self.shape = shape
            self.size = size
            self.corner = corner
            self.mirrored = mirrored
            self.side = side
            self.background = background
            self.recordedFillsAreSegments = recordedFillsAreSegments
        }

        /// `isShown` stays in what is saved, so a version that knows no layouts still hides the camera when
        /// the layout is screen only.
        private enum CodingKeys: String, CodingKey {
            case isShown, shape, size, corner, mirrored, layout, side, background, recordedFillsAreSegments
        }

        /// A camera saved before a setting existed takes its default; one saved before layouts shows its
        /// bubble, or nothing when it was hidden.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Camera()
            let shown = try container.decodeIfPresent(Bool.self, forKey: .isShown) ?? true
            // A layout from a newer version, unknown here, takes the one the old setting implies.
            layout = (try? container.decodeIfPresent(Layout.self, forKey: .layout)) ?? (shown ? .pictureInPicture : .screenOnly)
            shape = try container.decodeIfPresent(Shape.self, forKey: .shape) ?? defaults.shape
            size = try container.decodeIfPresent(Double.self, forKey: .size) ?? defaults.size
            corner = try container.decodeIfPresent(Corner.self, forKey: .corner) ?? defaults.corner
            mirrored = try container.decodeIfPresent(Bool.self, forKey: .mirrored) ?? defaults.mirrored
            side = (try? container.decodeIfPresent(Side.self, forKey: .side)) ?? defaults.side
            // One from a newer version, unknown here, shows the room as it was.
            background = (try? container.decodeIfPresent(Background.self, forKey: .background)) ?? defaults.background
            recordedFillsAreSegments = try container.decodeIfPresent(Bool.self, forKey: .recordedFillsAreSegments) ?? defaults.recordedFillsAreSegments
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(isShown, forKey: .isShown)
            try container.encode(layout, forKey: .layout)
            try container.encode(shape, forKey: .shape)
            try container.encode(size, forKey: .size)
            try container.encode(corner, forKey: .corner)
            try container.encode(mirrored, forKey: .mirrored)
            try container.encode(side, forKey: .side)
            try container.encode(background, forKey: .background)
            try container.encode(recordedFillsAreSegments, forKey: .recordedFillsAreSegments)
        }
    }

    /// A stretch of the movie where the camera is shown another way than elsewhere: in its bubble, filling
    /// the movie, or not at all. Side by side widens the whole movie, so a stretch is never that.
    public struct CameraSegment: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        /// Seconds into the recording.
        public var start: Double
        public var end: Double
        public var layout: Camera.Layout

        public init(id: UUID = UUID(), start: Double, end: Double, layout: Camera.Layout) {
            self.id = id
            self.start = start
            self.end = end
            self.layout = layout
        }

        private enum CodingKeys: String, CodingKey {
            case id, start, end, layout
        }

        /// A layout from a newer version, unknown here, shows the camera in its bubble, as the plan takes a
        /// stretch of Side by side.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            start = try container.decode(Double.self, forKey: .start)
            end = try container.decode(Double.self, forKey: .end)
            layout = (try? container.decode(Camera.Layout.self, forKey: .layout)) ?? .pictureInPicture
        }

        /// The identifier of the stretch the camera's fill from `start` to `end` becomes, made from those times
        /// so that taking the same fill twice (a saved project opened again, one in the history compared with
        /// one on disk) makes the same stretch.
        static func adoptedID(start: Double, end: Double) -> UUID {
            let bits = [start.bitPattern, end.bitPattern]
            let bytes = bits.flatMap { word in (0..<8).map { UInt8(truncatingIfNeeded: word >> UInt64(56 - 8 * $0)) } }
            return UUID(uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
        }
    }

    /// How loud the recording's sounds play in the movie, each set on its own: the system's sound and the
    /// microphone, kept apart while recording, or the recording's sound as one where they weren't.
    public struct Audio: Codable, Equatable, Sendable {
        /// How loud one sound plays.
        public struct Level: Codable, Equatable, Sendable {
            public var isMuted: Bool
            /// Against the sound as recorded, from 0 to 1.
            public var volume: Double

            public init(isMuted: Bool = false, volume: Double = 1) {
                self.isMuted = isMuted
                self.volume = volume
            }

            /// What the movie plays it at, from 0 (silent) to 1 (as recorded).
            public var gain: Double {
                isMuted ? 0 : min(max(volume, 0), 1)
            }

            private enum CodingKeys: String, CodingKey {
                case isMuted, volume
            }

            public init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
                volume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1
            }
        }

        public var system: Level
        public var microphone: Level
        public var recorded: Level
        /// Master level applied across every sound track (defaults to unmuted at 100%).
        public var master: Level
        /// Fade-in duration at the start of the movie in seconds (`0...maxFade`).
        public var fadeIn: Double
        /// Fade-out duration at the end of the movie in seconds (`0...maxFade`).
        public var fadeOut: Double

        public static let maxFade = 5.0

        public init(
            system: Level = Level(),
            microphone: Level = Level(),
            recorded: Level = Level(),
            master: Level = Level(),
            fadeIn: Double = 0,
            fadeOut: Double = 0
        ) {
            self.system = system
            self.microphone = microphone
            self.recorded = recorded
            self.master = master
            self.fadeIn = Self.clampedFade(fadeIn)
            self.fadeOut = Self.clampedFade(fadeOut)
        }

        public subscript(sound: StudioSound) -> Level {
            get {
                switch sound {
                case .system: system
                case .microphone: microphone
                case .recorded: recorded
                }
            }
            set {
                switch sound {
                case .system: system = newValue
                case .microphone: microphone = newValue
                case .recorded: recorded = newValue
                }
            }
        }

        /// Effective gain for `sound` combining its own level and `master`.
        public func effectiveGain(for sound: StudioSound) -> Double {
            self[sound].gain * master.gain
        }

        public static func clampedFade(_ value: Double) -> Double {
            guard value.isFinite else { return 0 }
            return min(max(value, 0), maxFade)
        }

        private enum CodingKeys: String, CodingKey {
            case system, microphone, recorded, master, fadeIn, fadeOut
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            system = try container.decodeIfPresent(Level.self, forKey: .system) ?? Level()
            microphone = try container.decodeIfPresent(Level.self, forKey: .microphone) ?? Level()
            recorded = try container.decodeIfPresent(Level.self, forKey: .recorded) ?? Level()
            master = try container.decodeIfPresent(Level.self, forKey: .master) ?? Level()
            fadeIn = Self.clampedFade(try container.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0)
            fadeOut = Self.clampedFade(try container.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0)
        }
    }

    /// A stretch of the recording played faster or slower than it was recorded, everything in it alike: the
    /// picture, the sounds (at their own pitch), the pointer, the clicks, the keys, the zooms, and the camera.
    public struct Speed: Codable, Equatable, Sendable {
        /// Seconds into the recording.
        public var start: Double
        public var end: Double
        /// Against the recording: 2 plays the stretch in half the time.
        public var rate: Double

        public init(start: Double, end: Double, rate: Double) {
            self.start = start
            self.end = end
            self.rate = rate
        }
    }

    /// The speeds a stretch can be played at, besides as recorded.
    public static let speedRates: [Double] = [0.5, 1.5, 2, 3, 4]

    public var background: Background
    /// The room around the recording, as a fraction of its shorter side.
    public var padding: Double
    /// The recording's corners, in its points.
    public var cornerRadius: Double
    /// The shadow under the recording, from 0 (none) to 1.
    public var shadow: Double
    public var aspect: Aspect
    public var cursor: Cursor
    public var showsCursor: Bool
    public var redactions: [RedactionMask]
    public var zooms: [Zoom]
    /// Stretches of the recording left out of the movie, in its seconds: in order and apart once the project is
    /// opened (`normalizedCuts`).
    public var cuts: [ClosedRange<Double>]
    /// The keys pressed, shown at the foot of the movie, when they were written down.
    public var showsKeys: Bool
    /// Which of them: all, or shortcuts only (never more than were written down).
    public var keystrokeMode: KeystrokeMode
    /// Zooms are placed on the clicks and the typing; the ones placed or changed by hand stay either way.
    public var automaticZooms: Bool
    /// The camera, when one was recorded beside the recording.
    public var camera: Camera
    /// Stretches of the movie that show the camera another way than its layout does, in order.
    public var cameraSegments: [CameraSegment]
    /// The picture blurs along its way while the camera zooms and pans, as a film camera's would.
    public var motionBlur: Bool
    /// How closely the exported movie is encoded.
    public var quality: Quality
    /// Longest side of the exported movie in pixels; nil exports at the recording's own size up to 4K.
    public var outputMaxSide: Int?
    /// Export frame rate in frames per second (e.g. 30 or 60); nil uses 60 fps.
    public var framesPerSecond: Int?
    /// How loud each of the recording's sounds plays.
    public var audio: Audio
    /// Stretches of the recording played faster or slower, in its seconds: in order and apart once the project is
    /// opened (`normalizedSpeeds`). The cuts leave out what they cover of them.
    public var speeds: [Speed]
    /// Normalized crop rectangle (`0...1`, top-left origin) in recording coordinates; nil uses the full recording.
    public var crop: CGRect?
    /// Non-destructive color adjustments and image filter applied to the movie.
    public var colorAdjustments: MediaColorAdjustments

    /// Effective export maximum side in pixels (`outputMaxSide` when set, otherwise `StudioRenderer.largestSide`).
    public var resolvedOutputMaxSide: Double {
        outputMaxSide.map { max(2, Double($0)) } ?? StudioRenderer.largestSide
    }

    /// Effective frame rate in frames per second (`framesPerSecond` when set, otherwise 60).
    public var resolvedFramesPerSecond: Int {
        min(max(framesPerSecond ?? 60, 1), 120)
    }

    /// Effective normalized crop rectangle (`0...1`, top-left origin), or `(0, 0, 1, 1)` when uncropped.
    public var effectiveCrop: CGRect {
        Self.normalizedCrop(crop) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    /// The defaults are the annotation editor's background card's: the same padding, corners, and shadow.
    public init(
        background: Background = .gradient("sky"), padding: Double = 0.08, cornerRadius: Double = 12, shadow: Double = 0.5,
        aspect: Aspect = .auto, cursor: Cursor = Cursor(), zooms: [Zoom] = [], cuts: [ClosedRange<Double>] = [], showsKeys: Bool = true,
        keystrokeMode: KeystrokeMode = .all, automaticZooms: Bool = true, camera: Camera = Camera(), motionBlur: Bool = true,
        quality: Quality = .standard, cameraSegments: [CameraSegment] = [], outputMaxSide: Int? = nil, framesPerSecond: Int? = nil,
        audio: Audio = Audio(), speeds: [Speed] = [], crop: CGRect? = nil, showsCursor: Bool = true, redactions: [RedactionMask] = [],
        colorAdjustments: MediaColorAdjustments = .identity
    ) {
        self.background = background
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadow = shadow
        self.aspect = aspect
        self.cursor = cursor
        self.showsCursor = showsCursor
        self.redactions = redactions
        self.zooms = zooms
        self.cuts = cuts
        self.showsKeys = showsKeys
        self.keystrokeMode = keystrokeMode
        self.automaticZooms = automaticZooms
        self.camera = camera
        self.cameraSegments = cameraSegments
        self.motionBlur = motionBlur
        self.quality = quality
        self.outputMaxSide = outputMaxSide
        self.framesPerSecond = framesPerSecond
        self.audio = audio
        self.speeds = speeds
        self.crop = Self.normalizedCrop(crop)
        self.colorAdjustments = colorAdjustments
    }

    private enum CodingKeys: String, CodingKey {
        case background, padding, cornerRadius, shadow, aspect, cursor, zooms, cuts, showsKeys, keystrokeMode, automaticZooms, camera, cameraSegments, motionBlur, quality,
            outputMaxSide, framesPerSecond, audio, speeds, crop, showsCursor, redactions, colorAdjustments
    }

    /// A project saved before a setting existed takes its default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = StudioProject()
        // A background from a newer version, unknown here, takes the default rather than losing the project.
        background = (try? container.decodeIfPresent(Background.self, forKey: .background)) ?? defaults.background
        padding = try container.decodeIfPresent(Double.self, forKey: .padding) ?? defaults.padding
        cornerRadius = try container.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? defaults.cornerRadius
        shadow = try container.decodeIfPresent(Double.self, forKey: .shadow) ?? defaults.shadow
        aspect = try container.decodeIfPresent(Aspect.self, forKey: .aspect) ?? defaults.aspect
        cursor = try container.decodeIfPresent(Cursor.self, forKey: .cursor) ?? defaults.cursor
        showsCursor = try container.decodeIfPresent(Bool.self, forKey: .showsCursor) ?? true
        redactions = try container.decodeIfPresent([RedactionMask].self, forKey: .redactions) ?? []
        zooms = try container.decodeIfPresent([Zoom].self, forKey: .zooms) ?? []
        cuts = try container.decodeIfPresent([ClosedRange<Double>].self, forKey: .cuts) ?? []
        showsKeys = try container.decodeIfPresent(Bool.self, forKey: .showsKeys) ?? defaults.showsKeys
        keystrokeMode = try container.decodeIfPresent(KeystrokeMode.self, forKey: .keystrokeMode) ?? defaults.keystrokeMode
        automaticZooms = try container.decodeIfPresent(Bool.self, forKey: .automaticZooms) ?? defaults.automaticZooms
        camera = try container.decodeIfPresent(Camera.self, forKey: .camera) ?? defaults.camera
        cameraSegments = try container.decodeIfPresent([CameraSegment].self, forKey: .cameraSegments) ?? []
        motionBlur = try container.decodeIfPresent(Bool.self, forKey: .motionBlur) ?? defaults.motionBlur
        quality = try container.decodeIfPresent(Quality.self, forKey: .quality) ?? defaults.quality
        outputMaxSide = try container.decodeIfPresent(Int.self, forKey: .outputMaxSide)
        framesPerSecond = try container.decodeIfPresent(Int.self, forKey: .framesPerSecond)
        audio = try container.decodeIfPresent(Audio.self, forKey: .audio) ?? defaults.audio
        speeds = try container.decodeIfPresent([Speed].self, forKey: .speeds) ?? []
        crop = Self.normalizedCrop(try container.decodeIfPresent(CGRect.self, forKey: .crop))
        colorAdjustments = (try? container.decodeIfPresent(MediaColorAdjustments.self, forKey: .colorAdjustments)) ?? .identity
    }

    /// Makes the times the camera filled what was recorded (`fills`, in the recording's seconds) stretches of
    /// the timeline, camera only, so they can be moved and removed like any other; the movie is the same. Done
    /// once: a project that has them as stretches already, or hides the camera (which kept them hidden), is left.
    public mutating func adoptRecordedFills(_ fills: [ClosedRange<Double>], duration: Double) {
        guard !camera.recordedFillsAreSegments, camera.layout != .screenOnly else { return }
        camera.recordedFillsAreSegments = true
        // Where the camera filled, in the room the project's own stretches leave.
        let covered = cameraSegments.map { (start: $0.start, end: $0.end) }
        for part in StudioCameraPlan.parts(of: fills, outside: covered) {
            let start = max(0, part.lowerBound), end = min(duration, part.upperBound)
            guard end - start >= Self.shortestSegment else { continue }
            cameraSegments.append(CameraSegment(id: CameraSegment.adoptedID(start: start, end: end), start: start, end: end, layout: .cameraOnly))
        }
        cameraSegments.sort { $0.start < $1.start }
    }

    /// The project as Studio opens it: the times the camera filled what was recorded are stretches by then,
    /// and the cuts are as Cut leaves them (`normalizedCuts`). Projects are compared in this form, so one kept
    /// before being opened equals the same one opened and kept.
    public func opened(for telemetry: StudioTelemetry, duration: Double) -> StudioProject {
        var project = self
        project.cuts = Self.normalizedCuts(cuts, duration: duration)
        project.redactions = redactions.compactMap { $0.normalized(duration: duration) }
        project.speeds = Self.normalizedSpeeds(speeds, duration: duration)
        project.crop = Self.normalizedCrop(crop)
        if let camera = telemetry.camera { project.adoptRecordedFills(camera.fills, duration: duration) }
        return project
    }

    /// `cuts` as Studio keeps them: inside the recording's `duration`, none empty, in order, and those that overlap
    /// or touch joined into one. Cut leaves them so, and everything that reads a project's cuts takes them so: the
    /// movie's time against the recording's, the cuts drawn on the timeline and chosen by where they start, Restore
    /// Cut taking back the one that starts at a time. A project.json written by hand or by another version is held
    /// to none of that: read as it was, two cuts over one stretch took it out of the playhead's time twice and out
    /// of the movie once, so the playhead stood away from the frame it showed, and a cut wholly past the
    /// recording's end stopped the app as the movie was put together. Made so where a project is opened, and again
    /// where a movie is put together from the cuts it is given.
    static func normalizedCuts(_ cuts: [ClosedRange<Double>], duration: Double) -> [ClosedRange<Double>] {
        var budget = max(0, duration - minimumKeptDuration)
        if duration - budget < minimumKeptDuration { budget = budget.nextDown }
        return mergedCuts(cuts, duration: duration).compactMap { cut in
            guard budget > 0 else { return nil }
            let length = cut.upperBound - cut.lowerBound
            defer { budget -= length }
            return length <= budget ? cut : cut.lowerBound...min(cut.upperBound, cut.lowerBound + budget)
        }
    }

    static let minimumKeptDuration = 0.05

    static func mergedCuts(_ cuts: [ClosedRange<Double>], duration: Double) -> [ClosedRange<Double>] {
        var kept: [ClosedRange<Double>] = []
        for cut in cuts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let lower = max(0, cut.lowerBound), upper = min(duration, cut.upperBound)
            guard upper > lower else { continue }
            if let last = kept.last, lower <= last.upperBound {
                kept[kept.count - 1] = last.lowerBound...max(last.upperBound, upper)
            } else {
                kept.append(lower...upper)
            }
        }
        return kept
    }

    /// `speeds` as Studio keeps them: inside the recording's `duration`, none empty or as recorded, each between the
    /// slowest and fastest offered, in order, and apart: where two overlap, the one that starts first keeps the
    /// overlap. Set Speed leaves them so; made so where a project is opened, and where a movie is put together.
    static func normalizedSpeeds(_ speeds: [Speed], duration: Double) -> [Speed] {
        var kept: [Speed] = []
        for speed in speeds.sorted(by: { $0.start < $1.start }) {
            guard speed.rate.isFinite, speed.start.isFinite, speed.end.isFinite else { continue }
            let rate = min(max(speed.rate, speedRates.min() ?? 1), speedRates.max() ?? 1)
            let start = max(0, speed.start, kept.last?.end ?? 0), end = min(duration, speed.end)
            guard end - start > 0.001, rate != 1 else { continue }
            kept.append(Speed(start: start, end: end, rate: rate))
        }
        return kept
    }

    /// How long `range` of the recording plays in the movie, at the speeds set across it: a cut there makes the movie
    /// this much shorter.
    func playedLength(of range: ClosedRange<Double>) -> Double {
        speeds.reduce(range.upperBound - range.lowerBound) { length, speed in
            let overlap = max(0, min(range.upperBound, speed.end) - max(range.lowerBound, speed.start))
            return length - overlap + overlap / speed.rate
        }
    }

    /// Clamps a normalized crop rectangle into `0...1` with at least `0.1` width and height, returning `nil`
    /// when effectively uncropped (`x <= 0.001 && y <= 0.001 && width >= 0.999 && height >= 0.999`).
    public static func normalizedCrop(_ rect: CGRect?) -> CGRect? {
        guard let raw = rect,
              raw.origin.x.isFinite, raw.origin.y.isFinite,
              raw.size.width.isFinite, raw.size.height.isFinite else {
            return nil
        }
        let r = raw.standardized
        if r.origin.x >= 0, r.origin.y >= 0, r.size.width >= 0.1, r.size.height >= 0.1, r.maxX <= 1, r.maxY <= 1 {
            if r.origin.x <= 0.001 && r.origin.y <= 0.001 && r.size.width >= 0.999 && r.size.height >= 0.999 {
                return nil
            }
            return r
        }
        var minX = min(max(Double(r.minX), 0), 1)
        var minY = min(max(Double(r.minY), 0), 1)
        var maxX = min(max(Double(r.maxX), 0), 1)
        var maxY = min(max(Double(r.maxY), 0), 1)
        if maxX - minX < 0.1 {
            maxX = min(1, minX + 0.1)
            minX = max(0, maxX - 0.1)
        }
        if maxY - minY < 0.1 {
            maxY = min(1, minY + 0.1)
            minY = max(0, maxY - 0.1)
        }
        let width = maxX - minX
        let height = maxY - minY
        if minX <= 0.001 && minY <= 0.001 && width >= 0.999 && height >= 0.999 {
            return nil
        }
        return CGRect(x: minX, y: minY, width: width, height: height)
    }

    /// Computes a centered normalized crop rectangle achieving `aspectRatio` (width / height) on `recordingSize`,
    /// or `nil` when `recordingSize` already matches `aspectRatio`.
    public static func centeredCrop(aspectRatio: Double, recordingSize: CGSize) -> CGRect? {
        guard aspectRatio.isFinite, aspectRatio > 0,
              recordingSize.width > 0, recordingSize.height > 0 else {
            return nil
        }
        let sourceRatio = Double(recordingSize.width / recordingSize.height)
        if abs(sourceRatio - aspectRatio) <= 0.001 { return nil }
        let width: Double
        let height: Double
        if sourceRatio > aspectRatio {
            height = 1.0
            width = min(max(aspectRatio / sourceRatio, 0.1), 1.0)
        } else {
            width = 1.0
            height = min(max(sourceRatio / aspectRatio, 0.1), 1.0)
        }
        return Self.normalizedCrop(CGRect(x: (1.0 - width) / 2, y: (1.0 - height) / 2, width: width, height: height))
    }

    /// The shortest stretch of the timeline for the camera's layout, in seconds.
    public static let shortestSegment = 0.5
    /// The shortest zoom, in seconds: one dragged or typed shorter keeps this long, and an automatic one shorter is
    /// not placed.
    public static let shortestZoom = 0.3
    /// The shortest stretch of the timeline for a new or resized speed change, in seconds.
    public static let shortestSpeed = 0.05
}
