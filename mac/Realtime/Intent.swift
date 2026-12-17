import Foundation

/// Declarative predicates chosen by the semantic producer. Coordinates here
/// are fractions of the authorized view, independent of encoder resolution.
@available(macOS 14, *)
struct RTVisualRule: Sendable, Equatable, Decodable {
    enum Metric: String, Decodable { case chroma, luminance, rgbDistance }
    enum Trigger: String, Decodable { case once, appearance, replacement, relocation }
    enum Missing: String, Decodable { case wait, review, advance }
    let equivalentPair: Bool?
    let metric: Metric
    let range: [Double]
    let reference: [Double]?
    let area: [Double]
    let fill: [Double]?
    let aspect: [Double]?
    let region: [Double]
    let trigger: Trigger
    let missing: Missing
    var recurring: Bool { trigger != .once }

    static let schema: [String:Any] = {
        func vector(_ length:Int, _ description:String) -> [String:Any] {
            ["type":"array","items":["type":"number"],"minItems":length,"maxItems":length,
             "description":description]
        }
        let properties: [String:Any] = [
            "equivalentPair":["type":"boolean","description":"True only if exactly two disconnected regions are interchangeable for the same action. Otherwise require uniqueness."],
            "metric":["type":"string","enum":["chroma","luminance","rgbDistance"]] as [String:Any],
            "reference":vector(3,"RGB in 0..1. Required only for rgbDistance."),
            "range":vector(2,"Inclusive min,max in 0..1. Chroma = max minus min RGB. RGB distance = maximum channel difference from reference."),
            "area":vector(2,"Min,max component area as fractions of the search region."),
            "fill":vector(2,"Optional min,max foreground fraction of the component bounding box."),
            "aspect":vector(2,"Optional min,max width divided by height."),
            "region":vector(4,"Normalized left,top,right,bottom search extent. Include only the intended area."),
            "trigger":["type":"string","enum":["once","appearance","replacement","relocation"],
                "description":"appearance requires disappearance before another activation; replacement also allows new intrinsic appearance; relocation also treats position changes as new. Repeat only when explicitly requested."] as [String:Any],
            "missing":["type":"string","enum":["wait","review","advance"],
                "description":"On absence, wait for appearance, review with model, or finish this step after prior delivery."] as [String:Any]]
        return ["type":"object","properties":properties,"additionalProperties":false,
                "required":["metric","range","area","region","trigger","missing"]]
    }()

    static func parse(_ object: Any) throws -> RTVisualRule {
        guard let fields = object as? [String:Any],
              let allowed = schema["properties"] as? [String:Any],
              Set(fields.keys).isSubset(of:allowed.keys), !fields.values.contains(where: { $0 is NSNull })
        else { throw Invalid.rule }
        let r = try JSONDecoder().decode(Self.self, from:JSONSerialization.data(withJSONObject:fields))
        func interval(_ pair:[Double], max:Double = 1) -> Bool {
            pair.count == 2 && pair[0] >= 0 && pair[0] <= pair[1] && pair[1] <= max
        }
        guard interval(r.range), interval(r.area), r.area[1] > 0,
              r.fill.map({ interval($0) }) ?? true,
              r.aspect.map({ interval($0,max:.greatestFiniteMagnitude) && $0[1] > 0 }) ?? true,
              r.region.count == 4, r.region.allSatisfy({ (0...1).contains($0) }),
              r.region[0] < r.region[2], r.region[1] < r.region[3],
              (r.metric == .rgbDistance) == (r.reference != nil),
              r.reference.map({ $0.count == 3 && $0.allSatisfy { (0...1).contains($0) } }) ?? true,
              r.recurring || r.missing != .advance else { throw Invalid.rule }
        return r
    }
    enum Invalid: Error { case rule }
}
