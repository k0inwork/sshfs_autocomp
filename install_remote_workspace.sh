#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Universal Remote Workspace Installer (True Stateful Remote Execution)
# ==============================================================================

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)
USER_SSH_CONFIG="${REAL_HOME}/.ssh/config"
STATE_FILE="${REAL_HOME}/.ssh/workspace_mounts.json"
BOOKMARKS_FILE="${REAL_HOME}/.ssh/workspace_bookmarks.json"
AUTOFS_MAP="/etc/auto.sshfs"

# Initialize state files if absent
if [[ ! -f "$STATE_FILE" ]]; then
    mkdir -p "$(dirname "$STATE_FILE")"
    echo "{}" > "$STATE_FILE"
    chmod 600 "$STATE_FILE"
    chown "${REAL_USER}:" "$STATE_FILE" 2>/dev/null || true
fi

if [[ ! -f "$BOOKMARKS_FILE" ]]; then
    echo "{}" > "$BOOKMARKS_FILE"
    chmod 600 "$BOOKMARKS_FILE"
    chown "${REAL_USER}:" "$BOOKMARKS_FILE" 2>/dev/null || true
fi

# Function: Rebuild /etc/auto.sshfs from workspace_mounts.json state
sync_autofs_map() {
    echo -e "\e[1;34m[+] Rebuilding ${AUTOFS_MAP} from persistent state...\e[0m"
    local tmp_map
    tmp_map=$(mktemp)

    jq -r 'to_entries[] |
      .key as $alias |
      .value.user as $user |
      .value.host as $host |
      .value.path as $path |
      "\($alias):\($user):\($host):\($path)"' "$STATE_FILE" 2>/dev/null | while read -r line; do
      if [[ -z "$line" ]]; then
        continue
      fi
      IFS=':' read -r alias user host path <<< "$line"
      if [[ -n "$alias" && -n "$host" ]]; then
        # Extract actual hostname/IP from SSH config
        actual_host=$(ssh -G "$host" 2>/dev/null | awk '/^hostname / {print $2}')
        actual_host="${actual_host:-$host}"

        opts="fstype=fuse,rw,allow_other,reconnect,ServerAliveInterval=15,ServerAliveCountMax=3,ssh_command=\"ssh\\ -F\\ $REAL_HOME/.ssh/config\""
        target=":sshfs\\#${user}@${actual_host}\\:${path}"
        printf "%s -%s %s\n" "$alias" "$opts" "$target" >> "$tmp_map"
      fi
    done

    sudo cp "$tmp_map" "$AUTOFS_MAP"
    sudo chmod 644 "$AUTOFS_MAP"
    rm -f "$tmp_map"

    sudo umount -l /mnt/wsl/remote/* 2>/dev/null || true
    sudo systemctl restart autofs
}

# Function: List all bookmarks
list_bookmarks() {
    local total
    total=$(jq 'length' "$BOOKMARKS_FILE" 2>/dev/null || echo 0)

    if [[ $total -eq 0 ]]; then
        echo -e "\e[1;33mNo bookmarks saved.\e[0m"
        return
    fi

    echo -e "\e[1;34mBookmarks ($total total):\e[0m"
    jq -r 'to_entries[] | "  [\(.key)] → \(.value)"' "$BOOKMARKS_FILE" 2>/dev/null | sort
}

# Function: Remove a bookmark
remove_bookmark() {
    local bookmarks bookmark_name
    mapfile -t bookmarks < <(jq -r 'keys[]' "$BOOKMARKS_FILE" 2>/dev/null)

    if [[ ${#bookmarks[@]} -eq 0 ]]; then
        echo "No bookmarks found."
        exit 0
    fi

    echo "Select bookmark to remove:"
    select bookmark_name in "${bookmarks[@]}"; do
        if [[ -n "$bookmark_name" ]]; then
            read -rp "Delete bookmark '$bookmark_name'? (y/N): " confirm
            if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                jq "del(.\"$bookmark_name\")" "$BOOKMARKS_FILE" > "$BOOKMARKS_FILE.tmp" && mv "$BOOKMARKS_FILE.tmp" "$BOOKMARKS_FILE"
                echo -e "\e[1;32m✓ Deleted bookmark: ${bookmark_name}\e[0m"
            else
                echo "Cancelled."
            fi
            break
        fi
    done
}

# Function: Clear all bookmarks
clear_bookmarks() {
    read -rp "Clear ALL bookmarks? (y/N): " confirm
    if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
        echo "{}" > "$BOOKMARKS_FILE"
        echo -e "\e[1;32mBookmarks cleared.\e[0m"
    else
        echo "Cancelled."
    fi
}

# Function: Interactive bookmark restore
restore_bookmark_interactive() {
    local bookmarks index selection bookmark_name bookmark_path
    mapfile -t bookmarks < <(jq -r 'keys[]' "$BOOKMARKS_FILE" 2>/dev/null)

    if [[ ${#bookmarks[@]} -eq 0 ]]; then
        echo -e "\e[1;33mNo bookmarks saved.\e[0m"
        exit 0
    fi

    echo -e "\e[1;34mAvailable bookmarks:\e[0m"
    for i in "${!bookmarks[@]}"; do
        bookmark_path=$(jq -r ".\"${bookmarks[$i]}\"" "$BOOKMARKS_FILE")
        printf "  [%d] %s → %s\n" $((i+1)) "${bookmarks[$i]}" "$bookmark_path"
    done

    while true; do
        read -rp $'\nSelect bookmark (1-'"${#bookmarks[@]}"') or q to quit: ' selection
        if [[ "$selection" == "q" || "$selection" == "Q" ]]; then
            break
        fi
        if [[ $selection =~ ^[0-9]+$ ]] && ((selection >= 1 && selection <= ${#bookmarks[@]})); then
            index=$((selection - 1))
            bookmark_name="${bookmarks[$index]}"
            bookmark_path=$(jq -r ".\"$bookmark_name\"" "$BOOKMARKS_FILE")

            cd "$bookmark_path" || return 1
            echo -e "\e[1;32m✓ Entered bookmark:\e[0m $bookmark_name"
            exec bash
            break
        else
            echo "Invalid selection."
        fi
    done
}

# Function: Tmux restore bookmarks
restore_bookmarks_tmux() {
    local bookmarks bookmark_name bookmark_path
    mapfile -t bookmarks < <(jq -r 'keys[]' "$BOOKMARKS_FILE" 2>/dev/null | sort)

    if [[ ${#bookmarks[@]} -eq 0 ]]; then
        echo -e "\e[1;33mNo bookmarks to restore.\e[0m"
        exit 0
    fi

    local session_name="bookmarks"
    local win_index=0

    echo -e "\e[1;34mCreating tmux session '$session_name' with ${#bookmarks[@]} windows...\e[0m"

    # Kill existing session if present
    tmux kill-session -t "$session_name" 2>/dev/null || true

    # Create new session (don't attach yet)
    tmux new-session -d -s "$session_name" -x 200 -y 50

    for i in "${!bookmarks[@]}"; do
        bookmark_name="${bookmarks[$i]}"
        bookmark_path=$(jq -r ".\"$bookmark_name\"" "$BOOKMARKS_FILE")

        if [[ $i -gt 0 ]]; then
            tmux new-window -t "$session_name"
        fi

        win_index=$((i))

        # Set window name to bookmark name
        tmux rename-window -t "$session_name:$win_index" "$bookmark_name"

        # Navigate to bookmark
        tmux send-keys -t "$session_name:$win_index" "cd '$bookmark_path'" Enter

        echo -e "  [$((i+1))/${#bookmarks[@]}] $bookmark_name → $bookmark_path"
    done

    # Select first window and attach
    tmux select-window -t "$session_name:0"
    tmux attach-session -t "$session_name"
}

# Check operation mode
MODE="add"
if [[ "${1:-}" == "--remove" || "${1:-}" == "-r" ]]; then
    MODE="remove"
elif [[ "${1:-}" == "--list" || "${1:-}" == "-l" ]]; then
    MODE="list"
elif [[ "${1:-}" == "--list-bookmarks" ]]; then
    MODE="list-bookmarks"
elif [[ "${1:-}" == "--remove-bookmark" ]]; then
    MODE="remove-bookmark"
elif [[ "${1:-}" == "--clear-bookmarks" ]]; then
    MODE="clear-bookmarks"
elif [[ "${1:-}" == "--restore-bookmark" ]]; then
    MODE="restore-bookmark"
elif [[ "${1:-}" == "--restore-bookmarks-tmux" ]]; then
    MODE="restore-bookmarks-tmux"
fi

if [[ "$MODE" == "list" ]]; then
    echo -e "\e[1;34mActive Configured Workspace Mounts:\e[0m"
    jq -r 'to_entries[] | " - \(.key) -> Host: \(.value.host), Path: \(.value.path)"' "$STATE_FILE" 2>/dev/null || echo "No mounts configured"
    exit 0
fi

if [[ "$MODE" == "list-bookmarks" ]]; then
    list_bookmarks
    exit 0
fi

if [[ "$MODE" == "remove-bookmark" ]]; then
    remove_bookmark
    exit 0
fi

if [[ "$MODE" == "clear-bookmarks" ]]; then
    clear_bookmarks
    exit 0
fi

if [[ "$MODE" == "restore-bookmark" ]]; then
    restore_bookmark_interactive
    exit 0
fi

if [[ "$MODE" == "restore-bookmarks-tmux" ]]; then
    restore_bookmarks_tmux
    exit 0
fi

if [[ "$MODE" == "remove" ]]; then
    echo -e "\e[1;34m[1/2] Removing Workspace Entry...\e[0m"
    ALIASES=($(jq -r 'keys[]' "$STATE_FILE" 2>/dev/null || true))

    if [ ${#ALIASES[@]} -eq 0 ]; then
        echo "No configured mounts found."
        exit 0
    fi

    echo "Select workspace entry to remove:"
    select REM_ALIAS in "${ALIASES[@]}"; do
        if [[ -n "$REM_ALIAS" ]]; then
            break
        fi
    done

    jq "del(.\"$REM_ALIAS\")" "$STATE_FILE" > "$STATE_FILE.tmp" && mv "$STATE_FILE.tmp" "$STATE_FILE"
    echo -e "\e[1;32mRemoved state entry for: ${REM_ALIAS}\e[0m"
    sync_autofs_map
    exit 0
fi

echo -e "\e[1;34m[1/5] Auditing System Dependencies...\e[0m"
DEPS=(autofs sshfs stat realpath awk grep)
MISSING_PKGS=()

for pkg in "${DEPS[@]}"; do
    if ! command -v "$pkg" &>/dev/null; then
        MISSING_PKGS+=("$pkg")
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

# Function: Inject or Update Remote Workspace Logic in ~/.bashrc
update_bashrc() {
    echo -e "\e[1;34m[+] Injecting/Updating Remote Workspace Logic in ~/.bashrc...\e[0m"
    local bashrc_file="${REAL_HOME}/.bashrc"
    local start_marker="# === UNIVERSAL REMOTE WORKSPACE INTEGRATION ==="

    sed -i '/# === UNIVERSAL REMOTE WORKSPACE INTEGRATION ===/,/set +H/d' "$bashrc_file" 2>/dev/null || true

    cat << 'BASHRC_BLOCK' >> "$bashrc_file"

# === UNIVERSAL REMOTE WORKSPACE INTEGRATION ===
if [[ -z "$ORIGINAL_PS1" ]]; then
  export ORIGINAL_PS1="$PS1"
fi

declare -A SSHFS_MAP
declare -A SSHFS_DEVS

_sync_sshfs_mappings() {
  if [[ -f /etc/auto.sshfs ]]; then
    while read -r line; do
      [[ "$line" =~ ^#.* || -z "$line" ]] && continue
      local m_name target_spec
      m_name=$(echo "$line" | awk '{print $1}')
      # Remove backslash escapes first, then extract target_spec after :sshfs#
      target_spec=$(echo "$line" | tr -d '\\' | sed -n 's/.*:sshfs#\(.*\)/\1/p')
      if [[ -n "$m_name" && -n "$target_spec" ]]; then
        SSHFS_MAP["/mnt/wsl/remote/${m_name}"]="${target_spec}"
      fi
    done < /etc/auto.sshfs
  fi
}

_refresh_sshfs_devs() {
  _sync_sshfs_mappings
  SSHFS_DEVS=()
  for mnt in "${!SSHFS_MAP[@]}"; do
    if mountpoint -q "$mnt" 2>/dev/null; then
      local dev_id
      dev_id=$(stat -c "%d" "$mnt" 2>/dev/null)
      [[ -n "$dev_id" ]] && SSHFS_DEVS["$dev_id"]="$mnt"
    fi
  done
}

_get_current_remote_info() {
  local current_dev root_mnt target_spec
  current_dev=$(stat -c "%d" . 2>/dev/null)

  _refresh_sshfs_devs
  root_mnt="${SSHFS_DEVS[$current_dev]}"
  if [[ -n "$root_mnt" ]]; then
    target_spec="${SSHFS_MAP[$root_mnt]}"
    echo "$root_mnt|$target_spec"
    return 0
  fi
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

    local local_real remote_rel actual_remote_path
    local_real=$(realpath . 2>/dev/null)
    remote_rel="${local_real#$root_mnt}"

    if [[ "$base_remote_dir" == "/" || "$base_remote_dir" == "/./" ]]; then
      actual_remote_path="/${remote_rel#/}"
    else
      actual_remote_path="${base_remote_dir}${remote_rel}"
    fi
    actual_remote_path="${actual_remote_path//\/\//\/}"

    PS1="\[\e[1;33m\][${mount_name}:${target_host}]\[\e[0m\] \[\e[1;34m\]${actual_remote_path}\[\e[0m\] \$ "
  else
    PS1="$ORIGINAL_PS1"
  fi
}

if [[ -z "$PROMPT_COMMAND" ]]; then
  PROMPT_COMMAND="_update_remote_ps1"
elif [[ "$PROMPT_COMMAND" != *"_update_remote_ps1"* ]]; then
  PROMPT_COMMAND="_update_remote_ps1; $PROMPT_COMMAND"
fi

_show_hints_once() {
  if [[ -z "$SSHFS_HINTS_SHOWN" ]]; then
    echo -e "\e[1;34m[Remote Workspace Bookmarks]\e[0m"
    echo -e "  \e[1;32mAlt+S\e[0m  Save current path as bookmark"
    echo -e "  \e[1;32mAlt+G\e[0m  Go to bookmark (fuzzy search)"
    echo -e "  \e[1;32mAlt+X\e[0m  Delete a bookmark"
    echo -e "  \e[1;32mAlt+R\e[0m  Execute command on remote host"
    export SSHFS_HINTS_SHOWN=1
  fi
}

_toggle_remote_mode() {
  if _get_current_remote_info &>/dev/null; then
    READLINE_LINE="REMOTE: ${READLINE_LINE}"
    READLINE_POINT=$((${#READLINE_LINE}))
    echo ""
  else
    echo -e "\e[1;33m[Notice]:\e[0m Not inside an active remote mount point."
  fi
}

_save_bookmark() {
  local current_pwd bookmark_name server remote_path
  current_pwd=$(pwd 2>/dev/null) || return

  # Check if this path already exists as a bookmark
  local exists=$(jq --arg pwd "$current_pwd" \
    'to_entries[] | select(.value == $pwd) | .key' \
    ~/.ssh/workspace_bookmarks.json 2>/dev/null | head -1)

  if [[ -n "$exists" ]]; then
    echo -e "\e[1;33m[Notice]:\e[0m Path already bookmarked as: \e[1;32m$exists\e[0m"
    return
  fi

  # Auto-generate bookmark name from current path: server#path
  local info
  if info=$(_get_current_remote_info); then
    local root_mnt="${info%%|*}"
    local target_spec="${info#*|}"
    server="${target_spec%%:*}"
    local base_remote_dir="${target_spec#*:}"

    local local_real remote_rel actual_remote_path
    local_real=$(realpath . 2>/dev/null)
    remote_rel="${local_real#$root_mnt}"

    if [[ "$base_remote_dir" == "/" || "$base_remote_dir" == "/./" ]]; then
      actual_remote_path="/${remote_rel#/}"
    else
      actual_remote_path="${base_remote_dir}${remote_rel}"
    fi
    actual_remote_path="${actual_remote_path//\/\//\/}"

    bookmark_name="${server}#${actual_remote_path}"
  else
    echo -e "\e[1;31m[Error]:\e[0m Not inside a remote mount. Cannot auto-generate bookmark name."
    return
  fi

  # Check if name already exists - overwrite silently (idempotent)
  jq --arg name "$bookmark_name" --arg pwd "$current_pwd" \
    '.[$name] = $pwd' \
    ~/.ssh/workspace_bookmarks.json > ~/.ssh/workspace_bookmarks.json.tmp && \
    mv ~/.ssh/workspace_bookmarks.json.tmp ~/.ssh/workspace_bookmarks.json

  echo -e "\e[1;32m✓ Bookmark saved:\e[0m $bookmark_name"
}

_go_to_bookmark() {
  if ! command -v fzf &>/dev/null; then
    echo -e "\e[1;31m[Error]:\e[0m fzf not installed. Install with: sudo apt-get install fzf"
    return 1
  fi

  local bookmarks
  mapfile -t bookmarks < <(jq -r 'keys[]' \
    ~/.ssh/workspace_bookmarks.json 2>/dev/null | sort)

  if [[ ${#bookmarks[@]} -eq 0 ]]; then
    echo -e "\e[1;33mNo bookmarks found.\e[0m"
    return
  fi

  local selected
  selected=$(printf '%s\n' "${bookmarks[@]}" | fzf --preview "jq -r \".\\\"{}\\\"\" ~/.ssh/workspace_bookmarks.json" 2>/dev/null)
  [[ -z "$selected" ]] && return

  local bookmark_path
  bookmark_path=$(jq -r ".\"$selected\"" ~/.ssh/workspace_bookmarks.json)

  if [[ -d "$bookmark_path" ]]; then
    READLINE_LINE="cd '$bookmark_path'"
    READLINE_POINT=${#READLINE_LINE}
  else
    echo -e "\e[1;31m[Error]:\e[0m Directory not found: $bookmark_path"
  fi
}

_delete_bookmark() {
  if ! command -v fzf &>/dev/null; then
    echo -e "\e[1;31m[Error]:\e[0m fzf not installed. Install with: sudo apt-get install fzf"
    return 1
  fi

  local bookmarks
  mapfile -t bookmarks < <(jq -r 'keys[]' \
    ~/.ssh/workspace_bookmarks.json 2>/dev/null | sort)

  if [[ ${#bookmarks[@]} -eq 0 ]]; then
    echo -e "\e[1;33mNo bookmarks found.\e[0m"
    return
  fi

  local selected
  selected=$(printf '%s\n' "${bookmarks[@]}" | fzf --preview "jq -r \".\\\"{}\\\"\" ~/.ssh/workspace_bookmarks.json" 2>/dev/null)
  [[ -z "$selected" ]] && return

  jq "del(.\"$selected\")" \
    ~/.ssh/workspace_bookmarks.json > \
    ~/.ssh/workspace_bookmarks.json.tmp && \
    mv ~/.ssh/workspace_bookmarks.json.tmp \
    ~/.ssh/workspace_bookmarks.json

  echo -e "\e[1;32m✓ Deleted:\e[0m $selected"
}

# Show hints on first interactive prompt
_show_hints_once

command_not_found_handle() {
  local cmd="$1"
  shift

  # Check if command starts with REMOTE:
  if [[ "$cmd" == "REMOTE:" ]]; then
    local info
    if ! info=$(_get_current_remote_info); then
      echo -e "\e[1;31m[Error]:\e[0m Not inside an active remote mount point." >&2
      return 127
    fi

    local root_mnt="${info%%|*}"
    local target_spec="${info#*|}"
    local target_host="${target_spec%%:*}"
    local base_remote_dir="${target_spec#*:}"
    local local_real=$(realpath . 2>/dev/null)
    local remote_rel="${local_real#$root_mnt}"
    local actual_remote_path

    if [[ "$base_remote_dir" == "/" || "$base_remote_dir" == "/./" ]]; then
      actual_remote_path="/${remote_rel#/}"
    else
      actual_remote_path="${base_remote_dir}${remote_rel}"
    fi
    actual_remote_path="${actual_remote_path//\/\//\/}"

    echo -e "\e[1;31m[Exec Remote (${target_host}:${actual_remote_path})]:\e[0m $@"
    ssh -q -t "$target_host" "cd \"${actual_remote_path}\" && $@"
    return $?
  fi

  # Default: command not found
  echo "bash: command not found: $cmd" >&2
  return 127
}

bind -x '"\es": _save_bookmark'
bind -x '"\eg": _go_to_bookmark'
bind -x '"\ex": _delete_bookmark'
bind -x '"\er": _toggle_remote_mode'
set +H
BASHRC_BLOCK
}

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

echo -e "\e[1;34m[4/5] Updating Persistent State Map (${STATE_FILE})...\e[0m"

jq --arg alias "$MOUNT_NAME" --arg host "$TARGET_HOST" --arg user "$REMOTE_USER" --arg path "$REMOTE_BASE" \
  '.[$alias] = {"host": $host, "user": $user, "path": $path}' "$STATE_FILE" > "$STATE_FILE.tmp" && mv "$STATE_FILE.tmp" "$STATE_FILE"

chown "${REAL_USER}:" "$STATE_FILE" 2>/dev/null || true

echo -e "\e[1;34m[5/5] Updating autofs Mount Maps...\e[0m"
sudo mkdir -p /mnt/wsl/remote

if ! grep -q "/mnt/wsl/remote /etc/auto.sshfs" /etc/auto.master 2>/dev/null; then
    echo "/mnt/wsl/remote /etc/auto.sshfs --timeout=300 --ghost" | sudo tee -a /etc/auto.master >/dev/null
fi

sync_autofs_map

echo -e "\e[1;32m========================================================================\e[0m"
echo -e "\e[1;32m Workspace Updated Successfully!\e[0m"
echo -e " Mount Commands:"
echo -e "   List mounts:    ./install_remote_workspace.sh --list"
echo -e "   Remove mount:   ./install_remote_workspace.sh --remove"
echo -e " Bookmark Commands:"
echo -e "   List bookmarks: ./install_remote_workspace.sh --list-bookmarks"
echo -e "   Remove bookmark:./install_remote_workspace.sh --remove-bookmark"
echo -e "   Restore:        ./install_remote_workspace.sh --restore-bookmark"
echo -e "   Restore tmux:   ./install_remote_workspace.sh --restore-bookmarks-tmux"
echo -e "   Clear all:      ./install_remote_workspace.sh --clear-bookmarks"
echo -e " Keyboard Shortcuts (inside terminal):"
echo -e "   Alt+S           Save current path as bookmark"
echo -e "   Alt+G           Go to bookmark (fuzzy search)"
echo -e "   Alt+X           Delete a bookmark"
echo -e "   Alt+R           Execute command on remote host"
echo -e " Setup:"
echo -e "   Reload shell:   source ~/.bashrc"
echo -e "   Enter mount:    cd /mnt/wsl/remote/${MOUNT_NAME}"
echo -e "\e[1;32m========================================================================\e[0m"
