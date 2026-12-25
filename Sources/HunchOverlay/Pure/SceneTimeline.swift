import Foundation
import HunchCore

/// How long a scene (`EffectScene`) takes over a run of letters, in ms at 100 % speed. Shorter runs play
/// quicker; longer ones never take longer than a full one.
public struct SceneTiming: Equatable, Sendable {
    /// When the scene has crossed the line, so the next words or line may start.
    public var sweep: Double
    /// When the last letter stands still in its own color.
    public var settle: Double
    /// When the last spark or fleck of dust has gone.
    public var end: Double

    public init(_ scene: EffectScene, letters: Int, words: Int) {
        let share = Self.share(letters)
        switch scene {
        case .rain:
            sweep = Self.rainStep(letters) * Double(max(0, letters - 1)) + 130
            settle = sweep + Self.rainFall + 480
            end = settle
        case .neon:
            sweep = 110 + Self.wordStep(words) * Double(max(1, words) - 1) + 95
            settle = sweep - 95 + 200 + 420 + 15
            end = settle
        case .comet:
            sweep = 600 * share
            settle = sweep + 350
            end = sweep + 950
        case .burn:
            sweep = 720 * share
            settle = sweep + 750
            end = sweep + 950
        case .swell:
            sweep = Self.swellRun * share
            // The letters still rock a little while the water ebbs.
            settle = sweep + 500
            end = max(sweep + 1420, 500 + 1050 * share + 2400)
        case .vine:
            sweep = Self.vineRun * share
            settle = sweep + 680
            end = sweep + 230 + 85 * max(4, (18 * share).rounded(.down) - 1) + 2300
        case .leaves:
            sweep = Self.windStart + Self.windRun * share
            settle = sweep + 490
            end = sweep + 170 + 1800
        case .snow:
            sweep = Self.snowStep(letters) * Double(max(0, letters - 1)) + Self.snowScatter * share
            settle = sweep + 920
            end = max(settle + 700, 1680 * share + 2800)
        case .ghosts:
            sweep = Self.rippleStep(letters) * Double(max(1, letters))
            settle = sweep + 900
            end = max(settle, 1050 + 2800)
        }
    }

    /// How much of a full sweep a run this long gets.
    static func share(_ letters: Int) -> Double { min(1, max(0.35, Double(letters) / 24)) }
    static let rainFall = 230.0
    static let swellRun = 980.0
    static let vineRun = 520.0
    /// How long the leaves lie still, and how long the wind takes across the line.
    static let windStart = 330.0
    static let windRun = 620.0
    static let snowScatter = 420.0
    static func snowStep(_ letters: Int) -> Double { min(8, 216 / Double(max(1, letters))) }
    static func rippleStep(_ letters: Int) -> Double { min(30, 600 / Double(max(1, letters))) }
    static func rainStep(_ letters: Int) -> Double { min(15, 405 / Double(max(1, letters))) }
    static func wordStep(_ words: Int) -> Double { min(95, 475 / Double(max(1, words))) }

    /// The room a scene needs around a line `height` tall, in points.
    static func room(_ r: PopInRecipe, height: Double, unit: Double) -> Double {
        switch r.scene {
        // Two rows of code, or letters falling, above the line.
        case .rain, .snow: height * 1.5 + 6 * unit
        case .neon: 24 * unit * max(1, r.sceneGlow / 100)
        // The comet flies on past the last letter, its glow around it.
        case .comet: 36 * unit
        // Sparks rise until they're out.
        case .burn: height + 34 * unit
        case .swell, .vine: 30 * unit
        // Room for the leaves to blow off past the last letter.
        case .leaves: 60 * unit
        case .ghosts: 36 * unit
        }
    }

    /// `elapsed` seconds as the scene's own ms, with the Speed slider.
    static func ms(_ elapsed: TimeInterval, _ r: PopInRecipe) -> Double { elapsed * 1000 * speed(r) }
    static func seconds(_ ms: Double, _ r: PopInRecipe) -> TimeInterval { ms / 1000 / speed(r) }
    private static func speed(_ r: PopInRecipe) -> Double { max(0.1, r.sceneSpeed / 100) }

    /// The timing in seconds for `characters` letters of ordinary text (about five to a word).
    public static func seconds(_ r: PopInRecipe, characters: Int) -> (sweep: TimeInterval, settle: TimeInterval, end: TimeInterval) {
        let t = SceneTiming(r.scene, letters: characters, words: max(1, Int((Double(characters) / 5.5).rounded())))
        return (seconds(t.sweep, r), seconds(t.settle, r), seconds(t.end, r))
    }
}

/// A scene as it plays over a suggestion that is typed through at its front and grows at its end. Letters
/// keep their place in time and on the line: the ones typed through stay as `lead`, and words that arrive
/// later play the scene on their own.
public struct SceneTimeline: Equatable, Sendable {
    public struct Run: Equatable, Sendable {
        /// Its first letter, counted from the front of `lead`.
        public var first: Int
        public var count: Int
        /// Seconds on the timeline's clock; `settled` for letters that were already there.
        public var begin: TimeInterval
    }

    public static let settled: TimeInterval = -1_000_000

    /// What was typed through since the scene began.
    public private(set) var lead = ""
    public private(set) var text: String
    public private(set) var runs: [Run]
    let recipe: PopInRecipe

    public init(_ text: String, recipe: PopInRecipe) {
        self.text = text
        self.recipe = recipe
        runs = [Run(first: 0, count: text.count, begin: 0)]
    }

    public var full: [Character] { Array(lead + text) }

    /// The suggestion is now `next`, `shift` letters shorter at its front (negative: backspaced into).
    public mutating func update(_ next: String, shift: Int, now: TimeInterval) {
        if shift > 0 {
            lead += text.prefix(shift)
        } else if shift < 0 {
            let back = -shift
            if lead.count >= back {
                lead.removeLast(back)
            } else {
                let extra = back - lead.count
                lead = ""
                for i in runs.indices { runs[i].first += extra }
                runs.insert(Run(first: 0, count: extra, begin: Self.settled), at: 0)
            }
        }
        text = next
        let total = lead.count + next.count, known = runs.last.map { $0.first + $0.count } ?? 0
        guard total > known else { return }
        // New words wait until the scene has crossed the ones before them.
        let ready = runs.last.map { $0.begin + timing($0, in: full).sweep } ?? now
        runs.append(Run(first: known, count: total - known, begin: max(now, ready)))
    }

    func timing(_ run: Run, in letters: [Character]) -> (sweep: TimeInterval, end: TimeInterval) {
        let t = SceneTiming(recipe.scene, letters: run.count, words: Self.words(run, in: letters).count)
        return (SceneTiming.seconds(t.sweep, recipe), SceneTiming.seconds(t.end, recipe))
    }

    /// When nothing moves any more.
    public var end: TimeInterval {
        let letters = full
        return runs.map { $0.begin + timing($0, in: letters).end }.max() ?? 0
    }

    /// The run's words, as letter ranges.
    static func words(_ run: Run, in letters: [Character]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start: Int?
        let end = min(letters.count, run.first + run.count)
        for i in min(run.first, end)..<end {
            if letters[i].isWhitespace {
                if let s = start { out.append(s..<i) }
                start = nil
            } else if start == nil { start = i }
        }
        if let s = start { out.append(s..<end) }
        return out
    }
}
