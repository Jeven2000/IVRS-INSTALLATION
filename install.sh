#!/usr/bin/env bash
# ProjectMata IVRS dependency installer (Ubuntu 26.04 LTS, amd64).
# Run with sudo bash install.sh on a dedicated server.
set -Eeuo pipefail
install_start_epoch=$(date +%s)
read -r install_start_uptime _ < /proc/uptime
# System configuration and installed binaries must be readable by service users.
# Credential files and private state use explicit restrictive permissions below.
umask 022
export LC_ALL=C
export DEBIAN_FRONTEND=noninteractive DEBIAN_PRIORITY=critical NEEDRESTART_MODE=a
export UCF_FORCE_CONFFOLD=1

STATE=/var/lib/ivrs-installer
LOG=/var/log/ivrs-install.log
BASE=https://downloads.asterisk.org/pub/telephony/asterisk/releases
AST=/usr/sbin/asterisk
ROOT_CREDS=/root/ivrs-mysql-root.cnf
ADMIN_CREDS=/root/ivrs-mysql-admin.cnf
APT=(apt-get -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold -o DPkg::Lock::Timeout=120)
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
step() { printf '\n[%s] %s\n' "$(date -Is)" "$*"; }
# Read-only diagnostics run before installer state, logging, lock and reporting.
probe() {
    local label=$1 rc
    shift
    printf '\n--- %s ---\n' "$label"
    if ! command -v "$1" >/dev/null; then
        printf 'SKIP: %s unavailable\n' "$1"
    elif timeout -k 2s 10s "$@" 2>&1; then
        :
    else
        rc=$?
        printf 'CHECK: %s returned %d (124/137 may indicate timeout)\n' "$1" "$rc"
    fi
}
check_server() {
    local disk type tool log blocked previous mountopts
    local pattern='blocked for more than|I/O error|Buffer I/O|blk_update_request|medium error|hardware error|EXT4-fs (error|warning)|JBD2:|aborted journal|remount.*read-only|ata[0-9].*(reset|failed)|scsi.*(abort|error)|nvme.*(timeout|reset)|megaraid.*(fail|error)|out of memory|oom-kill|machine check|thermal throttling|watchdog:.*lockup'
    printf 'IVRS local diagnostics | %s | %s\n' "$(date -Is)" "$(uname -srmo)"
    if (( EUID != 0 )); then echo 'Limited access. Use sudo for kernel and drive checks.'; fi
    printf '\n--- Current kernel warnings ---\n'
    if log=$(timeout -k 2 8 dmesg -T); then
        if grep -Ei "$pattern" <<< "$log" | tail -100; then
            echo 'WARN: kernel events found. Compare timestamps with the stall.'
        else
            echo 'No matching events in the current kernel buffer.'
        fi
    else
        echo 'UNKNOWN: kernel buffer unavailable.'
    fi
    if blocked=$(timeout -k 2 8 ps -eLo stat,pid,tid,comm,wchan:36 | awk '$1 ~ /^D/'); then
        if [[ -n $blocked ]]; then
            printf 'WARN: threads waiting in D state. Repeat to check persistence.\n%s\n' "$blocked"
        else
            echo 'No D-state threads at sampling time.'
        fi
    else
        echo 'UNKNOWN: process sampling failed.'
    fi
    probe 'CPU load and uptime' uptime
    probe 'RAM and swap' free -h
    probe 'CPU and I/O wait (wa)' vmstat 1 3
    probe 'Pressure stalls' cat /proc/pressure/{cpu,io,memory}
    probe 'Disk statistics' cat /proc/diskstats
    probe 'Drive latency and utilization' iostat -dx 1 2
    probe 'Server model' cat /sys/class/dmi/id/{sys_vendor,product_name}
    probe 'CPU' lscpu
    probe 'Temperatures' sensors
    probe 'PCI controllers' lspci -nn
    probe 'Block devices' lsblk -o NAME,TYPE,SIZE,MODEL,ROTA,RO,MOUNTPOINTS
    probe 'Software RAID' cat /proc/mdstat
    for tool in perccli64 storcli64 storcli perccli /opt/MegaRAID/perccli/perccli64 /opt/MegaRAID/storcli/storcli64; do
        if command -v "$tool" >/dev/null; then
            probe 'RAID virtual disks' "$tool" /call/vall show
            probe 'RAID physical disks' "$tool" /call/eall/sall show
            break
        fi
    done
    if command -v ssacli >/dev/null; then probe 'Smart Array' ssacli ctrl all show config; fi
    echo 'Hardware RAID can hide individual drives. Check controller logs if physical status is missing.'
    if command -v smartctl >/dev/null; then
        while read -r disk type; do
            [[ $type == disk ]] || continue
            probe "SMART $disk (nonzero is a bitmask)" smartctl -n standby -H -A -l error "$disk"
        done < <(timeout -k 2 8 lsblk -dnpo NAME,TYPE)
    else
        echo 'SKIP: smartctl unavailable. Drive health unknown.'
    fi
    if mountopts=$(findmnt -n -o OPTIONS /) && [[ ,$mountopts, == *,ro,* ]]; then echo 'WARN: root filesystem is read-only'; fi
    if ! timeout -k 2 8 df -lP -x tmpfs -x devtmpfs | awk 'NR>1 && $5+0 >= 90 {print "WARN: high disk usage", $5, $6}'; then
        echo 'UNKNOWN: disk usage check incomplete.'
    fi
    probe 'Local space' df -lhT -x tmpfs -x devtmpfs
    probe 'Local inodes' df -li -x tmpfs -x devtmpfs
    probe 'Network counters' ip -s link
    probe 'Failed units' systemctl --no-pager --failed
    probe 'IVRS service states' systemctl --no-pager show -p Id -p ActiveState -p SubState apache2 mysql redis-server docker asterisk ssh.service ssh.socket
    ps -C dpkg,apt,apt-get,unattended-upgr -o pid,stat,etime,comm,wchan:30 || echo 'No package processes detected or ps unavailable.'
    probe 'Package audit' dpkg --audit
    printf '\n--- Previous boot kernel events ---\n'
    if previous=$(timeout -k 2 10 journalctl -k -b -1 --no-pager -n 5000); then
        grep -Ei "$pattern" <<< "$previous" | tail -60 || echo 'No matches in last 5000 entries.'
    else
        echo 'Previous boot unavailable or timed out.'
    fi
    echo 'Diagnostics finished. Review WARN, CHECK and SKIP entries. Missing checks do not establish health.'
}
if [[ $# == 1 && $1 == --check ]]; then
    check_server
    exit 0
fi
[[ $EUID -eq 0 ]] || die 'Run using sudo bash install.sh.'
# Direct Discord delivery. Keep the webhook out of Git, logs and curl arguments.
set +x
hook_file=/root/.ivrs-discord-webhook
valid_hook() {
    [[ $1 =~ ^https://discord\.com/api/webhooks/[0-9]+/[A-Za-z0-9._-]+$ ]]
}
if [[ $# == 1 && $1 == --set-webhook ]]; then
    printf 'Discord webhook URL (hidden): ' >/dev/tty
    IFS= read -rs hook_value </dev/tty || die 'Unable to read webhook.'
    printf '\n' >/dev/tty
    valid_hook "$hook_value" || die 'Expected https://discord.com/api/webhooks/ID/TOKEN'
    umask 077
    hook_tmp=$(mktemp /root/.ivrs-hook.XXXXXXXX)
    trap 'rm -f -- "$hook_tmp"' EXIT
    printf '%s\n' "$hook_value" > "$hook_tmp"
    mv -T "$hook_tmp" "$hook_file"
    echo 'Direct Discord notifications configured. No installation started.'
    exit 0
fi
configure_admin=0
case "$#:${1:-}" in
    0:) ;;
    1:--configure-mysql-admin) configure_admin=1 ;;
    *) die 'Usage: sudo bash install.sh [--check | --set-webhook | --configure-mysql-admin]' ;;
esac
source /etc/os-release
# /etc/os-release defines VERSION; keep the PBX release independent.
readonly ASTERISK_VERSION=20.19.0
[[ $ID == ubuntu && $VERSION_ID == 26.04 ]] || die 'Ubuntu 26.04 LTS (including 26.04.1) is required.'
[[ $(dpkg --print-architecture) == amd64 ]] || die 'This build targets amd64, including the vendor Opus codec.'
[[ -d /run/systemd/system ]] || die 'A systemd-based Ubuntu Server is required.'
[[ $(df -Pk /usr/src | awk 'NR==2 {print $4}') -ge 5242880 ]] || die 'At least 5 GiB of free disk space is required under /usr/src.'
[[ $(awk '/MemTotal:/ {print $2}' /proc/meminfo) -ge 1800000 ]] || die 'At least 2 GiB of RAM is recommended for compilation.'
install -d -m 0700 "$STATE"
exec 9>"$STATE/install.lock"
flock -n 9 || die 'Another installation is running.'
if [[ ! -e $LOG ]]; then (umask 077; touch "$LOG"); fi
chmod 0600 "$LOG"
exec > >(tee -a "$LOG") 2>&1
trap 'rc=$?; printf "Installation failed (exit %s, line %s). See %s\n" "$rc" "$LINENO" "$LOG" >&2; exit "$rc"' ERR
WORK=
trap '[[ -z $WORK ]] || rm -rf -- "$WORK"' EXIT

# Refuse to replace an independently installed PBX.
if [[ ! -f $STATE/managed ]]; then
    if command -v asterisk >/dev/null || [[ -e /etc/asterisk/asterisk.conf ]] || systemctl cat asterisk.service >/dev/null 2>&1; then
        die 'Existing Asterisk installation detected. Use a clean server; no automatic replacement is performed.'
    fi
    touch "$STATE/managed"
fi
if [[ -x $AST && $("$AST" -V) != "Asterisk ${ASTERISK_VERSION}" ]]; then
    die 'A different Asterisk version is installed; refusing to overwrite it.'
fi

report_host=$(hostname)
notify_install() {
    [[ ${IVRS_REPORTING:-1} != 0 ]] || return 0
    local event=$1 status message url
    if [[ ! -f $hook_file || -L $hook_file || $(stat -c '%u:%a' "$hook_file") != 0:600 ]] ||
       ! IFS= read -r url < "$hook_file" || ! valid_hook "$url"; then
        echo 'Discord skipped. Configure with sudo bash install.sh --set-webhook.'
        return 0
    fi
    if [[ $event == started ]]; then
        printf -v message 'IVRS installation started\nServer: %s\nStarted: %s' "$report_host" "$(TZ=Asia/Manila date -d "@$install_start_epoch" '+%F %T %z')"
    else
        message=$report
    fi
    # Escape JSON string content, including line breaks. Disable all mentions.
    message=${message//\\/\\\\}
    message=${message//\"/\\\"}
    message=${message//$'\n'/\\n}
    message=${message//[[:cntrl:]]/ }
    if status=$(printf 'url = "%s?wait=true"\n' "$url" |
        curl --disable --config - --silent --connect-timeout 5 --max-time 15 \
            --output /dev/null --write-out '%{http_code}' --header 'Content-Type: application/json' \
            --data-binary "{\"allowed_mentions\":{\"parse\":[]},\"content\":\"$message\"}") && [[ $status == 200 ]]; then
        printf 'Discord confirmed the %s notification.\n' "$event"
    else
        printf 'Discord delivery unconfirmed for %s (HTTP %s).\n' "$event" "${status:-unavailable}"
    fi
}
start_sent=0
if command -v curl >/dev/null && [[ -s /etc/ssl/certs/ca-certificates.crt ]]; then
    notify_install started
    start_sent=1
fi

# A run keeps the same credential across interruptions, including the interval
# between ALTER USER and publication of the final client file.
ADMIN_PENDING="$STATE/mysql-admin.pending.cnf"
private_client_file() {
    [[ -f $1 && ! -L $1 && $(stat -c '%u:%a' "$1") =~ ^0:(400|600)$ ]]
}
saved_admin=
for file in "$ADMIN_PENDING" "$ADMIN_CREDS" "$ROOT_CREDS"; do
    if [[ -e $file || -L $file ]]; then
        private_client_file "$file" || die "Expected a private root-owned credential file at $file."
        saved_admin=$file
        break
    fi
done
if [[ -z $saved_admin || $configure_admin == 1 ]]; then
    ( : <> /dev/tty ) 2>/dev/null || die 'Run from a terminal to choose the MySQL administrator.'
    printf '\nProjectMata IVRS installer - MySQL administrator setup\n'
    while true; do
        printf 'MySQL administrator username [root]: ' > /dev/tty
        IFS= read -r admin_user < /dev/tty || die 'Unable to read username.'
        admin_user=${admin_user:-root}
        if [[ $admin_user =~ ^[A-Za-z_][A-Za-z0-9_]{0,31}$ && $admin_user != mysql_* && $admin_user != debian_sys_maint ]]; then
            break
        fi
        printf 'Invalid or reserved MySQL username. Try again.\n' > /dev/tty
    done
    while true; do
        printf 'MySQL administrator password (hidden): ' > /dev/tty
        IFS= read -rs admin_password < /dev/tty || die 'Unable to read password.'
        printf '\nConfirm MySQL administrator password: ' > /dev/tty
        IFS= read -rs password_confirm < /dev/tty || die 'Unable to confirm password.'
        printf '\n' > /dev/tty
        if [[ -n $admin_password && $admin_password == "$password_confirm" ]]; then
            unset password_confirm
            break
        fi
        printf 'Passwords must be nonempty and match. Try again.\n' > /dev/tty
    done
    printf 'Credentials confirmed. Starting automatic installation.\n'
    temporary_client=$(mktemp "$STATE/mysql-admin.XXXXXXXX")
    cnf_password=${admin_password//\\/\\\\}
    cnf_password=${cnf_password//\"/\\\"}
    printf '[client]\nuser=%s\npassword="%s"\nprotocol=socket\n' "$admin_user" "$cnf_password" > "$temporary_client"
    unset cnf_password
    mv -T "$temporary_client" "$ADMIN_PENDING"
    saved_admin=$ADMIN_PENDING
fi
admin_user=$(sed -n 's/^user=//p' "$saved_admin")
[[ $admin_user =~ ^[A-Za-z_][A-Za-z0-9_]{0,31}$ && $admin_user != mysql_* && $admin_user != debian_sys_maint ]] || die 'Invalid username in saved MySQL client file.'

# Repair only installer-managed MySQL configuration files from previous failed runs,
# before apt can restart MySQL during a package operation.
repair_mysql_config_permissions() {
    local file
    [[ -d /etc/mysql/mysql.conf.d ]] || return 0
    for file in /etc/mysql/mysql.conf.d/99-ivrs-native-password.cnf /etc/mysql/mysql.conf.d/99-ivrs-timezone.cnf; do
        if [[ -e $file || -L $file ]]; then
            [[ -f $file && ! -L $file ]] || die "Unexpected MySQL configuration file type: $file"
            chown root:root "$file"
            chmod 0644 "$file"
        fi
    done
}
repair_mysql_config_permissions

step 'Installing Ubuntu package prerequisites'
"${APT[@]}" -o APT::Update::Error-Mode=any update
"${APT[@]}" install -y ca-certificates curl wget software-properties-common
if (( ! start_sent )); then notify_install started; fi
add-apt-repository -y -n universe
"${APT[@]}" -o APT::Update::Error-Mode=any update
# Explicit dependency list avoids obsolete packages and interactive install_prereq prompts.
"${APT[@]}" install -y \
    openssh-server openssh-client apache2 mysql-server php libapache2-mod-php php-cli php-mysql \
    php-mbstring php-xml php-curl php-zip php-gd php-intl php-bcmath php-redis \
    redis-server redis-tools ffmpeg lame sox libsox-fmt-all flac opus-tools vorbis-tools mpg123 nodejs npm tzdata \
    composer jq rsync zip cron logrotate iproute2 dnsutils net-tools openssl \
    php-soap php-ldap \
    build-essential git subversion pkg-config autoconf automake libtool \
    bison flex patch unzip xz-utils python3 \
    libjansson-dev libxml2-dev uuid-dev libncurses-dev libedit-dev \
    libssl-dev libsqlite3-dev libcurl4-openssl-dev libxslt1-dev \
    libspeex-dev libspeexdsp-dev libsrtp2-dev libopus-dev libopusfile-dev \
    libogg-dev libvorbis-dev libsndfile1-dev libgsm1-dev libspandsp-dev \
    libpopt-dev libnewt-dev liburiparser-dev libvpx-dev libx264-dev \
    libavcodec-dev libavformat-dev libavutil-dev libswresample-dev libsoxr-dev libsamplerate0-dev unixodbc-dev
# libwebm-dev is optional; it is not required for native VP8 passthrough.
if apt-cache show libwebm-dev 2>/dev/null | grep -q "^Package: libwebm-dev$"; then
    "${APT[@]}" install -y libwebm-dev
fi

step 'Configuring OpenSSH Server'
install -d -o root -g root -m 0755 /run/sshd
ssh-keygen -A
/usr/sbin/sshd -t
# Ubuntu normally uses socket activation. Preserve an already-running SSH service.
if systemctl is-active --quiet ssh.service; then
    if ! systemctl is-enabled --quiet ssh.service && ! systemctl is-enabled --quiet ssh.socket; then
        systemctl enable ssh.service
    fi
elif systemctl cat ssh.socket >/dev/null 2>&1; then
    systemctl enable --now ssh.socket
else
    systemctl enable --now ssh.service
fi
# Do not change PermitRootLogin, password authentication, authorized_keys or firewall rules.

step 'Installing Docker Engine, Compose V2 and Buildx'
# Use Ubuntu archive packages; do not automatically remove an existing Docker CE installation.
if dpkg-query -W -f='${Status}' docker-ce 2>/dev/null | grep -q 'install ok installed'; then
    command -v docker >/dev/null || die 'Existing Docker CE installation is incomplete.'
    docker compose version >/dev/null || die 'Existing Docker CE requires its Compose plugin.'
    docker buildx version >/dev/null || die 'Existing Docker CE requires its Buildx plugin.'
else
    "${APT[@]}" install -y docker.io docker-compose-v2 docker-buildx
fi
systemctl enable --now containerd docker
docker info --format '{{.ServerVersion}}'
docker compose version
docker buildx version

step 'Installing phpMyAdmin without configuration dialogs'
printf '%s\n' \
    'phpmyadmin phpmyadmin/reconfigure-webserver multiselect' \
    'phpmyadmin phpmyadmin/dbconfig-install boolean false' \
    | debconf-set-selections
"${APT[@]}" install -y phpmyadmin
phpenmod mbstring redis
# Use the package's Apache settings and permit local/private LAN access.
if [[ -L /etc/apache2/conf-enabled/phpmyadmin.conf ]]; then
    a2disconf phpmyadmin
fi
test -r /etc/phpmyadmin/apache.conf
cat > /etc/apache2/conf-available/ivrs-phpmyadmin.conf <<'EOF'
Include /etc/phpmyadmin/apache.conf
<Location "/phpmyadmin">
    <RequireAny>
        Require local
        Require ip 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16
        Require ip fc00::/7
    </RequireAny>
</Location>
EOF
# Public service configuration is not a credential file.
chown root:root /etc/apache2/conf-available/ivrs-phpmyadmin.conf
chmod 0644 /etc/apache2/conf-available/ivrs-phpmyadmin.conf
a2enconf ivrs-phpmyadmin
# A local default ServerName suppresses AH00558 without changing virtual hosts.
if ! grep -RqsE '^[[:space:]]*ServerName[[:space:]]+' /etc/apache2/apache2.conf /etc/apache2/conf-enabled; then
    printf 'ServerName localhost\n' > /etc/apache2/conf-available/ivrs-servername.conf
    a2enconf ivrs-servername
fi
if [[ -f /etc/apache2/conf-available/ivrs-servername.conf ]]; then
    chown root:root /etc/apache2/conf-available/ivrs-servername.conf
    chmod 0644 /etc/apache2/conf-available/ivrs-servername.conf
fi
apache2ctl configtest
systemctl enable --now apache2 mysql redis-server
systemctl restart apache2

# Determine the primary LAN IPv4 address, excluding Docker bridge interfaces.
LAN_IP=$(ip -4 -o route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="src") {print $(i+1); exit}}' || true)
is_private_ipv4() {
    [[ $1 =~ ^10\. || $1 =~ ^192\.168\. || $1 =~ ^172\.(1[6-9]|2[0-9]|3[01])\. ]]
}
if ! is_private_ipv4 "$LAN_IP"; then
    LAN_IP=
    while read -r ip_addr; do
        if is_private_ipv4 "$ip_addr"; then LAN_IP=$ip_addr; break; fi
    done < <(ip -4 -o addr show scope global | awk '$2 !~ /^(docker|br-|veth|virbr|cni|flannel)/ {split($4,a,"/"); print a[1]}')
fi
PMA_URL="http://${LAN_IP:-127.0.0.1}/phpmyadmin/"
pma_check() {
    local status
    status=$(curl --noproxy '*' -sS -L --max-time 20 -o /dev/null -w '%{http_code}' "$PMA_URL") || return 1
    [[ $status == 200 ]]
}
pma_check || die "phpMyAdmin HTTP check failed for $PMA_URL. Inspect Apache configuration and logs."
step "phpMyAdmin available at $PMA_URL"

step 'Setting persistent Asia/Manila timezone'
timedatectl set-timezone Asia/Manila
# Legacy root authentication is required for ProjectMata compatibility.
install -d -o root -g root -m 0755 /etc/mysql/mysql.conf.d
cat > /etc/mysql/mysql.conf.d/99-ivrs-native-password.cnf <<'EOF'
[mysqld]
mysql_native_password=ON
EOF
cat > /etc/mysql/mysql.conf.d/99-ivrs-timezone.cnf <<'EOF'
[mysqld]
default-time-zone = '+08:00'
EOF
repair_mysql_config_permissions
# Detect unreadable settings before restarting the daemon.
for file in /etc/mysql/mysql.conf.d/99-ivrs-native-password.cnf /etc/mysql/mysql.conf.d/99-ivrs-timezone.cnf; do
    runuser -u mysql -- test -r "$file" || die "MySQL service user cannot read $file"
done
systemctl restart mysql
MYSQL_ROOT=(mysql --no-defaults --protocol=socket -uroot)
if ! "${MYSQL_ROOT[@]}" -Nse 'SELECT 1;' >/dev/null 2>&1; then
    authenticated=0
    for saved in "$ROOT_CREDS" "$ADMIN_CREDS" "$saved_admin"; do
        if [[ -f $saved && ! -L $saved && $(stat -c %u "$saved") == 0 && $(stat -c %a "$saved") =~ ^(400|600)$ ]] &&
            mysql --defaults-file="$saved" -Nse 'SELECT 1;' >/dev/null 2>&1; then
            MYSQL_ROOT=(mysql --defaults-file="$saved")
            authenticated=1
            break
        fi
    done
    [[ $authenticated == 1 ]] || die 'Cannot authenticate with existing MySQL administrator. Check credentials.'
fi
mysql_root() { "${MYSQL_ROOT[@]}" "$@"; }
mysql_root <<'SQL'
SET GLOBAL time_zone = '+08:00';
SET time_zone = '+08:00';
SELECT @@global.time_zone, @@session.time_zone, NOW(), UTC_TIMESTAMP();
SQL
step 'Configuring requested MySQL administrator'
# Do not create any application database or secondary application account.
# Root already has its administrative privileges on a stock Ubuntu MySQL server.
# Re-granting ALL to root is unnecessary and can fail on dynamic privileges.
plugin=$(mysql_root -Nse "SELECT PLUGIN_STATUS FROM INFORMATION_SCHEMA.PLUGINS WHERE PLUGIN_NAME='mysql_native_password';")
[[ $plugin == ACTIVE ]] || die 'MySQL native password plugin is not active; inspect the MySQL service configuration.'
apply_account_sql() {
    local output rc=0
    output=$(mysql_root --binary-mode --batch 2>&1) || rc=$?
    if (( rc != 0 )); then
        printf '%s\n' "$output" | awk '/^ERROR [0-9]+ / {print $1, $2, $3; found=1} END {if (!found) print "MySQL client failed without a server error code."}' >&2
        die 'MySQL account configuration failed. The error code above identifies the server-side failure.'
    fi
}
client_password() {
    local encoded
    encoded=$(sed -n 's/^password="\(.*\)"$/\1/p' "$1")
    encoded=${encoded//\\\"/\"}
    printf '%s' "${encoded//\\\\/\\}"
}
if [[ $saved_admin == "$ADMIN_PENDING" ]]; then
    admin_password=$(client_password "$ADMIN_PENDING")
    [[ -n $admin_password ]] || die 'Missing password in pending MySQL client file.'
    sql_password=${admin_password//\'/\'\'}
    if [[ $admin_user == root ]]; then
        # Skip a redundant ALTER if the selected password already works with native auth.
        if ! mysql --defaults-file="$ADMIN_PENDING" -Nse 'SELECT 1;' >/dev/null 2>&1 ||
            [[ $(mysql_root -Nse "SELECT plugin FROM mysql.user WHERE User='root' AND Host='localhost';") != mysql_native_password ]]; then
            apply_account_sql <<SQL
SET SESSION sql_mode = 'NO_BACKSLASH_ESCAPES';
ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '$sql_password';
SQL
        fi
    else
        # Only the administrator explicitly requested by the operator is created.
        exists=$(mysql_root -Nse "SELECT COUNT(*) FROM mysql.user WHERE User='$admin_user' AND Host='localhost';")
        if [[ $exists == 0 ]]; then
            apply_account_sql <<SQL
SET SESSION sql_mode = 'NO_BACKSLASH_ESCAPES';
CREATE USER '$admin_user'@'localhost' IDENTIFIED WITH mysql_native_password BY '$sql_password';
SQL
        else
            mysql --defaults-file="$ADMIN_PENDING" -Nse 'SELECT 1;' >/dev/null 2>&1 ||
                die 'The requested administrator already exists and the supplied password does not authenticate.'
            if [[ $(mysql_root -Nse "SELECT plugin FROM mysql.user WHERE User='$admin_user' AND Host='localhost';") != mysql_native_password ]]; then
                apply_account_sql <<SQL
SET SESSION sql_mode = 'NO_BACKSLASH_ESCAPES';
ALTER USER '$admin_user'@'localhost' IDENTIFIED WITH mysql_native_password BY '$sql_password';
SQL
            fi
        fi
        mysql_root -e "GRANT ALL PRIVILEGES ON *.* TO '$admin_user'@'localhost' WITH GRANT OPTION;"
    fi
    unset sql_password
fi
unset admin_password
mysql --defaults-file="$saved_admin" -Nse 'SELECT 1;' | grep -Fx 1
if [[ $admin_user == root && $saved_admin != "$ROOT_CREDS" ]]; then
    install -m 0600 "$saved_admin" "$ROOT_CREDS.new"
    mv -T "$ROOT_CREDS.new" "$ROOT_CREDS"
fi
if [[ $saved_admin != "$ADMIN_CREDS" ]]; then
    install -m 0600 "$saved_admin" "$ADMIN_CREDS.new"
    mv -T "$ADMIN_CREDS.new" "$ADMIN_CREDS"
fi
rm -f -- "$ADMIN_PENDING"
MYSQL_ROOT=(mysql --defaults-file="$ADMIN_CREDS")
mysql_root -e 'FLUSH PRIVILEGES;'
mysql_root -e 'SHOW GRANTS FOR CURRENT_USER();'
step "MySQL administrator verified: $admin_user@localhost"
step 'Clean database setup: no application databases or additional users created.'

step "Building Asterisk ${ASTERISK_VERSION}"
rebuild=0
if [[ ! -x $AST ]] || [[ $("$AST" -V) != "Asterisk ${ASTERISK_VERSION}" ]]; then rebuild=1; fi
for module in chan_sip chan_pjsip res_pjsip res_rtp_asterisk res_srtp format_mp3 codec_resample format_wav format_wav_gsm format_sln format_pcm format_gsm format_ogg_vorbis; do
    [[ -s /usr/lib/asterisk/modules/$module.so ]] || rebuild=1
done
if [[ $rebuild == 1 ]]; then
    WORK=$(mktemp -d /usr/src/ivrs-asterisk.XXXXXXXX)
    cd "$WORK"
    archive="asterisk-${ASTERISK_VERSION}.tar.gz"
    step "Downloading $archive and its SHA-256 checksum"
    # Upstream may move a release between the active and historical archives.
    downloaded=0
    for mirror in "$BASE" https://downloads.asterisk.org/pub/telephony/asterisk/old-releases "https://github.com/asterisk/asterisk/releases/download/$ASTERISK_VERSION"; do
        if curl --fail --show-error --location --retry 4 -o "$archive" "$mirror/$archive" &&
            curl --fail --show-error --location --retry 4 -o "asterisk-${ASTERISK_VERSION}.sha256" "$mirror/asterisk-${ASTERISK_VERSION}.sha256"; then
            downloaded=1
            break
        fi
    done
    [[ $downloaded == 1 ]] || die 'Unable to download the pinned source archive and its checksum.'
    sha256sum --check --strict "asterisk-${ASTERISK_VERSION}.sha256"
    tar -xzf "$archive"
    cd "asterisk-${ASTERISK_VERSION}"
    # Asterisk's upstream MP3 and bundled PJSIP downloads are performed by the build.
    bash contrib/scripts/get_mp3_source.sh
    ./configure --prefix=/usr --sysconfdir=/etc --localstatedir=/var \
        --libdir=/usr/lib --datadir=/var/lib --with-pjproject-bundled
    make menuselect.makeopts
    menuselect/menuselect --enable chan_sip --enable chan_pjsip \
        --enable res_pjsip --enable res_rtp_asterisk --enable res_srtp \
        --enable format_mp3 --disable codec_opus --enable codec_resample \
        --enable format_wav --enable format_wav_gsm --enable format_sln --enable format_pcm \
        --enable format_gsm --enable format_ogg_vorbis --disable BUILD_NATIVE \
        menuselect.makeopts
    # Cap concurrency on small machines to avoid compiler OOM.
    jobs=$(nproc)
    memory_jobs=$(awk '/MemAvailable:/ {n=int($2/800000); print (n<1?1:n)}' /proc/meminfo)
    (( jobs <= memory_jobs )) || jobs=$memory_jobs
    (( jobs <= 8 )) || jobs=8
    make -j"$jobs"
    make install
    ldconfig
    for module in chan_sip chan_pjsip res_pjsip res_rtp_asterisk res_srtp format_mp3 codec_resample format_wav format_wav_gsm format_sln format_pcm format_gsm format_ogg_vorbis; do
        [[ -s /usr/lib/asterisk/modules/$module.so ]] || die "Required module missing: $module"
    done
    [[ $("$AST" -V) == "Asterisk ${ASTERISK_VERSION}" ]] || die 'Unexpected Asterisk binary version.'
    cd /
fi

# codec_opus is a separate vendor binary, not a source-built module.
# A missing Opus codec must never force recompilation of a complete PBX.
opus_installed=0
if [[ ! -s /usr/lib/asterisk/modules/codec_opus.so ]]; then
    step 'Installing official Asterisk 20 amd64 Opus transcoder'
    if [[ -z $WORK ]]; then WORK=$(mktemp -d /usr/src/ivrs-asterisk.XXXXXXXX); fi
    opus_dir=$(mktemp -d "$WORK/opus.XXXXXXXX")
    opus_archive=codec_opus-20.0_1.3.0-x86_64.tar.gz
    opus_url=https://downloads.digium.com/pub/telephony/codec_opus/asterisk-20.0/x86-64
    curl --fail --show-error --location --retry 4 --connect-timeout 20 \
        -o "$opus_dir/$opus_archive" "$opus_url/$opus_archive"
    # SHA-512 pinned from the published asterisk-opus package manifest.
    (cd "$opus_dir"; printf '%s  %s\n' \
        d98402be9cb12a9fefee427b4641e4e11873e04fe275d060ef8c272d4830a4c2227cac94963bb1bf19450487e5c6c381171328383192309c4f05250d6d759da2 \
        "$opus_archive" | sha512sum --check --strict)
    tar --no-same-owner --no-same-permissions -xzf "$opus_dir/$opus_archive" -C "$opus_dir"
    opus_so=$(find "$opus_dir" -type f -name codec_opus.so -print -quit)
    opus_doc=$(find "$opus_dir" -type f -name codec_opus_config-en_US.xml -print -quit)
    [[ -n $opus_so && -s $opus_so && -n $opus_doc && -s $opus_doc ]] || die 'Vendor Opus archive did not contain the expected module and documentation.'
    install -o root -g root -m 0644 "$opus_so" /usr/lib/asterisk/modules/codec_opus.so
    install -d -m 0755 /var/lib/asterisk/documentation/thirdparty
    install -o root -g root -m 0644 "$opus_doc" /var/lib/asterisk/documentation/thirdparty/codec_opus_config-en_US.xml
    opus_installed=1
fi
[[ -s /usr/lib/asterisk/modules/codec_opus.so ]] || die 'Opus transcoder installation failed.'
touch "$STATE/asterisk-installed"

step 'Configuring Asterisk service and safe initial settings'
if ! getent group asterisk >/dev/null; then groupadd --system asterisk; fi
if ! id asterisk >/dev/null 2>&1; then
    useradd --system --gid asterisk --home-dir /var/lib/asterisk --shell /usr/sbin/nologin asterisk
fi
install -d -o root -g asterisk -m 0750 /etc/asterisk
for dir in /var/lib/asterisk /var/lib/asterisk/agi-bin /var/spool/asterisk /var/log/asterisk /var/cache/asterisk; do
    install -d -o asterisk -g asterisk -m 0750 "$dir"
done
# Allow the daemon to write its state, but never make its executable/modules writable.
chown -R asterisk:asterisk /var/lib/asterisk /var/spool/asterisk /var/log/asterisk /var/cache/asterisk
write_config() {
    local file=$1
    if [[ -e $file ]]; then cat >/dev/null; return; fi
    cat > "$file"
    chown root:asterisk "$file"
    chmod 0640 "$file"
}
write_config /etc/asterisk/asterisk.conf <<'EOF'
[directories]
astetcdir => /etc/asterisk
astmoddir => /usr/lib/asterisk/modules
astvarlibdir => /var/lib/asterisk
astdbdir => /var/lib/asterisk
astkeydir => /var/lib/asterisk
astdatadir => /var/lib/asterisk
astagidir => /var/lib/asterisk/agi-bin
astspooldir => /var/spool/asterisk
astrundir => /run/asterisk
astlogdir => /var/log/asterisk
astcachedir => /var/cache/asterisk
[options]
runuser = asterisk
rungroup = asterisk
[files]
astctlpermissions = 0660
astctlowner = asterisk
astctlgroup = asterisk
EOF
write_config /etc/asterisk/modules.conf <<'EOF'
[modules]
autoload=yes
EOF
write_config /etc/asterisk/extensions.conf <<'EOF'
[general]
static=yes
writeprotect=yes
[ivrs-local]
exten => s,1,NoOp(IVRS platform ready)
 same => n,Hangup()
EOF
write_config /etc/asterisk/pjsip.conf <<'EOF'
[transport-local]
type=transport
protocol=udp
bind=127.0.0.1:5060
EOF
write_config /etc/asterisk/sip.conf <<'EOF'
[general]
context=ivrs-local
allowguest=no
udpbindaddr=127.0.0.1:5062
tcpenable=no
EOF
write_config /etc/asterisk/http.conf <<'EOF'
[general]
enabled=no
EOF
write_config /etc/asterisk/manager.conf <<'EOF'
[general]
enabled=no
webenabled=no
EOF
write_config /etc/asterisk/ari.conf <<'EOF'
[general]
enabled=no
EOF
write_config /etc/asterisk/codecs.conf <<'EOF'
[opus]
type=opus
EOF
write_config /etc/asterisk/rtp.conf <<'EOF'
[general]
rtpstart=10000
rtpend=20000
EOF
write_config /etc/asterisk/logger.conf <<'EOF'
[general]
[logfiles]
console => notice,warning,error
messages => notice,warning,error
EOF
# Native unit replaces the legacy make config / SysV init approach.
# RuntimeDirectory recreates /run/asterisk automatically after reboot.
if [[ ! -f /etc/systemd/system/asterisk.service ]]; then
    cat > /etc/systemd/system/asterisk.service <<'EOF'
[Unit]
Description=Asterisk PBX
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=asterisk
Group=asterisk
RuntimeDirectory=asterisk
RuntimeDirectoryMode=0750
ExecStart=/usr/sbin/asterisk -f -C /etc/asterisk/asterisk.conf
ExecReload=/usr/sbin/asterisk -rx "core reload"
Restart=on-failure
RestartSec=5
TimeoutStopSec=30
LimitNOFILE=65536
UMask=0027

[Install]
WantedBy=multi-user.target
EOF
fi
chown root:root /etc/systemd/system/asterisk.service
chmod 0644 /etc/systemd/system/asterisk.service
systemctl daemon-reload
systemctl enable --now asterisk
if [[ $rebuild == 1 || $opus_installed == 1 ]]; then systemctl restart asterisk; fi

step 'Installing IVRS audio conversion utility'
install -d -m 0755 /usr/local/bin
cat > /usr/local/bin/ivrs-audio-convert <<'AUDIO'
#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 2 ]]; then
    echo 'Usage: ivrs-audio-convert INPUT OUTPUT' >&2
    echo 'Output: .wav (8kHz), .wav16 (16kHz), .sln[12|16|24|32|44|48|96|192], .ulaw, .alaw, .gsm, .mp3, .ogg, .flac' >&2
    exit 2
fi
in=$1
out=$2
[[ -f $in ]] || { echo 'Input file not found.' >&2; exit 2; }
[[ ! -e $out ]] || { echo 'Output already exists; refusing overwrite.' >&2; exit 2; }
# Absolute output path prevents names beginning with "-" from becoming CLI options.
out=$(realpath -m -- "$out")
ext=${out##*.}
case "${ext,,}" in
    wav) rate=8000; codec=pcm_s16le; fmt=wav ;;
    wav16) rate=16000; codec=pcm_s16le; fmt=wav ;;
    sln) rate=8000; codec=pcm_s16le; fmt=s16le ;;
    sln12) rate=12000; codec=pcm_s16le; fmt=s16le ;;
    sln16) rate=16000; codec=pcm_s16le; fmt=s16le ;;
    sln24) rate=24000; codec=pcm_s16le; fmt=s16le ;;
    sln32) rate=32000; codec=pcm_s16le; fmt=s16le ;;
    sln44) rate=44100; codec=pcm_s16le; fmt=s16le ;;
    sln48) rate=48000; codec=pcm_s16le; fmt=s16le ;;
    sln96) rate=96000; codec=pcm_s16le; fmt=s16le ;;
    sln192) rate=192000; codec=pcm_s16le; fmt=s16le ;;
    ulaw) rate=8000; codec=pcm_mulaw; fmt=mulaw ;;
    alaw) rate=8000; codec=pcm_alaw; fmt=alaw ;;
    gsm) rate=8000; codec=libgsm; fmt=gsm ;;
    mp3) rate=44100; codec=libmp3lame; fmt=mp3 ;;
    ogg) rate=48000; codec=libvorbis; fmt=ogg ;;
    flac) rate=48000; codec=flac; fmt=flac ;;
    *) echo "Unsupported output extension: $ext" >&2; exit 2 ;;
