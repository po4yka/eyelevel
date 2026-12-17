#!/bin/sh
# Use a signed host on macOS with an active Eyelevel extension. Write text reports only.
set -eu
app=${1:?path to Eyelevel.app}
models=${2:?compiled proxy directory}
mode=${3:?clients or hour}
codesign --verify --deep --strict "$app"
test -d "$models/proxy_generator.mlmodelc"
test -d "$models/proxy_estimator.mlmodelc"
reports=$(mktemp -d "${TMPDIR:-/tmp}/eyelevel-check.XXXXXXXX")
echo "Text reports in $reports"

run_host() {
    report="$reports/$1"
    shift
    caffeinate -i open -n -W --stdout "$report" -a "$app" --args "$@"
    cat "$report"
    grep -q '^PASS:' "$report"
    # `open` does not return the status of the host. A report can have a PASS line for the client and a FAIL line for the host.
    ! grep -q '^FAIL' "$report"
}

measure_direct() {
    name=$1
    seconds=$2
    format=$3
    shift 3
    run_host "$name" --measure "$seconds" --camera built-in --format "$format" --proxies "$models" cpuAndGPU "$@"
    grep -q '^active .*Core Media IO' "$reports/$name"
    grep -q '^proxy graphs .*cpuAndGPU, bypass: false' "$reports/$name"
}

check_calls() {
    awk '
        /^generator \(/ { generator = $2 }
        /^estimator \(/ { estimator = $2 }
        /^host outcomes of the complete run: published [0-9]+$/ { frames = $NF }
        /^published frames that did not reach the client: 0$/ { matched = 1 }
        END { exit !(matched && frames > 0 && generator == "(" frames ")" && estimator == generator) }
    ' "$reports/$1" || { echo "Check publication, delivery and prediction counts in $1" >&2; exit 1; }
}

case "$mode" in
    clients)
        # Let all finite checks finish if any foreground check fails.
        trap 'wait' EXIT
        measure_direct first 19 1280x720 &
        first=$!
        sleep 12
        run_host restart --check restart &
        reader=$!
        run_host live --check live
        run_host slow --check slow &
        slow=$!
        sleep 2
        run_host concurrent --check live
        wait "$slow"
        wait "$first"
        run_host neutral --check neutral
        measure_direct second 8 1920x1080 &
        second=$!
        wait "$reader"
        wait "$second"
        check_calls first
        check_calls second
        measure_direct stress 15 1280x720 --stress-path
        grep -q '^stress verified:' "$reports/stress"
        ;;
    hour)
        measure_direct hour 3600 1280x720
        grep -q '^MEASURED .*window 3600.0 s' "$reports/hour"
        ;;
    *) echo "Use clients or hour." >&2; exit 2 ;;
esac
