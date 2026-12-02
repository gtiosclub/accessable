import Foundation
import Observation

/// Owner: User Interaction (3.4). Onboarding: account role → settings → tutorial → done. A volunteer is done once
/// the role is chosen, and fills in their profile on the Profile tab.
@MainActor
@Observable
final class OnboardingViewModel {
    enum Step: Hashable {
        case accountRole
        case settings
        case tutorial
        case complete
    }

    private(set) var step: Step
    private(set) var accountRole: UserRole = .caller

    /// What a new account is saved with until the user edits their profile: the store requires a name and a language.
    static let defaultLanguages = ["English"]
    var defaultDisplayName: String { accountRole.title }

    init(includesAccount: Bool = true) { step = includesAccount ? .accountRole : .settings }

    func chooseAccountRole(_ role: UserRole) {
        accountRole = role
        if role == .caller { step = .settings }
    }

    static let safetyDisclosure =
        "AccessAble is a mobility aid. It does not replace a white cane, guide dog, or your own judgement, " +
        "and it never tells you when it is safe to cross a street."

    func finishSettings() {
        step = .tutorial
    }

    func finishTutorial() {
        step = .complete
    }

    func repeatTutorial() {
        step = .tutorial
    }
}
