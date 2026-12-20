import Foundation

public enum ScreenPrompt: Equatable {
    case permission(summary: String, approve: KeyInput, deny: KeyInput)
    case question(String)
    case none
}

public enum KeyInput: Equatable {
    case enter
    case text(String)
    case escape
}

public enum ScreenClassifier {
    private struct Choice {
        let label: String
        let highlighted: Bool
        let number: String?
        let shortcut: KeyInput?

        init(_ line: String) {
            let marker = line.first.map { ">❯›▌▶".contains($0) } == true
            let text = marker ? String(line.dropFirst()).trimmed : line
            let prefix = text.prefix(while: \.isNumber)
            if !prefix.isEmpty, text.dropFirst(prefix.count).hasPrefix(".") {
                number = String(prefix)
                label = String(text.dropFirst(prefix.count + 1)).trimmed.lowercased()
            } else {
                number = nil
                label = text.lowercased()
            }
            highlighted = marker
            if let match = label.range(of: #"\((esc(?:ape)?|[a-z0-9])\)\s*$"#, options: .regularExpression) {
                let key = String(label[match]).trimmed.dropFirst().dropLast()
                shortcut = key == "esc" || key == "escape" ? .escape : .text(String(key))
            } else {
                shortcut = nil
            }
        }

        var isAllow: Bool {
            let oneTime = matches(#"^(yes|allow|accept|approve|run|continue|proceed)\b"#)
            let persistent = matches(#"\b(always|all|session|remember|auto.accept|don't ask|do not ask|never ask)\b"#)
            return oneTime && !persistent
        }

        var isDeny: Bool {
            matches(#"^(no|deny|reject|cancel|skip|decline)\b"#)
        }

        private func matches(_ pattern: String) -> Bool {
            label.range(of: pattern, options: .regularExpression) != nil
        }
    }

    public static func classify(_ screen: String) -> ScreenPrompt {
        // Terminal captures may contain ANSI styling and blank lines around prompts.
        let plain = screen.replacingOccurrences(
            of: "\u{001B}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression
        )
        let lines = plain.components(separatedBy: .newlines).map(\.trimmed).filter { !$0.isEmpty }
        guard let index = lines.lastIndex(where: { $0.contains("?") && !isStyledContent($0) }),
              let end = lines[index].firstIndex(of: "?")
        else { return .none }

        let question = String(lines[index][...end])
        let wording = question.lowercased()
        let following = lines.dropFirst(index + 1)
        // A command preview can sit between the question and menu.
        let menu = following.drop(while: { $0.hasPrefix("$ ") })
        let choices = menu.map(Choice.init)
        let allow = choices.first(where: \.isAllow)
        let deny = choices.first(where: \.isDeny)
        let hasMenu = choices.contains { $0.highlighted || $0.number != nil } || (allow != nil && deny != nil)
        let hotkeyText = ([String(lines[index][lines[index].index(after: end)...])] + Array(menu.prefix(1)))
            .joined(separator: " ").lowercased()
        let inlineKeys = hotkeyText.range(
            of: #"\(y\)es\s*/\s*\(n\)o|\[y\].*\[n\]"#, options: .regularExpression
        ) != nil

        guard hasMenu || inlineKeys else { return .none }
        // Plans and ordinary questions require a person to choose an answer.
        guard wording.range(of: #"\bplan\b"#, options: .regularExpression) == nil else {
            return .question(question)
        }

        let preceding = lines.prefix(index)
        let box = preceding.reversed().drop(while: { $0.hasPrefix("╰") }).prefix(while: { $0.hasPrefix("│") })
        let boxLines = box.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "│ ")).trimmed }
        let boxedPreview = boxLines.count >= 2 ? boxLines.first : nil
        let shellPreview = following.first.flatMap { $0.hasPrefix("$ ") ? String($0.dropFirst(2)) : nil }

        let permissionWording = wording.range(
            of: #"\b(allow|authorize|execute|approve|run|write|apply)\b|\bmake this edit\b"#,
            options: .regularExpression
        ) != nil
        let boxedPermission = boxedPreview != nil && wording.contains("proceed")
        guard permissionWording || boxedPermission else { return .question(question) }

        // Prefer a command or file preview when the terminal displays one.
        let inlinePreview = preceding.last.flatMap { line in
            inlineKeys && !isStyledContent(line) && !line.contains("?") ? line : nil
        }
        let summary = shellPreview ?? boxedPreview ?? inlinePreview ?? question
        if inlineKeys {
            return .permission(summary: summary, approve: .text("y"), deny: .text("n"))
        }

        // Enter activates the selected choice. For other choices require a visible
        // hotkey or number before offering approval. Escape dismisses unkeyed menus.
        guard let allow,
              let approve = allow.highlighted ? .enter : allow.shortcut ?? allow.number.map(KeyInput.text)
        else { return .question(question) }

        let reject = deny?.shortcut ?? deny?.number.map(KeyInput.text) ?? .escape
        return .permission(summary: summary, approve: approve, deny: reject)
    }

    private static func isStyledContent(_ line: String) -> Bool {
        line.hasPrefix("│") || line.hasPrefix("$ ")
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
