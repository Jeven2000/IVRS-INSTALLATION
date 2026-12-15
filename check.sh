#!/usr/bin/env bash
# Standalone local diagnostics. Optional direct Discord summaries.
set -uo pipefail
export LC_ALL=C
die() { echo "$*" >&2; exit 1; }
# Direct Discord delivery. Keep the webhook out of Git, logs and curl arguments.
set +x
hook_file=/root/.ivrs-discord-webhook
valid_hook() {
    [[ $1 =~ ^https://discord\.com/api/webhooks/[0-9]+/[A-Za-z0-9._-]+$ ]]
}
if [[ $# == 1 && $1 == --set-webhook ]]; then
    (( EUID == 0 )) || die 'Use sudo for webhook setup.'
    printf 'Discord webhook URL (hidden): ' >/dev/tty
    IFS= read -rs hook_value </dev/tty || die 'Unable to read webhook.'
    printf '\n' >/dev/tty
    valid_hook "$hook_value" || die 'Expected https://discord.com/api/webhooks/ID/TOKEN'
    umask 077
    hook_tmp=$(mktemp /root/.ivrs-hook.XXXXXXXX)
    trap 'rm -f -- "$hook_tmp"' EXIT
    printf '%s\n' "$hook_value" > "$hook_tmp"
    mv -T "$hook_tmp" "$hook_file"
    echo 'Direct Discord notifications configured. No other action taken.'
    exit 0
fi
report_host=$(hostname || echo unknown)
discord_ready=0
discord_errors=0
discord_init() {
    [[ ${IVRS_REPORTING:-1} != 0 ]] || return 0
    if [[ ! -f $hook_file || -L $hook_file || $(stat -c '%u:%a' "$hook_file" 2>/dev/null) != 0:600 ]] ||
       ! IFS= read -r discord_url < "$hook_file" || ! valid_hook "$discord_url"; then
        echo 'Discord skipped. Configure with --set-webhook.' >&2
    elif command -v curl >/dev/null && [[ -s /etc/ssl/certs/ca-certificates.crt ]]; then
        discord_ready=1
    else
        echo 'Discord unavailable without curl and CA certificates.' >&2
    fi
    return 0
}
discord_send() {
    (( discord_ready )) || return 0
    local message status attempt
    printf -v message 'IVRS %s | %s | %s\n%s' "$mode" "$report_host" "$(TZ=Asia/Manila date '+%F %T %z')" "$1"
    # Escape JSON string content, including line breaks. Disable all mentions.
    message=${message//\\/\\\\}
    message=${message//\"/\\\"}
    message=${message//$'\n'/\\n}
    message=${message//[[:cntrl:]]/ }
    for attempt in 1 2; do
        if status=$(printf 'url = "%s?wait=true"\n' "$discord_url" |
            curl --disable --config - --silent --connect-timeout 3 --max-time 6 \
                --output /dev/null --write-out '%{http_code}' --header 'Content-Type: application/json' \
                --data-binary "{\"allowed_mentions\":{\"parse\":[]},\"content\":\"$message\"}") && [[ $status == 200 ]]; then
            discord_errors=0
            return 0
        fi
        [[ $status == 429 && $attempt == 1 ]] || break
        sleep 2 || :
    done
    printf 'Discord delivery unconfirmed (HTTP %s).\n' "${status:-unavailable}" >&2
    discord_errors=$((discord_errors + 1))
    if (( discord_errors >= 2 )); then
        echo 'Pausing Discord updates until the final report.' >&2
        discord_ready=0
    fi
    return 0
}
verbose=0
case "$#:${1:-}" in
    0:) ;;
    1:--verbose) verbose=1 ;;
    *) echo 'Usage: sudo bash check.sh [--verbose | --set-webhook]' >&2; exit 64 ;;
esac
declare -A count=([PASS]=0 [WARNING]=0 [FAILED]=0 [SKIP]=0 [INFO]=0)
declare -A color=([PASS]=32 [WARNING]=33 [FAILED]=31 [SKIP]=36 [INFO]=34)
batch=''
group='Access'
flush_checks() {
    if [[ -n $batch ]]; then discord_send "$group"$'\n'"$batch"; fi
    batch=''
}
show() {
    local s=$1
    ((count[$s]+=1))
    local line="$s | $2 | ${3:0:200}"
    if (( ${#batch} + ${#line} > 1450 )); then flush_checks; fi
    batch+="$line"$'\n'
    if [[ -t 1 && -z ${NO_COLOR:-} ]]; then
        printf '\033[1;%sm%-8s\033[0m' "${color[$s]}" "$s"
    else
        printf '%-8s' "$s"
    fi
    printf ' %-23s %s\n' "$2" "$3"
}
section() { flush_checks; group=$1; printf '\n== %s ==\n' "$1"; }
details() { if (( verbose )); then printf '%s\n' "$1"; fi; }
probe() {
    local label=$1 rc=0 out level=INFO note='Collected'
    shift
    if ! command -v "$1" >/dev/null; then
        show SKIP "$label" "$1 unavailable"
        return
    fi
    out=$(timeout -k 2 10 "$@" 2>&1) || rc=$?
    if (( rc )); then
        level=WARNING
        note="Incomplete (exit $rc)"
        if (( rc == 124 || rc == 137 )); then note='Timed out'
        elif [[ $1 == smartctl ]] && (( rc & 24 )); then level=FAILED; note="SMART health or attribute failure ($rc)"
        elif [[ $1 == ps && $rc == 1 ]]; then level=INFO; note='No matching processes'
        fi
    else
        case "$label" in
            'Package audit'|'Failed units')
                if [[ -n $out ]]; then level=WARNING; note='Review entries below'
                else level=PASS; note='No entries'; fi ;;
            'Software RAID'|'RAID '*|'Smart Array')
                if grep -Eiq '\[[U_]*_[U_]*\]|degraded|failed|offline|Dgrd|Offln|failure|rebuild|recovery *=' <<< "$out"; then
                    level=WARNING; note='Review array state'
                else note='Review with --verbose'; fi ;;
            'SMART '*) level=PASS; note='No smartctl flags' ;;
            'Space'|'Inodes')
                level=PASS; note='All sampled filesystems below 90%'
                if awk 'NR>1 && $5 ~ /%$/ && $5+0 >= 100 {bad=1} END {exit !bad}' <<< "$out"; then
                    level=FAILED; note='Filesystem at capacity'
                elif awk 'NR>1 && $5 ~ /%$/ && $5+0 >= 90 {bad=1} END {exit !bad}' <<< "$out"; then
                    level=WARNING; note='At least 90% used'
                fi ;;
            'I/O wait')
                note=$(awk 'END {print $16}' <<< "$out")
                if [[ $note =~ ^[0-9]+$ ]]; then
                    if (( note >= 20 )); then level=WARNING; fi
                    note="$note% in last sample"
                else note='Review with --verbose'; fi ;;
            'CPU load'|'Server model') note=${out//$'\n'/ } ;;
            'RAM and swap') note=$(awk '/^Mem:/ {print $7 " available of " $2}' <<< "$out") ;;
            'Package processes') note='Active package tools'; level=WARNING ;;
        esac
    fi
    show "$level" "$label" "$note"
    if [[ $level == FAILED || $level == WARNING ]]; then printf '%s\n' "$out"; else details "$out"; fi
}
pattern='blocked for more than|I/O error|Buffer I/O|blk_update_request|medium error|hardware error|EXT4-fs (error|warning)|JBD2:|aborted journal|remount.*read-only|ata[0-9].*(reset|failed)|scsi.*(abort|error)|nvme.*(timeout|reset)|megaraid.*(fail|error)|out of memory|oom-kill|machine check|thermal throttling|watchdog:.*lockup'
kernel_events() {
    local title=$1 log matches
    shift
    if ! log=$(timeout -k 2 10 "$@" 2>&1); then
        show SKIP "$title" 'Log unavailable or timed out'
        details "$log"
        return
    fi
    if matches=$(grep -Ei "$pattern" <<< "$log" | tail -60); then
        if [[ $title == 'Current kernel' ]] && grep -Eiq 'I/O error|aborted journal|EXT4-fs error|medium error' <<< "$matches"; then
            show FAILED "$title" 'Storage errors recorded this boot'
        else
            show WARNING "$title" 'Check timestamps against the stall'
        fi
        printf '%s\n' "$matches"
    else
        show PASS "$title" 'No matching events in sampled log'
    fi
}
mode=CHECK
discord_init
discord_send 'STARTED | Server health check'
check_exit() {
    local rc=$? result=FINISHED
    if (( rc > 2 )); then result=INTERRUPTED
    elif (( rc == 2 )); then result=FAILED
    elif (( rc == 1 )); then result=WARNING
    fi
    if (( discord_errors >= 2 )); then discord_init; fi
    flush_checks
    discord_send "$result | FAILED ${count[FAILED]} | WARNING ${count[WARNING]} | PASS ${count[PASS]} | SKIP ${count[SKIP]} | INFO ${count[INFO]}"
    exit "$rc"
}
trap check_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
printf 'IVRS server health | %s | %s\n' "$(date -Is)" "$(uname -srmo)"
if (( EUID != 0 )); then show WARNING 'Permissions' 'Run with sudo for full access'; fi
section 'Storage and blocked tasks'
kernel_events 'Current kernel' dmesg -T
if blocked=$(timeout -k 2 8 ps -eLo stat,pid,tid,comm,wchan:36 | awk '$1 ~ /^D/'); then
    if [[ -n $blocked ]]; then
        show WARNING 'Blocked threads' 'D state detected. Repeat to check persistence.'
        printf '%s\n' "$blocked"
    else show PASS 'Blocked threads' 'None at sampling time'; fi
else show WARNING 'Blocked threads' 'Sampling failed'; fi
if opts=$(timeout -k 2 8 findmnt -n -o OPTIONS /); then
    if [[ ,$opts, == *,ro,* ]]; then show FAILED 'Root filesystem' 'Mounted read-only'
    else show PASS 'Root filesystem' 'Mounted read-write'; fi
else show WARNING 'Root filesystem' 'Mount status unknown'; fi
probe 'I/O wait' vmstat 1 3
probe 'Space' df -lhP -x tmpfs -x devtmpfs -x squashfs
probe 'Inodes' df -liP -x tmpfs -x devtmpfs -x squashfs
probe 'Block devices' lsblk -o NAME,TYPE,SIZE,MODEL,ROTA,RO,MOUNTPOINTS
probe 'Disk statistics' cat /proc/diskstats
probe 'Drive latency' iostat -dx 1 2
section 'RAID and drive health'
raid=0
probe 'Software RAID' cat /proc/mdstat
for tool in perccli64 storcli64 storcli perccli /opt/MegaRAID/perccli/perccli64 /opt/MegaRAID/storcli/storcli64; do
    if command -v "$tool" >/dev/null; then
        probe 'RAID virtual disks' "$tool" /call/vall show
        probe 'RAID physical disks' "$tool" /call/eall/sall show
        raid=1
        break
    fi
done
if command -v ssacli >/dev/null; then raid=1; probe 'Smart Array' ssacli ctrl all show config; fi
if (( ! raid )); then show SKIP 'Hardware RAID' 'No supported controller utility found'; fi
if ! command -v smartctl >/dev/null; then show SKIP SMART 'smartctl unavailable'
elif disks=$(timeout -k 2 8 lsblk -dnpo NAME,TYPE); then
    drives=0
    while read -r disk type; do
        [[ $type == disk ]] || continue
        ((drives+=1))
        probe "SMART $disk" smartctl -n standby -H -A -l error "$disk"
    done <<< "$disks"
    if (( ! drives )); then show SKIP SMART 'No disks enumerated'; fi
else show WARNING SMART 'Cannot enumerate disks'; fi
echo 'Hardware RAID may hide physical disks. Check controller logs for drive status.'
section 'System resources'
probe 'Server model' cat /sys/class/dmi/id/{sys_vendor,product_name}
probe 'CPU load' uptime
probe 'CPU' lscpu
probe 'RAM and swap' free -h
probe 'Pressure stalls' cat /proc/pressure/{cpu,io,memory}
probe 'Temperatures' sensors
probe 'PCI controllers' lspci -nn
probe 'Network counters' ip -s link
section 'Services and packages'
probe 'Failed units' systemctl --no-pager --failed --no-legend --plain
probe 'IVRS services' systemctl --no-pager show -p Id -p ActiveState -p SubState apache2 mysql redis-server docker asterisk ssh.service ssh.socket
probe 'Package processes' ps -C dpkg,apt,apt-get,unattended-upgr -o pid,stat,etime,comm,wchan:30
probe 'Package audit' dpkg --audit
kernel_events 'Previous boot' journalctl -k -b -1 --no-pager -n 5000
section 'Summary'
for status in FAILED WARNING PASS SKIP INFO; do printf '%s %s  ' "$status" "${count[$status]}"; done
printf '\nINFO is observational. SKIP means unknown. Use --verbose for full output.\n'
if (( count[FAILED] )); then exit 2; fi
if (( count[WARNING] )); then exit 1; fi
exit 0
