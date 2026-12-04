import Foundation
import HunchCore

/// One-time update when the built-in categories got a separate tone and notes (crunch jobs 77, 108): a saved category
/// whose notes are still exactly the old built-in text never had them edited, so it takes the preset's tone and notes
/// as they are now. Any other text, edited by even one character, is the user's own and stays; other saved settings
/// stay too. Saved category settings replace the preset completely, so without this an unedited old text would stay
/// forever. Ships with the new presets so everyone who updates gets it.
public enum PresetTextRefresh {
    public static let id = "presetTexts1"

    /// The notes every install got before the tone/notes split (the built-in texts, word for word, by category).
    /// Terminals copied AI's.
    public static let oldNotes: [String: String] = [
        CategoryNames.ai: oldAI,
        CategoryNames.terminals: oldAI,
        CategoryNames.work: "Here I\u{2019}m writing to coworkers, clients and business contacts. I write complete sentences with proper capitals and punctuation, clear and well organized, and I keep it brief. My tone is courteous, confident and approachable, more formal with clients and a bit lighter with close colleagues. I stick to what matters and say clearly what happens next.",
        CategoryNames.chats: "here i\u{2019}m texting friends. i keep it short and casual, mostly lowercase, with contractions and abbreviations like lol, idk, tbh, and the odd emoji. i match their energy and show i\u{2019}m actually listening. i use commas sparingly and a question mark only on real questions, otherwise no punctuation, not even at the end",
    ]
    static let oldAI = "Here I\u{2019}m writing prompts for an AI model, in my own words. I say exactly what I want done, give the background it needs, and spell out the requirements and what the result should look like. For bigger tasks I lay out the steps in order and mention edge cases up front. I get straight to the point, with no greeting, small talk or thank-yous."

    public static func migrate(_ patches: inout [PolicyKey: AppPolicyPatch]) {
        for (name, old) in oldNotes {
            guard let key = CategoryPresets.savedKey(named: name, in: patches), var patch = patches[key],
                  patch.customInstructions == old, let preset = CategoryPresets.preset(named: name) else { continue }
            patch.customInstructions = preset.customInstructions
            if (patch.tone ?? "").isEmpty { patch.tone = preset.tone }
            patches[key] = patch
        }
    }
}
