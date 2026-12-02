#!/usr/bin/env bash
# ProjectMata IVRS dependency installer (Ubuntu 26.04 LTS, amd64).
# Run with sudo bash install.sh on a dedicated server.
set -Eeuo pipefail
umask 027
export LC_ALL=C
export DEBIAN_FRONTEND=noninteractive DEBIAN_PRIORITY=critical NEEDRESTART_MODE=a
export UCF_FORCE_CONFFOLD=1

VERSION=20.19.0
STATE=/var/lib/ivrs-installer
LOG=/var/log/ivrs-install.log
BASE=https://downloads.asterisk.org/pub/telephony/asterisk/old-releases
AST=/usr/sbin/asterisk
CREDS=/root/ivrs-mysql.cnf
ROOT_CREDS=/root/ivrs-mysql-root.cnf
ADMIN_CREDS=/root/ivrs-mysql-admin.cnf
APT=(apt-get -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold -o DPkg::Lock::Timeout=120)
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
step() { printf '\n[%s] %s\n' "$(date -Is)" "$*"; }
[[ $EUID -eq 0 ]] || die 'Run using sudo bash install.sh.'
source /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 26.04 ]] || die 'Ubuntu 26.04 LTS (including 26.04.1) is required.'
[[ $(dpkg --print-architecture) == amd64 ]] || die 'This build targets amd64, including the vendor Opus codec.'
[[ -d /run/systemd/system ]] || die 'A systemd-based Ubuntu Server is required.'
[[ $(df -Pk /usr/src | awk 'NR==2 {print $4}') -ge 5242880 ]] || die 'At least 5 GiB of free disk space is required under /usr/src.'
[[ $(awk '/MemTotal:/ {print $2}' /proc/meminfo) -ge 1800000 ]] || die 'At least 2 GiB of RAM is recommended for compilation.'
install -d -m 0700 "$STATE"
exec 9>"$STATE/install.lock"
flock -n 9 || die 'Another installation is running.'
touch "$LOG"
chmod 0600 "$LOG"
exec > >(tee -a "$LOG") 2>&1
trap 'rc=$?; printf "Installation failed (exit %s, line %s). See %s\n" "$rc" "$LINENO" "$LOG" >&2; exit "$rc"' ERR
WORK=
trap '[[ -z $WORK ]] || rm -rf -- "$WORK"' EXIT

# Refuse to replace an independently installed PBX or existing MySQL account.
if [[ ! -f $STATE/managed ]]; then
    if command -v asterisk >/dev/null || [[ -e /etc/asterisk/asterisk.conf ]] || systemctl cat asterisk.service >/dev/null 2>&1; then
        die 'Existing Asterisk installation detected. Use a clean server; no automatic replacement is performed.'
    fi
    [[ ! -e $CREDS ]] || die 'Existing IVRS credential file detected.'
    touch "$STATE/managed"
fi
if [[ -x $AST && $("$AST" -V) != "Asterisk $VERSION" ]]; then
    die 'A different Asterisk version is installed; refusing to overwrite it.'
fi

# Ask for the desired local MySQL administrator once, before package installation.
# Use /dev/tty so this works even when the installer is piped through bash.
[[ -t 0 || -r /dev/tty ]] || die 'An interactive terminal is required for initial MySQL credentials.'
printf '\nProjectMata IVRS installer - MySQL administrator setup\n'
printf 'MySQL administrator username [root]: ' > /dev/tty
IFS= read -r admin_user < /dev/tty || die 'Unable to read username.'
admin_user=${admin_user:-root}
[[ $admin_user =~ ^[A-Za-z_][A-Za-z0-9_]{0,31}$ ]] || die 'Use a MySQL username of 1-32 letters, digits or underscores.'
[[ $admin_user != ivrs_app && $admin_user != mysql_* && $admin_user != debian_sys_maint ]] || die 'Reserved administrator username.'
printf 'MySQL administrator password (hidden, minimum 12 characters): ' > /dev/tty
IFS= read -rs admin_password < /dev/tty || die 'Unable to read password.'
printf '\n' > /dev/tty
[[ $admin_password =~ ^[A-Za-z0-9@!_+.,:%=-]{12,128}$ ]] || die 'Password must be 12-128 letters, digits or @!_+.,:%=-.'
# The password is neither exported nor logged. Keep any pending credential file root-only.
ADMIN_PENDING=$(mktemp "$STATE/mysql-admin.XXXXXXXX")
chmod 0600 "$ADMIN_PENDING"
printf '[client]\nuser=%s\npassword="%s"\nprotocol=socket\n' "$admin_user" "$admin_password" > "$ADMIN_PENDING"
trap '[[ -z $WORK ]] || rm -rf -- "$WORK"; [[ -z $ADMIN_PENDING ]] || rm -f -- "$ADMIN_PENDING"' EXIT

