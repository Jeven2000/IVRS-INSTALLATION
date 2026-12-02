# ProjectMata IVRS Installation

Unattended installation of the server-side dependencies for ProjectMata IVRS on **Ubuntu Server 26.04.1 LTS (amd64)**, with Asterisk pinned to **20.19.0**.

![Ubuntu](https://img.shields.io/badge/Ubuntu-26.04%20LTS-E95420?logo=ubuntu&logoColor=white)
![Asterisk](https://img.shields.io/badge/Asterisk-20.19.0-F28C28)
![Shell](https://img.shields.io/badge/Installer-Bash-4EAA25?logo=gnubash&logoColor=white)
![License](https://img.shields.io/badge/License-Apache%202.0-blue)

## Overview

This repository prepares the web, database, media, caching and telephony services required by an IVRS application. It is intended for a clean, dedicated Ubuntu Server installation. The installer runs without configuration dialogs or manual Asterisk Menuselect interaction, validates the source archive, configures services to start automatically, and checks their health before reporting success.

It does not deploy the ProjectMata IVRS application itself, configure customer SIP credentials or create a live IVR flow.

## Quick start

On an Ubuntu 26.04.1 LTS server, run:

```bash
sudo apt-get update && sudo apt-get install -y curl &&
curl -fsSL https://raw.githubusercontent.com/Jeven2000/IVRS-INSTALLATION/main/install.sh -o install.sh &&
sudo bash install.sh
```

For a fully unattended deployment, execute the same command from a root provisioning session (e.g. cloud-init or SSH automation with pre-authorized sudo). Interactive sudo authentication, if configured, is outside the installer. Inspect the downloaded script before executing it with root privileges. For reproducible deployments, replace the branch name in the raw GitHub URL with a reviewed commit SHA.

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
| Apache HTTP Server | Ubuntu packages, enabled at boot |
| MySQL | Ubuntu MySQL 8.4 series; local database and Asia/Manila timezone |
| PHP | Ubuntu default PHP (8.5 on 26.04), Apache module, CLI and common extensions |
| phpMyAdmin | Noninteractive package installation; local-only web access |
| Redis | Redis server, CLI and PHP Redis extension |
| FFmpeg / LAME | Audio and media utilities |
| Node.js / npm | Ubuntu repository versions |
| Asterisk | Exactly 20.19.0, compiled from the official upstream release |
| Telephony modules | PJSIP, legacy chan_sip, RTP, SRTP, MP3 and vendor Opus codec |
| Video | Native VP8 passthrough capability; not a VP8 video transcoder or recorder |

The operating-system package versions follow the configured Ubuntu repositories. Only Asterisk is pinned to the exact upstream release.

## Installation workflow

1. Check Ubuntu version, architecture, memory, storage, systemd and installation lock.
2. Enable the Ubuntu Universe repository and install build and application dependencies.
3. Install Apache, MySQL, PHP, phpMyAdmin, Redis, FFmpeg, LAME, Node.js and npm.
4. Configure the server timezone and persistent MySQL offset of +08:00.
5. Create a local IVRS database and a randomly generated, database-scoped application account.
6. Download Asterisk 20.19.0 and its published SHA-256 checksum from the official archive.
7. Build Asterisk with bundled PJSIP and noninteractive Menuselect options.
8. Configure the Asterisk system user, writable runtime directories and native systemd unit.
9. Start the services, check the exact Asterisk version and required modules, and verify Redis, PHP, MySQL and Apache.

A successful run ends with an installation summary. Failures exit nonzero and report the log path.

## MySQL access

By default, the installer leaves Ubuntu's MySQL root authentication unchanged; on a fresh server, administrative access is through the local Unix socket:

```bash
sudo mysql
```

The default application database is **ivrs** and its local account is **ivrs_app**. A unique password is generated on the server and stored in a root-only MySQL client configuration:

```bash
sudo mysql --defaults-extra-file=/root/ivrs-mysql.cnf
```

Use `sudo cat /root/ivrs-mysql.cnf` in a private terminal to retrieve the application credentials for your deployment. Do not copy that file to a public repository, web root or shared log. The credentials are not reset on reruns. This account has privileges only on the IVRS database, not the entire MySQL server.

Ubuntu 26.04 ships MySQL 8.4, where the older mysql_native_password plugin is disabled by default. Standard mode preserves socket authentication and uses caching_sha2_password for the application account.

### Optional legacy root authentication (ProjectMata compatibility)

If your IVRS deployment specifically requires password-based MySQL root login using mysql_native_password, download the installer as above and run:

```bash
sudo env IVRS_LEGACY_ROOT=1 bash install.sh
```

This mode enables mysql_native_password in a persistent MySQL configuration file, sets global and session timezones to +08:00, changes root@localhost to native password authentication, grants all privileges with grant option, flushes privileges and verifies the resulting login. A unique password is generated automatically unless a password has been provisioned privately.

To use a predetermined password, provision a root-owned file at /root/ivrs-root-password (mode 0600 or 0400) containing only the password before executing the installer. The file itself also activates legacy mode. Use 8–128 ASCII letters, digits or the supported punctuation characters @!_+.,:%=-. Do not commit the secret file or put a real password into the public command or repository.

The root-only client configuration is saved at /root/ivrs-mysql-root.cnf. After installation, use:

```bash
sudo mysql -u root -p
# Or use the saved local credentials:
sudo mysql --defaults-file=/root/ivrs-mysql-root.cnf
```

The installer recognizes the saved root credentials on reruns. It does not automatically rotate them if the supplied secret changes. The separate ivrs_app account remains available. Legacy root mode is intended only for authorized compatibility deployments on a dedicated server; mysql_native_password is deprecated and should not be used for new applications. Use a unique strong password and restrict MySQL access to trusted local clients.

To check the configured timezone:

```bash
sudo mysql -e "SELECT @@global.time_zone, @@session.time_zone, NOW(), UTC_TIMESTAMP();"
# For legacy root mode, use sudo mysql --defaults-file=/root/ivrs-mysql-root.cnf -e with the same query.
timedatectl
```

## phpMyAdmin

The web administration interface is installed at:

```text
http://127.0.0.1/phpmyadmin/
```

For remote administration, establish an SSH tunnel from your workstation:

```bash
ssh -L 8080:127.0.0.1:80 your-user@your-server
```

Open `http://127.0.0.1:8080/phpmyadmin/` in your workstation browser and sign in using the IVRS application account. Keep phpMyAdmin restricted to local connections; do not publish it through a reverse proxy or tunnel accessible to untrusted clients. Its optional internal control database is not installed.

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
| phpMyAdmin | Local access only |

The separate SIP ports prevent binding conflicts. Configure your actual SIP endpoints, provider trunks, TLS certificates, NAT, firewall rules, dialplan and WebRTC transports before accepting live calls. The installer does not open SIP/RTP ports on the firewall or enable external calling.

The vendor Opus binary is required for this amd64 build; if it cannot be downloaded or loaded, the installer fails instead of reporting a successful installation. VP8 is a native passthrough media capability, not a module named codec_vp8. WebRTC media support does not by itself configure a WebRTC endpoint.

## Verify services

```bash
sudo systemctl status apache2 mysql redis-server asterisk --no-pager
sudo systemctl is-enabled apache2 mysql redis-server asterisk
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

Expected results: all four services active and enabled, Apache configuration syntax OK, Redis PONG, and the pinned Asterisk version. PHP should include mysqli, pdo_mysql, mbstring and redis.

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
| phpMyAdmin returns 403 | Access via the local SSH tunnel, not the server's public address |
| SIP registration fails remotely | Default transports are loopback-only; review authorized network, SIP and firewall configuration |
| Asterisk CLI cannot connect | Check service status and runtime directory permissions |

## Rerunning the installer

Run `sudo bash install.sh` again after resolving a failure. The installer serializes its own runs, preserves existing Asterisk configuration files and generated application credentials, and skips rebuilding a successfully installed pinned version. It does not automatically replace independently installed Asterisk instances or different versions. Package installation and service configuration may still restart Apache or MySQL; schedule reruns in a maintenance window.

The installer maintains state under `/var/lib/ivrs-installer/`. Do not remove that directory to force installation over an existing PBX.

## Security and validation notes

- Use a dedicated server and maintain backups.
- No shared or hard-coded database passwords are published.
- Asterisk runs as an unprivileged system user; executable modules remain root-controlled.
- Keep MySQL, Redis, management interfaces and SIP endpoints inaccessible to untrusted networks.
- The pinned Asterisk release is not necessarily the latest security-patched release. Review upstream security advisories before exposing it or using it for production traffic.
- The target platform and package names are based on Ubuntu 26.04 and official upstream documentation. A full clean-server build, reboot and live SIP/IVR test must be performed on your own Ubuntu 26.04.1 test VM before production rollout. No successful end-to-end deployment is claimed by this repository.

## References

- [Ubuntu 26.04 package archive](https://packages.ubuntu.com/resolute/)
- [Asterisk 20.19.0 release](https://github.com/asterisk/asterisk/releases/tag/20.19.0)
- [Asterisk source installation documentation](https://docs.asterisk.org/Getting-Started/Installing-Asterisk/Installing-Asterisk-From-Source/)
- [Asterisk audio and video capabilities](https://docs.asterisk.org/Operation/Asterisk-Audio-and-Video-Capabilities/)
- [MySQL 8.4 authentication documentation](https://dev.mysql.com/doc/refman/8.4/en/native-pluggable-authentication.html)

## About ProjectMata

This installer supports the ProjectMata IVRS environment. Visit [projectmata.com](https://projectmata.com) for more information.

The installer is provided under the repository's [Apache License 2.0](LICENSE). Installed third-party software remains subject to its own licenses and terms.
