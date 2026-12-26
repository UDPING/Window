import Foundation

public enum LoginPrompt {
    /// Only answer a plain password challenge. Other challenges (including
    /// passphrases, password changes, and second factors) stay interactive.
    public static func requestsPassword(_ prompt:String, user:String, mode:String?) -> Bool {
        guard mode == nil else { return false }
        let text = prompt.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.contains(where: { $0.isNewline }) else { return false }
        if text.lowercased() == "password:" { return true }
        let pattern = #"^\("# + NSRegularExpression.escapedPattern(for:user) + #"@[^\s()]+\) (?i:password):$"#
        if text.range(of:pattern,options:.regularExpression) != nil { return true }
        return text.hasPrefix(user+"@") && text.hasSuffix("'s password:") &&
            !text.dropLast("'s password:".count).contains(where:{ $0.isWhitespace })
    }
}
