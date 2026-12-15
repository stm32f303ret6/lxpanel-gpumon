#!/usr/bin/env bash
# Remove the GPU Usage Monitor plugin and take the graphs that install.sh
# added off the panel.
set -euo pipefail

cd "$(dirname "$0")"

state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/lxpanel-gpumon"
remove_ram=1
restart=1

usage() {
    cat <<EOF
Usage: ./uninstall.sh [options]

Takes the GPU graph and the RAM-only graph off every LXPanel panel, and the
CPU graph too where install.sh added it. Then deletes the GPU Usage Monitor
plugin. A CPU graph that was on the panel before install.sh stays.

Options:
  --keep-ram      Leave the RAM graph on the panel
  --no-restart    Don't restart the panel when done
  -h, --help      Show this help
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --keep-ram) remove_ram=0 ;;
        --no-restart) restart=0 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

say() { printf '\033[1m==> %s\033[0m\n' "$*"; }

as_root() {
    if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi
}

# Take the graphs off the panels first: LXPanel skips a plugin it can't load,
# but would keep its entry in the config.
config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
for panel_file in "$config_home"/lxpanel/*/panels/*; do
    [ -f "$panel_file" ] || continue
    remove_cpu=0
    if [ -f "$state_dir/added-cpu" ] && grep -qxF "$panel_file" "$state_dir/added-cpu"; then
        remove_cpu=1
    fi
    tmp=$(mktemp)
    # Drops top-level Plugin blocks of type gpumon, (unless --keep-ram)
    # monitors blocks that show RAM only, as install.sh adds them, and the CPU
    # graph if install.sh added it to this panel.
    awk -v remove_ram="$remove_ram" -v remove_cpu="$remove_cpu" '
        function flush() {
            if (type == "gpumon" || (remove_ram && type == "monitors" && cpu_off) ||
                (remove_cpu && type == "cpu" && !cpu_removed++))
                removed++
            else
                printf "%s", buf
            buf = ""; start = 0
        }
        depth == 0 && /^[[:space:]]*Plugin[[:space:]]*\{[[:space:]]*$/ {
            start = 1; type = ""; cpu_off = 0
        }
        start && depth == 1 && /^[[:space:]]*type[[:space:]]*=/ {
            type = $0
            sub(/^[^=]*=[[:space:]]*/, "", type)
            sub(/[[:space:]]*$/, "", type)
        }
        start && /^[[:space:]]*DisplayCPU[[:space:]]*=[[:space:]]*0[[:space:]]*$/ { cpu_off = 1 }
        /\{[[:space:]]*$/ { depth++ }
        start { buf = buf $0 "\n" } !start { print }
        /^[[:space:]]*\}[[:space:]]*$/ { depth--; if (depth == 0 && start) flush() }
        END { if (start) printf "%s", buf; exit removed ? 0 : 1 }
    ' "$panel_file" >"$tmp" && changed=1 || changed=0
    if [ "$changed" -eq 1 ]; then
        backup="$(dirname "$(dirname "$panel_file")")/$(basename "$panel_file").bak-$(date +%Y%m%d%H%M%S)"
        cp "$panel_file" "$backup"
        cat "$tmp" >"$panel_file"
        say "Took the graphs off $panel_file (backup: $backup)"
    fi
    rm -f "$tmp"
done
rm -f "$state_dir/added-cpu"
rmdir "$state_dir" 2>/dev/null || true

plugindir="${PLUGINDIR:-$(pkg-config --variable=pluginsdir lxpanel 2>/dev/null || true)}"
plugindir="${plugindir:-/usr/lib/$(gcc -print-multiarch 2>/dev/null || echo x86_64-linux-gnu)/lxpanel/plugins}"
if [ -e "$plugindir/gpumon.so" ]; then
    say "Deleting $plugindir/gpumon.so"
    if [ -w "$plugindir" ]; then
        rm -f "$plugindir/gpumon.so"
    else
        as_root rm -f "$plugindir/gpumon.so"
    fi
fi

if [ "$restart" -eq 1 ]; then
    if pgrep -x lxpanel >/dev/null && [ -n "${DISPLAY:-}" ] && command -v lxpanelctl >/dev/null; then
        say "Restarting LXPanel"
        lxpanelctl restart
    else
        echo "Restart LXPanel (or log out and back in) to finish."
    fi
fi

say "Done."
