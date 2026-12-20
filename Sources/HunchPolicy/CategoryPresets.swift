import Foundation
import HunchCore

/// The settings the built-in categories (AI, Work, Chats, Terminals, Browsers, Private) start with. The user can edit
/// them; an edited category is saved as its own patch (`PolicyKey.category`), which then replaces
/// the preset completely. Removing that patch restores the preset.
public enum CategoryPresets {
    public static let table: [String: AppPolicyPatch] = {
        var ai = AppPolicyPatch()
        // Tone and notes are drafts for the user (job 77): the tone says how it sounds, the notes what it's for.
        ai.tone = "Plain and direct: I get straight to the point, with no greeting, small talk or thank-yous."
        ai.customInstructions = "Here I\u{2019}m writing prompts for an AI model, in my own words. I say exactly what I want done, give the background it needs, and spell out the requirements and what the result should look like. For bigger tasks I lay out the steps in order and mention edge cases up front."
        ai.writeShape = .aiPrompt
        ai.emojiSearchEnabled = false
        ai.emoticonEmojiEnabled = false
        ai.personalInfoAllowed = false
        ai.length = .long
        // Prompts are written out in full: shorthand gets corrected here.
        ai.leavesChatShorthand = false

        var work = AppPolicyPatch()
        // Neutral drafts (crunch job 108): no "brief" (length is its own setting), no assumption about who reads it.
        work.tone = "Clear and professional: complete sentences with proper capitals and punctuation, courteous and confident."
        work.customInstructions = "Here I\u{2019}m mostly writing for work."
        work.writeShape = .email
        work.emojiSearchEnabled = false
        work.emoticonEmojiEnabled = false
        work.length = .long
        work.leavesChatShorthand = false

        var chats = AppPolicyPatch()
        // Chats: each conversation's tone is matched (`ThreadTone`). This neutral tone is for conversations with
        // no clear tone (crunch job 108): it assumes nothing about who the other side is (friends, coworkers,
        // family), only how a chat reply reads. Draft wording for the user.
        chats.tone = neutralChatsTone
        // "id", "ofc", "tbh", "rn" are left as typed; other slips are fixed as you type.
        chats.leavesChatShorthand = true
        // Chat typing is loose on purpose: no apostrophe, spacing or full-stop fixes.
        chats.fixesPunctuation = false
        // Chat apps are casual: "i", "monday", "iphone" stay as typed.
        chats.autoCapitalizationAllowed = false
        // Casual chat isn't checked for their/there, your/you're (a formal-apps fix).
        chats.fixConfusedWordsAllowed = false

        // Terminals: no shell command suggestions and no autocorrect (the user's rule, 2026-11-28). What's
        // left to write in a terminal is mostly agent prompts (Claude Code, Codex), so they get the AI
        // prompt settings Terminal had on a new install before this category existed.
        var terminals = AppPolicyPatch()
        terminals.shellCommandMode = .never
        terminals.autocorrectEnabled = false
        terminals.tone = ai.tone
        terminals.customInstructions = ai.customInstructions
        terminals.writeShape = .aiPrompt
        terminals.emojiSearchEnabled = false
        terminals.macrosEnabled = false
        terminals.emoticonEmojiEnabled = false
        terminals.personalInfoAllowed = false
        terminals.length = .long

        // Browsers (the user's rule, 2026-12-18): sites Hunch doesn't know follow their browser, so
        // they start without screen context, learning or personal info. A site in a category of its
        // own (automatic or the user's) takes that category instead.
        var browsers = AppPolicyPatch()
        browsers.screenContextAllowed = false
        browsers.learningAllowed = false
        browsers.personalInfoAllowed = false

        var personal = AppPolicyPatch()
        personal.learningAllowed = false
        personal.screenContextAllowed = false
        personal.personalInfoAllowed = false
        personal.emojiSearchEnabled = false
        personal.emoticonEmojiEnabled = false
        // Nothing is changed behind the user's back here: fixes wait for Tab.
        personal.fixAutomaticallyAllowed = false

        return [CategoryNames.ai: ai, CategoryNames.work: work, CategoryNames.chats: chats,
                CategoryNames.terminals: terminals, CategoryNames.browsers: browsers,
                CategoryNames.private: personal]
    }()

    /// The Chats tone when no conversation tone is read (crunch job 108, draft wording).
    public static let neutralChatsTone = "Friendly and natural: I match their energy and show I\u{2019}m actually listening. I use commas sparingly and a question mark only on real questions, otherwise no punctuation, not even at the end."

    /// The preset settings for a name (case-insensitive), nil for a user-made category.
    public static func preset(named name: String) -> AppPolicyPatch? {
        CategoryNames.preset(name).flatMap { table[$0] }
    }

    /// A category's settings now: the user's saved patch for it, else its preset.
    public static func patch(named name: String, in user: [PolicyKey: AppPolicyPatch]) -> AppPolicyPatch? {
        if let saved = savedKey(named: name, in: user) { return user[saved] }
        return preset(named: name)
    }

    /// The saved key of a category, matched case-insensitively.
    public static func savedKey(named name: String, in user: [PolicyKey: AppPolicyPatch]) -> PolicyKey? {
        if user[.category(name: name)] != nil { return .category(name: name) }
        return user.keys.first {
            if case .category(let n) = $0 { AppCategories.same(n, name) } else { false }
        }
    }

    /// Every category: the presets, the ones the user saved settings for, and the ones in use.
    public static func allNames(_ user: [PolicyKey: AppPolicyPatch], used: [String]) -> [String] {
        var names = CategoryNames.presets
        func add(_ n: String) {
            guard let n = AppCategories.clean(n), !names.contains(where: { AppCategories.same($0, n) }) else { return }
            names.append(n)
        }
        for key in user.keys { if case .category(let n) = key { add(n) } }
        used.forEach(add)
        let own = names.dropFirst(CategoryNames.presets.count)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return CategoryNames.presets + own
    }
}
