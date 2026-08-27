Here is the complete, publication-ready `README.md` file with all technical details, setup steps, SSH multiplexing instructions, and WSL path handling:

```markdown
# WSL Universal Remote Workspace & Dynamic Mounting System

A lightweight, automated integration tool for WSL2 (Windows Subsystem for Linux) and Linux environments that seamlessly mounts remote SSH server filesystems using **autofs** and **sshfs**. 

It dynamically detects active mount points (resolving physical paths across WSL symlinks), customizes your `PS1` prompt, and provides a keyboard shortcut (`Alt+R`) to execute commands directly on the remote server via SSH within your current directory context.

---

## Key Features

* **SSH Multiplexing Support:** Leverages existing `ControlMaster` socket connections to execute remote commands near-instantly without re-authenticating on every command execution.
* **WSL Symlink & Path Resolution:** Dynamically maps `/mnt/wsl/remote/<alias>` to its resolved physical mount location (`realpath`), preventing path resolution breaks under WSL2 dynamic mounts.
* **Zero-Latency Dynamic Mounts:** Uses `autofs` to automatically mount remote host file trees on access and unmount them cleanly after inactivity timeouts (`--timeout=300`).
* **Persistent Configuration:** Maintains host settings in a state file (`~/.ssh/workspace_mounts.json`) while auto-discovering SSH hosts from your `~/.ssh/config`.
* **Smart Prompt Integration:** Dynamically updates your `PS1` prompt when inside remote mount trees to reflect exact remote working paths.
* **Seamless Remote Execution:** Press `Alt+R` in your terminal to prefix commands with `REMOTECMD:`, executing them directly on the remote host via SSH inside the matched remote directory.
* **Early Shell Bootstrapping:** Updates `~/.bashrc` early in the installation flow, preserving shell helper functions even if host setup prompts are cancelled mid-way (`Ctrl+C`).

---

## Recommended SSH Configuration

To take full advantage of fast remote command execution (`Alt+R`), enable SSH connection multiplexing in your `~/.ssh/config`. This allows the script to reuse open SSH control sockets instantly:

```sshconfig
Host *
    ControlMaster auto
    ControlPath ~/.ssh/sockets/%r@%h:%p
    ControlPersist 4h
    # Suppress banners/warnings on multiplexed sessions
    LogLevel ERROR

```

> **Note:** Ensure the control socket directory exists on your local machine before establishing multiplexed connections:
> ```bash
> mkdir -p ~/.ssh/sockets && chmod 700 ~/.ssh/sockets
> 
> ```
> 
> 

---

## System Requirements

* **OS:** WSL2 (Ubuntu / Debian-based distributions recommended) or standard Linux distributions.
* **Privileges:** `sudo` access (required for configuring `/etc/auto.master`, `/etc/auto.sshfs`, and `autofs` services).
* **Dependencies:** `autofs`, `sshfs`, `python3`, `fzf`, `realpath`, `awk`, `grep` (automatically audited and installed by the installer).

---

## Quickstart

### 1. Installation

Clone the repository and make the installer script executable:

```bash
git clone [https://github.com/YOUR_USERNAME/wsl-remote-workspace.git](https://github.com/YOUR_USERNAME/wsl-remote-workspace.git)
cd wsl-remote-workspace
chmod +x install_remote_workspace.sh

```

### 2. Adding a Remote Host

Run the installer script to launch the interactive setup manager:

```bash
./install_remote_workspace.sh

```

1. Select a target SSH host parsed from your `~/.ssh/config`.
2. Confirm or override the remote user, mount alias, and base remote path.
3. Reload your active terminal shell configuration:

```bash
source ~/.bashrc

```

### 3. Entering a Remote Workspace

Navigate to your mount alias under `/mnt/wsl/remote/`:

```bash
cd /mnt/wsl/remote/<your-mount-alias>

```

---

## Key Shortcuts & CLI Usage

| Command / Key | Action |
| --- | --- |
| `Alt + R` | Prefixes `REMOTECMD:` onto the current command line to execute it directly on the remote server. |
| `./install_remote_workspace.sh` | Launches interactive wizard to add or update remote hosts. |
| `./install_remote_workspace.sh --list` | Displays all currently configured workspace mounts and metadata. |
| `./install_remote_workspace.sh --remove` | Prompts to cleanly remove an existing mount entry from state and map files. |

### Remote Execution Example

When working inside `/mnt/wsl/remote/oshad/app`:

1. Type `git status`
2. Press `Alt + R` $\rightarrow$ line changes to `REMOTECMD: git status`
3. Press `Enter` $\rightarrow$ executes directly on host `oshad` inside `/app` over SSH without leaving your shell.

---

## Architecture & Implementation Details

### State & Configuration Pipeline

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

### WSL Path Resolution Mechanics

In WSL2, `/mnt/wsl/` mounts operate over dynamic filesystem layers and symlinks. The `_get_current_remote_info` helper uses `realpath` on both the current working directory and configured mount destinations. This ensures that nested paths resolve accurately regardless of whether you access them via `/mnt/wsl/remote/<alias>` or underlying mount targets.

### Shell Integration & `PROMPT_COMMAND`

The installer injects shell logic wrapped inside clear markers (`# === UNIVERSAL REMOTE WORKSPACE INTEGRATION START ===`). It preserves your original `PS1` in `$ORIGINAL_PS1` and prepends `_update_remote_ps1` to your existing `PROMPT_COMMAND` chain, maintaining full compatibility with custom prompts like Starship or Powerlevel10k.

---

## Troubleshooting

### "Not inside an active remote mount point."

If pressing `Alt+R` gives this notice while inside `/mnt/wsl/remote/`:

1. Reload your active shell session:
```bash
source ~/.bashrc

```


2. Verify `/etc/auto.sshfs` contains active host entries:
```bash
cat /etc/auto.sshfs

```


3. Restart the `autofs` daemon:
```bash
sudo systemctl restart autofs

```



### Permission Denied on Mount Points

Ensure `/etc/fuse.conf` permits non-root user mounting:

```bash
grep "user_allow_other" /etc/fuse.conf

```

If commented out, uncomment `user_allow_other` or re-run `./install_remote_workspace.sh` to update system FUSE rules automatically.

---

## License

MIT License. See [LICENSE](https://www.google.com/search?q=LICENSE) for details.

```

```v
