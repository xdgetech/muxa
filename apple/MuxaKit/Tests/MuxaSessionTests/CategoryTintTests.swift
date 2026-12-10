import MuxaSession
import Testing

@Suite struct CategoryTintTests {
    /// Android's `CategoryTintTest` expects the same tokens for these labels.
    @Test func aLabelHasTheSameTintOnEveryPlatform() {
        #expect(CategoryTint.token(for: "News") == .needsYou)
        #expect(CategoryTint.token(for: "Work") == .textMid)
        #expect(CategoryTint.token(for: "Chief of Staff") == .decide)
    }

    @Test func noLabelGetsFailureRed() {
        #expect(!CategoryTint.tokens.contains(.failure))
    }
}
