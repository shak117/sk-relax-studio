# SK RELAX BEAUTY ACADEMY & SALON
## Hostinger VPS Production Deployment & Operations Guide

**Prepared by:** Cloud Technologies  
**Target Hardware:** Hostinger VPS KVM 2 (2 vCPU, 4 GB RAM, 50 GB NVMe SSD)  
**Operating System:** Ubuntu 26.04 LTS / Ubuntu 24.04 LTS / Ubuntu 22.04 LTS  
**Primary Domain:** `https://skrelaxbeauty.com` (with `www` redirect)  
**Architecture:** Nginx 1.24+ (Reverse Proxy & Static SPA) + Node.js 20/22 LTS (PM2 Daemon)  

---

## 1. Architecture Overview

```
                      INTERNET / CLIENT BROWSERS
                                  │
                                  ▼
                     UFW FIREWALL (Ports 80 & 443)
                                  │
                                  ▼
                   NGINX 1.24+ (SSL Termination / HTTP/2)
                   ├── Automatic HTTP -> HTTPS 301 Redirect
                   ├── SSL Certificate via Let's Encrypt / Certbot
                   ├── Static Assets from /var/www/sk-relax-studio/dist
                   ├── Video Streaming (/uploads/*) with HTTP 206
                   └── Proxy Pass: /api/ -> http://127.0.0.1:3000
                                  │
                                  ▼
                  PM2 PROCESS MANAGER (Daemon on Port 3000)
                  Node.js Server: server/server.js
                  ├── Salon Services CMS (31 Services)
                  ├── Academy Batches CMS (3 Batches)
                  ├── Gallery CMS (22 Items)
                  ├── Scrypt Authentication & Persistent Rate Limiting
                  └── Atomic Database Storage: server/data/*.json
```

---

## 2. Server Prerequisites

* **Hostinger VPS:** KVM 1, KVM 2, or KVM 4 instance running Ubuntu 22.04 LTS.
* **DNS Records:** Pointed to the Hostinger VPS public IP:
  * `A` Record: `skrelaxbeauty.com` -> `YOUR_SERVER_IP`
  * `A` Record: `www.skrelaxbeauty.com` -> `YOUR_SERVER_IP`
* **SSH Access:** Root or sudo-enabled non-root user credentials.

---

## 3. Step-by-Step Deployment Procedure

### Step 1: Connect to Server & Run Provisioning Script
Connect via SSH to your VPS:
```bash
ssh root@YOUR_SERVER_IP
```

Run system updates and install required runtimes:
```bash
sudo apt update && sudo apt upgrade -y
sudo apt install -y curl wget git ufw build-essential nginx certbot python3-certbot-nginx

# Configure UFW Firewall
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow OpenSSH
sudo ufw allow 'Nginx Full'
sudo ufw --force enable

# Install Node.js 20 LTS via NodeSource
curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -
sudo apt install -y nodejs

# Install PM2 globally
sudo npm install -g pm2
```

---

### Step 2: Clone Codebase to `/var/www/sk-relax-studio`
```bash
# Create directory and assign ownership
sudo mkdir -p /var/www/sk-relax-studio
sudo chown -R $USER:$USER /var/www/sk-relax-studio

# Clone repository
cd /var/www/sk-relax-studio
git clone https://github.com/shak117/sk-relax-studio.git .

# Install dependencies
npm install
```

---

### Step 3: Configure Environment Variables
Create the production environment file:
```bash
cp .env.example .env
nano .env
```

Configure the following variables in `.env`:
```env
PORT=3000
HOST=127.0.0.1
NODE_ENV=production
VITE_SITE_URL=https://skrelaxbeauty.com
VITE_META_PIXEL_ID=
VITE_GSC_VERIFICATION_TOKEN=
VITE_REQUIRE_CONSENT=true

# Generate secure admin credentials:
ADMIN_USERNAME=admin
ADMIN_SECRET=GENERATE_A_64_CHAR_RANDOM_HEX_KEY
ADMIN_PASSWORD_HASH=GENERATE_VIA_SCRIPTPASSWORD
ADMIN_PASSWORD_SALT=GENERATE_VIA_SCRIPTPASSWORD
```

