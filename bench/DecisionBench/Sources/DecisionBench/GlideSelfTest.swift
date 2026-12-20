import Foundation

func runGlideSelfTest() -> [String] {
    var failures = runGlideSelfTestLegacy()
    failures.append(contentsOf: runGlideSelfTestExpanded())
    return failures
}
