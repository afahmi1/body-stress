// Parity tool: run the Swift engine on inputs exported by `body_stress.py export-inputs`
// and write its bins, episodes and day labels as JSON for replay/parity.py to compare.
import BodyStressCore
import Foundation

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("usage: body-stress-parity INPUTS.json OUTPUT.json\n".data(using: .utf8)!)
    exit(2)
}
let inputs = try JSONDecoder().decode(EngineInputs.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
let started = Date()
let out = BodyStressEngine.compute(inputs)
let elapsed = Date().timeIntervalSince(started)
let enc = JSONEncoder()
enc.outputFormatting = [.sortedKeys]
try enc.encode(out).write(to: URL(fileURLWithPath: args[2]))
print("swift engine: \(out.bins.count) bins, \(out.episodes.count) episodes, \(out.days.count) days in \(String(format: "%.2f", elapsed)) s")
