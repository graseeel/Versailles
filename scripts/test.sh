#!/bin/sh
# Runs on a Mac the same tests the CI runs (.github/workflows/ci.yml calls this script).
# Extra arguments go to `swift test`, for example:
#   scripts/test.sh --filter VersaillesCoreTests
#
# This is the only place with the list of skipped tests. Tests tagged .requiresTCC /
# .requiresAqua are skipped, not failed, on the CI runner: they carry .enabled(if:)
# guards (missing TCC grant / non-Aqua session) and are also excluded by name below.
# Run them locally via VersaillesTestHost in an Aqua session
# (docs/arquitetura/testhost.md). Microphone capture and file-backed SpeechAnalyzer
# sessions also stay out of the unprivileged runner. Concrete provider construction
# skips itself with a reason when the pt-BR SpeechTranscriber locale is unavailable.
# Real TTS is Aqua-only. Keychain writes and AppKit panels require the signed TestHost
# in Aqua.
set -eu

cd "$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"

# Swift Testing starts every test of a target at once. The Runtime ones are thousands: on a CI runner with three cores
# some waited minutes for a turn in the middle of a request, and its time limit ran out. 64 at a time also finish sooner.
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-64}"

# Says where the tests stopped, if they do. `exec` keeps this process number, so it knows which run is its own.
scripts/where-tests-stop.sh $$ &

exec swift test -Xswiftc -warnings-as-errors \
    --skip 'DobraPanelTests' \
    --skip 'confirmationClickReadsARealEvent' \
    --skip 'AppShellPanelTests' \
    --skip 'InvocationPanelWindowTests' \
    --skip 'screenCaptureKitListsDisplaysInGlobalPoints' \
    --skip 'screenCaptureKitCapturesOneJPEGFrameWithinPixelBudget' \
    --skip 'screenCaptureKitStreamsFirstFrameThenHonorsCancellation' \
    --skip 'accessibilityReaderSnapshotsFrontmostApplicationWithStructuralInvariants' \
    --skip 'accessibilityReaderRecordsSnapshotLatencyMeasurements' \
    --skip 'accessibilityReaderHitTestsTopLeftGlobalPoints' \
    --skip 'accessibilityReaderValidatesActionsAndMissingElementsBeforePerformingEffects' \
    --skip 'eventTapStartsAndStopsWhenInputMonitoringGranted' \
    --skip 'droppingDriverWhileMonitoringDoesNotLeak' \
    --skip 'liveCapture' \
    --skip 'AppleSpeechFileTranscriptionTests' \
    --skip 'AppleTTSTerminationTests' \
    --skip 'keychainSecretStoreRoundTripsAndDeletesTestSecret' \
    --skip 'keychainRoundTripOverwriteSingleFallbackLogAndConcurrentSameNewKey' \
    --skip 'keychainErrorsNeverContainSecretValuesAndSurfaceAsSystem' \
    "$@"
