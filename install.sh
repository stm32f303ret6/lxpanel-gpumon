#!/usr/bin/env bash
# Build and install the GPU Usage Monitor plugin for LXPanel, then put CPU,
# GPU and RAM graphs on the panel, side by side.
set -euo pipefail

cd "$(dirname "$0")"

state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/lxpanel-gpumon"
add_cpu=1
add_ram=1
change_config=1
install_deps=1
restart=1
profile=""
panel=""

usage() {
    cat <<EOF
Usage: ./install.sh [options]

Builds and installs the GPU Usage Monitor plugin for LXPanel. Then puts three
graphs side by side on your panel, adding the ones it doesn't have yet:
  CPU  LXPanel's own "CPU Usage Monitor"
  GPU  the GPU Usage Monitor
  RAM  LXPanel's own "Resource monitors", showing RAM only

Options:
  --no-cpu         Don't add the CPU graph
  --no-ram         Don't add the RAM graph
  --no-config      Install the plugin only; leave the panel as it is
  --no-deps        Don't install build dependencies with apt
  --no-restart     Don't restart the panel when done
  --profile NAME   LXPanel profile to change (default: the running one)
  --panel NAME     Panel to change in that profile (default: the one with
                   the CPU or GPU graph, else the one with the system tray)
  -h, --help       Show this help

Set PLUGINDIR to install the plugin somewhere other than LXPanel's own
plugin directory.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --no-cpu) add_cpu=0 ;;
        --no-ram) add_ram=0 ;;
        --no-config) change_config=0 ;;
        --no-deps) install_deps=0 ;;
        --no-restart) restart=0 ;;
        --profile) profile="${2:?--profile needs a name}"; shift ;;
        --panel) panel="${2:?--panel needs a name}"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

say() { printf '\033[1m==> %s\033[0m\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

as_root() {
    if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi
}

# --- Build dependencies ------------------------------------------------------

have_deps() {
    command -v cc >/dev/null && command -v make >/dev/null &&
        command -v pkg-config >/dev/null &&
        pkg-config --exists lxpanel gtk+-3.0 libfm-gtk3
}

if ! have_deps; then
    deps="build-essential pkg-config lxpanel-dev libgtk-3-dev libfm-gtk3-dev"
    if [ "$install_deps" -eq 1 ] && command -v apt-get >/dev/null; then
        say "Installing build dependencies: $deps"
        # shellcheck disable=SC2086
        as_root apt-get install -y $deps
    else
        die "missing build dependencies. On Debian or Ubuntu: sudo apt-get install $deps"
    fi
    have_deps || die "build dependencies are still missing"
fi

case " $(pkg-config --print-requires lxpanel) " in
    *gtk+-3.0*) ;;
    *) die "this plugin needs LXPanel built with GTK 3 (yours uses: $(pkg-config --print-requires lxpanel | tr '\n' ' '))" ;;
esac

# --- Build and install the plugin -------------------------------------------

say "Building gpumon.so"
make

plugindir="${PLUGINDIR:-$(pkg-config --variable=pluginsdir lxpanel)}"
[ -n "$plugindir" ] || die "can't find LXPanel's plugin directory"
say "Installing gpumon.so to $plugindir"
if mkdir -p "$plugindir" 2>/dev/null && [ -w "$plugindir" ]; then
    make install PLUGINDIR="$plugindir"
else
    as_root make install PLUGINDIR="$plugindir"
fi

if ! { command -v nvidia-smi >/dev/null || ldconfig -p 2>/dev/null | grep -q libnvidia-ml.so.1; }; then
    echo "Note: the NVIDIA driver (libnvidia-ml.so.1) wasn't found. The GPU graph"
    echo "      will stay empty until it is installed."
fi

# --- Add the graphs to the panel ---------------------------------------------

