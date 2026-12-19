#!/bin/sh
# Run the unsigned host directly. Never open the GUI or request a camera.
set -eu
mode=--measure
if [ "${1:-}" = --verify-delivery ]; then
    mode=--verify-delivery
    shift
fi
host=${1:?host executable}
seconds=${2:-3}
models=${3:-}
status=0
run_local() {
    "$host" "$mode" "$seconds" --source synthetic --output local "$@" || status=1
}
check_gpu() {
    report=$("$host" "$mode" "$seconds" --source synthetic --output local --format "$size" --proxies "$models" cpuAndGPU) || status=1
    printf '%s\n' "$report"
    # Check the real graphs. Wall times depend on machine load.
    if ! printf '%s\n' "$report" | awk '
        /^submitted / { frames = $2 + 0 }
        /^startup generator / { starts++; once = ($3 == "(1)") }
        /^generator / { calls = $2 }
        END { exit !(frames > 0 && starts == 1 && once && calls == "(" frames ")") }
    '; then
        echo "Expected one generator warm-up and one prediction per submitted frame." >&2
        status=1
    fi
}
for size in 1280x720 1920x1080; do
    run_local --format "$size"
    run_local --format "$size" --bypass
    if [ -n "$models" ]; then
        run_local --format "$size" --proxies "$models" cpuOnly
        check_gpu
        for units in cpuAndNeuralEngine all; do
            run_local --format "$size" --proxies "$models" "$units"
        done
    fi
done
exit "$status"
