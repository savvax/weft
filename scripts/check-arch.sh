#!/bin/bash
# Architecture rules that the compiler does not enforce.
# Exit status is the number of violated rules (0 = all good).
set -u
cd "$(dirname "$0")/.."
fails=0
fail() { echo "check-arch: $*" >&2; fails=$((fails + 1)); }

# Swift sources of a directory, without comments-only noise.
swift_files() { find "$1" -name '*.swift' -type f | sort; echo /dev/null; }

# 1. Allowed imports per module (SwiftPM does not forbid importing a module that is not a dependency).
check_imports() {
  local dir=$1 allowed=$2
  local bad
  bad=$(grep -HnE '^\s*(@testable\s+|@preconcurrency\s+)?import\s+' $(swift_files "$dir") 2>/dev/null |
    awk -v allowed=" $allowed " '{ line=$0; sub(/^[^:]*:[0-9]+:[[:space:]]*/, "", line);
      sub(/^@[a-z]+[[:space:]]+/, "", line); split(line, w, /[[:space:]]+/); m=w[2];
      if (index(allowed, " " m " ") == 0) print $0 }')
  [ -n "$bad" ] && fail "forbidden import in $dir:"$'\n'"$bad"
}
check_imports Sources/WeftShared ""
check_imports Sources/WeftCore "WeftShared"
check_imports Sources/WeftEngine "WeftCore WeftShared Dispatch"
check_imports Sources/WeftSystem "WeftEngine WeftCore WeftShared Darwin Dispatch Network SystemConfiguration Foundation OSLog ServiceManagement Synchronization"
check_imports Sources/WeftUI "WeftCore WeftShared SwiftUI Charts Observation Foundation"
check_imports Sources/weft-helper "WeftShared Darwin Security"

# 2. Dispatch in WeftEngine only in EngineActor.swift.
bad=$(grep -lE '^\s*import\s+Dispatch' $(swift_files Sources/WeftEngine) | grep -v '/EngineActor.swift$')
[ -n "$bad" ] && fail "Dispatch imported outside EngineActor.swift: $bad"

# 3. `unsafe` only in WeftSystem, weft-helper and EngineActor.swift.
bad=$(grep -HnwE 'unsafe|Unsafe[A-Za-z]*|nonisolated\(unsafe\)' \
  $(swift_files Sources/WeftShared) $(swift_files Sources/WeftCore) $(swift_files Sources/WeftEngine) \
  $(swift_files Sources/WeftUI) | grep -v '/WeftEngine/EngineActor.swift:' | grep -vE ':[0-9]+:\s*//')
[ -n "$bad" ] && fail "unsafe outside the system layer:"$'\n'"$bad"

# 4. No fatalError, try!, as! outside tests (precondition is allowed for impossible states).
bad=$(grep -HnE 'fatalError\(|try!|as!' $(swift_files Sources) | grep -vE ':[0-9]+:\s*//')
[ -n "$bad" ] && fail "fatalError / try! / as! in Sources:"$'\n'"$bad"

# 5. Files at most 300 lines.
for f in $(swift_files Sources) $(swift_files Tests); do
  n=$(wc -l <"$f")
  [ "$n" -gt 300 ] && fail "$f has $n lines (limit 300)"
done

# 6. Helper: at most 650 lines of own code (non-blank, non-comment).
n=$(cat $(swift_files Sources/weft-helper) | grep -vE '^\s*$|^\s*//' | wc -l | tr -d ' ')
[ "$n" -gt 650 ] && fail "weft-helper has $n code lines (limit 650)"

# 7. WeftEngine never awaits; WeftCore has no classes, no randomness, no clocks.
bad=$(grep -HnwE 'await|async' $(swift_files Sources/WeftEngine) | grep -vE ':[0-9]+:\s*//')
[ -n "$bad" ] && fail "await/async in WeftEngine:"$'\n'"$bad"
bad=$(grep -HnE '\b(class|actor)\s+[A-Z]|\.random|random\(|Date\(\)|ContinuousClock|SuspendingClock' \
  $(swift_files Sources/WeftCore) | grep -vE ':[0-9]+:\s*//')
[ -n "$bad" ] && fail "class, actor, randomness or clock in WeftCore:"$'\n'"$bad"

# 8. No global mutable state: `static var` and file-level `var` in Sources.
bad=$(grep -HnE '^\s*(public |private |fileprivate |internal )?static var ' $(swift_files Sources) |
  grep -vE ':[0-9]+:\s*//')
[ -n "$bad" ] && fail "static var (global mutable state):"$'\n'"$bad"
bad=$(grep -HnE '^(public |private |fileprivate |internal )?var ' $(swift_files Sources) | grep -v '/main.swift:')
[ -n "$bad" ] && fail "file-level var (global mutable state):"$'\n'"$bad"

# 9. Classes are final.
bad=$(grep -HnE '^\s*(@[A-Za-z]+\s+)*(public |internal |private |fileprivate )?class\s+[A-Z]' $(swift_files Sources) |
  grep -v 'final class')
[ -n "$bad" ] && fail "non-final class:"$'\n'"$bad"

if [ "$fails" -eq 0 ]; then echo "check-arch: ok"; fi
exit "$fails"
