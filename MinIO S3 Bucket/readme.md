# MinIO S3 Bucket: ERPNext Backup Server

One script that sets up a self-hosted, S3-compatible storage server on Ubuntu, ready to store **ERPNext / Frappe backups**.

It installs MinIO (or its maintained fork, PGSTY Silo), runs it as a service, creates a backup bucket that deletes old backups automatically, creates a limited access key for ERPNext, sets up the firewall, and (optionally) connects it to a Cloudflare Tunnel.

---

## Contents

- [What the script does](#what-the-script-does)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Step-by-step: the questions it asks](#step-by-step-the-questions-it-asks)
- [Which MinIO should I choose?](#which-minio-should-i-choose)
- [Connecting ERPNext](#connecting-erpnext)
- [Adding more buckets (more ERPNext sites)](#adding-more-buckets-more-erpnext-sites)
- [Updating, changing passwords, switching versions](#updating-changing-passwords-switching-versions)
- [Useful commands](#useful-commands)
- [Troubleshooting](#troubleshooting)
- [Uninstall](#uninstall)
- [Security notes](#security-notes)

---

## What the script does

| Step | What happens |
|---|---|
| 1 | Asks which MinIO version to install, with the pros and cons of each |
| 2 | Asks for your admin login and an ERPNext access key |
| 3 | Asks how the server will be reached: **Cloudflare Tunnel**, **public IP**, or **local network / Tailscale** |
| 4 | Installs Go and builds the server **from source** (takes 5 to 15 minutes) |
| 5 | Runs it as a `systemd` service: starts on boot, restarts if it crashes |
| 6 | Creates the bucket `erp-backups`, which auto-deletes files older than **7 days** |
| 7 | Creates an ERPNext key that can only use the backup bucket |
| 8 | Sets up the firewall (asks first) |
| 9 | Prints every login and next step, and saves them to `/root/minio-credentials.txt` |

It also:
- **runs inside `tmux` by itself**, so a dropped SSH connection doesn't kill the install
- adds **2 GB of swap** on small servers so the build doesn't run out of memory
- is **safe to run again**: it keeps your logins, keys and data, and only updates what's needed

---

## Requirements

- **Ubuntu 24.04 LTS** (22.04 should also work), `x86_64` or `arm64`
- **root** access (or `sudo`)
- At least **2 CPU cores, 2 GB RAM** (4 GB is better) and some free disk space
- Internet access (to download Go and the source code)

Disk space guide: ERPNext backups of ~100 MB each, kept for 7 days, use less than 1 GB per site.

---

## Quick start

SSH into your server, then:

```bash
wget -O install-minio.sh "https://raw.githubusercontent.com/nazmulfx/dev-notes/main/MinIO%20S3%20Bucket/install-minio.sh"
sudo bash install-minio.sh
```

Answer the questions. When it's done, it prints something like:

```
===== MinIO credentials =====

Installed:     PGSTY Silo (maintained fork)

Web console:   https://minio.example.com
S3 endpoint:   https://s3.example.com

-- Admin login (web console) --
Username:      admin
Password:      ********

-- ERPNext S3 Backup Settings --
Endpoint URL:  https://s3.example.com
Bucket:        erp-backups
Access Key ID: erpnext
Secret Key:    ********
```

You can see this again any time:

```bash
sudo cat /root/minio-credentials.txt
```

---

## Step-by-step: the questions it asks

### 1. Which MinIO do you want to install?

```
  1) Original MinIO - latest code
  2) Original MinIO - older version WITH FULL UI (April 2025)
  3) PGSTY Silo - maintained fork of MinIO  << RECOMMENDED
```

Press **Enter** for option 3. See [Which MinIO should I choose?](#which-minio-should-i-choose) for details.

### 2. Admin login

This is **your** login for the web console (full control).

- Username: at least 3 characters, letters, numbers and `. _ -`
- Password: at least 8 characters, letters, numbers and `@ % + = : , . / _ ! ^ ~ * -`
  (no spaces, no `#`, `$` or quotes)
- The password is hidden while you type, and you type it twice

If MinIO is already installed, it asks `Keep this login? [Y/n]`. Press Enter to keep it.

### 3. ERPNext backup key

A **second, limited login made only for ERPNext**. It is *not* a key you already have: the script creates it.

- **Access key ID**: its username. Press Enter for `erpnext`.
- **Secret key**: its password. Press Enter to generate a strong random one.

You don't need to remember them; they're printed at the end and saved in `/root/minio-credentials.txt`.

### 4. How will MinIO be reached?

```
  1) Cloudflare Tunnel  - server has no public IP, or you want HTTPS through Cloudflare
  2) Public IP          - rented server with its own public IP (no tunnel)
  3) Local network / Tailscale only - nothing exposed to the internet
```

#### Option 1: Cloudflare Tunnel (recommended if you already use Cloudflare)

Good when your servers have no public IP, or you want free HTTPS. MinIO only listens on `localhost`, so nothing is open to the internet; Cloudflare connects to it from inside.

The script asks for:

1. **API hostname**: used by ERPNext, e.g. `s3.example.com`
2. **Console hostname**: the web login page, e.g. `minio.example.com`
3. **Tunnel token**. To get it:
   1. Open <https://one.dash.cloudflare.com>
   2. **Networks → Tunnels → Create a tunnel → Cloudflared**
   3. Name it (e.g. `minio-server`) and save
   4. Choose **Debian** and copy the install command shown. Pasting the **whole command** is fine; the script picks out the token.

   Press Enter to skip if `cloudflared` is already running on this server.

At the end, the script prints the last steps with your hostnames filled in:

| Public hostname | Service type | URL |
|---|---|---|
| `s3.example.com` | HTTP | `localhost:9000` |
| `minio.example.com` | HTTP | `localhost:9001` |

Add both in **Networks → Tunnels → your tunnel → Configure → Public Hostname** (newer dashboards call it *Published application routes*).

**Protect the console** (recommended): in **Zero Trust → Access → Applications**, add a *Self-hosted* app for the console hostname and allow only your email.
**Don't** put Access on the API hostname, or ERPNext can't upload.

> **Note:** Cloudflare's free plan limits each upload request to 100 MB. S3 clients split big files into parts, so ERPNext backups normally work fine. Still, run one real backup (with files) and check that it arrives.

#### Option 2: Public IP

For a rented server (VPS) with its own public IP and no tunnel.

- The script asks whether to turn on the firewall (UFW) if it's off, and shows any other services (like a website on 80/443) that would be blocked, so you can keep them open.
- **Allowed IPs**: which IPs may use port 9000. Put your ERPNext server's public IP here. Press Enter to allow everyone (less safe).
- **Web console**: closed to the internet by default. Open it from your PC through an SSH tunnel:

  ```bash
  ssh -L 9001:localhost:9001 root@YOUR_SERVER_IP
  ```

  Keep that window open, then browse to <http://localhost:9001>.

> This mode uses plain **HTTP**, so keys and backups travel unencrypted. Limit port 9000 to your ERPNext server's IP, or use Cloudflare/Tailscale instead.

#### Option 3: Local network / Tailscale only

For a home server (mini PC) or private network. Ports 9000/9001 are only open to private networks and Tailscale (`100.64.0.0/10`). If Tailscale is installed, the script shows the Tailscale IP.

Install Tailscale on both servers (and your laptop) with:

```bash
curl -fsSL https://tailscale.com/install.sh | sh
tailscale up
```

Then use `http://<tailscale-ip>:9000` as the endpoint in ERPNext.

### 5. Firewall

The script never locks you out: it always keeps SSH open, on the port in your config **and** the port you're connected through right now.

---

## Which MinIO should I choose?

| | 1) Original, latest | 2) Original, April 2025 | 3) PGSTY Silo ⭐ |
|---|---|---|---|
| Source | [`nazmulfx/minio_orginal`](https://github.com/nazmulfx/minio_orginal) `master` | same repo, tag `RELEASE.2025-04-22T22-12-26Z` | [`Orbit-Software-Limited/minio_pgsty`](https://github.com/Orbit-Software-Limited/minio_pgsty), newest release tag |
| Maintained | ❌ Archived | ❌ Archived | ✅ Yes, regular fixes |
| Security fixes | Up to Feb 2026 | ❌ Missing fixes after Apr 2025 | ✅ Ongoing |
| Web console | File browser only | ✅ Full admin UI | ✅ Full admin UI |
| Users / keys / policies in UI | ❌ (use `mc`) | ✅ | ✅ |
| Auto-delete rules in UI | ❌ (use `mc`) | ✅ | ✅ |
| Good for | If you only need the S3 API | Learning / practice only | **Real use** |

**Why the difference?** In 2025, MinIO removed the admin features from the free version's console and later archived the project. [PGSTY Silo](https://silo.pgsty.com/) is an independent community fork that brought the full console back and keeps fixing bugs and security issues. It uses the same settings and the same S3 API, so ERPNext, `mc` and any S3 tool work with it unchanged.

### Switching later

Run the script again and choose another option. Your data stays.

Going **back** to an older version (e.g. from Silo to option 2) is risky, because MinIO doesn't support downgrades. The script warns you and lets you choose:

- `wipe`: delete all buckets and files and start fresh
- `keep`: keep the data and try anyway
- Enter: cancel without changing anything

---

## Connecting ERPNext

In ERPNext, open **S3 Backup Settings** and fill in the values the script printed:

| Field | Value |
|---|---|
| Enable Automatic Backup | ✅ |
| Endpoint URL | the **S3 endpoint**, e.g. `https://s3.example.com` |
| Bucket Name | `erp-backups` (or your own bucket) |
| Access Key ID | `erpnext` |
| Access Key Secret | the secret key |
| Backup Frequency | Daily |
| Backup Files | ✅ (attachments aren't in the database backup) |

Click **Take Backup Now** once, then check the bucket in the web console to confirm the files arrived.

---

## Adding more buckets (more ERPNext sites)

One bucket per site keeps things tidy.

### With the full UI (options 2 and 3)

1. **Buckets → Create Bucket**, e.g. `orbit-erp`
2. In the bucket, open **Lifecycle → Add Lifecycle Rule → Expiry**, 7 days
3. Let the ERPNext key use it: **Policies → `erpnext-backup`** and add the bucket to `Resource`:

   ```json
   "Resource": [
     "arn:aws:s3:::erp-backups", "arn:aws:s3:::erp-backups/*",
     "arn:aws:s3:::orbit-erp",   "arn:aws:s3:::orbit-erp/*"
   ]
   ```

### With the command line (any option)

```bash
# create the bucket + 7-day auto-delete
mc mb local/orbit-erp
mc ilm rule add --expire-days 7 local/orbit-erp
```

Then give the ERPNext key access. Easiest: allow it every bucket, so new buckets work automatically:

```bash
cat > /tmp/erp-policy.json <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": ["s3:*"], "Resource": ["arn:aws:s3:::*"] }
  ]
}
EOF
mc admin policy create local erpnext-backup /tmp/erp-policy.json
rm /tmp/erp-policy.json
```

> With `arn:aws:s3:::*` the key can read or delete **any** bucket (but still can't change users or settings). Fine when the server only holds backups.

Re-running the script **does not** overwrite your `erpnext-backup` policy, so these changes stay.

---

## Updating, changing passwords, switching versions

Everything is done by running the script again:

```bash
sudo bash install-minio.sh
```

| You want to... | Answer |
|---|---|
| Update to the newest version | Same version option, keep login (Enter), keep key (Enter) |
| Change the admin password | `Keep this login?` → `n`, then type the new one |
| Change the ERPNext secret | `Keep the existing ERPNext key?` → `n`, then update it in ERPNext too |
| Switch Cloudflare / public IP / local | Choose the new option in "How will MinIO be reached?" |
| Switch MinIO version | Choose another option in step 1 |

**Advanced:** build any repo or branch, skipping the menu:

```bash
REPO_URL=https://github.com/you/your-fork.git REPO_REF=main sudo -E bash install-minio.sh
```

Run without tmux:

```bash
NO_TMUX=1 sudo -E bash install-minio.sh
```

---

## Useful commands

```bash
# service
systemctl status minio          # is it running?
systemctl restart minio         # restart
journalctl -u minio -n 50       # last 50 log lines
journalctl -u minio -f          # live logs

# version
minio --version

# buckets and files (mc is already set up as "local")
mc ls local                     # list buckets
mc ls local/erp-backups         # list files in a bucket
mc du local/erp-backups         # bucket size
mc ilm rule ls local/erp-backups  # auto-delete rules

# keys
mc admin user ls local
mc admin user info local erpnext

# health check
curl -I http://127.0.0.1:9000/minio/health/live

# saved logins
sudo cat /root/minio-credentials.txt

# reconnect to the installer if SSH dropped
tmux attach -t minio-install
```

### Files the script creates

| Path | What |
|---|---|
| `/usr/local/bin/minio` | The server |
| `/usr/local/bin/mc` | The command-line client |
| `/srv/minio/data` | **Your data** (buckets and files) |
| `/etc/default/minio` | Settings (admin login, ports, URLs) |
| `/etc/systemd/system/minio.service` | The service |
| `/opt/minio-src` | Source code used for the build |
| `/root/minio-credentials.txt` | Saved logins (root only) |
| `/swapfile` | 2 GB swap (only on small servers) |

---

## Troubleshooting

**The build is taking a long time.** Normal: 5 to 15 minutes on 2 cores. If your SSH drops, log back in and run `tmux attach -t minio-install` (or just run the script again; it reconnects).

**"MinIO did not start"**
```bash
journalctl -u minio -n 50
```
Common causes: a port already in use, or a downgrade on existing data.

**The build was killed / ran out of memory.** Check `free -h`. The script adds swap automatically when RAM + swap is under 6 GB; if that failed, add it by hand:
```bash
fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
```

**The password is rejected.** It contains a character that isn't allowed (`#`, `$`, quotes or a space). Use letters, numbers and `@ % + = : , . / _ ! ^ ~ * -`.

**ERPNext backup fails with "Access Denied".** The key doesn't have access to that bucket. Add the bucket to the `erpnext-backup` policy (see [Adding more buckets](#adding-more-buckets-more-erpnext-sites)).

**The Cloudflare console page doesn't load or the login loops.** Check that the tunnel is *Healthy* and both hostnames point to the right ports (`9000` API, `9001` console). The script sets `MINIO_SERVER_URL` and `MINIO_BROWSER_REDIRECT_URL` for you; check them in `/etc/default/minio`.

**I can't open the console on a public-IP server.** It's closed to the internet by default. Use the SSH tunnel:
```bash
ssh -L 9001:localhost:9001 root@YOUR_SERVER_IP
```
then open <http://localhost:9001>.

**Large uploads fail through Cloudflare.** The free plan limits a single request to 100 MB. Use Tailscale or the public-IP option for very large single files.

---

## Uninstall

> ⚠️ The last command deletes **all buckets and files**. Download anything you need first.

```bash
systemctl disable --now minio
rm -f /etc/systemd/system/minio.service /etc/default/minio
systemctl daemon-reload
rm -f /usr/local/bin/minio /usr/local/bin/mc
rm -rf /opt/minio-src /root/minio-credentials.txt
userdel minio-user

# deletes ALL data:
rm -rf /srv/minio

# optional: Cloudflare tunnel
cloudflared service uninstall && apt remove -y cloudflared
```

---

## Security notes

- **Never commit** `/root/minio-credentials.txt` or `/etc/default/minio` anywhere. They contain your passwords.
- Use the **Cloudflare Tunnel** or **Tailscale** option when you can: both encrypt traffic and keep ports closed.
- On a public IP, limit port 9000 to your ERPNext server's IP and keep the console closed (use the SSH tunnel).
- Prefer **PGSTY Silo** (option 3) for real data: the original MinIO is archived and gets no more security fixes.
- Turn on SSH key login and disable password login for root on any internet-facing server.
- Backups on the same server as ERPNext aren't really backups. Keep this on a **different** machine.

---

*Script: [`install-minio.sh`](install-minio.sh) · Tested on Ubuntu 24.04 LTS*