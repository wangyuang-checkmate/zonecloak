import Foundation

// Experiments H1/H2 only; compiled on the runner by ci/spike/h1.sh, never shipped.
//
// The whole interface between the H1 helper and its clients: one call, one string back.
// The Objective-C name is fixed so that the helper and every client describe the same
// interface, whatever module name the compiler gives each program.
@objc(ZCH1Protocol)
protocol ZCH1Protocol {
    func hello(_ tag: String, withReply reply: @escaping (String) -> Void)
}