if [ "$change_config" -eq 1 ]; then
    running_profile=$(ps -C lxpanel -o args= 2>/dev/null |
        sed -n 's/.*--profile[= ]\([^ ]*\).*/\1/p' | head -n 1)
    if [ -z "$profile" ]; then
        if [ -n "$running_profile" ]; then
            profile="$running_profile"
        elif [ -n "${DESKTOP_SESSION:-}" ] && [ -d "/etc/xdg/lxpanel/$DESKTOP_SESSION" ]; then
            profile="$DESKTOP_SESSION"
        else
            profile="default"
        fi
    fi

    config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
    panels_dir="$config_home/lxpanel/$profile/panels"

    # LXPanel reads the system panels when the user has none of their own:
    # copy them, so there is a file to change.
    if [ ! -d "$panels_dir" ]; then
        system_panels=""
        IFS=: read -r -a xdg_dirs <<<"${XDG_CONFIG_DIRS:-/etc/xdg}"
        for dir in "${xdg_dirs[@]}"; do
            if [ -d "$dir/lxpanel/$profile/panels" ]; then
                system_panels="$dir/lxpanel/$profile/panels"
                break
            fi
        done
        [ -n "$system_panels" ] || die "no panels found for LXPanel profile \"$profile\" (try --profile)"
        mkdir -p "$panels_dir"
        cp "$system_panels"/* "$panels_dir"/
    fi

    if [ -z "$panel" ]; then
        # The panel with the CPU or GPU graph, else the one with the system tray.
        for type in cpu gpumon tray; do
            panel_file=$(grep -lE "^[[:space:]]*type[[:space:]]*=[[:space:]]*$type[[:space:]]*\$" "$panels_dir"/* 2>/dev/null | head -n 1 || true)
            [ -z "$panel_file" ] || break
        done
        if [ -z "$panel_file" ]; then
            if [ -f "$panels_dir/panel" ]; then
                panel_file="$panels_dir/panel"
            else
                panel_file=$(find "$panels_dir" -maxdepth 1 -type f | sort | head -n 1)
            fi
        fi
    else
        panel_file="$panels_dir/$panel"
    fi
    [ -n "$panel_file" ] && [ -f "$panel_file" ] || die "no panel file found in $panels_dir (try --panel)"

    # Reads the panel config. Prints which graphs it has (1 or 0 each, for
    # CPU, GPU and RAM), then for each the line to insert it after, so that
    # they end up in the order CPU, GPU, RAM next to the ones already there.
    # With none of them, they go just before the system tray, else at the end.
    # A "Resource monitors" graph showing CPU or RAM counts as that graph.
    read -r has_cpu has_gpu has_ram cpu_at gpu_at ram_at < <(awk '
        depth == 0 && /^[[:space:]]*Plugin[[:space:]]*\{[[:space:]]*$/ {
            start = NR; type = ""; cpu_off = 0; ram_off = 0
        }
        depth == 1 && /^[[:space:]]*type[[:space:]]*=/ {
            type = $0
            sub(/^[^=]*=[[:space:]]*/, "", type)
            sub(/[[:space:]]*$/, "", type)
        }
        /^[[:space:]]*DisplayCPU[[:space:]]*=[[:space:]]*0[[:space:]]*$/ { cpu_off = 1 }
        /^[[:space:]]*DisplayRAM[[:space:]]*=[[:space:]]*0[[:space:]]*$/ { ram_off = 1 }
        /\{[[:space:]]*$/ { depth++ }
        /^[[:space:]]*\}[[:space:]]*$/ {
            depth--
            if (depth == 0 && start) {
                if (type == "cpu" && !cpu_end) cpu_end = NR
                if (type == "monitors" && !cpu_off && !mon_cpu_end) mon_cpu_end = NR
                if (type == "gpumon" && !gpu_end) { gpu_start = start; gpu_end = NR }
                if (type == "monitors" && !ram_off && !ram_end) { ram_start = start; ram_end = NR }
                if (type == "tray" && !tray_start) tray_start = start
                start = 0
            }
        }
        END {
            if (!cpu_end) cpu_end = mon_cpu_end
            base = tray_start ? tray_start - 1 : NR
            cpu_at = gpu_end ? gpu_start - 1 : (ram_end ? ram_start - 1 : base)
            gpu_at = cpu_end ? cpu_end : (ram_end ? ram_start - 1 : base)
            ram_at = gpu_end ? gpu_end : (cpu_end ? cpu_end : base)
            print (cpu_end ? 1 : 0), (gpu_end ? 1 : 0), (ram_end ? 1 : 0), cpu_at, gpu_at, ram_at
        }' "$panel_file")

    cpu_block="" gpu_block="" ram_block=""
    if [ "$has_cpu" -eq 1 ]; then
        echo "The panel already has a CPU graph."
    elif [ "$add_cpu" -eq 1 ]; then
        cpu_block=$'Plugin {\n  type=cpu\n  Config {\n  }\n}\n'
    fi
    if [ "$has_gpu" -eq 1 ]; then
        echo "The panel already has the GPU graph."
    else
        gpu_block=$'Plugin {\n  type=gpumon\n  Config {\n  }\n}\n'
    fi
    if [ "$has_ram" -eq 1 ]; then
        echo "The panel already has a RAM graph."
    elif [ "$add_ram" -eq 1 ]; then
        ram_block=$'Plugin {\n  type=monitors\n  Config {\n    DisplayCPU=0\n    DisplayRAM=1\n    RAMColor=#0040ff\n  }\n}\n'
    fi

    if [ -n "$cpu_block$gpu_block$ram_block" ]; then
        # LXPanel loads every file in panels/ as a panel: keep the backup and
        # the temporary file out of it.
        backup="$(dirname "$panels_dir")/$(basename "$panel_file").bak-$(date +%Y%m%d%H%M%S)"
        cp "$panel_file" "$backup"
        tmp=$(mktemp)
        CPU_BLOCK="$cpu_block" GPU_BLOCK="$gpu_block" RAM_BLOCK="$ram_block" \
        awk -v cpu_at="$cpu_at" -v gpu_at="$gpu_at" -v ram_at="$ram_at" '
            function emit(n) {
                if (cpu_at == n) printf "%s", ENVIRON["CPU_BLOCK"]
                if (gpu_at == n) printf "%s", ENVIRON["GPU_BLOCK"]
                if (ram_at == n) printf "%s", ENVIRON["RAM_BLOCK"]
            }
            NR == 1 { emit(0) }
            { print; emit(NR) }
        ' "$panel_file" >"$tmp"
        cat "$tmp" >"$panel_file"
        rm -f "$tmp"
        # Remember adding the CPU graph, so uninstall.sh takes away only a
        # CPU graph that was not there before.
        if [ -n "$cpu_block" ]; then
            mkdir -p "$state_dir"
            echo "$panel_file" >>"$state_dir/added-cpu"
        fi
        say "Added the graphs to $panel_file (backup: $backup)"
    fi
fi

# --- Restart the panel --------------------------------------------------------

if [ "$restart" -eq 1 ]; then
    if pgrep -x lxpanel >/dev/null && [ -n "${DISPLAY:-}" ] && command -v lxpanelctl >/dev/null; then
        say "Restarting LXPanel"
        lxpanelctl restart
    else
        echo "Restart LXPanel (or log out and back in) to see the graphs."
    fi
fi

say "Done. Hover over the GPU or RAM graph for details."
