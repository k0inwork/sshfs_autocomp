#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Universal Remote Workspace Installer & Manager
# ==============================================================================

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
USER_SSH_CONFIG="${REAL_HOME}/.ssh/config"
STATE_FILE="${REAL_HOME}/.ssh/workspace_mounts.json"
AUTOFS_MAP="/etc/auto.sshfs"

# Initialize state file if absent
if [[ ! -f "$STATE_FILE" ]]; then
    mkdir -p "$(dirname "$STATE_FILE")"
    echo "{}" > "$STATE_FILE"
    chmod 600 "$STATE_FILE"
    chown "${REAL_USER}:" "$STATE_FILE" 2>/dev/null || true
fi

# Function: Rebuild /etc/auto.sshfs from workspace_mounts.json state map
sync_autofs_map() {
    echo -e "\e[1;34m[+] Rebuilding ${AUTOFS_MAP} from persistent state...\e[0m"
    local tmp_map
    tmp_map=$(mktemp)

    python3 -c '
import json, sys, os, subprocess

state_file = sys.argv[1]
real_home = sys.argv[2]

if not os.path.exists(state_file):
    sys.exit(0)

with open(state_file, "r") as f:
    try:
        data = json.load(f)
    except Exception:
        data = {}

for alias, cfg in data.items():
    host_alias = cfg.get("host", "")
    remote_path = cfg.get("path", "/")
    custom_user = cfg.get("user", "")

    try:
        ssh_g = subprocess.check_output(["ssh", "-G", host_alias], text=True)
        ssh_opts = dict(line.split(" ", 1) for line in ssh_g.splitlines() if " " in line)
        target_ip = ssh_opts.get("hostname", host_alias)
        default_user = ssh_opts.get("user", "root")
        identity = ssh_opts.get("identityfile", cfg.get("identity", "")).replace("~", real_home)
    except Exception:
        target_ip = host_alias
        default_user = "root"
        identity = cfg.get("identity", "").replace("~", real_home)

    target_user = custom_user if custom_user else default_user

    opts = ["fstype=fuse", "rw", "allow_other", "reconnect", "ServerAliveInterval=15", "ServerAliveCountMax=3"]
    if identity and os.path.exists(identity):
        opts.append(f"IdentityFile={identity}")

    opts_str = ",".join(opts)
    clean_path = remote_path.lstrip("/")
    path_str = f"/{clean_path}" if remote_path != "/" else "/"

    print(f"{alias} -{opts_str} :sshfs\\#{target_user}@{target_ip}\\:{path_str}")
' "$STATE_FILE" "$REAL_HOME" > "$tmp_map"

    sudo cp "$tmp_map" "$AUTOFS_MAP"
    sudo chmod 644 "$AUTOFS_MAP"
    rm -f "$tmp_map"

    sudo umount -l /mnt/wsl/remote/* 2>/dev/null || true
    sudo systemctl restart autofs
}

# Function: Inject or Update Remote Workspace Logic in ~/.bashrc
update_bashrc() {
    echo -e "\e[1;34m[+] Injecting/Updating Remote Workspace Logic in ~/.bashrc...\e[0m"
    local bashrc_file="${REAL_HOME}/.bashrc"
    local start_marker="# === UNIVERSAL REMOTE WORKSPACE INTEGRATION START ==="
    local end_marker="# === UNIVERSAL REMOTE WORKSPACE INTEGRATION END ==="

    sed -i "/# === UNIVERSAL REMOTE WORKSPACE INTEGRATION ===/,/set +H/d" "$bashrc_file" 2>/dev/null || true
    sed -i "/${start_marker}/,/${end_marker}/d" "$bashrc_file" 2>/dev/null || true

    cat << 'BASHRC_BLOCK' >> "$bashrc_file"
# === UNIVERSAL REMOTE WORKSPACE INTEGRATION START ===
if [[ -z "$ORIGINAL_PS1" ]]; then
  export ORIGINAL_PS1="$PS1"
fi

declare -A SSHFS_MAP

_sync_sshfs_mappings() {
  if [[ -f /etc/auto.sshfs ]]; then
    SSHFS_MAP=()
    while read -r line; do
      [[ "$line" =~ ^#.* || -z "$line" ]] && continue
      local m_name raw_target target_spec
      m_name=$(echo "$line" | awk '{print $1}')
      raw_target=$(echo "$line" | awk '{print $NF}')
      target_spec=$(echo "$raw_target" | sed 's/.*#//; s/\\//g')
      
      if [[ -n "$m_name" && -n "$target_spec" ]]; then
        SSHFS_MAP["/mnt/wsl/remote/${m_name}"]="${target_spec}"
      fi
    done < /etc/auto.sshfs
  fi
}

_get_current_remote_info() {
  _sync_sshfs_mappings
  local curr_pwd real_root
  curr_pwd=$(realpath . 2>/dev/null) || return 1

  for root_mnt in "${!SSHFS_MAP[@]}"; do
    real_root=$(realpath "$root_mnt" 2>/dev/null || echo "$root_mnt")
    if [[ "$curr_pwd" == "$root_mnt" || "$curr_pwd" == "$root_mnt"/* || "$curr_pwd" == "$real_root" || "$curr_pwd" == "$real_root"/* ]]; then
      echo "${root_mnt}|${SSHFS_MAP[$root_mnt]}"
      return 0
    fi
  done
  return 1
}

_update_remote_ps1() {
  local info
  if info=$(_get_current_remote_info); then
    local root_mnt="${info%%|*}"
    local target_spec="${info#*|}"
    local target_host="${target_spec%%:*}"
    local base_remote_dir="${target_spec#*:}"
    local mount_name="${root_mnt##*/}"

    base_remote_dir="${base_remote_dir/\/\//\/}"
    base_remote_dir="${base_remote_dir/\/.\//\/}"

    local local_real remote_rel actual_remote_path
    local_real=$(realpath . 2>/dev/null)
    remote_rel="${local_real#$root_mnt}"
    
    if [[ "$base_remote_dir" == "/" ]]; then
      actual_remote_path="/${remote_rel#/}"
    else
      actual_remote_path="${base_remote_dir}${remote_rel}"
    fi
    actual_remote_path="${actual_remote_path//\/\//\/}"

    PS1="\[\e[1;33m\][${mount_name}: ${target_host}]\[\e[0m\] \[\e[1;34m\]${actual_remote_path}\[\e[0m\] \$ "
  else
    PS1="$ORIGINAL_PS1"
  fi
}