step 'Installing Ubuntu package prerequisites'
"${APT[@]}" -o APT::Update::Error-Mode=any update
"${APT[@]}" install -y ca-certificates curl wget software-properties-common
add-apt-repository -y -n universe
"${APT[@]}" -o APT::Update::Error-Mode=any update
# Explicit dependency list avoids obsolete packages and interactive install_prereq prompts.
"${APT[@]}" install -y \
    apache2 mysql-server php libapache2-mod-php php-cli php-mysql \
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
# Use the package's own Apache settings, but restrict its URL to local clients.
if [[ -L /etc/apache2/conf-enabled/phpmyadmin.conf ]]; then
    a2disconf phpmyadmin
fi
test -r /etc/phpmyadmin/apache.conf
cat > /etc/apache2/conf-available/ivrs-phpmyadmin.conf <<'EOF'
Include /etc/phpmyadmin/apache.conf
<Location "/phpmyadmin">
    Require local
</Location>
EOF
a2enconf ivrs-phpmyadmin
apache2ctl configtest
systemctl enable --now apache2 mysql redis-server
systemctl restart apache2

step 'Setting persistent Asia/Manila timezone'
# Legacy root authentication is required for ProjectMata compatibility.
install -d /etc/mysql/mysql.conf.d
cat > /etc/mysql/mysql.conf.d/99-ivrs-native-password.cnf <<'EOF'
[mysqld]
mysql_native_password=ON
EOF
install -d /etc/mysql/mysql.conf.d
cat > /etc/mysql/mysql.conf.d/99-ivrs-timezone.cnf <<'EOF'
[mysqld]
default-time-zone = '+08:00'
EOF
systemctl restart mysql
MYSQL_ROOT=(mysql --no-defaults --protocol=socket -uroot)
if ! "${MYSQL_ROOT[@]}" -Nse 'SELECT 1;' >/dev/null 2>&1; then
    authenticated=0
    for saved in "$ROOT_CREDS" "$ADMIN_CREDS" "$ADMIN_PENDING"; do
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
if [[ $admin_user == root ]]; then
    if ! mysql_root >/dev/null 2>&1 <<SQL
ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '$admin_password';
GRANT ALL PRIVILEGES ON *.* TO 'root'@'localhost' WITH GRANT OPTION;
FLUSH PRIVILEGES;
SQL
    then
        die 'MySQL root configuration failed. Check server error log and password policy.'
    fi
else
    # Do not overwrite an independently existing administrator.
    exists=$(mysql_root -Nse "SELECT COUNT(*) FROM mysql.user WHERE User='$admin_user' AND Host='localhost';")
    if [[ $exists == 1 ]]; then
        mysql --defaults-file="$ADMIN_PENDING" -Nse 'SELECT 1;' >/dev/null 2>&1 ||
            die 'The requested administrator already exists and the entered password does not authenticate.'
        # Existing account must already use the requested plugin; do not silently replace it.
        [[ $(mysql_root -Nse "SELECT plugin FROM mysql.user WHERE User='$admin_user' AND Host='localhost';") == mysql_native_password ]] ||
            die 'The existing administrator uses a different authentication plugin.'
    else
        if ! mysql_root >/dev/null 2>&1 <<SQL
CREATE USER '$admin_user'@'localhost' IDENTIFIED WITH mysql_native_password BY '$admin_password';
GRANT ALL PRIVILEGES ON *.* TO '$admin_user'@'localhost' WITH GRANT OPTION;
FLUSH PRIVILEGES;
SQL
        then
            die 'MySQL administrator creation failed. Check server error log and password policy.'
        fi
    fi
    # Ensure a previously created custom administrator has the expected privileges.
    mysql_root -e "GRANT ALL PRIVILEGES ON *.* TO '$admin_user'@'localhost' WITH GRANT OPTION; FLUSH PRIVILEGES;"
fi
unset admin_password
mysql --defaults-file="$ADMIN_PENDING" -Nse 'SELECT 1;' | grep -Fx 1
[[ $(mysql --defaults-file="$ADMIN_PENDING" -Nse "SELECT plugin FROM mysql.user WHERE User='$admin_user' AND Host='localhost';") == mysql_native_password ]] || die 'Administrator authentication plugin verification failed.'
if [[ $admin_user == root ]]; then
    install -m 0600 "$ADMIN_PENDING" "$ROOT_CREDS"
fi
install -m 0600 "$ADMIN_PENDING" "$ADMIN_CREDS"
rm -f "$ADMIN_PENDING"
ADMIN_PENDING=
MYSQL_ROOT=(mysql --defaults-file="$ADMIN_CREDS")
step "MySQL administrator verified: $admin_user@localhost"

