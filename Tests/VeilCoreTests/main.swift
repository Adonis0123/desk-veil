import Foundation

let suites: [(String, [TestCase])] = [
    ("identity", identityTests),
    ("strategy", strategyTests),
    ("input", inputTests),
    ("ddc", ddcTests),
    ("journal", journalTests),
    ("session", sessionTests),
    ("protocol", protocolTests),
    ("session guards", sessionGuardTests),
    ("ledger", ledgerTests),
    ("identity guards", identityGuardTests),
    ("policy guards", policyGuardTests),
    ("protocol guards", protocolGuardTests),
    ("session ownership", sessionOwnershipTests),
    ("journal revisions", journalRevisionTests),
    ("attribution", attributionTests),
    ("standby", standbyTests),
    ("authentication", authenticationTests),
    ("reporting", reportingTests),
    ("onboarding", onboardingTests),
    ("lock screen safety", lockScreenSafetyTests),
    ("panel care", panelCareTests),
]

// Line buffering keeps the name of a test that kills the process in the output.
setlinebuf(stdout)

var passed = 0
var failed = 0
for (suite, cases) in suites {
    for test in cases {
        do {
            try test.body()
            passed += 1
            print("ok    \(suite): \(test.name)")
        } catch let failure as ExpectationFailure {
            failed += 1
            print("FAIL  \(suite): \(test.name) (line \(failure.line)): \(failure.message)")
        } catch {
            failed += 1
            print("FAIL  \(suite): \(test.name): \(error)")
        }
    }
}
print("\(passed) passed, \(failed) failed")
// A runner that found nothing to run must not look like a pass.
exit(failed == 0 && passed >= 20 ? 0 : 1)
