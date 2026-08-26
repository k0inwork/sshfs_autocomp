
# WSL Universal Remote Workspace & Dynamic Mounting System

A lightweight, automated integration tool for WSL2 (Windows Subsystem for Linux) and Linux environments that seamlessly mounts remote SSH server filesystems using **autofs** and **sshfs**. 

It dynamically detects active mount points, customizes your `PS1` prompt, and provides a keyboard shortcut to execute commands directly on the remote server via SSH within your current local directory context.

---

## Features

* **Zero-Latency Dynamic Mounts:** Uses `autofs` to automatically mount remote host file trees upon access and unmount them after periods of inactivity.
* **Persistent Configuration:** Stores host settings in a simple JSON state map (`~/.ssh/workspace_mounts.json`) and parses your SSH config (`~/.ssh/config`) automatically.
* **Smart Prompt Integration:** Dynamically updates your `PS1` prompt when navigating under `/mnt/wsl/remote/<host>` to display active remote path contexts cleanly.
* **Seamless Remote Execution:** Hit `Alt+R` in your terminal to prefix commands with `REMOTECMD:`, running them directly on the remote server inside the equivalent remote path.
* **Early Shell Bootstrapping:** Updates your `~/.bashrc` configurations early during the setup sequence, keeping shell integrations active even if setup process prompts are interrupted.

---

## System Requirements

* **OS:** WSL2 (Ubuntu / Debian-based distributions recommended) or Linux.
* **Privileges:** `sudo` access (required for configuring `autofs` maps and installing system packages).
* **Dependencies:** `autofs`, `sshfs`, `fzf`, `python3`, `bash` (automatically audited and installed by the script).

---

## Quickstart

### 1. Installation

Clone the repository and make the installer executable:

```bash
git clone [https://github.com/YOUR_USERNAME/wsl-remote-workspace.git](https://github.com/YOUR_USERNAME/wsl-remote-workspace.git)
cd wsl-remote-workspace
chmod +x install_remote_workspace.sh

```

### 2. Adding a Remote Host

Run the script to launch the interactive setup manager:

```bash
./install_remote_workspace.sh

```

1. Select a target SSH host parsed from your `~/.ssh/config`.
2. Confirm or override the remote user, mount alias, and base remote directory.
3. Reload your terminal configuration:

```bash
source ~/.bashrc

```

### 3. Entering a Remote Workspace

Navigate to your mount alias inside `/mnt/wsl/remote/`:

```bash
cd /mnt/wsl/remote/<your-mount-alias>

```

---

## Key Shortcuts & CLI Usage

| Command / Key | Action |
| --- | --- |
| `Alt + R` | Toggles `REMOTECMD:` on the current line to execute commands on the remote server. |
| `./install_remote_workspace.sh` | Launches interactive wizard to add or update remote hosts. |
| `./install_remote_workspace.sh --list` | Displays all configured mounts and metadata. |
| `./install_remote_workspace.sh --remove` | Prompts to cleanly remove an existing mount entry. |

### Remote Execution Example

When navigating inside `/mnt/wsl/remote/oshad/app`:

1. Type `git status`
2. Press `Alt + R` $\rightarrow$ line updates to `REMOTECMD: git status`
3. Press `Enter` $\rightarrow$ command executes directly on `oshad` inside the remote `/app` directory via SSH.

---

## Architecture Overview

```
                          ┌─────────────────────────────┐
                          │   ~/.ssh/workspace_mounts   │
                          └──────────────┬──────────────┘
                                         │
                                         ▼
┌─────────────────────────┐    ┌───────────────────┐    ┌───────────────────────────┐
│     ~/.ssh/config       ├───►│  sync_autofs_map  ├───►│     /etc/auto.sshfs       │
└─────────────────────────┘    └───────────────────┘    └─────────────┬─────────────┘
                                                                      │
                                                                      ▼
┌─────────────────────────┐    ┌───────────────────┐    ┌───────────────────────────┐
│        ~/.bashrc        │◄───┤   update_bashrc   │    │  /mnt/wsl/remote/<alias>  │
└─────────────────────────┘    └───────────────────┘    └───────────────────────────┘

```

1. **State Engine:** `~/.ssh/workspace_mounts.json` retains persistent host metadata.
2. **Mount System:** `autofs` watches `/mnt/wsl/remote/` and dynamically triggers `sshfs` using parameters declared in `/etc/auto.sshfs`.
3. **Shell Hook:** `~/.bashrc` hooks into `PROMPT_COMMAND` to cross-reference your current `realpath` against active `/etc/auto.sshfs` mappings.

---

## Troubleshooting

### "Not inside an active remote mount point"

If `Alt+R` displays this message while inside `/mnt/wsl/remote/`:

1. Reload your active shell context:
```bash
source ~/.bashrc

```


2. Check if the map file contains valid entries:
```bash
cat /etc/auto.sshfs

```


3. Restart `autofs` manually if necessary:
```bash
sudo systemctl restart autofs

```



### Permission Denied on Mount Points

Ensure `/etc/fuse.conf` allows non-root access options:

```bash
grep "user_allow_other" /etc/fuse.conf

```

If commented out, enable it manually or re-run `./install_remote_workspace.sh` to fix FUSE permissions automatically.

---

## License

MIT License. See [LICENSE](https://www.google.com/search?q=LICENSE) for details.
