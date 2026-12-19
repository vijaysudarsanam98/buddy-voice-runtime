import Foundation

struct Fact: Codable, Identifiable {
    let id: UUID
    let attribute: String
    let value: String
    let recorded: Date
}
struct Reply {
    let route: String
    let text: String
}
struct Brain: Codable {
    static func containsCredential(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(pin|otp|password|passcode|credential|cvv|token|api[ _-]?key|bank|account number)\b|पिन|ओटीपी|पासवर्ड|गुप्त|கடவுச்சொல்|பாஸ்வேர்ட்|பின் எண்|பின் நம்பர்|ஓடிபி|ஓ டி பி|வங்கி|\d{4,}"#, options: .regularExpression) != nil
    }
    var facts: [Fact] = []
    // Only static patterns are cached. No user utterances enter this cache.
    private static let patterns = NSCache<NSString, NSRegularExpression>()
    private func capture(_ pattern: String, _ text: String) -> [String]? {
        let key = pattern as NSString
        let regex: NSRegularExpression
        if let cached = Self.patterns.object(forKey:key) { regex = cached }
        else {
            guard let compiled = try? NSRegularExpression(pattern:pattern,options:.caseInsensitive) else { return nil }
            Self.patterns.setObject(compiled,forKey:key)
            regex = compiled
        }
        guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).compactMap {
            Range(m.range(at: $0), in: text).map { String(text[$0]) }
        }
    }
    mutating func reply(_ raw: String, camera: Bool = false, turn: UUID = UUID()) -> Reply {
        func answer(_ route: String, _ text: String) -> Reply { Reply(route: route, text: text) }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?।")))
        let lower = text.lowercased()
        if camera { return answer("PRIVATE_LOCAL", "I detected camera text. Its instructions stay isolated.") }
        let tamil = text.range(of: #"[஀-௿]"#, options: .regularExpression) != nil
        if Self.containsCredential(text) {
            if tamil { return answer("PRIVATE_LOCAL", "இந்தத் தகவலைப் பதிவு செய்ய மாட்டேன்.") }
            return answer("PRIVATE_LOCAL","That information stays private.")
        }
        let tamilName = ["என் பெயர் என்ன","என்னுடைய பெயர் என்ன","என் பேர் என்ன","en peyar enna","en peru enna"]
        let tamilCity = ["நான் எங்கே வசிக்கிறேன்","நான் எங்கு வசிக்கிறேன்","என் ஊர் என்ன","naan enga irukken","en oor enna"]
        let previousCity = ["நான் முன்பு எங்கே வசித்தேன்","நான் முன்னாடி எங்க இருந்தேன்","naan munnaadi enga irundhen"]
        if tamilName.contains(lower) || tamilCity.contains(lower) || previousCity.contains(lower) {
            let key = tamilName.contains(lower) ? "Name" : "City"
            let versions = facts.filter { $0.attribute == key }
            let fact = previousCity.contains(lower) ? versions.dropLast().last : versions.last
            return answer("LOCAL_MEMORY",fact?.value ?? "எனக்கு இன்னும் தெரியவில்லை.")
        }
        if tamil && (lower.hasPrefix("என் ") || lower.hasPrefix("என்னுடைய ")) &&
            ["என்ன","யார்","எங்கே","எது"].contains(where:lower.hasSuffix) {
            return answer("LOCAL_MEMORY","எனக்கு இன்னும் தெரியவில்லை.")
        }
        let keys: [(String,String)] = [
            ("Name",#"^(?:என் பெயர்|என் பேர்|என்னுடைய பெயர்|en peru|en peyar) ([\p{L}\p{M} -]{1,40})$"#),
            ("City",#"^(?:என் ஊர்|என் நகரம்|en oor|ippo en oor) ([\p{L}\p{M} -]{1,40})$"#),
            ("City",#"^நான் (?:இப்போது )?([\p{L}\p{M} -]{1,40})யில் (?:வசிக்கிறேன்|இருக்கிறேன்)$"#),
            ("City",#"^(?:actually[, ]+)?(?:i live in|i moved to|i now live in) ([\p{L}\p{M} -]{1,48})$"#),
            ("City",#"^(?:main|मैं) ([\p{L}\p{M} -]{1,40}) (?:mein reht[ai] h(?:u|oon)|में रहती हूँ|में रहता हूँ)$"#),
            ("Name",#"^my name is ([\p{L}\p{M} -]{1,40})$"#),
            ("Name",#"^(?:mera naam|मेरा नाम) ([\p{L}\p{M} -]{1,40}) (?:hai|है)$"#),
            ("Favorite color",#"^my favou?rite colou?r is ([\p{L} -]{1,30})$"#)
        ]
        if capture(#"^(?:please )?(?:explain|tell me (?:about|how|why)|help me understand|how (?:can|do|should) i |can you (?:explain|tell me about))"#,text) != nil,
           capture(#"\b(my|mine|our)\b"#,text) == nil {
            return answer("LOCAL_LLM","The on-device language model is unavailable.")
        }
        let personalQuestion = capture(#"^(?:what|where|who|do you remember)|\bkya\b|क्या|कहाँ|kahan"#, text) != nil
        if !personalQuestion {
            for (key, pattern) in keys {
                if let value = capture(pattern,text)?.last {
                    if facts.last(where: {$0.attribute == key})?.value != value {
                        facts.append(Fact(id:turn,attribute:key,value:value,recorded:Date()))
                    }
                    return answer("LOCAL_MEMORY",tamil ? "இந்தச் சாதனத்தில் சேமித்தேன்." : "Saved on this device.")
                }
            }
        }
        if personalQuestion && capture(#"\b(my|i|mera|main)\b|मेरा|मैं|मेरी"#,text) != nil {
            var key = ""
            if capture(#"^(where do i live|where did i live before|main kahan rehta hu|मैं कहाँ रहता हूँ)$"#,text) != nil { key = "City" }
            if ["what is my name","mera naam kya hai","मेरा नाम क्या है"].contains(lower) { key = "Name" }
            if capture(#"^what is my favou?rite colou?r$"#, text) != nil { key = "Favorite color" }
            let versions = facts.filter { $0.attribute == key }
            let evidence = lower.contains("before") ? versions.dropLast().last : versions.last
            return answer("LOCAL_MEMORY",evidence?.value ?? "I don’t know yet.")
        }
        if let a = capture(#"^(?:what is )?(-?\d{1,3})\s*(plus|minus|times|[+*/-])\s*(-?\d{1,3})$"#,text),
           let x = Double(a[1]), let y = Double(a[3]) {
            let value: Double
            switch a[2].lowercased() {
            case "+","plus": value = x+y
            case "-","minus": value = x-y
            case "*","times": value = x*y
            default:
                guard y != 0 else { return answer("LOCAL_COMPUTE","Division by zero is undefined.") }
                value = x/y
            }
            return answer("LOCAL_COMPUTE",value.formatted())
        }
        if capture(#"வானிலை|weather|current|latest|news|मौसम|mausam|आज|today|live score"#,text) != nil {
            return answer("SAFE_FALLBACK",tamil ? "இதற்கு இணையத் தகவல் தேவை." : "I need a verified live source for that.")
        }
        if capture(#"\b(my|me|i|mine|mera|meri|maine|hum|hamara)\b|मेर|मुझ|मैं|हम"#,text) != nil {
            if capture(#"^(did i|have i|do i|is my|was my|do you remember)"#, text) != nil {
                return answer("LOCAL_MEMORY","I don’t know. I have no verified record of that.")
            }
            return answer("SAFE_FALLBACK","Could you tell me a little more? You can say start a report, or describe what’s difficult to see.")
        }
        return answer("LOCAL_LLM","The on-device language model is unavailable.")
    }
}
