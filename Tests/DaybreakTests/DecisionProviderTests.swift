import DaybreakCore
import Testing

@testable import Daybreak

@Test func separateDecisionKeychainAccountsPreserveTheOpenAIKey() {
    #expect(Vault.account(for: .openAI) == "OpenAI Decisions")
    #expect(Vault.account(for: .jev) != Vault.account(for: .openAI))
    #expect(DecisionAPI.jev.displayName.contains("TypeSafe"))
}
