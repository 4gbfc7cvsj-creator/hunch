/// Step order of the first-run welcome tour. Pure, so the gating is testable without AppKit.
///
/// Two parts: setup (models, the intro video, permissions, login) and a skippable feature tour.
public enum OnboardingFlow {
    /// Bump when the tour gains a step every existing user should see; older completions reopen it.
    /// 2: models first, the feature tour (suggestions, autocorrect, Write for me, dictation, appearance,
    /// personalization).
    /// Not bumped for the intro video or the Autocorrect, Quick replies and Macros pages: they are for new users,
    /// and Settings → General reopens the tour.
    public static let currentVersion = 2

    public enum Step: Int, CaseIterable, Sendable {
        case welcome
        /// The intro video, right after the models are picked (it plays while they start downloading).
        case intro
        case permissions, loginItem
        case suggestions, quickReplies, autocorrect, writeForMe, dictation, macros, appearance, personalize
        case done
    }

    public enum Part: Sendable { case setup, features }

    public static func part(of step: Step) -> Part {
        step.rawValue <= Step.loginItem.rawValue ? .setup : .features
    }

    /// The steps of a part, in order (`done` belongs to neither).
    public static func steps(in part: Part) -> [Step] {
        switch part {
        case .setup: [.welcome, .intro, .permissions, .loginItem]
        case .features: [.suggestions, .quickReplies, .autocorrect, .writeForMe, .dictation, .macros, .appearance,
                    .personalize]
        }
    }

    /// The step after `step`. Permissions hold the tour until Accessibility and Input Monitoring
    /// are both granted (nothing works without them). `done` is the last step.
    public static func next(from step: Step, requiredGranted: Bool) -> Step {
        if step == .permissions, !requiredGranted { return .permissions }
        return Step(rawValue: step.rawValue + 1) ?? .done
    }

    /// The step before `step`, in plain order.
    public static func previous(from step: Step) -> Step {
        Step(rawValue: step.rawValue - 1) ?? .welcome
    }

    /// "Skip" on a feature page jumps to the end.
    public static func skipFeatures(from step: Step) -> Step {
        part(of: step) == .features ? .done : step
    }

    // MARK: Quick Start

    /// The first page's two ways through: Quick Start (recommended models and settings, three short
    /// pages) or Custom Setup (the full tour, `Step`).
    public enum Path: Sendable { case quick, custom }

    /// Quick Start's pages, after the downloads start: the intro video (time for them to run), the
    /// permissions with Open at Login, then the three feature switches.
    public enum QuickStep: Int, CaseIterable, Sendable {
        case intro, permissions, features
    }

    /// The Quick Start page after `step`; nil when Finish ends the tour. Permissions hold it like
    /// the full tour's.
    public static func quickNext(from step: QuickStep, requiredGranted: Bool) -> QuickStep? {
        if step == .permissions, !requiredGranted { return .permissions }
        return QuickStep(rawValue: step.rawValue + 1)
    }

    /// The Quick Start page before `step`; nil goes back to the first page's choice.
    public static func quickPrevious(from step: QuickStep) -> QuickStep? {
        QuickStep(rawValue: step.rawValue - 1)
    }

    /// Where the tour is: the path chosen on the first page and each path's page.
    public struct Position: Equatable, Sendable {
        public var path: Path?
        public var step: Step
        public var quickStep: QuickStep
        public init(path: Path?, step: Step, quickStep: QuickStep) {
            self.path = path
            self.step = step
            self.quickStep = quickStep
        }
        /// The first page, with the Quick Start / Custom Setup choice.
        public static let start = Position(path: nil, step: .welcome, quickStep: .intro)
    }

    /// Where the tour opens when it is shown: a closed tour starts again at the first page's choice
    /// (whichever path was taken before, and also after it was finished); an open one keeps its page.
    public static func reopened(_ position: Position, windowVisible: Bool) -> Position {
        windowVisible ? position : .start
    }

    /// True when the tour was never finished, or finished in an older version of it.
    public static func needsTour(completedVersion: Int?) -> Bool {
        guard let completedVersion else { return true }
        return completedVersion < currentVersion
    }
}
