#!/bin/sh
# Runs the container command. When ADB_CONNECT is set and the command starts
# an adb server, a background loop also keeps the listed network devices
# connected (adb connect), reconnecting them after they drop off.
# Without ADB_CONNECT this only execs the command.
set -e

if [ -z "${ADB_CONNECT:-}" ]; then
    exec "$@"
fi

port=5037
is_server=
prev=
for arg in "$@"; do
    case "$arg" in
        server) is_server=1 ;;
    esac
    if [ "$prev" = "-P" ]; then
        port=$arg
    fi
    prev=$arg
done

if [ -z "$is_server" ]; then
    exec "$@"
fi

# Leave an invalid port to adb to report, without the loop.
port=${port#"${port%%[!0]*}"} # drop leading zeros, which printf reads as octal
case "$port" in
    ''|*[!0-9]*) exec "$@" ;;
esac
if [ "${#port}" -gt 5 ] || [ "$port" -gt 65535 ]; then
    exec "$@"
fi

interval=${ADB_CONNECT_INTERVAL:-30}
case "$interval" in
    ''|*[!0-9]*|0|00*)
        echo "ADB_CONNECT_INTERVAL must be a positive number of seconds, using 30" >&2
        interval=30
        ;;
esac
hexport=$(printf '%04X' "$port")

# Any adb client command starts its own server when none is running, which
# would race with the server started below. Wait until something listens on
# the port before the first adb connect.
listening() {
    grep -qs "^ *[0-9]*: [0-9A-F]*:$hexport [0-9A-F]*:0000 0A " /proc/net/tcp /proc/net/tcp6
}

(
    set -f # host entries are not file name patterns
    while ! listening; do
        sleep 1
    done
    while :; do
        for host in $(echo "$ADB_CONNECT" | tr ',' ' '); do
            # Log changes only, not "already connected" every interval.
            out=$(adb -P "$port" connect "$host" 2>&1) || true
            case "$out" in
                "already connected"*) ;;
                *) echo "$out" ;;
            esac
        done
        sleep "$interval"
    done
) &

exec "$@"