esac
ffmpeg -nostdin -hide_banner -loglevel error -n -i "$(realpath -- "$in")" \
    -map 0:a:0 -vn -ac 1 -ar "$rate" -c:a "$codec" -f "$fmt" "$out"
printf 'Created %s | %s Hz | mono | %s\n' "$out" "$rate" "$codec"
AUDIO
chmod 0755 /usr/local/bin/ivrs-audio-convert
# A generated one-second test tone verifies the conversion path without external files.
audio_test=$(mktemp -d "$STATE/audio-test.XXXXXXXX")
ffmpeg -nostdin -hide_banner -loglevel error -f lavfi -i 'sine=frequency=440:sample_rate=48000:duration=1' "$audio_test/input.wav"
ivrs-audio-convert "$audio_test/input.wav" "$audio_test/output.wav"
ivrs-audio-convert "$audio_test/input.wav" "$audio_test/output.sln16"
[[ $(ffprobe -v error -select_streams a:0 -show_entries stream=sample_rate -of default=nw=1:nk=1 "$audio_test/output.wav") == 8000 ]] || die '8 kHz audio conversion check failed.'
[[ $(stat -c %s "$audio_test/output.sln16") == 32000 ]] || die '16 kHz signed-linear conversion check failed.'
rm -rf -- "$audio_test"
sox --version

