import Foundation


/// A shell that `init` can write code for.
public enum UserShell: String, CaseIterable, Sendable {
    case zsh, bash, fish

    /// The line that sets previews up, and the file it belongs in.
    public var setupLine: String {
        self == .fish ? "fzf-ql-preview init --fish | source" : "eval \"$(fzf-ql-preview init --\(rawValue))\""
    }

    public var startupFile: String {
        switch self {
        case .zsh: "~/.zshrc"
        // Terminals on a Mac start login shells, and those skip ~/.bashrc.
        case .bash: "~/.bash_profile"
        case .fish: "~/.config/fish/config.fish"
        }
    }

    /// Quotes text so that the shell reads it back unchanged.
    func quote(_ text: String) -> String {
        guard self == .fish else { return ShellInit.quote(text) }
        return "'" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    func export(_ name: String, _ value: String) -> String {
        (self == .fish ? "set -gx \(name) " : "export \(name)=") + quote(value) + "\n"
    }

    /// Adds to a variable, unless that has been done before. When it is empty, it can start with
    /// FZF_DEFAULT_OPTS and some other options.
    func append(_ text: String, to name: String, orStartWith start: String? = nil) -> String {
        var first = ""
        if let start {
            first = self == .fish
                ? "  test -n \"$\(name)\"; or set -gx \(name) \"$FZF_DEFAULT_OPTS \(start)\"\n"
                : "  [[ -n \"${\(name)-}\" ]] || export \(name)=\"${FZF_DEFAULT_OPTS-} \(start)\"\n"
        }
        return self == .fish
            ? """
                if not string match -q '*FZF_QL_PREVIEW_SCRIPT*' -- "$\(name)"
                \(first)  set -gx \(name) "$\(name)"\(quote(text))
                end

                """
            : """
                if [[ "${\(name)-}" != *FZF_QL_PREVIEW_SCRIPT* ]]; then
                \(first)  export \(name)="${\(name)-}"\(quote(text))
                fi

                """
    }
}