step 'Preparing local IVRS database credentials'
# The application account remains separate from the administrator.
# Write credentials before creating the account, so a failed run can be resumed.
if [[ ! -f $CREDS ]]; then
    existing=$(mysql_root -Nse "SELECT COUNT(*) FROM mysql.user WHERE User='ivrs_app' AND Host='localhost';")
    [[ $existing == 0 ]] || die 'ivrs_app already exists; refusing to reset its password.'
    password="Aa1!$(openssl rand -hex 24)"
    (umask 077; set -o noclobber; printf '[client]\nuser=ivrs_app\npassword="%s"\nhost=localhost\nprotocol=socket\ndatabase=ivrs\n' "$password" > "$CREDS")
    unset password
fi
chmod 0600 "$CREDS"
password=$(sed -n 's/^password="\([^"]*\)"$/\1/p' "$CREDS")
[[ $password =~ ^Aa1![a-f0-9]{48}$ ]] || die 'Unexpected IVRS credential file format.'
mysql_root <<SQL
CREATE DATABASE IF NOT EXISTS ivrs CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'ivrs_app'@'localhost' IDENTIFIED WITH caching_sha2_password BY '$password';
GRANT ALL PRIVILEGES ON ivrs.* TO 'ivrs_app'@'localhost';
SQL
unset password
mysql --defaults-extra-file="$CREDS" -Nse 'SELECT DATABASE();' | grep -Fx ivrs
# This does not configure phpMyAdmin's optional advanced-feature control database.

step "Building Asterisk $VERSION"
rebuild=0
if [[ ! -f $STATE/asterisk-installed || ! -x $AST ]]; then rebuild=1; fi
for module in chan_sip chan_pjsip res_pjsip res_rtp_asterisk res_srtp format_mp3 codec_opus codec_resample format_wav format_wav_gsm format_sln format_pcm format_gsm format_ogg_vorbis; do
    [[ -s /usr/lib/asterisk/modules/$module.so ]] || rebuild=1
done
if [[ $rebuild == 1 ]]; then
    WORK=$(mktemp -d /usr/src/ivrs-asterisk.XXXXXXXX)
    cd "$WORK"
    archive="asterisk-$VERSION.tar.gz"
    # Upstream may move a release between the active and historical archives.
    downloaded=0
    for mirror in "$BASE" https://downloads.asterisk.org/pub/telephony/asterisk/releases; do
        if curl --fail --show-error --location --retry 4 -o "$archive" "$mirror/$archive" &&
            curl --fail --show-error --location --retry 4 -o "asterisk-$VERSION.sha256" "$mirror/asterisk-$VERSION.sha256"; then
            downloaded=1
            break
        fi
    done
    [[ $downloaded == 1 ]] || die 'Unable to download the pinned source archive and its checksum.'
    sha256sum --check --strict "asterisk-$VERSION.sha256"
    tar -xzf "$archive"
    cd "asterisk-$VERSION"
    # Asterisk's upstream MP3 and bundled PJSIP downloads are performed by the build.
    bash contrib/scripts/get_mp3_source.sh
    ./configure --prefix=/usr --sysconfdir=/etc --localstatedir=/var \
        --libdir=/usr/lib --datadir=/var/lib --with-pjproject-bundled
    make menuselect.makeopts
    menuselect/menuselect --enable chan_sip --enable chan_pjsip \
        --enable res_pjsip --enable res_rtp_asterisk --enable res_srtp \
        --enable format_mp3 --enable codec_opus --enable codec_resample \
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
    for module in chan_sip chan_pjsip res_pjsip res_rtp_asterisk res_srtp format_mp3 codec_opus codec_resample format_wav format_wav_gsm format_sln format_pcm format_gsm format_ogg_vorbis; do
        [[ -s /usr/lib/asterisk/modules/$module.so ]] || die "Required module missing: $module"
    done
    [[ $("$AST" -V) == "Asterisk $VERSION" ]] || die 'Unexpected Asterisk binary version.'
    touch "$STATE/asterisk-installed"
    cd /
fi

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
systemctl daemon-reload
systemctl enable --now asterisk
if [[ $rebuild == 1 ]]; then systemctl restart asterisk; fi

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
    if "$AST" -rx 'core waitfullybooted' >/dev/null 2>&1 && "$AST" -rx 'core show version' 2>/dev/null | grep -Fq "Asterisk $VERSION "; then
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
touch "$STATE/complete"
printf 'MySQL administrator credentials: %s (root only)\nAudio conversion: ivrs-audio-convert INPUT OUTPUT\n' "$ADMIN_CREDS"
printf '\nIVRS dependency installation complete.\nLog: %s\nDatabase credentials: %s (root only)\nAsterisk CLI: sudo asterisk -rvvvvv\nphpMyAdmin: http://127.0.0.1/phpmyadmin/ (local access only)\nConfigure your actual IVR dialplan, SIP trunks, and TLS separately.\n' "$LOG" "$CREDS"
