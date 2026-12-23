import Foundation
import GrammarCore

/// The result of Settings › Models › Test.
enum CloudTestState: Equatable {
    case running
    case passed(String)
    case failed(String)
}

/// The DeepSeek balance as Settings and the popover show it.
enum BalanceState: Equatable {
    /// No key, or not asked yet.
    case unknown
    case loading
    case loaded(DeepSeekBalance, at: Date)
    case failed(String)
}
