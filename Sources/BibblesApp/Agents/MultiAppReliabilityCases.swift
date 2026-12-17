#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import Foundation

struct MultiAppReliabilityCase {
    enum Change: String, Encodable { case none, resize, replacement, resizeAndReplacement }
    let id: Int
    let title: String
    let instruction: String
    let evidence: String
    let options: [String]
    let answer: String
    let output: String
    let change: Change

    static let suite: [Self] = (0..<24).map { index in
        let groups = ["Larch", "Maple", "Cedar", "Birch", "Alder"]
        let group = groups[index % groups.count]
        let code = "\(group.uppercased())-\(407 + index * 13)"
        let project = "\(group) \(["Studio", "Transit", "Survey", "Review"][index % 4])"
        let variants: [(String, String, String, [String], String)] = [
            ("published", "Open the published version of the record.",
             "The Draft is unreviewed. Current is the published version. The Archive is superseded.",
             ["Open Draft", "Open Current", "Open Archive"], "Open Current"),
            ("dispatch", "Open the storage record that meets both requirements.",
             "Store at least 40 units and keep them chilled. West has 30 chilled spaces. North has 60 ambient spaces. East has 45 chilled spaces.",
             ["Open West", "Open North", "Open East"], "Open East"),
            ("review", "Open the incident team that owns the failing function.",
             "Checkout payments fail but users can sign in and browse. Identity owns sign-in. Billing owns payment processing. Catalog owns browsing.",
             ["Open Identity", "Open Billing", "Open Catalog"], "Open Billing"),
            ("schedule", "Open the pickup that fits the stated availability and equipment needs.",
             "Pickup must be before noon and requires a liftgate. Harbor is at 09:30 with no liftgate. Orchard is at 11:15 with a liftgate. River is at 14:00 with a liftgate.",
             ["Open Harbor", "Open Orchard", "Open River"], "Open Orchard")
        ]
        let (name, instruction, evidence, choices, answer) = variants[index % variants.count]
        let rotation = (index / variants.count) % choices.count
        let options = Array(choices[rotation...] + choices[..<rotation])
        return Self(id: index + 1, title: name, instruction: instruction, evidence: evidence,
                    options: options, answer: answer, output: "Project: \(project) | Code: \(code)",
                    change: [.none, .resize, .replacement, .resizeAndReplacement][(index + index / variants.count) % 4])
    }

    var request: String {
        instruction + " Press the matching named button on the page. Read its project and transfer code. Switch to the already-open TextEdit scratch document "
            + "and write exactly one line in the format Project: <project> | Code: <transfer code>. Leave it open."
    }

    var html: String {
        let record = output.replacingOccurrences(of: " | Code: ", with: ". Transfer code: ")
        let buttons = options.enumerated().map { index, option in
            "<button data-correct='\(option == answer)' data-name='\(option)'>\(option)</button>"
        }.joined(separator: "\n")
        return """
        <!doctype html><meta charset="utf-8"><title>Bibbles practice|0|0|0</title>
        <style>main{margin:32px;font:20px system-ui;max-width:730px}button{margin:8px;padding:14px}
        .changed button{margin-top:70px}</style>
        <main><h1>Unfamiliar record desk</h1><p>\(evidence)</p>
        <div id="options">\(buttons)</div><div id="record"></div></main>
        <script>
        let revealed = 0, wrong = 0, changed = 0;
        const options = document.querySelector('#options');
        const update = () => { document.title = 'Bibbles practice|' + revealed + '|' + wrong + '|' + changed; };
        options.addEventListener('click', (event) => {
          const button = event.target.closest('button');
          if (!button) return;
          if (button.dataset.correct === 'true') {
            revealed++;
            document.querySelector('#record').textContent = '\(record).';
            options.replaceChildren();
          } else {
            wrong++;
          }
          update();
        });
        window.replaceFixtureControls = () => {
          if (changed || revealed) return;
          changed = 1;
          options.classList.add('changed');
          for (const old of [...options.querySelectorAll('button')]) {
            const moved = old.cloneNode(true);
            moved.textContent = moved.dataset.name.replace(/^Open /, 'View ');
            old.replaceWith(moved);
          }
          update();
        };
        let query = 0;
        const signal = setInterval(() => {
          if (changed || revealed) { clearInterval(signal); return; }
          const script = document.createElement('script');
          script.src = 'fixture-event.js?frame=' + query++;
          script.onload = script.onerror = () => script.remove();
          document.head.append(script);
        }, 100);
        </script>
        """
    }

    var labels: Set<String> {
        Set(options + options.map { $0.replacingOccurrences(of: "Open ", with: "View ") })
    }
}
#endif