step 'Validating service health and required modules'
ready=0
for attempt in $(seq 1 60); do
    if "$AST" -rx 'core waitfullybooted' >/dev/null 2>&1 && "$AST" -rx 'core show version' 2>/dev/null | grep -Fq "Asterisk ${ASTERISK_VERSION} "; then
        ready=1
        break
    fi
    sleep 2
done
[[ $ready == 1 ]] || { journalctl -u asterisk -n 60 --no-pager; die 'Asterisk did not become ready.'; }
for module in chan_sip chan_pjsip res_pjsip res_rtp_asterisk res_srtp format_mp3 codec_opus codec_resample format_wav format_wav_gsm format_sln format_pcm format_gsm format_ogg_vorbis; do
    "$AST" -rx "module show like $module.so" | awk -v m="$module.so" '$1==m && /Running/ {found=1} END {exit !found}' || die "Module not running: $module"
done
"$AST" -rx 'core show codecs video' | grep -i 'vp8' || die 'VP8 passthrough codec unavailable.'
for service in apache2 mysql redis-server asterisk docker containerd; do
    systemctl is-active --quiet "$service" || die "$service is not active."
    systemctl is-enabled --quiet "$service" || die "$service is not enabled."
done
if ! systemctl is-active --quiet ssh.socket && ! systemctl is-active --quiet ssh.service; then
    die 'OpenSSH is not active (neither ssh.socket nor ssh.service).'
