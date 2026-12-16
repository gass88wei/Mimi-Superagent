// Offline JSON-lines adapter. Inputs contain no current click, target label or scorer result.
import Foundation
import CoreGraphics

typealias Solver = RTSpatialSolver

private struct Input: Decodable {
    struct Center: Decodable {
        let x, y: Double
        let hole: Bool
        var region: Solver.Region { .init(center:CGPoint(x:x,y:y),hasHole:hole) }
    }
    let width, height: Int
    let scale, x, y, screenWidth, ox, oy: Double
    let columns: Int?
    let data: Data
    let a,b: Center
    let previous: [Double]?

    func evaluate() -> [String:Any]? {
        guard let grid = Solver.Grid(screenWidth:screenWidth,windowOrigin:CGPoint(x:ox,y:oy),columns:columns),
              previous == nil || previous?.count == 2 else { return nil }
        let frame = Solver.Mask(width:width,height:height,origin:CGPoint(x:x,y:y),scale:scale,pixels:data)
        let history = previous.map { CGPoint(x:$0[0],y:$0[1]) }
        guard let result = Solver.solve(frame,regions:.init(a:a.region,b:b.region),previous:history,grid:grid)
        else { return nil }
        return ["selected":result.selected,"choices":result.choices.map {
            ["score":$0.score, "area":$0.area, "depth":$0.euclideanDepth, "chess":$0.chessboardDepth,
             "x":$0.point.x, "y":$0.point.y]
        }]
    }
}

@main struct SpatialProbe {
    static func main() throws {
        let decoder = JSONDecoder()
        while let line = readLine() {
            let input = try decoder.decode(Input.self,from:Data(line.utf8))
            let body = input.evaluate() ?? ["abstained":true]
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:body)+Data([10]))
        }
    }
}
