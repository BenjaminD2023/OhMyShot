import Foundation

enum FormulaMathML {
    static func convert(_ latex: String) -> String? {
        guard latex.utf8.count <= 8192 else { return nil }
        var text = latex.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        for (start, end) in [("$$", "$$"), ("$", "$"), (#"\("#, #"\)"#), (#"\["#, #"\]"#)] {
            if text.hasPrefix(start), text.hasSuffix(end), text.count >= start.count + end.count {
                text = text.dropFirst(start.count).dropLast(end.count)
                break
            }
        }
        var parser = Parser(input: text)
        guard let expression = parser.row(depth: .root) else { return nil }
        return #"<math xmlns="http://www.w3.org/1998/Math/MathML">"# + expression + "</math>"
    }

    private struct Parser {
        var input: Substring

        mutating func row(endingAt end: Character? = nil, depth: Depth) -> String? {
            guard depth.allowsParsing else { return nil }
            var nodes = [String]()
            while let next = peek(), next != end {
                guard let node = scriptedAtom(depth: depth) else { return nil }
                nodes.append(node)
            }
            if let end, input.first != end { return nil }
            if end != nil { input.removeFirst() }
            guard !nodes.isEmpty else { return nil }
            return nodes.count == 1 ? nodes[0] : "<mrow>" + nodes.joined() + "</mrow>"
        }

        struct Depth {
            static let root = Depth(remaining: 48)
            private let remaining: Int

            var allowsParsing: Bool { remaining > 0 }
            var nested: Depth { Depth(remaining: remaining - 1) }
        }

        private struct Scripts {
            var sub: String?
            var sup: String?

            func applying(to base: String) -> String {
                switch (sub, sup) {
                case (let sub?, let sup?): "<msubsup>\(base)\(sub)\(sup)</msubsup>"
                case (let sub?, nil): "<msub>\(base)\(sub)</msub>"
                case (nil, let sup?): "<msup>\(base)\(sup)</msup>"
                case (nil, nil): base
                }
            }
        }

        private mutating func scriptedAtom(depth: Depth) -> String? {
            guard let base = atom(depth: depth, single: false) else { return nil }
            var scripts = Scripts()
            while let marker = peek(), marker == "^" || marker == "_" {
                input.removeFirst()
                guard let argument = atom(depth: depth.nested, single: true) else { return nil }
                switch marker {
                case "^" where scripts.sup == nil: scripts.sup = argument
                case "_" where scripts.sub == nil: scripts.sub = argument
                default: return nil
                }
            }
            return scripts.applying(to: base)
        }

        private mutating func peek() -> Character? {
            while input.first?.isWhitespace == true { input.removeFirst() }
            return input.first
        }

        private mutating func atom(depth: Depth, single: Bool) -> String? {
            guard depth.allowsParsing, let character = peek() else { return nil }
            input.removeFirst()
            switch character {
            case "{": return row(endingAt: "}", depth: depth.nested)
            case "\\": return command(depth: depth.nested)
            case _ where character.isNumber: return number(startingWith: character, single: single)
            case _ where character.isLetter: return "<mi>\(character)</mi>"
            case _ where "+-=<>/()[]|,.!:;×⋅±≤≥≠∞".contains(character):
                return "<mo>\(Self.escape(String(character)))</mo>"
            default: return nil
            }
        }

        private mutating func number(startingWith digit: Character, single: Bool) -> String {
            var value = String(digit)
            if !single {
                value += takeDigits()
                if input.first == ".", input.dropFirst().first?.isNumber == true {
                    input.removeFirst()
                    value += "." + takeDigits()
                }
            }
            return "<mn>\(value)</mn>"
        }

        private mutating func takeDigits() -> Substring {
            let digits = input.prefix(while: \.isNumber)
            input = input.dropFirst(digits.count)
            return digits
        }

        private mutating func command(depth: Depth) -> String? {
            let name = input.prefix { $0.isASCII && $0.isLetter }
            input = input.dropFirst(name.count)
            switch name {
            case "frac", "tfrac", "dfrac": return fraction(depth: depth)
            case "sqrt": return root(depth: depth)
            case "mathrm", "operatorname", "text": return textCommand(name)
            default: return symbol(name)
            }
        }

        private mutating func fraction(depth: Depth) -> String? {
            guard let top = atom(depth: depth, single: true), let bottom = atom(depth: depth, single: true) else { return nil }
            return "<mfrac>\(top)\(bottom)</mfrac>"
        }

        private mutating func root(depth: Depth) -> String? {
            if peek() == "[" {
                input.removeFirst()
                guard let index = row(endingAt: "]", depth: depth), let body = atom(depth: depth, single: true) else { return nil }
                return "<mroot>\(body)\(index)</mroot>"
            }
            guard let body = atom(depth: depth, single: true) else { return nil }
            return "<msqrt>\(body)</msqrt>"
        }

        private mutating func textCommand(_ name: Substring) -> String? {
            guard peek() == "{" else { return nil }
            input.removeFirst()
            let text = input.prefix { $0 != "}" && $0 != "{" && $0 != "\\" && !$0.isNewline }
            input = input.dropFirst(text.count)
            guard input.first == "}", !text.isEmpty,
                  text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            input.removeFirst()
            let value = Self.escape(String(text))
            return name == "text" ? "<mtext>\(value)</mtext>" : "<mi mathvariant=\"normal\">\(value)</mi>"
        }

        private mutating func symbol(_ name: Substring) -> String? {
            switch name {
            case "left", "right":
                guard let delimiter = peek(), "()[]|".contains(delimiter) else { return nil }
                input.removeFirst()
                return "<mo stretchy=\"true\">\(delimiter)</mo>"
            case "sin", "cos", "tan", "log", "ln", "lim", "exp", "min", "max":
                return "<mi>\(name)</mi>"
            case "":
                guard let escaped = input.first, "{}%$#&_".contains(escaped) else { return nil }
                input.removeFirst()
                return "<mo>\(Self.escape(String(escaped)))</mo>"
            default:
                if let letter = Self.letters[String(name)] { return "<mi>\(letter)</mi>" }
                if let symbol = Self.operators[String(name)] { return "<mo>\(symbol)</mo>" }
                return nil
            }
        }

        private static func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }

        private static let letters = [
            "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε",
            "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ",
            "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ", "upsilon": "υ",
            "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ",
            "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ",
            "Psi": "Ψ", "Omega": "Ω"
        ]
        private static let operators = [
            "times": "×", "cdot": "⋅", "div": "÷", "pm": "±", "mp": "∓", "le": "≤", "leq": "≤", "ge": "≥",
            "geq": "≥", "ne": "≠", "neq": "≠", "approx": "≈", "equiv": "≡", "infty": "∞", "sum": "∑",
            "prod": "∏", "int": "∫", "partial": "∂", "nabla": "∇", "to": "→", "rightarrow": "→",
            "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "cup": "∪", "cap": "∩", "ldots": "…"
        ]
    }
}
