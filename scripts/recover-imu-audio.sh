# Shared by the bounded recorder and continuous stream. Caller owns the lock and snapshots.
matching_audio() {
    python3 - "$dest/before.json" "$1" <<'PY'
import json,sys
def channels(path):
    rows=json.load(open(path))["audio"]
    return {key for key in ("coreaudio_device_input","coreaudio_device_output") if any(r.get(key) for r in rows)}
before=channels(sys.argv[1])
sys.exit(0 if before <= channels(sys.argv[2]) else 1)
PY
}
verified_audio() {
    # The route setter may return before the Bluetooth audio profile finishes changing.
    # Compare the three device UIDs privately and keep only redacted public snapshots.
    "$work/audio-route" snapshot > "$work/current-routes" || return 1
    if [ "${2:-}" = stream ]; then
        # A missing peer can otherwise pass when the original default routes were all local.
        python3 -c 'import json,sys; sys.exit(len(json.load(open(sys.argv[1]))["firmware"]) != 1)' "$1" || return 1
    fi
    python3 "$root/scripts/verify-audio-recovery.py" "$dest/before.json" "$1" "$work/routes" "$work/current-routes"
}
recover() {
    sleep 2
    python3 "$root/scripts/inventory.py" > "$dest/recovery.json"
    for attempt in 1 2; do
        if ! matching_audio "$dest/recovery.json" || { [ "$attempt" = 2 ] && [ "${1:-}" = stream ]; }; then
            PODS_ADDRESS="$address" "$root/scripts/run-probe.sh" "$app" "$dest/restore-$attempt" restore-audio || :
        fi
        for delay in 1 2 3; do
            sleep "$delay"
            python3 "$root/scripts/inventory.py" > "$dest/after.json"
            if matching_audio "$dest/after.json" && "$work/audio-route" restore "$work/routes"; then
                sleep 2
                python3 "$root/scripts/inventory.py" > "$dest/after.json"
                if verified_audio "$dest/after.json" "${1:-}"; then
                    sleep 3
                    python3 "$root/scripts/inventory.py" > "$dest/after.json"
                    if verified_audio "$dest/after.json" "${1:-}"; then
                        echo 'audio endpoints, default routes and rates verified twice after restoration' > "$dest/recovery-status.txt"
                        return 0
                    fi
                fi
            fi
        done
        cp "$dest/after.json" "$dest/recovery.json"
    done
    echo 'audio endpoint or default route restoration unverified' > "$dest/recovery-status.txt"
    return 1
}
