import Foundation

/// Route requests that can be fulfilled with Bibbles' own canvas before any
/// screen-control planner runs. The screen remains untrusted context and is only
/// inspected for requests that explicitly refer to visible content.
enum IllustrationIntent: Equatable {
    case create, revise, basic, annotation, clear, undo, none

    static func classify(_ request: String, hasIllustration: Bool = false) -> Self {
        var text = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^(?:(?:hey )?bibbles[, ]+)?(?:(?:can|could|would|will) you )?(?:please )?"#,
                                         with: "", options: .regularExpression)
        func matches(_ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }

        if matches(#"^(?:undo (?:the )?(?:last )?|remove the last |erase the last )(?:drawing|sketch|diagram|annotation|doodle)s?(?: please)?$"#) { return .undo }
        if matches(#"^(?:clear|erase|remove|wipe|hide|take away|get rid of) (?:all |the |my )?(?:drawings?|sketch(?:es)?|diagrams?|annotations?|doodles?)(?: please)?$"#) { return .clear }
        if hasIllustration, matches(#"^(?:clear|erase|remove|hide|undo) (?:it|that|this)(?: please)?$"#) { return text.hasPrefix("undo") ? .undo : .clear }

        // Requests to manipulate a document or point out something visible must
        // still use the existing grounded route. Avoid treating "draw ... to
        // explain" as a pointer annotation.
        let contextText = text.replacingOccurrences(of: #"\bon (?:my |the |this )?screen\b"#, with: "", options: .regularExpression)
        let refersToScreen = contextText.range(of: #"\b(?:this|that|the current|visible|selected|existing) (?:screen|window|page|chart|graph|image|picture|photo|text|button|control|menu|field|icon|app|document|diagram|line|shape)\b"#, options: .regularExpression) != nil
        let inAnotherApp = matches(#"\b(?:in|into|using) (?:my |the |a )?(?:photoshop|illustrator|figma|paint|excel|numbers|word|pages|powerpoint|keynote|whiteboard|notion|canvas|document|spreadsheet|browser)\b"#)
        let drawingVerb = matches(#"^(?:draw|sketch|illustrate|doodle|diagram|visuali[sz]e|depict)\b"#)
        let pointing = matches(#"^(?:circle|underline|highlight|point (?:at|to|out)|annotate|mark|outline)\b"#)
        let targetDrawing = matches(#"^(?:draw|sketch) (?:me )?(?:a |an )?(?:\w+ )?(?:arrow|circle|box|rectangle|line|outline) \b(?:around|under|over|through|at|to|on)\b"#)
            && !matches(#"\b(?:to explain|to illustrate|on (?:my |the |this )?screen|at the cent(?:er|re)|on a blank)\b"#)
        if inAnotherApp || matches(#"\b(?:without (?:a |any )?(?:diagram|drawing|illustration|visuals?)|words only|no (?:drawings?|diagrams?|visuals?))\b"#) { return .none }
        if hasIllustration, matches(#"^(?:revise|redraw|edit|update|improve|simplify|refine|zoom in on) (?:it\b|(?:this|that)$|(?:the|this|that) (?:[a-z0-9-]+ ){0,3}(?:drawing|sketch|diagram|illustration|scene)\b)|^(?:make|turn) (?:it\b|(?:the|this|that) (?:drawing|sketch|diagram|illustration)\b|(?:this|that) (?:bigger|smaller|clearer|more|less)\b)|^(?:add|remove|change|label|colour|color) (?:more |the |some |a |an )?(?:labels?|details?|arrows?|colou?rs?|parts?|background|outline|title|annotations?)\b|^(?:explain|show) (?:it|each part|the (?:drawing|diagram))\b"#) { return .revise }
        if refersToScreen || targetDrawing || pointing {
            if drawingVerb || pointing || targetDrawing { return .annotation }
            return .none
        }
        if matches(#"^draw (?:a |an )?(?:conclusion|inference|comparison|distinction)s?\b|^draw (?:from|upon|lots)\b"#) { return .none }

        if let simple = SimpleDrawingCommand.parse(request),
           [.triangle, .circle, .rectangle, .arrow, .line, .underline, .star, .spotlight].contains(simple) { return .basic }
        if drawingVerb { return .create }
        if matches(#"^(?:make|create|show(?: me)?|give me) (?:me )?(?:a |an |the )?(?:drawing|sketch|diagram|illustration|doodle|visual(?:ization|isation)?|picture|graph|chart|comic)\b"#) { return .create }
        if matches(#"\b(?:with (?:a |an )?(?:diagram|drawing|sketch|illustration|visual explanation)|visually|animated explanation|doodle explanation|draw (?:it|a diagram) (?:for me|to explain))\b"#) { return .create }
        // A concept, mechanism or relationship is often easier to understand
        // with a drawing even when "draw" was omitted.
        if matches(#"^(?:explain|teach me|show me) (?:the concept of|how .+ works?|the process of|the difference between|why .+ (?:happens|occurs))\b"#) { return .create }
        if matches(#"^(?:explain|teach me about|help me understand)\b"#),
           matches(#"\b(?:concept|anatomy|atom|molecule|mole|photosynthesis|cell|orbit|solar system|anatomical|physics|chemistry|biology|geometry|theorem|equation|calculus|fractions?|derivative|gravity|circuit|mechanism|algorithm|architecture|cycle|structure|function|wave|spectrum|periodic table|electricity|blood circulation|nervous system|eye|heart|brain)\b"#) { return .create }
        return .none
    }
}
