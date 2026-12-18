import RocketCore
import Testing

@testable import Rocket

@Test func separateDecisionKeychainAccountsPreserveTheOpenAIKey() {
    #expect(Vault.account(for: .openAI) == "OpenAI Decisions")
    #expect(Vault.account(for: .jev) == "TypeSafe Jev")
    #expect(Vault.account(for: .gemini) == "Gemini Decisions")
    #expect(Vault.account(for: .geminiOAuth) == "Gemini Decisions OAuth")
    #expect(DecisionAPI.jev.displayName.contains("TypeSafe"))
    #expect(DecisionAPI.gemini.displayName == "Gemini Decision 2")
}