To generate a new secure password hash, execute:
```bash
node scripts/generate-admin-hash.js
```
Follow the prompt, enter your strong admin password, and copy the output `ADMIN_PASSWORD_HASH` and `ADMIN_PASSWORD_SALT` into `.env`.

Secure file permissions:
```bash
chmod 600 /var/www/sk-relax-studio/.env
```

---

### Step 4: Build Frontend Assets
Run the optimized production build:
```bash
npm run build
```
*This command executes `sync-services-data.js`, `generate-sitemap.js`, compiles TypeScript, and runs Vite build. The resulting `dist/` directory will be ~270 MB (down from 2.1 GB).*

---

### Step 5: Start Backend with PM2
Launch the production server using the ecosystem configuration:
```bash
pm2 start ecosystem.config.cjs
pm2 save
pm2 startup
```
*(Copy and execute the `sudo env PATH=...` command shown on the screen to enable automatic startup on server boot).*

Verify process status:
```bash
pm2 status
pm2 logs sk-relax-api --lines 20
```

Test internal health check:
```bash
curl http://127.0.0.1:3000/api/health
```
Expected output:
```json
{"status":"ok","service":"SK Relax API Service","timestamp":"...","uptime":...,"nodeVersion":"..."}
```

---

### Step 6: Configure Nginx & SSL
Copy the initial bootstrap configuration (which listens on HTTP port 80 and enables domain verification):
```bash
sudo cp deployment/nginx-initial.conf /etc/nginx/sites-available/skrelaxbeauty.com
sudo ln -sf /etc/nginx/sites-available/skrelaxbeauty.com /etc/nginx/sites-enabled/
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t
sudo systemctl reload nginx
```

Obtain free SSL certificate via Let's Encrypt:
```bash
sudo certbot --nginx -d skrelaxbeauty.com -d www.skrelaxbeauty.com
```

Once certificates are issued, copy the full production HTTPS configuration with HTTP/2 and 1-year asset caching:
```bash
sudo cp deployment/nginx.conf /etc/nginx/sites-available/skrelaxbeauty.com
sudo nginx -t
sudo systemctl reload nginx
```

Obtain a free SSL certificate from Let's Encrypt:
```bash
sudo certbot --nginx -d skrelaxbeauty.com -d www.skrelaxbeauty.com
```

Select option to redirect all HTTP traffic to HTTPS. Test automatic renewal:
```bash
sudo certbot renew --dry-run
```

---

### Step 7: Configure Automated Daily Backups
Make the backup script executable:
```bash
chmod +x deployment/backup.sh
```

Add a daily cron job running at 2:00 AM:
```bash
(crontab -l 2>/dev/null; echo "0 2 * * * /var/www/sk-relax-studio/deployment/backup.sh >> /var/log/skrelax_backup.log 2>&1") | crontab -
```

---

## 4. Disaster Recovery & Restoration Procedure

If database files or uploaded media need to be restored:
```bash
# 1. Stop the application process
pm2 stop sk-relax-api

# 2. Extract the desired backup archive
tar -xzf /var/backups/sk-relax/skrelax_backup_YYYYMMDD_HHMMSS.tar.gz -C /var/www/sk-relax-studio/

# 3. Ensure permissions are correct
chmod -R 775 /var/www/sk-relax-studio/server/data
chmod -R 775 /var/www/sk-relax-studio/public/uploads

# 4. Restart the application
pm2 restart sk-relax-api
```

---

## 5. Ongoing Maintenance Commands

| Task | Command |
|---|---|
| View live API logs | `pm2 logs sk-relax-api` |
| View Nginx error logs | `sudo tail -f /var/log/nginx/error.log` |
| Restart backend | `pm2 restart sk-relax-api` |
| Reload Nginx | `sudo systemctl reload nginx` |
| Pull git updates & rebuild | `git pull && npm run build && pm2 restart sk-relax-api` |
| Check API health | `curl https://skrelaxbeauty.com/api/health` |

