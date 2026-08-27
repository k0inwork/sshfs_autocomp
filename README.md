# WSL Universal Remote Workspace & Dynamic Mounting System

A lightweight, automated integration tool for WSL2 (Windows Subsystem for Linux) and Linux environments that seamlessly mounts remote SSH server filesystems using **autofs** and **sshfs**. 

It dynamically detects active mount points (resolving physical paths across WSL symlinks), customizes your `PS1` prompt, and provides a keyboard shortcut (`Alt+R`) to execute commands directly on the remote server via SSH within your current directory context.

---

## Key Features

* **SSH Multiplexing Support:** Leverages existing `ControlMaster` socket connections to execute remote commands near-instantly without re-authenticating every time.
* **WSL Symlink & Path Resolution:** Dynamically maps `/mnt/wsl/remote/<alias>` to its resolved physical mount location (`realpath`), preventing path resolution breaks under WSL2.
* **Zero-Latency Dynamic Mounts:** Uses `autofs` to automatically mount remote host file trees on access and unmount them cleanly after inactivity timeouts.
* **Persistent Configuration:** Maintains host settings in a JSON state map (`~/.ssh/workspace_mounts.json`) while auto-discovering hosts from your `~/.ssh/config`.
* **Smart Prompt Integration:** Dynamically updates your `PS1` prompt when inside remote mount trees to reflect exact remote working paths.
* **Seamless Remote Execution:** Press `Alt+R` in your terminal to prefix commands with `REMOTECMD:`, executing them directly on the remote host via SSH within the matched remote directory.
* **Early Shell Bootstrapping:** Updates `~/.bashrc` early in the installation flow, preserving shell helper functions even if host setup prompts are cancelled mid-way.

---

## Recommended SSH Configuration

To take full advantage of fast remote command execution (`Alt+R`), enable SSH connection multiplexing in your `~/.ssh/config`. This allows the script to reuse open SSH connections instantly:

```sshconfig
Host *
    ControlMaster auto
    ControlPath ~/.ssh/sockets/%r@%h:%p
    ControlPersist 4h
    # Suppress banners/warnings on multiplexed sessions
    LogLevel ERROR