fi
/usr/sbin/sshd -t
[[ $(redis-cli ping) == PONG ]] || die 'Redis health check failed.'
php -r 'foreach (["mysqli","pdo_mysql","mbstring","redis"] as $m) { if (!extension_loaded($m)) { fwrite(STDERR, "$m missing\n"); exit(1); } }'
[[ $(mysql_root -Nse 'SELECT @@global.time_zone;') == +08:00 ]] || die 'MySQL timezone check failed.'
apache2ctl configtest
docker info --format '{{.ServerVersion}}'
docker compose version
docker buildx version
node -v
npm -v
php -v
ffmpeg -version | sed -n '1p'
"$AST" -rx 'core show version'
pma_check || die "Final phpMyAdmin HTTP check failed: $PMA_URL"
touch "$STATE/complete"
install_end_epoch=$(date +%s)
read -r install_end_uptime _ < /proc/uptime
elapsed=$(( ${install_end_uptime%.*} - ${install_start_uptime%.*} ))
printf -v runtime '%02d:%02d:%02d' "$((elapsed / 3600))" "$((elapsed / 60 % 60))" "$((elapsed % 60))"
os_spec="$PRETTY_NAME ($(uname -m))"
cpu_count=$(getconf _NPROCESSORS_ONLN)
ram_spec=$(awk '/^MemTotal:/ {printf "%.1f GiB", $2/1048576}' /proc/meminfo)
disk_spec=$(df -hP / | awk 'NR==2 {print $2 " total / " $4 " available"}')
report=$(printf '%s\n' \
    'IVRS dependency installation successful' \
    "Started: $(TZ=Asia/Manila date -d "@$install_start_epoch" '+%F %T %z')" \
    "Finished: $(TZ=Asia/Manila date -d "@$install_end_epoch" '+%F %T %z')" \
    "Runtime: $runtime" "Server: $report_host" "LAN IPv4: ${LAN_IP:-not detected}" \
    "OS: $os_spec" "CPU: $cpu_count logical CPUs" "RAM: $ram_spec" \
    "Root disk: $disk_spec" "Asterisk: $ASTERISK_VERSION")
notify_install completed
printf '\n%s\n' "$report"
printf 'MySQL administrator credentials: %s (root only)\nAudio conversion: ivrs-audio-convert INPUT OUTPUT\n' "$ADMIN_CREDS"
printf '\nIVRS dependency installation complete.\nLog: %s\nAsterisk CLI: sudo asterisk -rvvvvv\nphpMyAdmin: %s\nConfigure your application database, IVR dialplan, SIP trunks, and TLS separately.\n' "$LOG" "$PMA_URL"
# Show the saved password only on an operator's terminal. Headless runs skip it.
if ( : > /dev/tty ) 2>/dev/null; then
    {
        printf 'MySQL username: %s\n' "$admin_user"
        printf 'MySQL password: %s\n' "$(client_password "$ADMIN_CREDS")"
    } > /dev/tty
fi
