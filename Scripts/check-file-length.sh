#!/bin/sh
# Stops the commit when a file has more lines than the limit. Ruff has no file length rule; SwiftLint has file_length with the same limit.
max=500
status=0
for file in "$@"; do
    lines=$(($(wc -l <"$file")))
    if [ "$lines" -gt "$max" ]; then
        echo "$file:$((max + 1)):1: error: the file has $lines lines, the limit is $max. Split it into modules."
        status=1
    fi
done
exit $status
