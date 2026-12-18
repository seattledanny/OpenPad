import Foundation
import OpenPadCore

// Headless engine tests: swift run -c release openpad-test
//   openpad-test                      all checks (includes the short djay replay, 66-92 s)
//   openpad-test djay                 only the djay OSC replay, full window (53-255 s, ~3.5 min)
//   openpad-test fa                   only the v0.6 phrase math (pure, no engine)
//   openpad-test l                    only the v0.9 Lights checks
//   openpad-test phrase               only the v0.6 phrase checks on the djay replay (53-245 s, ~3.2 min)
//   openpad-test replay PORT FROM TO  only send the djay capture to 127.0.0.1:PORT (check with tools/osc-listen.py)
// Never run two at once: they share the Link session.
let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "djay": exit(Smoke.runDjay())
case "fa": exit(Smoke.runFA())
case "phrase": exit(Smoke.runPhraseReplay())
case "ea": exit(Smoke.runEA())
case "eb": exit(Smoke.runEB())
case "ec": exit(Smoke.runEC())
case "ga": exit(Smoke.runGA())   // v0.7: tag I/O (pure, temp files)
case "gc": exit(Smoke.runGC())
case "g": exit(Smoke.runG())     // v0.7: engine + fixture library + live tagger
case "h": exit(Smoke.runH())     // v0.8: saved mappings / layouts / devices, .openpad export + import
case "he": exit(Smoke.runHE())   // v0.8 piece E: loaded/unsaved, auto-load ask, device confirm, community
case "l": exit(Smoke.runL())     // v0.9: Lights tab (LED mapping from the page's light show, tilt, settings)
case "replay":
    guard args.count == 4, let p = UInt16(args[1]), let a = Double(args[2]), let b = Double(args[3]) else {
        print("usage: openpad-test replay PORT FROM TO"); exit(2) }
    exit(Smoke.replayOnly(port: p, from: a, to: b))
case nil: exit(Smoke.run())
default: print("usage: openpad-test [djay | phrase | fa | ea | eb | ec | ga | gc | g | h | he | l | replay PORT FROM TO]"); exit(2)
}
