import Testing
@testable import Base

/// A space icon is an SF Symbol name or one emoji, in the same string.
struct SpaceIconTests {
    @Test func emojiAreToldApartFromSymbolNames() {
        for emoji in ["🚀", "👨‍💻", "🇱🇧", "❤️", "👍🏽", "1️⃣"] {
            #expect(SpaceIcon.isEmoji(emoji), "\(emoji)")
        }
        for symbol in ["circle.fill", "house.fill", "chevron.left.forwardslash.chevron.right", "1", "#", "a", "", "🚀🚀", "é"] {
            #expect(!SpaceIcon.isEmoji(symbol), "\(symbol)")
        }
    }

    @Test func theLastEmojiTypedIsTheOneKept() {
        #expect(SpaceIcon.emoji(in: "🚀") == "🚀")
        #expect(SpaceIcon.emoji(in: "🚀🎸") == "🎸")
        #expect(SpaceIcon.emoji(in: "work 💼") == "💼")
        #expect(SpaceIcon.emoji(in: "👨‍💻") == "👨‍💻")
        #expect(SpaceIcon.emoji(in: "hello") == nil)
        #expect(SpaceIcon.emoji(in: "") == nil)
    }

    @Test func spacesWithAnEmojiIconSaveAndLoad() throws {
        let store = TestSupport.makeStore()
        store.updateSpace(store.activeSpace) { $0.icon = "🎸" }
        #expect(store.activeSpace.record.icon == "🎸")
    }
}
