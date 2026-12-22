import Foundation

/// Hides anything that might be a credential. It prefers hiding too much.
public enum Secrets {
    public static let hidden = "••••••"

    /// Flags whose next argument is a credential.
    private nonisolated(unsafe) static let secretFlag =
        /(?i)-+[\w\-]*(?:token|secret|pass|pwd|key|pat|auth|cred|cookie|bearer|session|signature)[\w\-]*/
    /// A header with a sensitive name: everything after the colon, up to a closing quote.
    private nonisolated(unsafe) static let header =
        /(?i)([\w\-]*(?:token|secret|pass|key|auth|cred|cookie|session|signature)[\w\-]*:\s+)[^"']+/
    private nonisolated(unsafe) static let knownKey =
        /(?:sk|pk|rk)[-_][-_A-Za-z0-9]{8,}|gh[pousr]_[A-Za-z0-9]{8,}|github_pat_\w{8,}|glpat-[-\w]{8,}|xox[a-z]-[-\w]{8,}|ph[xc]_\w{8,}|AKIA[A-Z0-9]{8,}|AIza[-\w]{8,}|eyJ[-\w.]{12,}/

    public static func mask(arguments: [String]) -> [String] {
        var hideNext = false
        return arguments.map { argument in
            if hideNext { hideNext = false; return hidden }
            hideNext = argument.wholeMatch(of: secretFlag) != nil
            return mask(argument)
        }
    }

    public static func mask(_ text: String) -> String {
        let text = text.replacing(header) { "\($0.1)\(hidden)" }
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard words.count > 1 else { return maskWord(text) }
        var hideNext = false
        return words.map { word in
            if hideNext, !word.isEmpty { hideNext = false; return hidden }
            if word.wholeMatch(of: secretFlag) != nil { hideNext = true }
            return maskWord(word)
        }
        .joined(separator: " ")
    }

    private static func maskWord(_ word: String) -> String {
        // Any NAME=value, --flag=value or ?query=value: names can't be trusted to reveal which ones matter.
        let word = word.replacing(/([\w.\-\]\[]+=)[^\s&"']+/) { "\($0.1)\(hidden)" }
            .replacing(/(\w+:\/\/)[^\/\s@]+@/) { "\($0.1)\(hidden)@" }
            .replacing(knownKey, with: hidden)
        guard word.contains("://") else { return looksOpaque(word) ? hidden : word }
        return word.split(separator: "/", omittingEmptySubsequences: false)
            .map { looksOpaque(String($0)) ? hidden : String($0) }
            .joined(separator: "/")
    }

    /// A long run of letters and digits.
    private static func looksOpaque(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9_\-]{24,}/) != nil
            && text.contains(where: \.isNumber) && text.contains(where: \.isLetter)
    }
}