---

## 6. Multi-Client Hosting Isolation (Hostinger KVM 2 VPS)

When sharing this VPS across multiple Cloud Technologies client projects, SK RELAX is completely isolated:

1. **Dedicated Loopback Port**:
   * Default: `PORT=3000` (configurable in `.env` and `ecosystem.config.cjs` to e.g. `3001` or `3005`).
   * Node process strictly binds to `127.0.0.1` so it is never exposed directly on public network interfaces.
2. **Dedicated Nginx Virtual Host**:
   * `/etc/nginx/sites-available/skrelaxbeauty.com` handles only requests for `skrelaxbeauty.com` and `www.skrelaxbeauty.com`.
   * To prevent unmatched domain/IP traffic from falling through to any client, ensure `/etc/nginx/sites-available/00-default.conf` exists:
     ```nginx
     server {
         listen 80 default_server;
         listen [::]:80 default_server;
         server_name _;
         return 444;
     }
     ```
3. **Filesystem & Data Storage Isolation**:
   * Application: `/var/www/sk-relax-studio`
   * Databases: `/var/www/sk-relax-studio/server/data/*.json` (completely self-contained, no shared database daemon)
   * Media Uploads: `/var/www/sk-relax-studio/public/uploads`
   * Dedicated Backups: `/var/backups/sk-relax/` (daily automated tar.gz rotation)
   * Process Name & Logs: `sk-relax-api` -> `/var/log/pm2/sk-relax-*.log`
4. **Independent Environment & Credentials**:
   * Scoped to `/var/www/sk-relax-studio/.env` with `chmod 600`, inaccessible by other non-root system users.

---

## 7. Automated CI/CD Pipeline (GitHub Actions)

### 7.1 Architecture Overview

```
                      DEVELOPER PUSH / WORKFLOW DISPATCH
                                      │
                                      ▼
                        GITHUB ACTIONS CLOUD RUNNER
                        ├── Job 1: Build & Verify (Node 20 LTS)
                        │   ├── npm ci & npx tsc --noEmit
                        │   ├── npm run build -> dist/
                        │   └── Artifact Upload (production-dist)
                        │
                        ▼ (Environment: production with Review Approval Gate)
                        Job 2: Deploy to Production VPS
                        ├── Pre-verified SSH Authentication (Ed25519)
                        ├── Pre-sync snapshot: skrelax-deploy.sh --pre-backup
                        ├── Rsync (Preserves .env, server/data, public/uploads)
                        ├── Scoped Helper: sudo /usr/local/bin/skrelax-deploy.sh
                        │   ├── Granular permissions enforcement
                        │   ├── Dependencies: npm ci --omit=dev
                        │   ├── Root PM2 Reload: sk-relax-api (PM2_HOME=/root/.pm2)
                        │   └── Local health check: http://127.0.0.1:3000/api/health
                        └── External Health Verification: https://skrelaxbeautysalonandacademy.cloud/api/health
```

---

### 7.2 Infrastructure Status & Remaining Setup

#### Completed Prerequisites (Already Configured)
- [x] Dedicated system user `deploy` exists on the VPS.
- [x] SSH Ed25519 key pair `/home/deploy/.ssh/id_ed25519` exists on the VPS.
- [x] Public key is active in `/home/deploy/.ssh/authorized_keys`.
- [x] GitHub Secret `VPS_SSH_KEY` is configured in the repository.
- [x] GitHub Secret `VPS_SSH_KNOWN_HOSTS` is configured and fingerprint-verified.
- [x] Production Node.js process is active under root PM2 (`sk-relax-api`).
- [x] Dynamic production databases (`server/data/`) and customer media (`public/uploads/`) are active.

*(Do NOT run `ssh-keygen` or overwrite the existing `/home/deploy/.ssh/id_ed25519` key.)*

---

### 7.3 Remaining VPS Configuration Commands (Run as root on Ubuntu VPS)