if [[ -z "$PROMPT_COMMAND" ]]; then
  PROMPT_COMMAND="_update_remote_ps1"
elif [[ "$PROMPT_COMMAND" != *"_update_remote_ps1"* ]]; then
  PROMPT_COMMAND="_update_remote_ps1; $PROMPT_COMMAND"
fi

_toggle_remote_command() {
  if _get_current_remote_info &>/dev/null; then
    READLINE_LINE="REMOTECMD: ${READLINE_LINE}"
    READLINE_POINT=$((${#READLINE_LINE}))
  else
    echo -e "\n\e[1;31m[Notice]:\e[0m Not inside an active remote mount point."
  fi
}

_exec_remote() {
  local raw_cmd="$1"
  local actual_cmd="${raw_cmd#REMOTECMD: }"
  
  local info
  if info=$(_get_current_remote_info); then
    local root_mnt="${info%%|*}"
    local target_spec="${info#*|}"
    local target_host="${target_spec%%:*}"
    local base_remote_dir="${target_spec#*:}"

    base_remote_dir="${base_remote_dir/\/\//\/}"
    base_remote_dir="${base_remote_dir/\/.\//\/}"

    local local_real remote_rel actual_remote_path
    local_real=$(realpath . 2>/dev/null)
    remote_rel="${local_real#$root_mnt}"
    
    if [[ "$base_remote_dir" == "/" ]]; then
      actual_remote_path="/${remote_rel#/}"
    else
      actual_remote_path="${base_remote_dir}${remote_rel}"
    fi
    actual_remote_path="${actual_remote_path//\/\//\/}"

    echo -e "\e[1;33m[Exec Remote (${target_host}:${actual_remote_path})]:\e[0m $actual_cmd"
    ssh -q -t "$target_host" "cd \"${actual_remote_path}\" && $actual_cmd"
    return $?
  fi
}

command_not_found_handle() {
  local cmd="$1"
  shift
  local args=("$@")

  if [[ "$cmd" == "REMOTECMD:" ]]; then
    _exec_remote "${args[*]}"
    return $?
  fi

  echo "bash: command not found: $cmd" >&2
  return 127
}

bind -x '"\er": _toggle_remote_command'
set +H
# === UNIVERSAL REMOTE WORKSPACE INTEGRATION END ===
BASHRC_BLOCK
}

# Check operation mode
MODE="add"
if [[ "${1:-}" == "--remove" || "${1:-}" == "-r" ]]; then
    MODE="remove"
elif [[ "${1:-}" == "--list" || "${1:-}" == "-l" ]]; then
    MODE="list"
fi

if [[ "$MODE" == "list" ]]; then
    echo -e "\e[1;34mActive Configured Workspace Mounts:\e[0m"
    python3 -c '
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
for k, v in data.items():
    host = v.get("host", "")
    user = v.get("user", "")
    path = v.get("path", "")
    print(f" - \033[1;32m{k}\033[0m -> Host: {host}, User: {user}, Path: {path}")
' "$STATE_FILE"
    exit 0
fi

if [[ "$MODE" == "remove" ]]; then
    echo -e "\e[1;34m[1/2] Removing Workspace Entry...\e[0m"
    ALIASES=($(python3 -c 'import json, sys; print(" ".join(json.load(open(sys.argv[1])).keys()))' "$STATE_FILE"))
    
    if [ ${#ALIASES[@]} -eq 0 ]; then
        echo "No configured mounts found in state file."
        exit 0
    fi

    echo "Select workspace entry to remove:"
    select REM_ALIAS in "${ALIASES[@]}"; do
        if [[ -n "$REM_ALIAS" ]]; then
            break
        fi
    done

    python3 -c '
import json, sys
sf = sys.argv[1]
alias = sys.argv[2]
with open(sf, "r") as f:
    data = json.load(f)
if alias in data:
    del data[alias]
with open(sf, "w") as f:
    json.dump(data, f, indent=2)
' "$STATE_FILE" "$REM_ALIAS"

    echo -e "\e[1;32mRemoved state entry for: ${REM_ALIAS}\e[0m"
    sync_autofs_map
    update_bashrc
    exit 0
fi

# ==============================================================================
# Add / Update Workflow
# ==============================================================================

echo -e "\e[1;34m[1/5] Auditing System Dependencies...\e[0m"
DEPS=(autofs sshfs fzf stat realpath awk grep python3)
MISSING_PKGS=()

for pkg in "${DEPS[@]}"; do
    if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "ok installed"; then
        if ! command -v "$pkg" &>/dev/null && ! [ -x "/usr/sbin/$pkg" ] && ! [ -x "/sbin/$pkg" ]; then
            MISSING_PKGS+=("$pkg")
        fi
    fi
done

if [ ${#MISSING_PKGS[@]} -ne 0 ]; then
    echo "Installing missing dependencies: ${MISSING_PKGS[*]}"
    sudo apt-get update -qq
    sudo apt-get install -y -qq "${MISSING_PKGS[@]}"
else
    echo -e "\e[1;32mAll dependencies satisfied.\e[0m"
fi

if grep -q "^#user_allow_other" /etc/fuse.conf 2>/dev/null; then
    sudo sed -i 's/^#user_allow_other/user_allow_other/' /etc/fuse.conf
elif ! grep -q "^user_allow_other" /etc/fuse.conf 2>/dev/null; then
    echo "user_allow_other" | sudo tee -a /etc/fuse.conf >/dev/null
fi

echo -e "\e[1;34m[2/5] Updating ~/.bashrc Shell Integration First...\e[0m"
update_bashrc

echo -e "\e[1;34m[3/5] Parsing SSH Configurations from ${USER_SSH_CONFIG}...\e[0m"

if [[ ! -f "$USER_SSH_CONFIG" ]]; then
    echo -e "\e[1;31mError:\e[0m No ${USER_SSH_CONFIG} found."
    exit 1
fi

chmod 755 "$REAL_HOME"
chmod 755 "$REAL_HOME/.ssh"
chmod 644 "$USER_SSH_CONFIG"

HOSTS=($(awk '/^Host / {for (i=2; i<=NF; i++) if ($i !~ /[*?]/) print $i}' "$USER_SSH_CONFIG"))

if [ ${#HOSTS[@]} -eq 0 ]; then
    echo -e "\e[1;31mError:\e[0m No explicit Host entries found in ${USER_SSH_CONFIG}."
    exit 1
fi

echo "Available SSH Hosts discovered:"
select TARGET_HOST in "${HOSTS[@]}"; do
    if [[ -n "$TARGET_HOST" ]]; then
        echo -e "Selected Host: \e[1;32m${TARGET_HOST}\e[0m"
        break
    else
        echo "Invalid selection."
    fi
done

DEFAULT_CONFIG_USER=$(ssh -G "$TARGET_HOST" | awk '/^user / {print $2}')
DEFAULT_CONFIG_USER="${DEFAULT_CONFIG_USER:-root}"

read -rp "Enter remote user [default: ${DEFAULT_CONFIG_USER}]: " REMOTE_USER
REMOTE_USER="${REMOTE_USER:-$DEFAULT_CONFIG_USER}"

read -rp "Enter local mount alias name [default: ${TARGET_HOST}]: " MOUNT_NAME
MOUNT_NAME="${MOUNT_NAME:-$TARGET_HOST}"

read -rp "Enter remote target directory path [default: /]: " REMOTE_BASE
REMOTE_BASE="${REMOTE_BASE:-/}"

IDENTITY_FILE=$(ssh -G "$TARGET_HOST" | awk '/^identityfile / {print $2}' | head -n 1)
IDENTITY_FILE="${IDENTITY_FILE/#\~/$REAL_HOME}"

echo -e "\e[1;34m[4/5] Updating Persistent State Map (${STATE_FILE})...\e[0m"

python3 -c '
import json, sys
sf, alias, host, user, path, identity = sys.argv[1:]
with open(sf, "r") as f:
    try: data = json.load(f)
    except: data = {}
data[alias] = {
    "host": host,
    "user": user,
    "path": path,
    "identity": identity
}
with open(sf, "w") as f:
    json.dump(data, f, indent=2)
' "$STATE_FILE" "$MOUNT_NAME" "$TARGET_HOST" "$REMOTE_USER" "$REMOTE_BASE" "$IDENTITY_FILE"

chown "${REAL_USER}:" "$STATE_FILE" 2>/dev/null || true

echo -e "\e[1;34m[5/5] Updating autofs Mount Maps...\e[0m"
sudo mkdir -p /mnt/wsl/remote

if ! grep -q "/mnt/wsl/remote /etc/auto.sshfs" /etc/auto.master 2>/dev/null; then
    echo "/mnt/wsl/remote /etc/auto.sshfs --timeout=300 --ghost" | sudo tee -a /etc/auto.master >/dev/null
fi

sync_autofs_map

echo -e "\e[1;32m========================================================================\e[0m"
echo -e "\e[1;32m Workspace Updated Successfully!\e[0m"
echo -e " Commands:"
echo -e "   List entries:   ./install_remote_workspace.sh --list"
echo -e "   Remove entry:   ./install_remote_workspace.sh --remove"
echo -e " Reload shell:      source ~/.bashrc"
echo -e " Enter workspace:   cd /mnt/wsl/remote/${MOUNT_NAME}"
echo -e "\e[1;32m========================================================================\e[0m"
