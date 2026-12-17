#if !BIBBLES_DISTRIBUTION
import Foundation

/// Developer test set for the AI router (see docs/ROUTER_TEST_SET.md, generated
/// from the same list). Phrases today's keyword rules miss or get wrong.
struct RouterTestCase {
    let language: String
    let flags: RouterFlags
    let expected: HybridRoute
    let text: String
}

enum RouterTestSet {
    static func flags(_ codes: String) -> RouterFlags {
        var flags = RouterFlags()
        flags.hasSelectedText = codes.contains("S")
        flags.selectionLooksLikeCode = codes.contains("C")
        flags.recentBibblesWriting = codes.contains("R")
        flags.textFieldFocused = codes.contains("T")
        flags.filesAttached = codes.contains("F")
        flags.screenHotkeyUsed = codes.contains("H")
        return flags
    }

    static var cases: [RouterTestCase] {
        #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
        return baseCases + agentCases
        #else
        return baseCases
        #endif
    }

    #if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
    private static let agentCases: [RouterTestCase] = [
        RouterTestCase(language: "English", flags: flags(""), expected: .agentApps, text: "Put Safari on the left and Notes on the right"),
        RouterTestCase(language: "German", flags: flags(""), expected: .agentApps, text: "Öffne Mail und Kalender nebeneinander"),
        RouterTestCase(language: "English", flags: flags(""), expected: .agentFiles, text: "honestly my downloads are a disaster, can you sort everything in there into folders by file type"),
        RouterTestCase(language: "Spanish", flags: flags(""), expected: .agentFiles, text: "Pon todos los PDF del escritorio en una carpeta llamada Facturas"),
        RouterTestCase(language: "French", flags: flags(""), expected: .agentFiles, text: "Range mes captures d'écran par mois sur le bureau"),
        RouterTestCase(language: "Hindi", flags: flags(""), expected: .agentFiles, text: "डाउनलोड फ़ोल्डर की पुरानी dmg फ़ाइलें ट्रैश में डाल दो"),
        RouterTestCase(language: "English", flags: flags(""), expected: .agentScreen, text: "click Export and save it as a PDF for me"),
        RouterTestCase(language: "German", flags: flags(""), expected: .agentScreen, text: "Füll dieses Anmeldeformular mit meinen Daten aus"),
        RouterTestCase(language: "Mixed", flags: flags(""), expected: .agentScreen, text: "is page pe remember me wala box off kar do"),
    ]
    #endif

