#!/bin/sh
# Runs the container command. When ADB_CONNECT is set and the command starts
# an adb server, a background loop also keeps the listed network devices
# connected (adb connect), reconnecting them after they drop off.
# Without ADB_CONNECT this only execs the command.
set -e

if [ -z "${ADB_CONNECT:-}" ]; then
    exec "$@"
fi

# Sets command to the adb command word and port to the server port, skipping
# global options. Leaves command empty when the container does not run adb.
parse() {
    command=
    port=${ANDROID_ADB_SERVER_PORT:-5037}
    [ "${1##*/}" = adb ] || return 0
    shift
    option=
    for arg; do
        if [ -n "$option" ]; then
            value=$arg
        else
            case "$arg" in
                -[stHPL]) option=$arg; continue ;;
                -[stHPL]*) option=${arg%"${arg#??}"}; value=${arg#??} ;;
                -*) continue ;;
                *) command=$arg; return 0 ;;
            esac
        fi
        case "$option" in
            -P) port=$value ;;
            -L) case "$value" in
                    tcp:*) port=${value##*:} ;;
                    *) port= ;; # not a TCP port to wait for
                esac ;;
        esac
        option=
    done
}
parse "$@"

if [ "$command" != server ]; then
    exec "$@"
fi

# Leave an invalid port to adb to report, without the loop.
port=${port#"${port%%[!0]*}"} # drop leading zeros, which printf reads as octal
case "$port" in
    ''|*[!0-9]*)
        echo "ADB_CONNECT: no TCP server port found, not connecting" >&2
        exec "$@"
        ;;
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

connect() {
    # adb names a device given without a port host:5555.
    case "$1" in
        *:*) serial=$1 ;;
        *) serial=$1:5555 ;;
    esac
    # adb keeps a transport that dropped or never finished the handshake as
    # offline and answers "already connected" for it, so drop it first.
    if printf '%s\n' "$devices" | grep -qxF "$serial	offline"; then
        adb -P "$port" disconnect "$serial" >/dev/null 2>&1 || true
    fi
    # Log changes only, not "already connected" every interval.
    out=$(adb -P "$port" connect "$1" 2>&1) || true
    case "$out" in
        "already connected"*) ;;
        *) echo "$out" ;;
    esac
}

(
    set -f # host entries are not file name patterns
    waited=0
    while ! listening; do
        sleep 1
        waited=$((waited + 1))
        if [ "$waited" -eq 60 ]; then
            echo "ADB_CONNECT: nothing listens on port $port after 60 s, still waiting" >&2
        fi
    done
    while :; do
        devices=$(adb -P "$port" devices 2>/dev/null) || devices=
        # In parallel, so one host that does not answer does not delay the others.
        for host in $(echo "$ADB_CONNECT" | tr ',' ' '); do
            connect "$host" &
        done
        wait
        sleep "$interval"
    done
) &

exec "$@"
