import Foundation

enum PublicOperation: String, Encodable {
    case chennai, delhi, pune, solar, memory
    static func route(_ text: String, facts: [Fact], camera: Bool, connected: Bool, privateTurn: Bool, backend: URL?) -> Self? {
        guard connected, !camera, !privateTurn, let op = approved(text, facts:facts),
              op.isWeather || backend?.scheme == "https" || (backend?.scheme == "http" && backend?.host == "127.0.0.1")
        else { return nil }
        return op
    }
    var isWeather: Bool { [.chennai,.delhi,.pune].contains(self) }
    static func approved(_ text: String, facts: [Fact]) -> Self? {
        let value = text.replacingOccurrences(of:"’",with:"'").trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"?!."))).lowercased()
        guard !Brain.containsCredential(text), !facts.contains(where: { value.contains($0.value.lowercased()) }) else { return nil }
        for city in [Self.chennai,.delhi,.pune] {
            if ["weather in ","what is the weather in ","what's the weather in "].contains(where:{value == $0+city.rawValue}) { return city }
        }
        switch value {
        case "compare solar and wind power": return .solar
        case "compare ram and solid state storage": return .memory
        default: return nil
        }
    }
}
private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) { completionHandler(nil) }
}
enum PublicSkill {
    struct Payload: Encodable { let turn: UUID; let operation: PublicOperation }
    struct Usage: Decodable { let input, cached, output: Int }
    struct Failure: Decodable, Error { let turn: UUID; let costINR: Double?; let usage: Usage? }
    struct Result: Decodable { let turn: UUID; let text, source: String; let costINR: Double; var usage: Usage? = nil }
    static let session = URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil)
    static func call(_ op:PublicOperation,id:UUID,base:URL) async throws -> Result {
        guard base.scheme == "https" || (base.scheme == "http" && base.host == "127.0.0.1") else { throw URLError(.badURL) }
        var req = URLRequest(url:base.appendingPathComponent("public"))
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody = try JSONEncoder().encode(Payload(turn:id,operation:op))
        let (data,response) = try await session.data(for:req)
        if (response as? HTTPURLResponse)?.statusCode == 502,
           let failure = try? JSONDecoder().decode(Failure.self,from:data), failure.turn == id,
           (failure.costINR ?? 0) >= 0 { throw failure }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let value = try JSONDecoder().decode(Result.self,from:data)
        guard value.turn == id, value.costINR >= 0, !value.source.isEmpty, !value.text.isEmpty else { throw URLError(.cannotParseResponse) }
        return value
    }
}

extension PublicSkill {
    // Only fixed public coordinates are encoded. No user text, device location or history.
    static func weatherRequest(_ op: PublicOperation) throws -> URLRequest {
        let coordinates: (String, String)
        switch op {
        case .delhi: coordinates = ("28.61","77.21")
        case .pune: coordinates = ("18.52","73.86")
        case .chennai: coordinates = ("13.08","80.27")
        default: throw URLError(.badURL)
        }
        var parts = URLComponents(string:"https://api.open-meteo.com/v1/forecast")!
        parts.queryItems = [URLQueryItem(name:"latitude",value:coordinates.0),
                            URLQueryItem(name:"longitude",value:coordinates.1),
                            URLQueryItem(name:"current",value:"temperature_2m"),
                            URLQueryItem(name:"timeformat",value:"unixtime")]
        guard let url = parts.url else { throw URLError(.badURL) }
        return URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:7)
    }

    static func weatherResult(_ data: Data, op: PublicOperation, id: UUID, now: Date = Date()) throws -> Result {
        struct Forecast: Decodable {
            struct Reading: Decodable { let time: Double; let temperature_2m: Double }
            struct Units: Decodable { let temperature_2m: String }
            let current: Reading
            let current_units: Units
        }
        let forecast = try JSONDecoder().decode(Forecast.self,from:data)
        let reading = forecast.current
        let age = now.timeIntervalSince1970 - reading.time
        guard op.isWeather, (-300...3600).contains(age), (-90...65).contains(reading.temperature_2m),
              forecast.current_units.temperature_2m == "°C" else { throw URLError(.cannotParseResponse) }
        let asOf = Date(timeIntervalSince1970:reading.time).formatted(date:.omitted,time:.shortened)
        return Result(turn:id,text:"It’s \(reading.temperature_2m) degrees Celsius in \(op.rawValue.capitalized).",
                      source:"Open-Meteo · \(asOf)",costINR:0)
    }
    static func weather(_ op: PublicOperation, id: UUID) async throws -> Result {
        let request = try weatherRequest(op)
        let (data,response) = try await session.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try weatherResult(data,op:op,id:id)
    }
}

struct CallMetric: Identifiable {
    let id: UUID
    let route: String
    let provider: String
    let status: String
    let elapsedMS: Double
    let apiMS: Double?
    let cost: Double?
    let usage: PublicSkill.Usage?
    let started: Double
    var speechMS: Double? = nil
    var voiceWaitMS: Double? = nil
    var firstTextMS: Double? = nil
    static var clock: Double { ProcessInfo.processInfo.systemUptime }
    static func amount(_ value: Double?) -> String {
        guard let value else { return "Cost pending" }
        if value == 0 { return "₹0" }
        return "₹" + value.formatted(.number.locale(Locale(identifier:"en_IN")).precision(.fractionLength(2...9)))
    }
    static func latency(_ ms: Double) -> String {
        ms < 1 ? "<1 ms" : "\(Int(ms.rounded())) ms"
    }
    var summary: String { Self.latency(elapsedMS) + " · " + Self.amount(cost) }
}
