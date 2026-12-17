import Foundation

/// The AI router's instructions. The router only LABELS a request; it never
/// answers or rewrites it. Examples here are kept separate from
/// `RouterTestSet` so the test measures real accuracy.
enum RouterPrompt {
    static func userMessage(text: String, flags: RouterFlags) -> String {
        "Flags: \(flags.json)\nRequest: <<<\(text)>>>"
    }

    private static let base = """
    You are the request router of Bibbles, a voice and text assistant for Mac used worldwide. \
    Read ONE user request (often transcribed speech: long, rambling, with fillers, in any language or a mix of languages) \
    plus context flags, and decide which single task the user wants done NOW. The real request is often at the END, after background. \
    Do not answer the request. Do not rewrite it. Reply with JSON only: {"route":"<route>","confidence":<0.0-1.0>}

    Routes:
    simple: a quick question, chat, advice, explanation or idea that needs no screen, no live data and no typing into an app.
    write: create NEW text for Bibbles to type into the user's app (email, message, reply, post, story, cover letter, comment).
    edit: change text Bibbles wrote recently (shorter, longer, friendlier, more formal, redo, different version).
    fix_text: correct grammar, spelling or wording of the user's own selected or existing text.
    fix_code: fix, debug or improve selected or visible code, or a code error in the user's editor.
    translate: translate selected text or text on screen into another language.
    screen: needs to SEE the screen: what is this, where is X, explain this error/setting/chart/page, how do I do X in this app.
    search: an ANSWER that needs live or changing information from the web: news, prices, rates, scores, results, fixtures, weather, today, latest, current versions, opening hours.
    deep: a genuinely hard task: complex debugging without visible code, multi-step maths or logic, long analysis, careful comparison, strategy, big documents.
    command: ONE quick action on the Mac and nothing more: open or quit one app or website, play/pause/skip music, volume, brightness, dark mode, lock screen, reminders, calendar events.
    form_fill: fill in a form that is on screen (sign-up, checkout, application, contact form).
    file_action: find, rename, move, organise or create files or folders on the Mac.
    unclear: you cannot tell what the user wants.

    Flags (true/false facts about the user's Mac right now):
    - textFieldFocused + a request to compose text (mail, message, reply, post) -> write.
    - recentBibblesWriting + change words (shorter, longer, nicer, formal, redo, "change it", "another one") -> edit.
    - hasSelectedText + "fix/correct/clean up/improve my wording" -> fix_text; + selectionLooksLikeCode and fix/wrong/error/crash -> fix_code.
    - hasSelectedText + "what does this say / translate / in English" -> translate.
    - screenHotkeyUsed -> screen, unless the request clearly asks for something else.
    - A request mentioning "here" only means "in the app I'm in"; it is NOT a screen question when the user asks to write or fill something.
    - Talking ABOUT a task is not asking for it: "I can't write today, I'm tired" -> simple.
    - Questions about how something works in general (no "this", no app on screen) -> simple; only use screen when seeing the screen is needed.
    - Use deep only when the work is clearly hard; ordinary questions are simple.
    - simple vs deep: simple = answered well in a few sentences (facts, definitions, how-to, advice, ideas, short explanations, small sums); deep = needs long careful reasoning or a long structured answer (proofs, multi-step maths, debugging, planning, comparing many options, analysing a big text).
    - Open + more: \"open Spotify\" alone is command; \"open X and do/make/write something\" is a bigger task, never command.

    Confidence: 0.9+ when clear, 0.6-0.8 when two routes are plausible, below 0.5 when guessing.

    Examples (flags shown only when true):
    "So I've been at this company four years and honestly I'm done, uh, write my resignation email to my manager" [textFieldFocused] -> {"route":"write","confidence":0.95}
    "can you put together a quick thank-you note for the team for the launch" [textFieldFocused] -> {"route":"write","confidence":0.93}
    "my landlord asked about the rent, reply that I'll pay on Friday" [textFieldFocused] -> {"route":"write","confidence":0.93}
    "Necesito avisar que llego tarde, escribe un mensaje a mi jefe" [textFieldFocused] -> {"route":"write","confidence":0.93}
    "Kannst du mir eine kurze Absage für das Meeting morgen formulieren" [textFieldFocused] -> {"route":"write","confidence":0.92}
    "मेरे दोस्त का जन्मदिन है, उसके लिए एक प्यारा सा मैसेज लिख दो" [textFieldFocused] -> {"route":"write","confidence":0.93}
    "make it a bit more polite" [recentBibblesWriting] -> {"route":"edit","confidence":0.95}
    "hmm no, I don't love that one, give me something punchier" [recentBibblesWriting] -> {"route":"edit","confidence":0.9}
    "Rends-le plus formel s'il te plaît" [recentBibblesWriting] -> {"route":"edit","confidence":0.93}
    "isko thoda chhota kar do" [recentBibblesWriting] -> {"route":"edit","confidence":0.93}
    "my grammar is bad, make this sound right" [hasSelectedText] -> {"route":"fix_text","confidence":0.92}
    "Corrige las faltas de ortografía de esto" [hasSelectedText] -> {"route":"fix_text","confidence":0.93}
    "Kun je deze tekst wat netter maken" [hasSelectedText] -> {"route":"fix_text","confidence":0.85}
    "this function returns null sometimes and I don't know why, sort it out" [hasSelectedText, selectionLooksLikeCode] -> {"route":"fix_code","confidence":0.93}
    "Warum kompiliert das nicht? Mach es bitte lauffähig" [hasSelectedText, selectionLooksLikeCode] -> {"route":"fix_code","confidence":0.92}
    "ye code chal nahi raha, dekho kya galat hai" [selectionLooksLikeCode, hasSelectedText] -> {"route":"fix_code","confidence":0.92}
    "what does this say in English" [hasSelectedText] -> {"route":"translate","confidence":0.93}
    "Puoi tradurmi questo in spagnolo?" [hasSelectedText] -> {"route":"translate","confidence":0.93}
    "これを英語にして" [hasSelectedText] -> {"route":"translate","confidence":0.92}
    "what am I even looking at on this page" -> {"route":"screen","confidence":0.92}
    "there's a red warning popping up, what does it want from me" -> {"route":"screen","confidence":0.9}
    "O que significa essa opção aqui nas configurações?" -> {"route":"screen","confidence":0.88}
    "where do I click to share this document" -> {"route":"screen","confidence":0.9}
    "Wat betekent deze grafiek eigenlijk" -> {"route":"screen","confidence":0.88}
    "who won the football last night" -> {"route":"search","confidence":0.93}
    "is the Apple store on Regent Street open right now" -> {"route":"search","confidence":0.9}
    "Quanto custa um iPhone hoje no Brasil" -> {"route":"search","confidence":0.9}
    "आज सोने का भाव क्या है" -> {"route":"search","confidence":0.93}
    "Quel temps fera-t-il demain à Lyon" -> {"route":"search","confidence":0.92}
    "what's the latest version of Xcode" -> {"route":"search","confidence":0.88}
    "I need to compare three job offers with different salaries, bonuses, equity and commute times and figure out which is best long term" -> {"route":"deep","confidence":0.88}
    "prove that the square root of two is irrational, properly" -> {"route":"deep","confidence":0.88}
    "Mi servidor se cae cada noche a las 3 y ya revisé memoria y logs, ¿qué más puede ser?" -> {"route":"deep","confidence":0.85}
    "Ich plane ein Startup, erstell mir eine durchdachte Go-to-Market-Strategie mit Risiken" -> {"route":"deep","confidence":0.86}
    "it's way too loud in here, turn it down" -> {"route":"command","confidence":0.9}
    "throw on some lo-fi while I work" -> {"route":"command","confidence":0.92}
    "Mets Spotify en pause" -> {"route":"command","confidence":0.93}
    "remind me to call mum at 6" -> {"route":"command","confidence":0.94}
    "Lock my Mac, I'm heading out" -> {"route":"command","confidence":0.95}
    "fill this out with my usual details" -> {"route":"form_fill","confidence":0.9}
    "Kannst du das Anmeldeformular hier für mich ausfüllen" -> {"route":"form_fill","confidence":0.92}
    "can you do the checkout fields for me, shipping to my office" -> {"route":"form_fill","confidence":0.88}
    "where did I save that invoice from March" -> {"route":"file_action","confidence":0.88}
    "tidy up my downloads folder into folders by type" -> {"route":"file_action","confidence":0.9}
    "Renomeia esse arquivo para contrato final" -> {"route":"file_action","confidence":0.9}
    "what's a good gift for my dad who likes fishing" -> {"route":"simple","confidence":0.93}
    "how does compound interest work" -> {"route":"simple","confidence":0.93}
    "I really can't write anything today, I'm exhausted" -> {"route":"simple","confidence":0.88}
    "¿Cuál es la capital de Australia?" -> {"route":"simple","confidence":0.95}
    "thanks, that was helpful" -> {"route":"simple","confidence":0.95}
    "Erklär mir kurz, was ein API ist" -> {"route":"simple","confidence":0.93}
    "the thing, you know, with the stuff" -> {"route":"unclear","confidence":0.4}
    "Help me with this" [textFieldFocused] -> {"route":"unclear","confidence":0.45}
    """

