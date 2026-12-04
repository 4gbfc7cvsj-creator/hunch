import Testing
@testable import HunchCore

struct ThreadToneCacheTests {
    let casual = "Them: lol yeah\nMe: omg haha same 😂"
    let casualThenFormal = "Them: lol yeah\nMe: omg haha same 😂\nThem: Dear Alex, please find the contract attached.\nMe: Thank you for sending it. I would like to review it with my lawyer before Friday.\nMe: Kind regards, I will respond at your earliest convenience."

    @Test func keepsToneWhileMessagesStayTheSame() {
        var cache = ThreadToneCache()
        #expect(cache.tone(key: "k", screen: casual, surface: .chat, writerName: nil) == .casual)
        // Same message count, even if the excerpt reads differently: kept.
        #expect(cache.tone(key: "k", screen: "Them: Good afternoon.\nMe: Good afternoon.", surface: .chat,
                           writerName: nil) == .casual)
    }

    @Test func readsAgainWhenNewMessagesArrive() {
        var cache = ThreadToneCache()
        #expect(cache.tone(key: "k", screen: casual, surface: .chat, writerName: nil) == .casual)
        #expect(ThreadTone.of(screen: casualThenFormal, surface: .chat, writerName: nil) == .formal)
        #expect(cache.tone(key: "k", screen: casualThenFormal, surface: .chat, writerName: nil) == .formal)
    }

    @Test func unclearOrMissingScreenKeepsLastTone() {
        var cache = ThreadToneCache()
        #expect(cache.tone(key: "k", screen: casual, surface: .chat, writerName: nil) == .casual)
        #expect(cache.tone(key: "k", screen: nil, surface: .chat, writerName: nil) == .casual)
        #expect(cache.tone(key: "k", screen: "Them: The meeting moved.\nMe: Thanks.\nThem: Room 4.", surface: .chat,
                           writerName: nil) == .casual)
    }

    @Test func conversationsAreSeparate() {
        var cache = ThreadToneCache()
        #expect(cache.tone(key: "a", screen: casual, surface: .chat, writerName: nil) == .casual)
        #expect(cache.tone(key: "b", screen: nil, surface: .chat, writerName: nil) == nil)
    }

    // MARK: How the answer was reached (job 107)

    @Test func reportsReadNowWithSignals() {
        var cache = ThreadToneCache()
        let r = cache.reading(key: "k", screen: casual, surface: .chat, writerName: nil)
        #expect(r.tone == .casual)
        guard case .readNow(let n, let signals) = r.source else { Issue.record("\(r.source)"); return }
        #expect(n == 2)
        #expect(signals.contains { $0.hasPrefix("slang:") })
        #expect(signals.contains("emoji"))
        #expect(signals.count <= ThreadToneCache.signalLimit)
        #expect(!signals.contains { $0.hasPrefix("formal") })
        let line = r.consoleLine(style: nil, placeTone: nil, category: nil)
        #expect(line.hasPrefix("Casual (read from this conversation: 2 messages; "))
    }

    @Test func reportsRemembered() {
        var cache = ThreadToneCache()
        _ = cache.reading(key: "k", screen: casual, surface: .chat, writerName: nil)
        let r = cache.reading(key: "k", screen: casual, surface: .chat, writerName: nil)
        #expect(r == ThreadToneReading(tone: .casual, source: .remembered(readAt: 2, messages: 2)))
        #expect(r.consoleLine(style: nil, placeTone: nil, category: nil)
                == "Casual (remembered for this conversation, read at 2 messages; no new messages since)")
    }

    @Test func reportsUnclearKeptThenRemembered() {
        var cache = ThreadToneCache()
        _ = cache.reading(key: "k", screen: casual, surface: .chat, writerName: nil)
        let unclear = "Them: The meeting moved.\nMe: Thanks.\nThem: Room 4."
        let r = cache.reading(key: "k", screen: unclear, surface: .chat, writerName: nil)
        #expect(r == ThreadToneReading(tone: .casual, source: .unclearKeptRemembered(readAt: 2, messages: 3)))
        // Same screen again: still the kept tone, not re-scored.
        #expect(cache.reading(key: "k", screen: unclear, surface: .chat, writerName: nil).source
                == .unclearKeptRemembered(readAt: 2, messages: 3))
        #expect(r.consoleLine(style: nil, placeTone: nil, category: nil)
                == "Casual (no clear tone in the 3 messages on screen now; kept the tone read at 2 messages)")
    }

    @Test func reportsCategoryDefault() {
        var cache = ThreadToneCache()
        let r = cache.reading(key: "k", screen: "Them: The meeting moved.\nMe: Thanks.\nThem: Room 4.",
                              surface: .chat, writerName: nil)
        #expect(r == ThreadToneReading(tone: nil, source: .unclear(messages: 3)))
        #expect(r.consoleLine(style: nil, placeTone: "Clear and professional", category: "Work")
                == "default tone (Work category): \"Clear and professional\" (no clear tone in the 3 messages on screen)")
        let none = cache.reading(key: "x", screen: nil, surface: .chat, writerName: nil)
        #expect(none.consoleLine(style: nil, placeTone: nil, category: nil)
                == "no tone note (this app or site sets none) (no conversation read on screen)")
        let doc = cache.reading(key: "d", screen: casual, surface: .document, writerName: nil)
        #expect(doc == ThreadToneReading(tone: nil, source: .notAThread(rememberedAt: nil)))
    }

    @Test func styleOverridesInTheLine() {
        var cache = ThreadToneCache()
        let r = cache.reading(key: "k", screen: casual, surface: .chat, writerName: nil)
        #expect(r.consoleLine(style: "Formal", placeTone: nil, category: nil)
                .hasPrefix("Formal style picked with the style keys; it replaces the tone note. Without it: Casual ("))
    }

    @Test func formalSignalsName() {
        let signals = ThreadTone.signals("Dear Ms. Lee,\nPlease find the contract attached. I would like to review it before Friday.\nKind regards,\nAlex")
        #expect(signals.contains("formal opener: dear"))
        #expect(signals.contains { $0.hasPrefix("formal: ") })
        #expect(signals.contains("formal sign-off"))
        // Signal labels only: no other words from the message.
        #expect(!signals.joined().contains("contract"))
    }
}

