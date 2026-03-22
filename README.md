# Automated Filesystem Extension with VMware vSphere and Ansible

Ansible-based automation to extend Linux LVM filesystems on VMware virtual machines. When a filesystem needs more space, this solution checks available volume group capacity, adds a new virtual disk via vCenter if needed, and extends the logical volume — all in a single workflow. Jenkins integration provides approval gates and email notifications for production safety.

---

## Table of Contents

- [Architecture Overview](#architecture-overview)
- [Infrastructure Requirements](#infrastructure-requirements)
- [How It Works](#how-it-works)
- [Code Storage and Deployment](#code-storage-and-deployment)
- [Project Structure](#project-structure)
- [Prerequisites](#prerequisites)
- [Setup](#setup)
- [Usage](#usage)
  - [Option 1: Jenkins Pipeline (Recommended)](#option-1-jenkins-pipeline-recommended)
  - [Option 2: CLI with Extra Vars](#option-2-cli-with-extra-vars)
  - [Option 3: Interactive CLI](#option-3-interactive-cli)
- [Role Details](#role-details)
- [Security](#security)
- [Troubleshooting](#troubleshooting)

---

## Architecture Overview

```
┌──────────────┐       ┌─────────────────────┐       ┌──────────────┐
│              │       │                     │       │              │
│   Jenkins    │──────▶│  Ansible Controller  │──────▶│  Target VM   │
│   Server     │ HTTP  │  (Jenkins Agent)     │  SSH  │  (Linux)     │
│              │       │                     │       │              │
└──────────────┘       └────────┬────────────┘       └──────────────┘
                                │
                                │ PowerCLI (HTTPS/443)
                                ▼
                       ┌─────────────────────┐
                       │                     │
                       │   VMware vCenter    │
                       │                     │
                       └─────────────────────┘
```

**Flow:**

1. **Jenkins** triggers the pipeline and prompts for approval.
2. After approval, Jenkins invokes `ansible-playbook` on the **Ansible Controller**.
3. The Ansible Controller connects to the **Target VM** over **SSH (port 22)** to check filesystem/LVM state.
4. If a new disk is needed, the Ansible Controller runs **PowerCLI** locally, which connects to **vCenter** over **HTTPS (port 443)** to add a virtual disk.
5. Ansible then SSHs back into the Target VM to rescan SCSI, create PV, extend VG, and resize the filesystem.
6. Jenkins sends an **email notification** on completion.

---

## Infrastructure Requirements

### Production Environment — Minimum 3 Servers

| # | Server | Role | OS | Purpose |
|---|--------|------|----|---------|
| 1 | **Jenkins Server** | CI/CD Orchestrator | Linux (RHEL/CentOS/Ubuntu) | Hosts Jenkins, triggers pipelines, manages approvals |
| 2 | **Ansible Controller** | Automation Engine | Linux (RHEL/CentOS/Ubuntu) | Runs Ansible playbooks, executes PowerCLI scripts, must have network access to vCenter and target VMs |
| 3 | **Target VM(s)** | Client Node(s) | Linux (RHEL/CentOS/Ubuntu) | The VM(s) whose filesystems need to be extended |

> **Note:** In smaller setups, Jenkins and the Ansible Controller can run on the same server (2 servers total). In production, keeping them separate is recommended for scalability and security.

### Additional Infrastructure

| Component | Purpose | Network Access |
|-----------|---------|----------------|
| **VMware vCenter** | Manages ESXi hosts and VMs | Ansible Controller → vCenter (HTTPS/443) |
| **SMTP Server** | Sends email notifications from Jenkins | Jenkins → SMTP (port 25/587) |

### Network Connectivity Matrix

```
Jenkins Server ──(HTTP/HTTPS)──▶ Ansible Controller
Ansible Controller ──(SSH/22)──▶ Target VM(s)
Ansible Controller ──(HTTPS/443)──▶ VMware vCenter
Jenkins Server ──(SMTP/25 or 587)──▶ Mail Server
```

---

## How It Works

### End-to-End Workflow

```
User triggers Jenkins job with parameters
        │
        ▼
┌─────────────────────────────────────┐
│ 1. DETERMINE ENVIRONMENT            │
│    Classify vCenter as Prod or      │
│    Non-Prod based on IP list        │
└──────────────┬──────────────────────┘
               │
               ▼
┌─────────────────────────────────────┐
│ 2. APPROVAL GATE                    │
│    Display summary:                 │
│    "Extending 50GB on server01      │
│     in PRODUCTION"                  │
│    Wait for manual approval         │
└──────────────┬──────────────────────┘
               │ Approved
               ▼
┌─────────────────────────────────────┐
│ 3. CHECK FILESYSTEM (Role 1)        │
│    - Verify filesystem is mounted   │
│    - Identify Logical Volume (LV)   │
│    - Identify Volume Group (VG)     │
└──────────────┬──────────────────────┘
               │
               ▼
┌─────────────────────────────────────┐
│ 4. CHECK VG SPACE (Role 2)          │
│    - Query VG free space            │
│    - Compare with requested size    │
│    - Set flags:                     │
│      vg_space_insufficient = true   │
│      OR can_extend = true           │
└──────────────┬──────────────────────┘
               │
        ┌──────┴──────┐
        │             │
   Sufficient    Insufficient
        │             │
        │             ▼
        │  ┌──────────────────────────┐
        │  │ 5. ADD DISK (Role 3)     │
        │  │    - PowerCLI adds disk  │
        │  │      to VM via vCenter   │
        │  │    - Rescan SCSI bus     │
        │  │    - pvcreate + vgextend │
        │  └──────────┬───────────────┘
        │             │
        └──────┬──────┘
               │
               ▼
┌─────────────────────────────────────┐
│ 6. EXTEND LV (Role 4)              │
│    - lvextend + resize filesystem   │
│    - Display before/after sizes     │
└──────────────┬──────────────────────┘
               │
               ▼
┌─────────────────────────────────────┐
│ 7. EMAIL NOTIFICATION               │
│    Send success/failure report      │
└─────────────────────────────────────┘
```

### How Jenkins Connects to the Ansible Controller

Jenkins runs the Ansible playbook through one of these methods:

- **Jenkins Agent (Recommended):** The Ansible Controller runs a Jenkins agent (JNLP or SSH-based). Jenkins dispatches the pipeline to this agent, which executes `ansible-playbook` locally.
- **SSH Plugin:** Jenkins SSHs into the Ansible Controller and runs the playbook command remotely.
- **Same Host:** If Jenkins and Ansible are co-located, the playbook runs directly on the Jenkins server.

The Jenkinsfile uses `agent any`, so it runs on whichever agent has Ansible and PowerCLI installed.

### How Ansible Connects to Target Nodes

- **Protocol:** SSH (port 22)
- **Authentication:** SSH key-based (password-less)
- **Privilege Escalation:** `sudo` (configured in `ansible.cfg` with `become = True`)
- **Python Requirement:** Python 3 must be installed on the target node

### How Ansible Connects to vCenter

- **Protocol:** HTTPS (port 443) via VMware PowerCLI
- **Execution:** The `add_disk` role delegates the PowerCLI call to `localhost` (the Ansible Controller), which runs `pwsh` with the `diskadd.ps1` script
- **Authentication:** vCenter credentials stored in Ansible Vault, selected automatically based on Prod/Non-Prod environment

---

## Code Storage and Deployment

All source code is stored in a **Git repository** (GitHub). Jenkins and the Ansible Controller pull the code automatically — no manual file copying is needed.

### How Code Flows from Git to Execution

```
┌─────────────────┐                ┌─────────────────────────────┐
│   GitHub Repo   │   git clone    │   Jenkins Agent             │
│                 │───────────────▶│   (Ansible Controller)      │
│  ansible/       │   (automatic   │                             │
│  jenkins/       │    at every    │   $WORKSPACE/               │
│  diskadd.ps1    │    pipeline    │   ├── ansible/              │
│  README.md      │    run)        │   ├── jenkins/Jenkinsfile   │
│                 │                │   ├── diskadd.ps1           │
└─────────────────┘                │   └── README.md             │
                                   └─────────────────────────────┘
```

### What Lives Where

| Component | Storage Location | How It Gets There |
|-----------|-----------------|-------------------|
| Playbooks, roles, Jenkinsfile, scripts | **GitHub repository** | You push via `git push` |
| Working copy at runtime | **Jenkins agent workspace** (e.g., `/var/lib/jenkins/workspace/job-name/`) | Jenkins clones from GitHub automatically at every pipeline run |
| Ansible Vault password | **Jenkins credential store** (Secret file with ID `ansible-vault-pass`) | Added manually once in Jenkins UI |
| SSH private key | **Ansible Controller** (`~/.ssh/`) | Generated and configured once during setup |
| vCenter credentials | **`vault.yml`** in the repo (encrypted with Ansible Vault) | Committed encrypted; decrypted at runtime using the vault password from Jenkins |

### Jenkins SCM Configuration

When creating the Jenkins Pipeline job, point it to your Git repo:

| Setting | Value |
|---------|-------|
| **Definition** | Pipeline script from SCM |
| **SCM** | Git |
| **Repository URL** | `https://github.com/<your-username>/<repo-name>.git` |
| **Branch** | `*/main` |
| **Script Path** | `jenkins/Jenkinsfile` |

Jenkins will clone the repo into the agent's workspace at the start of every build. The Jenkinsfile then references playbooks using `${WORKSPACE}/ansible/...`, which resolves to the freshly cloned copy.

---

## Project Structure

```
.
├── README.md
├── .gitignore                                   # Excludes sensitive and unnecessary files
├── diskadd.ps1                                  # PowerCLI script for vSphere disk provisioning
├── ansible/
│   ├── ansible.cfg                              # Ansible configuration
│   ├── inventory.ini                            # Static host inventory
│   ├── extend_filesystem.yml                    # Interactive playbook (CLI with prompts)
│   ├── extend_filesystem_for_jenkins.yml        # Non-interactive playbook (for Jenkins/extra-vars)
│   └── roles/
│       ├── check_filesystem/
│       │   └── tasks/main.yml                   # Validate mount, discover LV and VG
│       ├── check_vg_space/
│       │   └── tasks/main.yml                   # Check VG free space, set decision flags
│       ├── add_disk/
│       │   ├── tasks/main.yml                   # Add vSphere disk, SCSI rescan, pvcreate, vgextend
│       │   └── vars/
│       │       ├── main.yml                     # Prod and Non-Prod vCenter server lists
│       │       └── vault.yml                    # Encrypted vCenter credentials
│       └── extend_lv/
│           └── tasks/main.yml                   # lvextend and resize filesystem
└── jenkins/
    └── Jenkinsfile                              # Pipeline with approval gate and email notification
```

---

## Prerequisites

### On the Ansible Controller

| Software | Version | Purpose |
|----------|---------|---------|
| Ansible | 2.9+ | Automation engine |
| PowerShell Core (`pwsh`) | 7.x | Runs PowerCLI scripts |
| VMware PowerCLI | 12.x+ | vCenter API interaction |
| Python | 3.x | Ansible runtime |
| SSH Key | — | Passwordless access to target VMs |

### On the Jenkins Server

| Software | Purpose |
|----------|---------|
| Jenkins | 2.x+ with Pipeline support |
| Ansible Plugin | Provides `ansiblePlaybook` pipeline step |
| Email Extension Plugin | Provides `emailext` for HTML email notifications |
| Credentials Plugin | Stores Ansible Vault password securely |

### On Target VMs

| Requirement | Purpose |
|-------------|---------|
| Python 3 | Ansible module execution |
| LVM2 | `pvcreate`, `vgextend`, `lvextend` commands |
| SSH server | Ansible connectivity |
| sudo access | Privilege escalation for disk/LVM operations |

---

## Setup

### 1. Clone the Repository

```bash
git clone <repo-url>
cd <repo-name>
```

### 2. Configure vCenter Server Lists

Edit `ansible/roles/add_disk/vars/main.yml` with your actual vCenter IPs:

```yaml
prod_vcenters:
  - "10.x.x.x"
  - "10.x.x.x"

nonprod_vcenters:
  - "10.x.x.x"
  - "10.x.x.x"
```

### 3. Set Up Ansible Vault

Encrypt your vCenter passwords:

```bash
cd ansible
ansible-vault encrypt roles/add_disk/vars/vault.yml
```

The vault file should contain:

```yaml
prod_vcenter_pass: "your_actual_prod_password"
nonprod_vcenter_pass: "your_actual_nonprod_password"
```

### 4. Update Ansible Configuration

Edit `ansible/ansible.cfg`:
- Set `roles_path` to the absolute path of your roles directory
- Set `become_user` to the sudo user on your target VMs

### 5. Update the PowerCLI Script Path

Update the `diskadd.ps1` path in `ansible/roles/add_disk/tasks/main.yml` to match your deployment:

```yaml
# Option A: Use the workspace copy (recommended — always in sync with Git)
command: >
  sudo -u <your_user> /usr/bin/pwsh -ExecutionPolicy Bypass -File {{ playbook_dir }}/../diskadd.ps1

# Option B: Deploy to a fixed path on the Ansible Controller
command: >
  sudo -u <your_user> /usr/bin/pwsh -ExecutionPolicy Bypass -File /opt/scripts/diskadd.ps1
```

### 6. Configure Jenkins

1. Install required plugins: **Ansible Plugin**, **Email Extension Plugin**
2. Add credential `ansible-vault-pass` (type: Secret file) containing the vault password
3. Configure SMTP under *Manage Jenkins > System > Extended E-mail Notification*
4. Create a new Pipeline job:
   - **Definition:** Pipeline script from SCM
   - **SCM:** Git
   - **Repository URL:** `https://github.com/<your-username>/<repo-name>.git`
   - **Branch:** `*/main`
   - **Script Path:** `jenkins/Jenkinsfile`
5. Update the `prodVcenters` list in the Jenkinsfile to match your `vars/main.yml`

### 7. Set Up SSH Keys

```bash
# On the Ansible Controller, generate a key (if not already done)
ssh-keygen -t rsa -b 4096

# Copy the public key to each target VM
ssh-copy-id <user>@<target-vm>
```

---

## Usage

### Option 1: Jenkins Pipeline (Recommended)

1. Open the Jenkins job in your browser
2. Click **Build with Parameters**
3. Fill in:
   - **TARGET_SERVER:** Hostname or IP of the target VM
   - **VCENTER_SERVER:** vCenter IP managing the target VM
   - **FILESYSTEM_NAME:** Mount point to extend (e.g., `/data`)
   - **EXTEND_SIZE:** Size in GB to add
   - **NOTIFY_EMAIL:** Email address for notification
4. Click **Build**
5. Review the approval summary and click **Approve & Proceed**
6. Monitor the build log; an email is sent on completion

### Option 2: CLI with Extra Vars

```bash
cd ansible
ansible-playbook extend_filesystem_for_jenkins.yml \
  -i "<target-host>," \
  -e "target_server=<target-host>" \
  -e "vcenter_server=<vcenter-ip>" \
  -e "filesystem_name=/data" \
  -e "extend_size=50" \
  --vault-password-file /path/to/vault-password-file
```

### Option 3: Interactive CLI

```bash
cd ansible
ansible-playbook extend_filesystem.yml \
  --vault-password-file /path/to/vault-password-file
```

You will be prompted for target server, vCenter, filesystem, and size.

---

## Role Details

### check_filesystem

Validates the target filesystem exists and is mounted. Discovers the underlying Logical Volume (LV) path and Volume Group (VG) name for downstream roles.

**Sets facts:** `lv_path`, `vg_name`

### check_vg_space

Queries the VG free space and compares it against the requested extension size.

- If VG has **enough space** → sets `can_extend = true` (skips disk addition)
- If VG has **insufficient space** → sets `vg_space_insufficient = true` (triggers disk addition)

Also snapshots the current disk list for new-disk detection after addition.

### add_disk

Runs only when `vg_space_insufficient = true`. Performs these steps:

1. Selects the correct vCenter password (Prod vs Non-Prod) from vault
2. Calls `diskadd.ps1` via PowerCLI to add a thin-provisioned virtual disk
3. Rescans the SCSI bus on the target VM
4. Detects the newly added disk by comparing before/after disk lists
5. Runs `pvcreate` and `vgextend` to add the disk to the Volume Group

**Safety checks in `diskadd.ps1`:**
- Blocks disk addition if datastore utilization is >= 90%
- Blocks if datastore free space is less than the requested disk size

### extend_lv

Runs only when `can_extend = true`. Extends the Logical Volume and resizes the filesystem in one command (`lvextend -r`). Displays a before/after summary.

---

## Security

| Concern | Mitigation |
|---------|------------|
| vCenter passwords | Stored in Ansible Vault (AES-256 encrypted) |
| Password in process list | Passed via environment variable (`$VCENTER_PASS`), not command-line arg |
| Password logging | `no_log: true` on the credential selection task |
| SSH access | Key-based authentication only, no password auth |
| Jenkins vault password | Stored as a Jenkins credential (Secret file), never in code |
| Vault file in Git | Add `**/vault.yml` to `.gitignore` if using real credentials |

---

## Troubleshooting

| Problem | Cause | Solution |
|---------|-------|----------|
| `Filesystem is not present or not mounted` | Wrong mount path provided | Verify with `df -h` on the target VM |
| `Successfully added` not in output | PowerCLI failed to add disk | Check vCenter connectivity, credentials, and datastore space |
| SCSI rescan doesn't detect new disk | Timing issue | Increase the sleep duration in `add_disk/tasks/main.yml` |
| `pvcreate` fails | Disk already has a partition table | Verify the disk is clean with `lsblk` |
| Jenkins approval times out | No one approved in time | Re-trigger the pipeline |
| Email not sent | SMTP not configured in Jenkins | Configure under *Manage Jenkins > System > Extended E-mail Notification* |
| Vault decryption fails | Wrong vault password | Verify the `ansible-vault-pass` credential in Jenkins |
