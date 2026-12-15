# lxpanel-gpumon

CPU, NVIDIA GPU and RAM usage graphs, side by side, for
[LXPanel](https://github.com/lxde/lxpanel), the panel of the LXDE desktop.

![CPU (green), GPU (orange) and RAM (blue) graphs in LXPanel](docs/screenshot.png)

- **CPU graph** (green): LXPanel's own "CPU Usage Monitor". It has no
  tooltip.
- **GPU graph** (orange): a new LXPanel plugin, "GPU Usage Monitor", drawn
  the same way as the CPU graph. Hover over it to see the GPU's name, usage,
  memory in use and temperature.
- **RAM graph** (blue): LXPanel's own "Resource monitors" plugin, set to show
  RAM only. Hover over it to see memory in use.

The GPU plugin is the only new code. The installer puts all three graphs on
your panel, adding the ones it doesn't have yet.

## Requirements

- LXPanel 0.10 or later, built with GTK 3, as on Ubuntu 24.04. The installer
  checks this and stops if your LXPanel uses GTK 2.
- An NVIDIA GPU with the proprietary driver. The plugin reads usage through
  NVML (`libnvidia-ml.so.1`), the library behind `nvidia-smi`. If the driver
  is missing, the panel still starts and the GPU graph stays empty.

## Install

```sh
git clone https://github.com/stm32f303ret6/lxpanel-gpumon.git
cd lxpanel-gpumon
./install.sh
```

The script:

1. installs the build dependencies with `apt` if they are missing
   (`build-essential pkg-config lxpanel-dev libgtk-3-dev libfm-gtk3-dev`);
2. builds `gpumon.so` and copies it into LXPanel's plugin directory (this
   step asks for your `sudo` password);
3. puts the CPU, GPU and RAM graphs on your panel, in that order, adding
   only the ones that are missing. They go next to the graphs you already
   have, or just before the system tray if you have none. Your old panel
   config is backed up next to the `panels` folder first, for example
   `~/.config/lxpanel/LXDE/panel.bak-20261215180934`;
4. restarts LXPanel.

It is safe to run again: graphs that are already on the panel are not added
twice.

Options:

| Option | What it does |
| --- | --- |
| `--no-cpu` | Don't add the CPU graph |
| `--no-ram` | Don't add the RAM graph |
| `--no-config` | Install the plugin only; add it yourself from *Panel Settings → Panel Applets → Add* |
| `--no-deps` | Don't install build dependencies |
| `--no-restart` | Don't restart the panel |
| `--profile NAME` | LXPanel profile to change (default: the running one) |
| `--panel NAME` | Panel to change (default: the one with the CPU or GPU graph, else the one with the system tray) |

### Install by hand

```sh
sudo apt-get install build-essential pkg-config lxpanel-dev libgtk-3-dev libfm-gtk3-dev
make
sudo make install
lxpanelctl restart
```

Then right-click the panel, choose *Panel Settings → Panel Applets → Add*, and
add **GPU Usage Monitor**. Add **CPU Usage Monitor** too if your panel doesn't
have it. For the RAM graph, add **Resource monitors**, open its preferences,
and untick *Display CPU usage*.

## Uninstall

```sh
./uninstall.sh              # remove the graphs and the plugin
./uninstall.sh --keep-ram   # keep the RAM graph
```

The CPU graph is removed only if `install.sh` added it. A CPU graph that was
on your panel before stays.

## Customizing

- **RAM graph**: right-click it and choose *"Resource monitors" Settings* to
  change its color or what happens when you click it (default: open `lxtask`).
- **GPU graph**: the color, update interval and which GPU to show are
  `#define`s at the top of [`gpumon.c`](gpumon.c) (`GRAPH_COLOR`,
  `UPDATE_INTERVAL_MS`, `GPU_INDEX`). Change them, then run `./install.sh`
  again.

## Limitations

- NVIDIA GPUs only, and one GPU per graph (the first one, as `nvidia-smi`
  numbers them).
- On laptops whose NVIDIA GPU powers down when idle, reading its usage every
  1.5 seconds keeps it awake, which costs battery.