    private static let baseCases: [RouterTestCase] = [
        RouterTestCase(language: "English", flags: flags("T"), expected: .write, text: "I'm not liking a job where I'm working right now. So uh, I want to resign. Uh, so write a mail of resignation to my HR here."),
        RouterTestCase(language: "English", flags: flags("T"), expected: .write, text: "okay so my friend just got engaged and I wanna send her something sweet, can you, like, put a message together for her"),
        RouterTestCase(language: "Spanish", flags: flags("T"), expected: .write, text: "No me gusta mi trabajo, así que quiero renunciar… escribe un correo de renuncia a RRHH aquí"),
        RouterTestCase(language: "German", flags: flags("T"), expected: .write, text: "Ich mag meinen Job nicht mehr, also… schreib hier eine Kündigungsmail an die Personalabteilung"),
        RouterTestCase(language: "French", flags: flags("T"), expected: .write, text: "Mon proprio m'a encore relancé pour le loyer, euh, tu peux lui répondre que je paie lundi"),
        RouterTestCase(language: "Portuguese", flags: flags("T"), expected: .write, text: "Meu cliente atrasou o pagamento de novo, né, então manda um e-mail educado cobrando ele"),
        RouterTestCase(language: "Italian", flags: flags("T"), expected: .write, text: "Domani non posso venire in ufficio, mi prepari due righe per avvisare il capo?"),
        RouterTestCase(language: "Dutch", flags: flags("T"), expected: .write, text: "Mijn collega gaat met pensioen, kun je een leuk afscheidsbericht voor haar maken"),
        RouterTestCase(language: "Japanese", flags: flags("T"), expected: .write, text: "来週の会議に出られないので、えっと、上司に丁寧な欠席のメールを書いてくれる?"),
        RouterTestCase(language: "Hindi", flags: flags("T"), expected: .write, text: "कल मेरी छुट्टी है तो, मैनेजर को एक छोटा सा मेल भेजने के लिए लिख दो"),
        RouterTestCase(language: "Mixed", flags: flags("T"), expected: .write, text: "Mi jefe me pidió el report, so uh, escribe un email diciéndole que lo mando mañana"),
        RouterTestCase(language: "English", flags: flags("T"), expected: .write, text: "The recruiter reached out on LinkedIn and I'm interested but busy this week, so a polite reply asking for next Tuesday would be great"),
        RouterTestCase(language: "English", flags: flags("R"), expected: .edit, text: "Hmm, that mail is kind of long, can you, like, cut it down a bit?"),
        RouterTestCase(language: "Portuguese", flags: flags("R"), expected: .edit, text: "deixa mais curto"),
        RouterTestCase(language: "English", flags: flags("R"), expected: .edit, text: "eh, it sounds a little too stiff, loosen it up"),
        RouterTestCase(language: "Spanish", flags: flags("R"), expected: .edit, text: "Mmm no me convence, hazlo más cercano y menos formal"),
        RouterTestCase(language: "German", flags: flags("R"), expected: .edit, text: "Das klingt zu hart, kannst du es freundlicher machen"),
        RouterTestCase(language: "French", flags: flags("R"), expected: .edit, text: "Ajoute une phrase pour remercier l'équipe à la fin"),
        RouterTestCase(language: "Italian", flags: flags("R"), expected: .edit, text: "Troppo lungo, accorcialo per favore"),
        RouterTestCase(language: "Dutch", flags: flags("R"), expected: .edit, text: "Kun je er nog een tweede versie van maken, iets grappiger"),
        RouterTestCase(language: "Japanese", flags: flags("R"), expected: .edit, text: "もう少し丁寧な感じにして"),
        RouterTestCase(language: "Hindi", flags: flags("R"), expected: .edit, text: "इसे थोड़ा और प्रोफेशनल बना दो"),
        RouterTestCase(language: "Mixed", flags: flags("R"), expected: .edit, text: "Ye wala thoda boring hai yaar, make it more fun"),
        RouterTestCase(language: "English", flags: flags("S"), expected: .fixText, text: "I wrote this but my English isn't great, can you clean it up?"),
        RouterTestCase(language: "English", flags: flags("S"), expected: .fixText, text: "there's probably a bunch of typos in here, sort them out for me"),
        RouterTestCase(language: "Spanish", flags: flags("S"), expected: .fixText, text: "Revísame esto que escribí, creo que tiene errores de gramática"),
        RouterTestCase(language: "German", flags: flags("S"), expected: .fixText, text: "Kannst du meinen Text hier mal korrekturlesen und verbessern"),
        RouterTestCase(language: "French", flags: flags("S"), expected: .fixText, text: "J'ai écrit ça vite fait, tu peux corriger les fautes"),
        RouterTestCase(language: "Portuguese", flags: flags("S"), expected: .fixText, text: "Dá uma melhorada nesse texto, tá meio confuso"),
        RouterTestCase(language: "Italian", flags: flags("S"), expected: .fixText, text: "Sistemami la grammatica di questo paragrafo"),
        RouterTestCase(language: "Dutch", flags: flags("S"), expected: .fixText, text: "Haal de spelfouten uit dit stuk tekst"),
        RouterTestCase(language: "Japanese", flags: flags("S"), expected: .fixText, text: "この文章の間違いを直してほしい"),
        RouterTestCase(language: "Hindi", flags: flags("S"), expected: .fixText, text: "इस पैराग्राफ में जो गलतियाँ हैं उन्हें ठीक कर दो"),
        RouterTestCase(language: "Mixed", flags: flags("S"), expected: .fixText, text: "Meine Präsentation ist auf Englisch, can you polish the wording a bit"),
        RouterTestCase(language: "English", flags: flags("SC"), expected: .fixCode, text: "So this thing keeps crashing when I click save, uh, can you look at what's wrong and fix it?"),
        RouterTestCase(language: "English", flags: flags("SC"), expected: .fixCode, text: "this loop never ends and I've been staring at it for an hour, help"),
        RouterTestCase(language: "English", flags: flags("C"), expected: .fixCode, text: "the build is failing with some type mismatch thing, sort it"),
        RouterTestCase(language: "Spanish", flags: flags("SC"), expected: .fixCode, text: "Este código me da un error de índice, ¿lo puedes arreglar?"),
        RouterTestCase(language: "German", flags: flags("SC"), expected: .fixCode, text: "Die Funktion gibt immer undefined zurück, was mache ich falsch"),
        RouterTestCase(language: "French", flags: flags("SC"), expected: .fixCode, text: "Mon script plante au démarrage, tu peux le réparer"),
        RouterTestCase(language: "Portuguese", flags: flags("SC"), expected: .fixCode, text: "Esse código tá dando erro de sintaxe, ajeita pra mim"),
        RouterTestCase(language: "Italian", flags: flags("SC"), expected: .fixCode, text: "Questa query SQL è lentissima, ottimizzala"),
        RouterTestCase(language: "Dutch", flags: flags("SC"), expected: .fixCode, text: "Deze functie werkt niet goed met lege lijsten, los het op"),
        RouterTestCase(language: "Japanese", flags: flags("SC"), expected: .fixCode, text: "このコード、エラーが出るんだけど直してくれる?"),
        RouterTestCase(language: "Hindi", flags: flags("SC"), expected: .fixCode, text: "ये कोड चल नहीं रहा, इसमें क्या गड़बड़ है ठीक करो"),
        RouterTestCase(language: "Mixed", flags: flags("SC"), expected: .fixCode, text: "Este endpoint returns 500 every time, ¿qué está mal?"),
        RouterTestCase(language: "English", flags: flags("S"), expected: .translate, text: "My boss sent this in German and I have no idea what it says"),
        RouterTestCase(language: "English", flags: flags("S"), expected: .translate, text: "can you turn this into French for me, it's going to a client in Paris"),
        RouterTestCase(language: "Spanish", flags: flags("S"), expected: .translate, text: "Pásame esto al inglés"),
        RouterTestCase(language: "German", flags: flags("S"), expected: .translate, text: "Was heißt das hier auf Deutsch?"),
        RouterTestCase(language: "French", flags: flags("S"), expected: .translate, text: "Mets ce passage en anglais"),
        RouterTestCase(language: "Portuguese", flags: flags("S"), expected: .translate, text: "Isso aqui tá em japonês, o que quer dizer?"),
        RouterTestCase(language: "Italian", flags: flags("S"), expected: .translate, text: "Questo testo è in olandese, me lo rendi in italiano?"),
        RouterTestCase(language: "Dutch", flags: flags("S"), expected: .translate, text: "Zet dit even om naar het Engels"),
        RouterTestCase(language: "Japanese", flags: flags("S"), expected: .translate, text: "この英文、日本語で何て言ってるの?"),
        RouterTestCase(language: "Hindi", flags: flags("S"), expected: .translate, text: "इसका हिंदी में मतलब बताओ"),
        RouterTestCase(language: "Mixed", flags: flags("S"), expected: .translate, text: "Ye Spanish mein kya likha hai, English mein bata do"),
        RouterTestCase(language: "English", flags: flags(""), expected: .screen, text: "I opened this settings page and honestly I don't get what this toggle does"),
        RouterTestCase(language: "Japanese", flags: flags(""), expected: .screen, text: "この画面のエラーは何?"),
        RouterTestCase(language: "English", flags: flags(""), expected: .screen, text: "okay so there's like a popup thing in the corner asking for permission, should I allow it"),
        RouterTestCase(language: "English", flags: flags(""), expected: .screen, text: "which of these buttons actually saves the project"),
        RouterTestCase(language: "Spanish", flags: flags(""), expected: .screen, text: "¿Qué me está diciendo este mensaje que me salió?"),
        RouterTestCase(language: "German", flags: flags(""), expected: .screen, text: "Was zeigt mir dieser Graph da gerade"),
        RouterTestCase(language: "French", flags: flags(""), expected: .screen, text: "C'est quoi cette icône rouge en haut à droite"),
        RouterTestCase(language: "Portuguese", flags: flags(""), expected: .screen, text: "Esse aviso que apareceu é perigoso?"),
        RouterTestCase(language: "Italian", flags: flags(""), expected: .screen, text: "Dove trovo l'opzione per esportare in PDF in questa app?"),
        RouterTestCase(language: "Dutch", flags: flags(""), expected: .screen, text: "Wat moet ik hier invullen bij dit veld"),
        RouterTestCase(language: "Hindi", flags: flags(""), expected: .screen, text: "स्क्रीन पर ये जो एरर आ रहा है उसका क्या मतलब है"),
        RouterTestCase(language: "Mixed", flags: flags("H"), expected: .screen, text: "Erklär mir das hier, what's going on in this chart"),
        RouterTestCase(language: "English", flags: flags(""), expected: .search, text: "I was wondering, uh, how much is bitcoin going for right now?"),
        RouterTestCase(language: "German", flags: flags(""), expected: .search, text: "was gibt's Neues bei Apple?"),
        RouterTestCase(language: "English", flags: flags(""), expected: .search, text: "did the flight from Delhi to London get cancelled today"),
        RouterTestCase(language: "English", flags: flags(""), expected: .search, text: "what did the Fed decide on rates this week"),
        RouterTestCase(language: "Spanish", flags: flags(""), expected: .search, text: "¿Cómo quedó el partido del Real Madrid ayer?"),
        RouterTestCase(language: "French", flags: flags(""), expected: .search, text: "Il y a des grèves de train prévues cette semaine ?"),
        RouterTestCase(language: "Portuguese", flags: flags(""), expected: .search, text: "Qual é a cotação do dólar agora?"),
        RouterTestCase(language: "Italian", flags: flags(""), expected: .search, text: "Che tempo fa a Milano nel weekend?"),
        RouterTestCase(language: "Dutch", flags: flags(""), expected: .search, text: "Hoe laat gaat de supermarkt hier vandaag dicht"),
        RouterTestCase(language: "Japanese", flags: flags(""), expected: .search, text: "今日の東京の天気どう?"),
        RouterTestCase(language: "Hindi", flags: flags(""), expected: .search, text: "आज की बड़ी खबरें क्या हैं"),
        RouterTestCase(language: "Mixed", flags: flags(""), expected: .search, text: "Yaar, latest iPhone ka price India mein kitna chal raha hai"),
        RouterTestCase(language: "English", flags: flags(""), expected: .deep, text: "My app works on my Mac but breaks on my friend's, I've tried everything, why?"),
        RouterTestCase(language: "English", flags: flags(""), expected: .deep, text: "walk me through how I'd design a database for a hospital with patients, doctors, shifts and billing"),
        RouterTestCase(language: "English", flags: flags(""), expected: .deep, text: "if I invest 500 a month for 20 years at a varying return, and inflation is 3 percent, what's the real value, show the maths"),
        RouterTestCase(language: "Spanish", flags: flags(""), expected: .deep, text: "Analiza a fondo las ventajas y riesgos de mudar toda la empresa a la nube"),
        RouterTestCase(language: "German", flags: flags(""), expected: .deep, text: "Unsere Datenbank wird bei vielen Nutzern extrem langsam, wir haben Indizes schon geprüft, was können wir noch tun"),
        RouterTestCase(language: "French", flags: flags(""), expected: .deep, text: "Explique-moi rigoureusement pourquoi l'algorithme de Dijkstra ne marche pas avec des poids négatifs"),
        RouterTestCase(language: "Portuguese", flags: flags(""), expected: .deep, text: "Monta um plano detalhado de estudos de seis meses para eu virar engenheiro de dados"),
        RouterTestCase(language: "Italian", flags: flags(""), expected: .deep, text: "Confronta in dettaglio tre strategie di pricing per un SaaS B2B e dimmi quale scegliere"),
        RouterTestCase(language: "Dutch", flags: flags(""), expected: .deep, text: "Leg stap voor stap uit hoe ik deze kansberekening met drie dobbelstenen oplos"),
        RouterTestCase(language: "Japanese", flags: flags(""), expected: .deep, text: "マイクロサービスとモノリス、うちの10人チームにはどっちがいいか詳しく比較して"),
        RouterTestCase(language: "Hindi", flags: flags(""), expected: .deep, text: "मेरे बिज़नेस के लिए पूरी मार्केटिंग स्ट्रेटेजी विस्तार से बनाओ"),
        RouterTestCase(language: "Mixed", flags: flags(""), expected: .deep, text: "Mi app de React se re-renderiza infinitamente only in production, I've checked useEffect deps, what else?"),
        RouterTestCase(language: "English", flags: flags(""), expected: .command, text: "I'm bored, put on some music or something"),
        RouterTestCase(language: "English", flags: flags(""), expected: .command, text: "ugh it's so bright, can you dim things a bit"),
        RouterTestCase(language: "English", flags: flags(""), expected: .command, text: "get Slack open for me"),
        RouterTestCase(language: "Spanish", flags: flags(""), expected: .command, text: "Pon algo de música tranquila"),
        RouterTestCase(language: "German", flags: flags(""), expected: .command, text: "Mach mal den Ton leiser"),
        RouterTestCase(language: "French", flags: flags(""), expected: .command, text: "Ouvre-moi Safari s'il te plaît"),
        RouterTestCase(language: "Portuguese", flags: flags(""), expected: .command, text: "Bota o modo escuro"),
        RouterTestCase(language: "Italian", flags: flags(""), expected: .command, text: "Ricordami di comprare il latte alle sette"),
        RouterTestCase(language: "Dutch", flags: flags(""), expected: .command, text: "Zet de muziek op pauze"),
        RouterTestCase(language: "Japanese", flags: flags(""), expected: .command, text: "音量をちょっと上げて"),
        RouterTestCase(language: "Hindi", flags: flags(""), expected: .command, text: "कोई अच्छा गाना चला दो"),
        RouterTestCase(language: "Mixed", flags: flags(""), expected: .command, text: "Kal subah 9 baje ka meeting calendar mein daal do"),
        RouterTestCase(language: "English", flags: flags(""), expected: .formFill, text: "There's this long sign-up thing here, can you do it for me?"),
        RouterTestCase(language: "English", flags: flags(""), expected: .formFill, text: "just pop my name and email into these boxes"),
        RouterTestCase(language: "English", flags: flags(""), expected: .formFill, text: "this job application wants all my details again, handle it"),
        RouterTestCase(language: "Spanish", flags: flags(""), expected: .formFill, text: "Rellena este formulario con mis datos"),
        RouterTestCase(language: "German", flags: flags(""), expected: .formFill, text: "Trag bitte meine Adresse in die Felder ein"),
        RouterTestCase(language: "French", flags: flags(""), expected: .formFill, text: "Complète le formulaire d'inscription avec mes infos"),
        RouterTestCase(language: "Portuguese", flags: flags(""), expected: .formFill, text: "Preenche esse cadastro pra mim"),
        RouterTestCase(language: "Italian", flags: flags(""), expected: .formFill, text: "Compila tu i campi di questo modulo"),
        RouterTestCase(language: "Dutch", flags: flags(""), expected: .formFill, text: "Vul dit contactformulier voor me in"),
        RouterTestCase(language: "Japanese", flags: flags(""), expected: .formFill, text: "このフォームに私の情報を入力して"),
        RouterTestCase(language: "Hindi", flags: flags(""), expected: .formFill, text: "ये फॉर्म मेरी डिटेल्स से भर दो"),
        RouterTestCase(language: "English", flags: flags(""), expected: .fileAction, text: "I downloaded a PDF about taxes last week and now I can't find it anywhere"),
        RouterTestCase(language: "English", flags: flags(""), expected: .fileAction, text: "my desktop is a total mess, sort everything into folders"),
        RouterTestCase(language: "Spanish", flags: flags(""), expected: .fileAction, text: "Busca el contrato que guardé el mes pasado"),
        RouterTestCase(language: "German", flags: flags(""), expected: .fileAction, text: "Benenn die Datei in Rechnung März um"),
        RouterTestCase(language: "French", flags: flags(""), expected: .fileAction, text: "Crée un dossier Projets sur le bureau"),
        RouterTestCase(language: "Portuguese", flags: flags(""), expected: .fileAction, text: "Move as fotos da viagem pra uma pasta nova"),
        RouterTestCase(language: "Italian", flags: flags(""), expected: .fileAction, text: "Dov'è finito il file Excel del budget?"),
        RouterTestCase(language: "Dutch", flags: flags(""), expected: .fileAction, text: "Zoek mijn cv op deze Mac"),
        RouterTestCase(language: "Japanese", flags: flags(""), expected: .fileAction, text: "デスクトップに「請求書」ってフォルダ作って"),
        RouterTestCase(language: "Hindi", flags: flags(""), expected: .fileAction, text: "डाउनलोड्स में जो पुरानी फाइलें हैं उन्हें एक फोल्डर में डाल दो"),
        RouterTestCase(language: "Mixed", flags: flags(""), expected: .fileAction, text: "Mera resume kahin save kiya tha, find it on my Mac"),
        RouterTestCase(language: "English", flags: flags(""), expected: .agentScreen, text: "open excel and make a table of real madrid last 5 games with scores"),
        RouterTestCase(language: "English", flags: flags(""), expected: .agentScreen, text: "get the top 5 laptops under 1 lakh and put them in a Numbers sheet"),
        RouterTestCase(language: "Mixed", flags: flags(""), expected: .agentScreen, text: "word kholo aur ek leave letter likh do"),
        RouterTestCase(language: "English", flags: flags(""), expected: .search, text: "what were the scores of Arsenal's last three games"),
        RouterTestCase(language: "English", flags: flags(""), expected: .simple, text: "how do I freeze the top row in Excel"),
        RouterTestCase(language: "English", flags: flags(""), expected: .command, text: "launch Excel please"),
        RouterTestCase(language: "English", flags: flags(""), expected: .simple, text: "what's a good name for my cat?"),
        RouterTestCase(language: "English", flags: flags(""), expected: .simple, text: "I can't write today, I'm so tired"),
        RouterTestCase(language: "English", flags: flags(""), expected: .simple, text: "honestly I've been feeling kinda unmotivated lately, any tips to get going again"),
        RouterTestCase(language: "English", flags: flags("T"), expected: .simple, text: "how long should I boil an egg for it to be soft"),
        RouterTestCase(language: "Spanish", flags: flags(""), expected: .simple, text: "¿Por qué el cielo es azul?"),
        RouterTestCase(language: "German", flags: flags(""), expected: .simple, text: "Ich schreibe heute keine Mails mehr, ich bin fertig"),
        RouterTestCase(language: "French", flags: flags(""), expected: .simple, text: "Donne-moi une idée de dîner rapide"),
        RouterTestCase(language: "Portuguese", flags: flags(""), expected: .simple, text: "Qual a diferença entre vírus e bactéria?"),
        RouterTestCase(language: "Italian", flags: flags(""), expected: .simple, text: "Come si dice 'grazie' in giapponese?"),
        RouterTestCase(language: "Dutch", flags: flags(""), expected: .simple, text: "Wat is een goed boek om Engels te leren"),
        RouterTestCase(language: "Japanese", flags: flags(""), expected: .simple, text: "猫の名前、何かいいのある?"),
        RouterTestCase(language: "Hindi", flags: flags(""), expected: .simple, text: "अच्छी नींद के लिए क्या करना चाहिए"),
        RouterTestCase(language: "English", flags: flags(""), expected: .unclear, text: "uh, the, you know, that one"),
        RouterTestCase(language: "English", flags: flags("T"), expected: .unclear, text: "do the thing"),
        RouterTestCase(language: "Spanish", flags: flags(""), expected: .unclear, text: "eso, lo de antes"),
        RouterTestCase(language: "German", flags: flags(""), expected: .unclear, text: "Ähm, ja, also"),
        RouterTestCase(language: "Mixed", flags: flags(""), expected: .unclear, text: "haan wo wala"),
        RouterTestCase(language: "Mixed", flags: flags(""), expected: .formFill, text: "Ye registration form hai, fill it with my details please"),
        RouterTestCase(language: "English", flags: flags("R"), expected: .edit, text: "okay that's good but, uh, the second paragraph sounds weird, rewrite just that part"),
        RouterTestCase(language: "English", flags: flags("S"), expected: .fixText, text: "I'm sending this to my professor so, um, make sure there are no mistakes in it"),
        RouterTestCase(language: "English", flags: flags("S"), expected: .translate, text: "a customer wrote this review in Portuguese, what are they complaining about"),
        RouterTestCase(language: "Spanish", flags: flags("T"), expected: .write, text: "Contéstale a este cliente que su pedido sale el lunes"),
        RouterTestCase(language: "English", flags: flags(""), expected: .search, text: "how much is a return ticket from Mumbai to Goa this Friday"),
    ]
}
#endif