Only three actions remain to be executed on the VPS:

```bash
# 1. Install the root-owned deployment helper script
sudo cp /var/www/sk-relax-studio/deployment/skrelax-deploy.sh /usr/local/bin/skrelax-deploy.sh
sudo chown root:root /usr/local/bin/skrelax-deploy.sh
sudo chmod 750 /usr/local/bin/skrelax-deploy.sh

# 2. Install the scoped sudoers rule for deploy user
sudo bash -c 'cat > /etc/sudoers.d/skrelax-deploy << "EOF"
deploy ALL=(root) NOPASSWD: /usr/local/bin/skrelax-deploy.sh, /usr/local/bin/skrelax-deploy.sh --pre-backup, /usr/local/bin/skrelax-deploy.sh --rollback
EOF'
sudo chmod 440 /etc/sudoers.d/skrelax-deploy
sudo visudo -c

# 3. Apply granular ownership and permissions to application directories
# Allows deploy to update code via rsync while strictly protecting .env, server/data/, and public/uploads/
sudo chown deploy:www-data /var/www/sk-relax-studio
sudo chmod 750 /var/www/sk-relax-studio

# Application code: deploy-owned
sudo chown -R deploy:www-data /var/www/sk-relax-studio/dist /var/www/sk-relax-studio/scripts 2>/dev/null || true
find /var/www/sk-relax-studio/server -path /var/www/sk-relax-studio/server/data -prune -o -exec chown deploy:www-data {} + 2>/dev/null || true
if [ -d /var/www/sk-relax-studio/public ]; then
  chown deploy:www-data /var/www/sk-relax-studio/public
  find /var/www/sk-relax-studio/public -path /var/www/sk-relax-studio/public/uploads -prune -o -exec chown deploy:www-data {} + 2>/dev/null || true
fi

# Protected customer data and media: owned by root:www-data (mode 750 dirs, 640 files)
# The deploy user CANNOT delete or overwrite these files; root PM2 retains full write access.
sudo chown -R root:www-data /var/www/sk-relax-studio/server/data /var/www/sk-relax-studio/public/uploads
sudo chmod 750 /var/www/sk-relax-studio/server/data /var/www/sk-relax-studio/public/uploads
sudo find /var/www/sk-relax-studio/server/data -type f -exec chmod 640 {} +
sudo find /var/www/sk-relax-studio/public/uploads -type f -exec chmod 640 {} +

# Protected environment configuration: root:root (mode 600)
sudo chown root:root /var/www/sk-relax-studio/.env
sudo chmod 600 /var/www/sk-relax-studio/.env
```

---

### 7.4 Dedicated Deploy User & Sudoers Security Model

- **User:** `deploy` (System user, member of `www-data` group).
- **Home:** `/home/deploy`
- **Sudo Permissions:** Strictly restricted via `/etc/sudoers.d/skrelax-deploy` to:
  1. `/usr/local/bin/skrelax-deploy.sh --pre-backup`
  2. `/usr/local/bin/skrelax-deploy.sh`
  3. `/usr/local/bin/skrelax-deploy.sh --rollback`
- **Zero Shell Escalation:** The deploy user cannot execute arbitrary commands as root or inspect other clients hosted on this VPS.
- **Rsync Safety:** Rsync connects as `deploy`, which owns `dist/`, `scripts/`, `server/` (code files), and `public/` (code files). Because `server/data/`, `public/uploads/`, and `.env` are owned by root with mode `750`/`640`/`600` and protected by Rsync filters, the `deploy` user cannot tamper with customer data or secrets.

---

### 7.5 GitHub Secrets (Already Configured)

The following SSH credentials are confirmed configured in **Settings** → **Secrets and variables** → **Actions**:

- `VPS_SSH_KEY`: Ed25519 private key matching `/home/deploy/.ssh/id_ed25519`
- `VPS_SSH_KNOWN_HOSTS`: Pre-verified known_hosts entry for `skrelaxbeautysalonandacademy.cloud`

*(No key modification or re-entry is required.)*

