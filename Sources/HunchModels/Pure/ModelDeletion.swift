import Foundation
import HunchCore

/// Deleting a model from Settings → Performance & Models (crunch job 50): which files go to the Trash,
/// what takes the place of a model in use, and when Delete isn't offered.
public enum ModelDeletion {
    /// An installed model the Language Model could fall back to.
    public struct Candidate: Equatable, Sendable {
        public var id: ModelEntryID
        public var byteSize: Int64
        public var usable: Bool
        public var isRecommended: Bool
        public init(id: ModelEntryID, byteSize: Int64, usable: Bool = true, isRecommended: Bool = false) {
            self.id = id
            self.byteSize = byteSize
            self.usable = usable
            self.isRecommended = isRecommended
        }
    }

    /// What deleting a model changes besides the file.
    public struct Plan: Equatable, Sendable {
        /// The new Language Model when the deleted one was it (nil: unchanged).
        public var languageModel: ModelEntryID?
        /// The writing model was the deleted one: the new one, or nil with `writingModelOff`.
        public var writingModel: ModelEntryID?
        /// The deleted model was the separate writing model and nothing else can take its place:
        /// Write for me goes back to the Language Model.
        public var writingModelOff = false
        /// Dynamic Power Mode's Efficiency pick was the deleted model: back to Automatic (smallest).
        public var efficiencyToAutomatic = false
        public init(languageModel: ModelEntryID? = nil, writingModel: ModelEntryID? = nil, writingModelOff: Bool = false,
                    efficiencyToAutomatic: Bool = false) {
            self.languageModel = languageModel
            self.writingModel = writingModel
            self.writingModelOff = writingModelOff
            self.efficiencyToAutomatic = efficiencyToAutomatic
        }
    }

    public enum Decision: Equatable, Sendable {
        case allowed(Plan)
        /// Delete isn't offered; the reason is shown instead (dialog text / help).
        case blocked(String)
    }

    /// The model that takes the place of `deleted`: the recommended one if installed, else the largest
    /// other usable model. nil when there is none.
    public static func fallback(deleting deleted: ModelEntryID, among installed: [Candidate]) -> ModelEntryID? {
        let others = installed.filter { $0.id != deleted && $0.usable }
        if let pick = others.first(where: \.isRecommended) { return pick.id }
        return others.max { a, b in
            a.byteSize != b.byteSize ? a.byteSize < b.byteSize : a.id.relativePath > b.id.relativePath
        }?.id
    }

    /// Whether `deleted` can go, and what replaces it where it's in use. The Language Model can't be
    /// deleted while it's the only usable model (suggestions would stop); everything else can.
    /// `languageModel`: the model actually in use (the app's pick when none is chosen), nil with an endpoint.
    /// `installed`: every usable Language Model choice; `writingCandidates`: instruct models only (Write for
    /// me shouldn't land on a base model), `installed` when nil.
    public static func decide(deleting deleted: ModelEntryID, languageModel: ModelEntryID?, writingModel: ModelEntryID?,
                              usesWritingModel: Bool, efficiencyModel: String?, installed: [Candidate],
                              writingCandidates: [Candidate]? = nil) -> Decision {
        var plan = Plan()
        let next = fallback(deleting: deleted, among: installed)
        let nextWriting = fallback(deleting: deleted, among: writingCandidates ?? installed)
        if languageModel == deleted {
            guard let next else {
                return .blocked("This is your only Language Model. Download or add another one first, then delete this one.")
            }
            plan.languageModel = next
        }
        if writingModel == deleted {
            if usesWritingModel, let nextWriting {
                plan.writingModel = nextWriting
            } else {
                plan.writingModelOff = usesWritingModel
            }
        }
        if efficiencyModel == deleted.relativePath { plan.efficiencyToAutomatic = true }
        return .allowed(plan)
    }

    /// The files that go to the Trash with `fileName`: itself, and for a split model the other parts of
    /// its set found among `siblings` (the names in its folder).
    public static func files(for fileName: String, siblings: [String]) -> [String] {
        guard let split = SplitName(fileName: fileName) else { return [fileName] }
        let parts = siblings.filter { name in
            guard let n = SplitName(fileName: name) else { return false }
            return n.base.lowercased() == split.base.lowercased() && n.total == split.total
        }
        return ([fileName] + parts.filter { $0 != fileName }).sorted()
    }
}

/// The items of Dynamic Power Mode's Language Model and Speech to Text pickers (crunch job 50), in order:
/// installed models, Hunch's recommended models not installed yet (each starts its download), then
/// "Add Model File…" and "Download from Hugging Face…".
public enum DynamicPickerItems {
    public enum Item: Equatable, Sendable {
        case installed(String)
        /// A catalog model to download; `progress` while it's downloading (0…1).
        case download(fileName: String, progress: Double?)
        case addFile
        case huggingFace
    }

    /// `installed`: picker tags, already in display order. `recommended`: catalog file names in display
    /// order with their download progress (nil = not downloading); installed ones are skipped.
    /// `huggingFace` is false for speech (Hugging Face search lists language models only).
    public static func items(installed: [String], recommended: [(fileName: String, progress: Double?)],
                             canAddFiles: Bool, huggingFace: Bool = true) -> [Item] {
        let have = Set(installed)
        var out = installed.map(Item.installed)
        out += recommended.filter { !have.contains($0.fileName) }.map { Item.download(fileName: $0.fileName, progress: $0.progress) }
        if canAddFiles {
            out.append(.addFile)
            if huggingFace { out.append(.huggingFace) }
        }
        return out
    }
}