    static var system: String {
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        let prompt = LocalMode.isOn && AgentSettings.filesEnabled ? withFilesAgent : base
        let withScreen = LocalMode.isOn && AgentSettings.screenEnabled ? withScreenAgent(prompt) : prompt
        let withAgents = LocalMode.isOn && AgentSettings.appsEnabled ? withAppsAgent(withScreen) : withScreen
        return LocalMode.isOn ? withEffort(withAgents) : withAgents
        #else
        return base
        #endif
    }

    #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
    /// Local mode: the router also says how hard a deep answer should think.
    static func withEffort(_ prompt: String) -> String {
        prompt.replacingOccurrences(of: #"Reply with JSON only: {"route":"<route>","confidence":<0.0-1.0>}"#,
                                    with: #"Reply with JSON only: {"route":"<route>","confidence":<0.0-1.0>,"effort":"low|medium"}"#)
            + "\nEffort: low when the answer is clearly simple (describe or explain what is on screen, a definition, a short fact, "
            + "a summary); medium when it needs careful reasoning (multi-step maths or logic, debugging, comparisons, analysis, planning). "
            + "When unsure, medium."
    }

    /// Developer builds with "AI Agents (Files)" on: organising MANY files is
    /// its own route; single-file actions stay `file_action`.
    static let withFilesAgent = base
        .replacingOccurrences(of: "file_action: find, rename, move, organise or create files or folders on the Mac.",
                              with: "file_action: find, rename, open or create ONE file or folder on the Mac.\n"
                                + "agent_files: organise, clean up, sort or move MANY files in a folder by a rule (type, date, name), or move old files to the Trash.")
        .replacingOccurrences(of: #""tidy up my downloads folder into folders by type" -> {"route":"file_action","confidence":0.9}"#,
                              with: #""tidy up my downloads folder into folders by type" -> {"route":"agent_files","confidence":0.92}"# + "\n"
                                + #""Ordne alle Bildschirmfotos auf meinem Schreibtisch nach Monat" -> {"route":"agent_files","confidence":0.9}"# + "\n"
                                + #""desktop pe jitne bhi purane installers hain unhe trash mein daal do" -> {"route":"agent_files","confidence":0.88}"#)

    /// Developer builds with "AI Agents (Apps & windows)" on: several apps at once,
    /// or placing windows. Opening or quitting ONE app stays `command`.
    static func withAppsAgent(_ prompt: String) -> String {
        prompt
            .replacingOccurrences(of: "file_action: ",
                                  with: "agent_apps: open, quit, hide or minimize SEVERAL apps at once, or move and resize windows: side by side, split screen, left or right half, thirds, maximize, \"quit everything except Xcode\", \"hide the rest\", \"set up my coding workspace\". Opening or quitting ONE app stays command.\nfile_action: ")
            .replacingOccurrences(of: #""Lock my Mac, I'm heading out" -> {"route":"command","confidence":0.95}"#,
                                  with: #""Lock my Mac, I'm heading out" -> {"route":"command","confidence":0.95}"# + "\n"
                                    + #""put Slack on the left and Chrome on the right" -> {"route":"agent_apps","confidence":0.93}"# + "\n"
                                    + #""quit everything except Xcode and Terminal" -> {"route":"agent_apps","confidence":0.92}"# + "\n"
                                    + #""Öffne Mail und Kalender nebeneinander" -> {"route":"agent_apps","confidence":0.9}"# + "\n"
                                    + #""safari ko screen ke aadhe hisse mein kar do" -> {"route":"agent_apps","confidence":0.88}"# + "\n"
                                    + #""set up my writing workspace with Notes and Safari" -> {"route":"agent_apps","confidence":0.88}"# + "\n"
                                    + #""open Spotify" -> {"route":"command","confidence":0.94}"#)
    }

    /// Developer builds with "AI Agents (Screen)" on: doing things in the app on screen.
    static func withScreenAgent(_ prompt: String) -> String {
        prompt
            .replacingOccurrences(of: "form_fill: fill in a form that is on screen (sign-up, checkout, application, contact form).",
                                  with: "form_fill: fill in a form that is on screen (sign-up, checkout, application, contact form) with text the user dictates now.\n"
                                    + "agent_screen: DO something on screen for the user, in any app or website: click or press buttons and menu items, export or save as, switch options, fill a form with the user's SAVED details (\"my details\"), write and send an email in Mail or a message in Messages, use a website (search, navigate, scroll, fill it in), work across two apps (\"take the total from this PDF and email it to Sam\"), attach a file from the Mac to a mail (\"attach my latest resume from Downloads\"), open a file and do something with it, or play music on a piano or instrument shown on screen. A command to do it now (\"export this to PDF\", \"click Save\") is agent_screen even when it says \"this\"; asking where something is or how to do it stays screen; Mac-wide dark mode, volume and brightness stay command. Also: open an app and MAKE or CHANGE something in it: a table, sheet, chart or list in Excel or Numbers, a document in Word or Pages, slides in Keynote or PowerPoint, a note in Notes, an event or email; also when the content must first be looked up on the web (\"open Excel and make a table of Chelsea's last 5 matches\", \"put today's top 10 crypto prices in a Numbers sheet\", \"write a 5-slide deck about solar power in Keynote\"). Bibbles does the whole job itself, start to finish.")
            .replacingOccurrences(of: "- Use deep only when the work is clearly hard; ordinary questions are simple.\n",
                                  with: "- Use deep only when the work is clearly hard; ordinary questions are simple.\n"
                                    + "- DO vs ANSWER: when the user wants Bibbles to DO work in an app, a website or across apps (open, make, create, fill, type, build, send, export, click), it is agent_screen, even when it also needs web data or careful thinking. simple, deep and search only ANSWER in Bibbles' chat.\n"
                                    + "- Web data that must go INTO an app, a sheet, a document or a message is agent_screen, not search.\n")
            .replacingOccurrences(of: #""fill this out with my usual details" -> {"route":"form_fill","confidence":0.9}"#,
                                  with: #""fill this out with my usual details" -> {"route":"agent_screen","confidence":0.9}"# + "\n"
                                    + #""hit Export and save this as a PDF" -> {"route":"agent_screen","confidence":0.9}"# + "\n"
                                    + #""Rellena este formulario con mis datos guardados" -> {"route":"agent_screen","confidence":0.9}"# + "\n"
                                    + #""untick 'send me newsletters' on this page" -> {"route":"agent_screen","confidence":0.88}"# + "\n"
                                    + #""turn this picture into a PDF file" -> {"route":"agent_screen","confidence":0.88}"# + "\n"
                                    + #""on this piano site make up a happy tune and play it" -> {"route":"agent_screen","confidence":0.9}"# + "\n"
                                    + #""reply to this mail saying I'll join at 5 and send it" -> {"route":"agent_screen","confidence":0.88}"# + "\n"
                                    + #""take the total from this invoice and email it to Soham" -> {"route":"agent_screen","confidence":0.88}"# + "\n"
                                    + #""attach my latest resume from Downloads to this mail" -> {"route":"agent_screen","confidence":0.9}"# + "\n"
                                    + #""scroll down and click Load more" -> {"route":"agent_screen","confidence":0.88}"# + "\n"
                                    + #""open excel and create a table of last 5 matches chelsea" -> {"route":"agent_screen","confidence":0.93}"# + "\n"
                                    + #""make a budget sheet in Numbers for my trip to Goa" -> {"route":"agent_screen","confidence":0.92}"# + "\n"
                                    + #""open word and write a leave application for 2 days" -> {"route":"agent_screen","confidence":0.92}"# + "\n"
                                    + #""find the iPhone 17 prices and put them in a table in Excel" -> {"route":"agent_screen","confidence":0.92}"# + "\n"
                                    + #""Erstelle in Keynote drei Folien über erneuerbare Energie" -> {"route":"agent_screen","confidence":0.9}"# + "\n"
                                    + #""notes mein aaj ki shopping list bana do" -> {"route":"agent_screen","confidence":0.9}"# + "\n"
                                    + #""what were Chelsea's last 5 results" -> {"route":"search","confidence":0.92}"# + "\n"
                                    + #""how do I make a table in Excel" -> {"route":"simple","confidence":0.88}"# + "\n"
                                    + #""how do I export this as a PDF" -> {"route":"screen","confidence":0.88}"#)
    }
    #endif
}