---

### 7.6 GitHub Production Environment & Approval Requirements

1. On GitHub, navigate to **Settings** → **Environments**.
2. Click **New environment** and enter name: `production`.
3. Check **Required reviewers** and add your GitHub username.
4. When code is pushed to `main`, GitHub Actions will:
   - Run Job 1 (`build-and-verify`) automatically.
   - Pause before Job 2 (`deploy`) and display a **Review deployments** prompt.
   - Deploy to the VPS only after you click **Approve and deploy**.

---

### 7.7 Separated Backups & Deterministic Rollback Strategy

#### 1. Three Independent Backup Categories
To prevent code updates from tangling with dynamic customer data:
- **Application Code Snapshots:** Managed by `deployment/skrelax-deploy.sh` in `/var/backups/sk-relax/deploy-snapshots/` (`rollback_release.tar.gz`). Captures `dist/`, `server/` (code), `scripts/`, `package*.json`, and `ecosystem.config.cjs`. Excludes `.env`, `server/data/`, and `public/uploads/`.
- **Database Backups:** Managed by `deployment/backup.sh` in `/var/backups/sk-relax/data-backups/` (`skrelax_data_*.tar.gz`). Retained for 30 days.
- **Media Upload Backups:** Managed by `deployment/backup.sh` in `/var/backups/sk-relax/upload-backups/` (`skrelax_uploads_*.tar.gz`). Retained for 14 days.

#### 2. Deterministic Code Rollback (No Orphan Artifacts)
When `skrelax-deploy.sh --rollback` (or automated internal health failure rollback) executes:
1. Verifies `rollback_release.tar.gz` integrity using `tar -tzf`.
2. **Cleans failed-release code artifacts** before extraction (`rm -rf dist/ scripts/`, cleans code in `server/` and `public/` while strictly preserving `server/data/` and `public/uploads/`).
3. Extracts the previous release snapshot.
4. Reloads root PM2 and verifies internal health (`http://127.0.0.1:3000/api/health`).
5. **Customer databases and uploads are never overwritten by an older state.**

#### 3. Separation of Deployment Rollback from External Monitoring
- Automated rollback triggers **only** if the local server process fails to start or fails internal loopback verification (`http://127.0.0.1:3000/api/health`).
- The external public check (`https://skrelaxbeautysalonandacademy.cloud/api/health`) verifies internet routing. If it fails due to temporary DNS propagation or network latency, the workflow fails with an error for investigation, but **never triggers an unsafe rollback on the live server**.

#### 4. Disaster Recovery Commands (Run on VPS)
- **Restore Application Code:**
  ```bash
  sudo /usr/local/bin/skrelax-deploy.sh --rollback
  ```
- **Restore Customer Databases Only:**
  ```bash
  sudo pm2 stop sk-relax-api
  sudo tar -xzf /var/backups/sk-relax/data-backups/skrelax_data_YYYYMMDD_HHMMSS.tar.gz -C /var/www/sk-relax-studio/
  sudo chmod 750 /var/www/sk-relax-studio/server/data
  sudo find /var/www/sk-relax-studio/server/data -type f -exec chmod 640 {} +
  sudo pm2 restart sk-relax-api
  ```
- **Restore Customer Media Uploads Only:**
  ```bash
  sudo tar -xzf /var/backups/sk-relax/upload-backups/skrelax_uploads_YYYYMMDD_HHMMSS.tar.gz -C /var/www/sk-relax-studio/
  sudo chmod 750 /var/www/sk-relax-studio/public/uploads
  sudo find /var/www/sk-relax-studio/public/uploads -type f -exec chmod 640 {} +
  ```

---

### 7.8 Proof of Data Protection (Rsync & File Permissions)

