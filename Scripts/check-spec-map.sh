#!/bin/sh
# Gives a warning when staged code of a mapped path changes and its spec does not.
# The map is docs/specs/MAP: "<path prefix> <spec file>" on each line.
# It never stops the commit: a change without a behavior change uses the trailer "Spec-Impact: none".
staged=$(git diff --cached --name-only)
while read -r prefix spec; do
    case "$prefix" in '' | '#'*) continue ;; esac
    [ -f "$spec" ] || echo "spec map: $spec does not exist (path $prefix)"
    if echo "$staged" | grep -q "^$prefix" && ! echo "$staged" | grep -qx "$spec"; then
        echo "spec map: $prefix changed and $spec did not. Update the spec, or add the trailer 'Spec-Impact: none'."
    fi
done <docs/specs/MAP
exit 0
