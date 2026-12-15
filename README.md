# ProjectMata IVRS Installation

Automated installation of the server-side dependencies for ProjectMata IVRS on **Ubuntu Server 26.04.1 LTS (amd64)**, with Asterisk pinned to **20.19.0**.

![Ubuntu](https://img.shields.io/badge/Ubuntu-26.04%20LTS-E95420?logo=ubuntu&logoColor=white)
![Asterisk](https://img.shields.io/badge/Asterisk-20.19.0-F28C28)
![Shell](https://img.shields.io/badge/Installer-Bash-4EAA25?logo=gnubash&logoColor=white)
![License](https://img.shields.io/badge/License-Apache%202.0-blue)

## Overview

This repository prepares the web, database, media, caching and telephony services required by an IVRS application. It is intended for a clean, dedicated Ubuntu Server installation. The installer asks for MySQL administrator credentials on first setup, then runs unattended, validates the source archive, configures services to start automatically, and checks their health before reporting success.

It does not deploy the ProjectMata IVRS application itself, configure customer SIP credentials or create a live IVR flow.

## Standalone server check

Use `check.sh` for diagnostics and `install.sh` for installation. Each runs independently. The old `install.sh --check` exits with a reminder and never starts setup.

```bash
work=$(mktemp -d /dev/shm/ivrs.XXXXXXXX) &&
curl -fsSL https://raw.githubusercontent.com/Jeven2000/IVRS-INSTALLATION/main/check.sh -o "$work/check.sh" &&
sudo bash "$work/check.sh"
```

For a detailed temporary report from the same shell, run the following.

```bash
sudo bash "$work/check.sh" --verbose 2>&1 | tee "$work/server-health.log"
echo "$work/server-health.log"
```

The checker runs locally without installing packages or repairing filesystems. If a Discord webhook is configured, the checker sends section results and totals. Use `sudo IVRS_REPORTING=0 bash check.sh` for a local-only run. Terminal output uses color. Piped reports use plain text. PASS applies only to the sampled check. INFO shows observations and SKIP means unavailable. WARNING includes active package tools, blocked threads, at least 20% I/O wait in the last sample or at least 90% space or inode usage. FAILED includes storage errors this boot, read-only root, full filesystems or SMART failure flags. Exit codes are 0 for no warnings or failures, 1 for warnings, 2 for failures and 64 for invalid arguments. Skipped checks can occur with exit 0.

Review kernel errors and D-state threads first. Compare repeated samples with drive latency, pressure, RAID status, SMART output, free space, package processes and service states. A blocked journal alone cannot identify the failing component. Missing utilities are skipped. Hardware RAID may require the controller management console. Some reads may still hang if the kernel cannot complete disk I/O. Avoid a second installation during a stall. Review logs for machine identifiers before sharing.

## Quick start

On an Ubuntu 26.04.1 LTS server, run:

```bash
sudo apt-get update && sudo apt-get install -y curl &&
curl -fsSL https://raw.githubusercontent.com/Jeven2000/IVRS-INSTALLATION/main/install.sh -o install.sh &&
sudo bash install.sh
```

On first setup, enter the MySQL administrator username (Enter defaults to root), password and password confirmation. Both password entries are hidden. After confirmation the installation continues automatically. Reruns reuse saved credentials. Your operating system may request your sudo password before it starts. For optional direct Discord progress reports, run `sudo bash install.sh --set-webhook` before installation. To disable installation reports, use `sudo IVRS_REPORTING=0 bash install.sh`. Inspect the downloaded script before executing it with root privileges. For reproducible deployments, replace the branch name in the raw GitHub URL with a reviewed commit SHA.

### Alternative: Git clone

```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/Jeven2000/IVRS-INSTALLATION.git
cd IVRS-INSTALLATION
sudo bash install.sh
```

## Requirements

| Requirement | Specification |
| --- | --- |
| Operating system | Ubuntu Server 26.04 LTS (26.04.1 is the target point release) |
| Architecture | x86-64 / amd64 |
| CPU | 2 vCPUs or more recommended |
| Memory | 2 GiB minimum recommended; 4 GiB or more preferred |
| Storage | At least 5 GiB free under /usr/src; 20 GiB or more recommended for a dedicated server |
| Network | Internet access to Ubuntu archives, upstream Asterisk downloads and build dependencies |
| Privileges | root or sudo; systemd running as the service manager |

Use a fresh server or a snapshot-backed test VM. The installer is not an in-place migration tool for an existing PBX or shared production server. A full source build may take significant time depending on CPU, memory and network speed.

## Components

| Component | Installation / configuration |
| --- | --- |
| OpenSSH Server / Client | Installed and enabled using Ubuntu's SSH socket or service; existing login policy preserved |
| Apache HTTP Server | Ubuntu packages, enabled at boot |
| MySQL | Ubuntu MySQL 8.4 series; administrator-only setup and Asia/Manila timezone |
| PHP | Ubuntu default PHP (8.5 on 26.04), Apache module, CLI and common extensions |
| phpMyAdmin | Noninteractive package installation; local and private LAN web access |
| Redis | Redis server, CLI and PHP Redis extension |
| FFmpeg / FFprobe / LAME | Audio encoding, decoding, analysis and resampling |
| SoX / libsox-fmt-all | Audio formats, processing and sample-rate conversion |
| FLAC / Opus / Vorbis / MPG123 | Audio encoding and decoding tools |
| Docker Engine / Compose V2 / Buildx | Ubuntu packages docker.io, docker-compose-v2, docker-buildx; enabled at boot |
| Composer / jq / rsync / ZIP | PHP dependency management and operational tools |
| Audio development libraries | libsoxr, libsamplerate, libswresample, libopus, libspeex, libsndfile |
| Node.js / npm | Ubuntu repository versions |
| Asterisk | Exactly 20.19.0, compiled from the official upstream release |
| Telephony modules | PJSIP, legacy chan_sip, RTP, SRTP, MP3 and vendor Opus codec |
| Video | Native VP8 passthrough capability; not a VP8 video transcoder or recorder |

The operating-system package versions follow the configured Ubuntu repositories. Only Asterisk is pinned to the exact upstream release.

## Installation workflow

The installer prepares local MySQL administrator credentials before installing packages.

1. Check Ubuntu version, architecture, memory, storage, systemd and installation lock.
2. Enable the Ubuntu Universe repository and install build and application dependencies.
3. Install OpenSSH Server and Client, Apache, MySQL, PHP, phpMyAdmin, Redis, Docker, Compose, Buildx, FFmpeg, SoX, LAME, audio tools, Node.js and npm.
4. Configure the server timezone and persistent MySQL offset of +08:00.
5. Configure the local MySQL administrator; no application database or user is created.
6. Download Asterisk 20.19.0 and its published SHA-256 checksum from the official archive.
7. Build Asterisk with bundled PJSIP and noninteractive Menuselect options; reuse a complete existing pinned source build. Install the vendor Opus transcoder separately from its pinned Asterisk 20 amd64 archive.
8. Configure the Asterisk system user, writable runtime directories and native systemd unit.
9. Install the IVRS audio conversion utility and test 8 kHz WAV and 16 kHz signed-linear conversion.
10. Start the services and verify Asterisk, Redis, PHP, MySQL, Apache, Docker and containerd.

A successful run ends with an installation summary containing the detected server LAN IP, phpMyAdmin URL, database username and password, Asterisk version, and log location. The password is displayed only on the controlling terminal, not written to the installer log. Keep the terminal private. Failures exit nonzero and report the log path.

### Automatic Discord notifications

Configure direct Discord delivery once per server using either script. Both use the same root-owned file at `/root/.ivrs-discord-webhook` (mode 0600). The hidden prompt accepts a full Discord webhook URL. Setup exits without running a check or installation. Repeat to replace the URL. Never commit it.

```bash
sudo bash check.sh --set-webhook
```

- **check.sh** sends a start message, each result grouped by section, and a final count by severity. Summaries include the hostname, Manila time, device labels, model, resource readings and status notes. Raw logs and verbose output stay local.
- **install.sh** reports startup, stage changes, APT group starts and outcomes, and package names from APT completion events in batches after each package command. Upgrades are included. A failure reports the stage and exit code. The success report includes hostname, Manila times, runtime, LAN IPv4, OS, CPU count, RAM, root disk usage and Asterisk version. Credentials stay local.
- Both require curl and CA certificates for delivery. The installer retries initialization after prerequisites. Missing configuration skips delivery. Two consecutive delivery failures pause progress messages until the final attempt. Delivery is best effort. Power loss or a hard freeze may prevent a final message.
- To disable reporting for one run, use `sudo IVRS_REPORTING=0 bash check.sh` or `sudo IVRS_REPORTING=0 bash install.sh`.

## MySQL administrator credentials

On a fresh server the installer asks for the local administrator username, password and password confirmation before installing packages. It stores a private pending credential before changing MySQL so an interrupted installation can be retried. Reruns reuse installer-managed credentials, including custom administrators configured by earlier versions. The completion summary identifies the private credential file. An operator with a controlling terminal also sees the credentials there.

- Choosing root sets its local password and retains its existing privileges.
- Choosing a custom username creates a local MySQL administrator and grants `ALL PRIVILEGES ON *.* WITH GRANT OPTION`. An existing custom account must authenticate with the chosen password. The installer uses mysql_native_password for IVRS compatibility.
- To choose an administrator on a server that already saved credentials (including an earlier generated root password), run `sudo bash install.sh --configure-mysql-admin`. This runs the installer again, prompts at startup and verifies the selected account. Ordinary reruns reuse the saved selection.
- Both global and session timezones are set to +08:00 and the server default persists across restarts.
- **No application database, ivrs_db, ivrs_app or other application account is created.** MySQL's standard system schemas and accounts remain intact. Existing user databases and accounts are never deleted.
- The deprecated mysql_native_password plugin is retained for legacy ProjectMata compatibility. New applications should prefer modern authentication and database-scoped accounts.

Use the saved administrator client configuration:

```bash
sudo mysql --defaults-file=/root/ivrs-mysql-admin.cnf
```

The administrator client configuration is root-owned and mode 0600. If an existing installation uses unknown credentials and has no usable saved administrator file or local socket access, authentication must be restored before retrying.

Verify timezone and authentication:

```bash
sudo mysql --defaults-file=/root/ivrs-mysql-admin.cnf -e "SELECT @@global.time_zone, @@session.time_zone, NOW(), UTC_TIMESTAMP();"
sudo mysql --defaults-file=/root/ivrs-mysql-admin.cnf -e "SHOW GRANTS FOR CURRENT_USER();"
timedatectl
```

MySQL errors are reported by server error code without exposing the entered password. For example, 1819 denotes a server password-policy rejection, 1524 indicates an unavailable authentication plugin, and 1045 indicates access denial. No application schema import is included; deploy your IVRS database separately.

## phpMyAdmin

Open the server LAN address from a workstation on a trusted private network. For example:

```text
http://192.168.2.30/phpmyadmin/
```

The actual detected LAN address is printed in the completion summary. The installer permits localhost and RFC1918 private IPv4 networks (10/8, 172.16/12, 192.168/16) and IPv6 unique-local addresses. It automatically replaces the earlier installer-managed local-only Apache rule and tests the login page over HTTP before declaring success. A successful HTTP check verifies the page responds, not browser login or remote firewall reachability.

Log in using the MySQL administrator credentials in /root/ivrs-mysql-admin.cnf. No additional phpMyAdmin control database is created. HTTP is unencrypted: use a trusted isolated test LAN only, and configure HTTPS or use an SSH tunnel before entering administrator credentials over an untrusted network. Do not expose phpMyAdmin to the internet or through a public reverse proxy. Firewall rules are not changed automatically.

For encrypted access using SSH:

```bash
ssh -L 8080:127.0.0.1:80 your-user@your-server
```

Then open `http://127.0.0.1:8080/phpmyadmin/` on the workstation.

## Asterisk management

Enter the live Asterisk CLI:

```bash
sudo asterisk -rvvvvv
```

Useful commands:

```bash
sudo asterisk -rx "core show version"
sudo asterisk -rx "core show uptime"
sudo asterisk -rx "module show like chan_sip"
sudo asterisk -rx "module show like chan_pjsip"
sudo asterisk -rx "module show like codec_opus"
sudo asterisk -rx "core show codecs video"
sudo asterisk -rx "pjsip show transports"
sudo asterisk -rx "sip show settings"
sudo asterisk -rx "dialplan show"
```

The installed version should report Asterisk 20.19.0.

### Configuration locations

| Path | Purpose |
| --- | --- |
| /etc/asterisk/asterisk.conf | Core directories and process settings |
| /etc/asterisk/modules.conf | Module loading |
| /etc/asterisk/extensions.conf | IVR dialplan |
| /etc/asterisk/pjsip.conf | PJSIP endpoints, transports and trunks |
| /etc/asterisk/sip.conf | Legacy SIP configuration |
| /etc/asterisk/rtp.conf | RTP port range |
| /etc/asterisk/http.conf | HTTP / WebSocket configuration |
| /etc/asterisk/manager.conf | AMI configuration |
| /usr/lib/asterisk/modules | Installed modules |
| /var/lib/asterisk | Runtime data, AGI scripts and sounds |
| /var/spool/asterisk | Spool and call recording files |
| /var/log/asterisk | Asterisk logs |
| /etc/systemd/system/asterisk.service | Native systemd service |

### Initial network settings

| Service | Default |
| --- | --- |
| PJSIP UDP | 127.0.0.1:5060 |
| Legacy chan_sip UDP | 127.0.0.1:5062 |
| RTP | 10000–20000 UDP (configured range; no firewall rule added) |
| HTTP / WebSocket / AMI / ARI | Disabled initially |
| phpMyAdmin | Localhost and private LAN addresses |

The separate SIP ports prevent binding conflicts. Configure your actual SIP endpoints, provider trunks, TLS certificates, NAT, firewall rules, dialplan and WebRTC transports before accepting live calls. The installer does not open SIP/RTP ports on the firewall or enable external calling.

The installer downloads the official Digium Asterisk 20 amd64 Opus 1.3.0 archive separately, verifies its pinned SHA-512 checksum, and installs the module and XML documentation. If only Opus is missing, a complete existing Asterisk 20.19.0 source build is reused without recompiling. If the vendor module cannot be downloaded or loaded, installation fails instead of falsely reporting success. The vendor codec remains subject to its license and periodically attempts to report anonymous usage statistics as described in the vendor README. VP8 is a native passthrough media capability, not a module named codec_vp8. WebRTC media support does not by itself configure a WebRTC endpoint.

## SSH access

The installer installs OpenSSH Server and Client, validates the SSH daemon configuration and enables the Ubuntu SSH socket or service at boot. It does not enable direct root login, change password authentication, alter authorized keys or modify firewall rules.

```bash
sudo systemctl status ssh.socket ssh.service --no-pager
ip -br address
```

Connect using an authorized operating-system account: `ssh your-user@server-ip`. This is separate from the MySQL administrator entered at installation.

## Docker Engine

Docker Engine, Compose V2, Buildx and containerd are installed from Ubuntu's package archive. If an existing Docker CE installation is detected, it is preserved and its plugins are checked instead.

```bash
sudo docker version
sudo docker compose version
sudo docker buildx version
sudo systemctl status docker containerd --no-pager
sudo docker run --rm hello-world
```

The last command pulls a public test image and requires network access to Docker Hub. The installer itself checks the daemon and plugins without pulling a container. Docker group membership is not automatically granted because it confers root-equivalent access. Publish container ports only when needed; Docker networking can bypass some UFW rules.

## IVRS audio conversion and sample rates

The installer provides a command-line helper available system-wide:

```bash
ivrs-audio-convert input.mp3 welcome.wav
ivrs-audio-convert input.mp3 welcome.wav16
ivrs-audio-convert input.mp3 welcome.sln16
ivrs-audio-convert input.mp3 welcome.ulaw
ivrs-audio-convert input.mp3 welcome.alaw
```

The output extension determines the sample rate and format. Output is mono. Existing files are not overwritten. Input may be any audio file FFmpeg can decode; raw headerless input requires explicit format information and should be converted directly with FFmpeg or SoX.

| Output extension | Sample rate (Hz) | Encoding |
| --- | ---: | --- |
| .wav | 8000 | 16-bit signed PCM, WAV |
| .wav16 | 16000 | 16-bit signed PCM, WAV |
| .sln | 8000 | 16-bit signed PCM, raw |
| .sln12 | 12000 | 16-bit signed PCM, raw |
| .sln16 | 16000 | 16-bit signed PCM, raw |
| .sln24 | 24000 | 16-bit signed PCM, raw |
| .sln32 | 32000 | 16-bit signed PCM, raw |
| .sln44 | 44100 | 16-bit signed PCM, raw |
| .sln48 | 48000 | 16-bit signed PCM, raw |
| .sln96 | 96000 | 16-bit signed PCM, raw |
| .sln192 | 192000 | 16-bit signed PCM, raw |
| .ulaw | 8000 | G.711 mu-law |
| .alaw | 8000 | G.711 A-law |
| .gsm | 8000 | GSM full-rate |
| .mp3 | 44100 | MP3 |
| .ogg | 48000 | Ogg Vorbis |
| .flac | 48000 | FLAC |

For standard telephone IVR prompts, use 8 kHz mono 16-bit WAV or a format matching your SIP trunk. Higher sample rates do not improve narrowband PSTN calls. For wideband prompts use .wav16 or .sln16 if the endpoint supports wideband media. MP3, Ogg and FLAC support as conversion outputs does not imply native Asterisk playback of every container.

### Manual conversion and inspection

```bash
# 8000 Hz / 16-bit mono WAV
ffmpeg -i input.mp3 -ar 8000 -ac 1 -c:a pcm_s16le welcome.wav

# 16000 Hz signed-linear raw audio
ffmpeg -i input.mp3 -ar 16000 -ac 1 -c:a pcm_s16le -f s16le welcome.sln16

# SoX high-quality resampling
sox input.wav -b 16 -c 1 welcome.wav rate -v 8000

# Inspect actual audio sample rate, channels and codec
ffprobe -v error -select_streams a:0 -show_entries stream=codec_name,sample_rate,channels,bits_per_sample welcome.wav

# Convert recording to MP3 for web playback (retains input channel layout)
ffmpeg -i recording.wav -c:a libmp3lame -q:a 3 recording.mp3

# Verify Asterisk file formats and codec translation
sudo asterisk -rx "core show file formats"
sudo asterisk -rx "core show translation"
```

For playback, copy validated prompts to the appropriate language/custom sounds directory under /var/lib/asterisk/sounds with permissions readable by the Asterisk service user. Dialplan playback typically references the filename without its extension. Use FFmpeg or SoX to normalize audio only when needed; the helper does not apply loudness normalization by default.

## Verify services

```bash
sudo systemctl status apache2 mysql redis-server asterisk docker containerd --no-pager
sudo systemctl is-enabled apache2 mysql redis-server asterisk docker containerd
sudo apache2ctl configtest
redis-cli ping
php -v
php -m
node -v
npm -v
ffmpeg -version
lame --version
sudo asterisk -rx "core show version"
```

Expected results: all six services active and enabled, Apache configuration syntax OK, Redis PONG, and the pinned Asterisk version. PHP should include mysqli, pdo_mysql, mbstring and redis.

## Recovery from MySQL configuration permission errors

Earlier installer revisions could create the MySQL configuration files with permissions 0640 and ownership root:root, preventing the mysql service from reading them. MySQL could start while ignoring these settings, leaving the legacy authentication plugin unavailable.

The current installer automatically repairs the two installer-managed configuration files before package installation and checks readability as the mysql service user before restarting MySQL. Service configuration is root-owned and mode 0644; credential files remain root-only and mode 0600.

To resume a failed installation from a cloned repository:

```bash
git pull origin main
sudo bash install.sh
```

For a standalone repair:

```bash
sudo chown root:root /etc/mysql/mysql.conf.d/99-ivrs-{native-password,timezone}.cnf
sudo chmod 644 /etc/mysql/mysql.conf.d/99-ivrs-{native-password,timezone}.cnf
sudo systemctl restart mysql
sudo journalctl -u mysql -n 30 --no-pager
```

Do not apply these public configuration permissions to files containing database passwords. If permission errors persist, inspect parent-directory traversal permissions and MySQL/AppArmor logs rather than disabling security protections.

## Logs and troubleshooting

```bash
sudo tail -n 100 /var/log/ivrs-install.log
sudo journalctl -u asterisk -n 100 --no-pager
sudo journalctl -u mysql -n 100 --no-pager
sudo journalctl -u redis-server -n 100 --no-pager
sudo journalctl -u apache2 -n 100 --no-pager
```

| Issue | Suggested check |
| --- | --- |
| Package not found | Check Ubuntu 26.04 repositories, Universe, network and package lists |
| Asterisk compilation fails | Check the installer log, available memory and disk space |
| Source checksum fails | Check the official archive; never bypass checksum verification |
| Opus module missing | Check upstream codec availability and amd64 binary compatibility |
| MySQL socket login fails | Check the MySQL service and existing root authentication; do not reset credentials blindly |
| phpMyAdmin returns 403 | Rerun the latest installer to replace the earlier local-only restriction; use the detected private LAN IP |
| SIP registration fails remotely | Default transports are loopback-only; review authorized network, SIP and firewall configuration |
| Asterisk CLI cannot connect | Check service status and runtime directory permissions |

## Clean-install testing

For an exact fresh-install test, restore a VM snapshot taken immediately after installing Ubuntu 26.04.1, or reinstall Ubuntu from its installation image. Package removal cannot guarantee an identical OS baseline because prior installation can change package versions, dependency state, configuration and service data. On a disposable test machine, package purging and removal of installer-managed state can approximate a clean installation. Never remove database or container storage on a production machine. Use a local console before removing OpenSSH, and retain a way to download the latest installer.

## Rerunning the installer

Run `sudo bash install.sh` again after resolving a failure. The installer serializes its own runs, preserves existing Asterisk configuration files and existing databases. Each run reuses its saved administrator. The installer skips rebuilding the pinned version when its required source-built modules are already installed, and repairs a missing vendor Opus module separately. It does not automatically replace independently installed Asterisk instances or different versions. Package installation and service configuration may still restart Apache or MySQL; schedule reruns in a maintenance window.

The installer maintains state under `/var/lib/ivrs-installer/`. Do not remove that directory to force installation over an existing PBX.

## Security and validation notes

- Use a dedicated server and maintain backups.
- No shared or hard-coded database passwords are published. Choose a unique local administrator password at first setup.
- Asterisk runs as an unprivileged system user; executable modules remain root-controlled.
- Keep MySQL, Redis, management interfaces and SIP endpoints inaccessible to untrusted networks.
- The pinned Asterisk release is not necessarily the latest security-patched release. Review upstream security advisories before exposing it or using it for production traffic.
- The target platform and package names are based on Ubuntu 26.04 and official upstream documentation. A full clean-server build, reboot and live SIP/IVR test must be performed on your own Ubuntu 26.04.1 test VM before production rollout. No successful end-to-end deployment is claimed by this repository.

## References

- [Docker Engine documentation](https://docs.docker.com/engine/install/ubuntu/)
- [Ubuntu 26.04 package archive](https://packages.ubuntu.com/resolute/)
- [Asterisk 20.19.0 release](https://github.com/asterisk/asterisk/releases/tag/20.19.0)
- [Asterisk source installation documentation](https://docs.asterisk.org/Getting-Started/Installing-Asterisk/Installing-Asterisk-From-Source/)
- [Official Opus codec archive](https://downloads.digium.com/pub/telephony/codec_opus/asterisk-20.0/x86-64/)
- [Vendor Opus installation notes and usage tracking](https://downloads.digium.com/pub/telephony/codec_opus/asterisk-20.0/x86-64/README)
- [Published Opus archive SHA-512 manifest](https://gitlab.com/liguros/liguros-repo/-/blob/develop/net-misc/asterisk-opus/Manifest)
- [Asterisk audio and video capabilities](https://docs.asterisk.org/Operation/Asterisk-Audio-and-Video-Capabilities/)
- [MySQL 8.4 authentication documentation](https://dev.mysql.com/doc/refman/8.4/en/native-pluggable-authentication.html)

## About ProjectMata

This installer supports the ProjectMata IVRS environment. Visit [projectmata.com](https://projectmata.com) for more information.

The installer is provided under the repository's [Apache License 2.0](LICENSE). Installed third-party software remains subject to its own licenses and terms.