1. **Rsync Filter Proof:**
   In `.github/workflows/deploy.yml`:
   ```bash
   --filter='P /.env' \
   --filter='P /server/data/***' \
   --filter='P /public/uploads/***' \
   --exclude='/.env' \
   --exclude='/server/data/' \
   --exclude='/public/uploads/'
   ```
   - In `rsync`, rule `P` (Protect) prevents matched paths on the receiver from being modified or deleted under all circumstances.
   - Rule `--exclude` tells rsync never to transfer or overwrite these paths from the repository.
   - The leading slash `/` anchors rules to the transfer root (`/var/www/sk-relax-studio`).
2. **Filesystem Permission Proof:**
   - `server/data/` and `public/uploads/` are owned by `root:www-data` with mode `750` (dirs) and `640` (files).
   - In Linux, creating or deleting files requires write (`w`) permission on the parent directory.
   - Because `deploy` is not root, and group `www-data` has only read/execute (`r-x`), `deploy` is mathematically blocked by kernel permissions from modifying or deleting customer files.
   - PM2 runs under root (`UID 0`), retaining full unrestricted write access for `atomicWriteJsonSync` and upload write streams.

---

### 7.9 Multi-Client Reusability & Parameterization

To adapt this deployment architecture for another Cloud Technologies client:
1. In `deployment/skrelax-deploy.sh`:
   All variables support environment overrides:
   `SK_APP_DIR`, `SK_BACKUP_ROOT`, `SK_PM2_APP`, `PORT`, `DEPLOY_USER`, `WEB_GROUP`, `MAX_SNAPSHOTS`.
2. In `.github/workflows/deploy.yml`:
   Configure top-level `env`:
   ```yaml
   env:
     VPS_HOST: client-domain.cloud
     VPS_PORT: '22'
     VPS_USER: deploy
     TARGET_DIR: /var/www/client-b
     SITE_URL: https://client-domain.cloud
     PM2_APP_NAME: client-b-api
   ```

---

### 7.10 Local Windows PowerShell Validation Commands

Run these commands locally on **Windows PowerShell** before pushing code:

```powershell
# 1. Check TypeScript compilation
npx tsc --noEmit

# 2. Test local production build
npm run build

# 3. Check git status to ensure no .env or private keys are staged
git status
```

---

### 7.11 Troubleshooting Guide

| Issue | Cause | Resolution |
|---|---|---|
| `deploy: Permission denied (publickey)` | Incorrect `VPS_SSH_KEY` or missing `authorized_keys` | Verify `/home/deploy/.ssh/authorized_keys` matches public key. Check permissions (`700` dir, `600` file). |
| `Host key verification failed` | `VPS_SSH_KNOWN_HOSTS` secret missing or changed | Update `VPS_SSH_KNOWN_HOSTS` with current `ssh-keyscan` output. |
| `sudo: a password is required` | Missing or incorrect `/etc/sudoers.d/skrelax-deploy` | Verify sudoers syntax with `sudo visudo -c -f /etc/sudoers.d/skrelax-deploy`. |
| `Health check failed (HTTP 000 / 502)` | Node server crash or port clash | Check PM2 error logs: `sudo pm2 logs sk-relax-api --lines 50`. |

---

### 7.12 First Deployment Checklist

- [x] Dedicated `deploy` system user exists on VPS.
- [x] SSH Ed25519 key pair `/home/deploy/.ssh/id_ed25519` active and authorized.
- [x] Secrets `VPS_SSH_KEY` and `VPS_SSH_KNOWN_HOSTS` configured in GitHub repository.
- [ ] Helper script `/usr/local/bin/skrelax-deploy.sh` installed with permissions `750` (`root:root`).
- [ ] Sudoers file `/etc/sudoers.d/skrelax-deploy` installed and validated with `visudo -c`.
- [ ] Granular directory permissions set on `/var/www/sk-relax-studio`.
- [ ] GitHub Environment `production` created with required reviewer approval.
- [ ] Local build verified (`npx tsc --noEmit` and `npm run build`).
- [ ] Secrets `VPS_SSH_KEY` and `VPS_SSH_KNOWN_HOSTS` configured in GitHub repository.
- [ ] GitHub Environment `production` created with required reviewer approval.
- [ ] Local build verified (`npx tsc --noEmit` and `npm run build`).
