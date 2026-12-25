#!/bin/sh
# Fails when a portable target imports a platform-specific framework or contains an
# unallowlisted trapping API. A trap can be allowed only with a reasoned
# `// portable-allow-trap: <reason>` comment on the same or immediately preceding line.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TARGETS="
Sources/VersaillesCore
Sources/VersaillesProviders
Sources/VersaillesPlatform
Sources/VersaillesRuntime
Sources/VersaillesTestSupport
Sources/versailles-mcp
"
FORBIDDEN='AppKit|CoreGraphics|ScreenCaptureKit|AVFoundation|Speech|Security|ApplicationServices|Cocoa|Combine|OSLog|Darwin|Glibc|Musl|WinSDK|os'
# Normalize each file into awk strings so imports split across lines or placed after
# semicolons are still checked. Check both the raw text and a copy with block and line
# comments removed: the raw pass is conservative inside strings/comments, while the
# stripped pass catches comment fragments used as whitespace inside an import.
PATTERN="(^|\n|;)[ \t]*(@[_A-Za-z]+[ \t\n]+)?import[ \t\n]+((struct|class|enum|protocol|typealias|func|var)[ \t\n]+)?(${FORBIDDEN})(\.|[ \t\n]|$)"
TRAP_PATTERN='(preconditionFailure|precondition|fatalError)[ \t]*[(]'

# The checks below read each file character by character. Only a file with one of these words on some line can fail
# them, so grep picks those first: it is the difference between 800 awk processes and fewer than 200.
IMPORT_WORDS="(^|[^A-Za-z0-9_])(${FORBIDDEN})"
TRAP_WORDS='preconditionFailure|precondition|fatalError'

status=0
for target in $TARGETS; do
    directory="$ROOT/$target"
    if [ ! -d "$directory" ]; then
        printf '%s\n' "check-portable: missing portable target directory: $target" >&2
        status=1
        continue
    fi

    matches=$(find "$directory" -type f -name '*.swift' -exec grep -lE "$IMPORT_WORDS" {} + | while IFS= read -r file; do
        awk -v pattern="$PATTERN" '
            {
                raw = raw "\n" $0
                line = $0
                output = ""
                for (position = 1; position <= length(line); position++) {
                    character = substr(line, position, 1)
                    nextCharacter = substr(line, position + 1, 1)

                    if (blockDepth > 0) {
                        if (character == "/" && nextCharacter == "*") {
                            blockDepth++
                            position++
                        } else if (character == "*" && nextCharacter == "/") {
                            blockDepth--
                            position++
                        }
                        continue
                    }

                    if (inString) {
                        output = output character
                        if (stringEscaped) {
                            stringEscaped = 0
                        } else if (character == "\\") {
                            stringEscaped = 1
                        } else if (character == "\"") {
                            inString = 0
                        }
                        continue
                    }

                    if (character == "/" && nextCharacter == "*") {
                        blockDepth = 1
                        position++
                        output = output " "
                        continue
                    }
                    if (character == "/" && nextCharacter == "/") {
                        break
                    }
                    if (character == "\"") {
                        inString = 1
                        stringEscaped = 0
                    }
                    output = output character
                }
                normalized = normalized "\n" output
            }
            END { if ((raw ~ pattern) || (normalized ~ pattern)) print FILENAME }
        ' "$file"
    done)
    if [ -n "$matches" ]; then
        printf '%s\n' "check-portable: forbidden import in $target:" >&2
        printf '%s\n' "$matches" >&2
        status=1
    fi

    trap_matches=$(find "$directory" -type f -name '*.swift' -exec grep -lE "$TRAP_WORDS" {} + | while IFS= read -r file; do
        awk -v pattern="$TRAP_PATTERN" '
            function hasAllowance(line) {
                return line ~ /\/\/[ \t]*portable-allow-trap:[ \t]*[^ \t]/
            }
            {
                rawLine[FNR] = $0
                line = $0
                output = ""
                for (position = 1; position <= length(line); position++) {
                    character = substr(line, position, 1)
                    nextCharacter = substr(line, position + 1, 1)

                    if (blockDepth > 0) {
                        if (character == "/" && nextCharacter == "*") {
                            blockDepth++
                            position++
                        } else if (character == "*" && nextCharacter == "/") {
                            blockDepth--
                            position++
                        }
                        continue
                    }

                    if (inString) {
                        output = output character
                        if (stringEscaped) {
                            stringEscaped = 0
                        } else if (character == "\\") {
                            stringEscaped = 1
                        } else if (character == "\"") {
                            inString = 0
                        }
                        continue
                    }

                    if (character == "/" && nextCharacter == "*") {
                        blockDepth = 1
                        position++
                        output = output " "
                        continue
                    }
                    if (character == "/" && nextCharacter == "/") {
                        break
                    }
                    if (character == "\"") {
                        inString = 1
                        stringEscaped = 0
                    }
                    output = output character
                }
                normalizedLine[FNR] = output
            }
            END {
                for (lineNumber = 1; lineNumber <= FNR; lineNumber++) {
                    previousRaw = lineNumber > 1 ? rawLine[lineNumber - 1] : ""
                    if (((rawLine[lineNumber] ~ pattern) || (normalizedLine[lineNumber] ~ pattern)) &&
                        !hasAllowance(rawLine[lineNumber]) && !hasAllowance(previousRaw)) {
                        print FILENAME ":" lineNumber ":" rawLine[lineNumber]
                    }
                }
            }
        ' "$file"
    done)
    if [ -n "$trap_matches" ]; then
        printf '%s\n' "check-portable: unallowlisted trap in $target:" >&2
        printf '%s\n' "$trap_matches" >&2
        status=1
    fi
done

# The tests of the portable targets also run on Linux. Only their imports are checked, and one under
# `#if canImport(...)` or `#if os(...)` is allowed.
TEST_TARGETS="
Tests/VersaillesCoreTests
Tests/VersaillesProvidersTests
Tests/VersaillesPlatformTests
Tests/VersaillesRuntimeTests
"
TEST_PATTERN="^[ \t]*(@[_A-Za-z]+[ \t]+)*import[ \t]+((struct|class|enum|protocol|typealias|func|var)[ \t]+)?(${FORBIDDEN})([.; \t]|\$)"

for target in $TEST_TARGETS; do
    directory="$ROOT/$target"
    [ -d "$directory" ] || continue

    matches=$(find "$directory" -type f -name '*.swift' -exec awk -v pattern="$TEST_PATTERN" '
        FNR == 1 { depth = 0; guarded = 0 }
        /^[ \t]*#if/ { depth++; if (!guarded && /(canImport|os)[ \t]*[(]/) guarded = depth; next }
        /^[ \t]*#elseif/ { if (!guarded && /(canImport|os)[ \t]*[(]/) guarded = depth; next }
        /^[ \t]*#endif/ { if (guarded == depth) guarded = 0; depth--; next }
        !guarded && $0 ~ pattern { print FILENAME ":" FNR ":" $0 }
    ' {} +)
    if [ -n "$matches" ]; then
        printf '%s\n' "check-portable: forbidden import in $target:" >&2
        printf '%s\n' "$matches" >&2
        status=1
    fi
done

if [ "$status" -ne 0 ]; then
    exit "$status"
fi

printf '%s\n' 'check-portable: portable targets have no forbidden imports or unallowlisted traps'
