# arch-vdi-clients

Notes and package recipes for installing two VDI clients on Arch-based distros
(set up on CachyOS, Nov 2026):

| Client | Source | Customised? |
|---|---|---|
| Omnissa Horizon Client | AUR `omnissa-horizon-client` | No, used as-is. Telemetry is turned off by config, plus an optional per-user launcher fix for dark KDE themes. See [horizon/](horizon/) |
| Citrix Workspace app | AUR `icaclient` | **Yes**. The recipe is in [citrix/icaclient/](citrix/icaclient/) |

Everything gets built in a temporary directory under `/tmp`, so nothing is left in
your home folder. The packages are installed with pacman and can be removed with
`pacman -R` (optional per-user launchers/configs from `vdi-sandbox`, `vdi-scaling`,
`horizon-light`, `/etc/omnissa/horizon-mandatory-config`, `IgnorePkg`, or an
enabled `ctxusbd.service` are cleaned up separately).

For keeping both clients out of your real `$HOME` (including Omnissa's
`~/omnissa-<user>` folder and Citrix's `~/.ICAClient`), see
[Bubblewrap isolation](#bubblewrap-isolation-both-clients). On Omarchy with a
fractional monitor scale, also see
[Omarchy: display scaling](#omarchy-display-scaling-both-clients).

If you use Claude Code, open it in this repo and ask it to set up the clients.
[CLAUDE.md](CLAUDE.md) has the step-by-step instructions it follows.

## Quick setup (one-shot script)

On a fresh Omarchy / Arch laptop, [`setup.sh`](setup.sh) runs the full install in
one go — updating the system (`omarchy update` on Omarchy, `pacman -Syu` on plain
Arch/CachyOS), building both clients in `/tmp`, adding
`IgnorePkg = icaclient`, disabling Omnissa telemetry, enabling Bubblewrap
isolation (`sandbox/vdi-sandbox`), and applying `omarchy/vdi-scaling` only if
Hyprland reports a fractional monitor scale:

```sh
./setup.sh --dry-run    # preview what will run
./setup.sh              # full setup (prompts to inspect Horizon's AUR PKGBUILD)
```

Setting up multiple laptops? Build once and reuse the `.pkg.tar.zst` files:

```sh
# Laptop 1: build, install, and save the packages
./setup.sh --keep-pkgs ./built-pkgs

# Laptops 2–4: copy ./built-pkgs over and install without rebuilding
./setup.sh --from-pkgs ./built-pkgs
```

Run `./setup.sh --help` for flags (`--citrix-only`, `--horizon-only`,
`--no-sandbox`, `--no-scaling`, `--scale 1.5`, `--no-sync`, `--yes`).

## Citrix: what's customised

Starting from the AUR `icaclient` package (base commit `77eafb5`, 26.04.10.1):

1. **Version bump to 26.11.0.103.** Uses Citrix's version-pinned download page
   (`_dl_url`) and the SHA-256 that **Citrix publishes** on that page.
2. **NetScaler Gateway Endpoint Analysis (EPA)**, installed to
   `/opt/Citrix/Browser-EPA`. It's what runs when a gateway asks for a device check
   (`nsgcepa://` links).
   - Arch's gpgme 2.x has a different library name than the one EPA expects. All
     the gpgme functions EPA uses exist in it with matching version tags, so EPA
     reaches it through a private compatibility link and a `/usr/bin/nsgcepa`
     wrapper. Nothing goes into `/usr/lib` or `/usr/local`.
   - The EPA binaries are unmodified. Their SHA-256s match `epaHash` and
     `epalibHash` in Citrix's `version.json`.
   - Not installed: Citrix's `startnsgcepa.sh`. It runs as root and launches EPA
     inside every logged-in user's session, and the browser or app starts EPA
     when needed anyway. Also not done: the world-writable (766) desktop file
     Citrix uses; ours is mode 644.
3. **URL and file handlers** that Citrix's own installer registers: `receiver://`,
   `citrixauthwebviewdone://`, `ctxlinuxamloauth://`, `ctxaadsso://`,
   `citrixweb://`, `citrixapp://`, `.cr` store files, plus the `.ica`/`.cr` MIME
   definitions. These make the web portal's "detect Workspace" step work, along
   with the in-app sign-in.
4. **Depends on `webkit2gtk-4.1` and `openssl-3`** (both in Arch's official
   repos). Version 26.08's app window ("selfservice") needs `webkit2gtk-4.1` (the
   old `webkit2gtk`/`libsoup` optional dependencies are gone), and `openssl-3`
   provides `libssl.so.3` now that `core/openssl` has moved to OpenSSL 4.x.
5. **systemd units** (`ctxcwalogd.service`, `ctxusbd.service`) are installed with
   mode 644 instead of 755. Their runtime folders under `/run` are managed with
   `RuntimeDirectory=` (`RuntimeDirectoryMode=0755`) instead of `mkdir`/`rm -rf`
   on `/var/run`. `ctxusbd` orders after `systemd-udevd.service` (Arch's real udev
   unit name) and `ctxcwalogd.service` (matching `Requires=`).
6. **Runs Citrix on X11 (XWayland) and fixes launcher arg handling.** Every Citrix
   launcher, URL/file handler and wrapper script sets `GDK_BACKEND=x11`. Citrix's
   sign-in helpers call X11 directly, and with GTK on Wayland `PrimaryAuthManager`
   segfaults (jumps to address 0) as soon as the sign-in window opens, so adding a
   store fails. Seen on Omarchy/Hyprland, which sets `GDK_BACKEND=wayland,x11,*`
   for the whole session. The helpers it starts (`AuthManagerDaemon`,
   `PrimaryAuthManager`) inherit the setting. Nothing outside Citrix changes.
   `citrix-wfica.desktop` passes `%f` to `wfica.sh`, and `wfica.sh`/`wfica_assoc.sh`
   handle zero-argument launches safely. After installing, quit Citrix completely
   once, because helpers that are still running keep their old setting.

7. **Disables Citrix Shield connection leasing** (`ConnectionLeasingEnabled=false`,
   `LeaseLaunchEnabledForSTAError=false` in `AuthManConfig.xml`). Shield writes
   a multi-line PEM RSA private key (`com.citrix.shield.secret`) into
   `gnome-keyring`, which triggers a `gnome-keyring` bug that corrupts plaintext
   (passwordless) default keyrings such as Omarchy's.

`citrix/local-changes.patch` holds the same changes as git patches (excluding
`.SRCINFO`, which is regenerated via `makepkg --printsrcinfo`), to re-apply on
top of a newer AUR version.

The usual Citrix telemetry settings come from the AUR package (`EnableCeip=Disable`,
`DisableHeartBeat=True` in `/opt/Citrix/ICAClient/config/module.ini`).

## Keep AUR helpers from replacing it

`icaclient` also exists in the AUR. An AUR helper such as `paru` or `yay` would see
its version there as an update and replace this build, which would drop EPA and the
handlers. To stop that, add `icaclient` to `IgnorePkg` in `/etc/pacman.conf`.
`IgnorePkg` lines add up, so a new line under `[options]` is fine even if one
already exists:

```sh
sudo sed -i '/^\[options\]/a IgnorePkg = icaclient' /etc/pacman.conf
pacman-conf IgnorePkg    # should list icaclient
```

Installing this build with `sudo pacman -U …` then asks
`icaclient is in IgnorePkg/IgnoreGroup. Install anyway?`. Answer **Y**. Updates
now only happen when you rebuild from this repo.

## After installing Citrix

Each user needs:

```sh
mkdir -p ~/.ICAClient/cache
cp -n /opt/Citrix/ICAClient/config/{All_Regions,Trusted_Region,Unknown_Region,canonicalization,regions}.ini ~/.ICAClient/
```

(If you use `sandbox/vdi-sandbox`, it seeds `$SANDBOX_HOME/.ICAClient/`
automatically on launch, so you don't need to create `~/.ICAClient` in your real
home folder.)

pacman prints that reminder on every install **and upgrade**. You only need to do it
once.

The first `.ica` file you open shows Citrix's license agreement. After you accept,
sessions start normally.

### USB redirection (optional)

Passing local USB devices into a Citrix session needs the USB service, which isn't
enabled by default:

```sh
sudo systemctl enable --now ctxusbd
```

It pulls in `ctxcwalogd` (the log writer) automatically. Not tested on this setup
yet.

## Bubblewrap isolation (both clients)

Both VDI clients are proprietary binaries that write folders directly into `$HOME`
(Omnissa creates `~/.omnissa` and `~/omnissa-<user>`; Citrix creates `~/.ICAClient`).
[`sandbox/vdi-sandbox`](sandbox/vdi-sandbox) runs either or both clients inside
Bubblewrap (`bwrap`) with a read-only `/` and a per-client fake `$HOME` under
`~/.local/share/vdi-sandbox/{citrix,horizon}`:

```sh
sandbox/vdi-sandbox install            # wrap installed Citrix & Horizon launchers
# or: sandbox/vdi-sandbox install horizon
# or: sandbox/vdi-sandbox install citrix
pkill -f '^/opt/Citrix/ICAClient/'     # quit running Citrix helpers so they restart sandboxed
```

Because `bwrap` bind-mounts the sandbox directory directly over `$HOME` inside the
client's mount namespace, it catches both `$HOME` lookups and `getpwuid()`
(`/etc/passwd`) lookups — keeping your real `~` clean and isolating both clients
from personal files (`~/.ssh`, browser profiles, documents).

How it works:
- Installs `~/.local/bin/vdi-sandbox` and writes per-user launcher overrides to
  `~/.local/share/applications/` (`citrix-*.desktop`, `nsgcepa.desktop`,
  `horizon.client.desktop`), without touching `/usr/share/applications/`.
- Shares `/tmp` and `$XDG_RUNTIME_DIR` (XWayland, Wayland, PipeWire) and `/dev`
  (GPU/VA-API, audio, webcam), and leaves PID/network namespaces shared so
  Citrix's background helpers and NetScaler EPA continue to work.
- Masks `$XDG_RUNTIME_DIR/keyring`, unsets `GNOME_KEYRING_CONTROL`, and filters
  the D-Bus session bus through `xdg-dbus-proxy` so sandboxed clients cannot read
  or corrupt the host's `gnome-keyring` (`org.freedesktop.secrets`,
  `org.gnome.keyring`, `org.freedesktop.portal.Secret`) or reach `systemd1`,
  while desktop notifications and `OpenURI` portals still work. (Fails closed by
  disabling session D-Bus if `xdg-dbus-proxy` is unavailable.)
- Automatically `--ro-bind`s single file arguments under `$HOME` (so opening a
  downloaded `.ica` or `.cr` file from `~/Downloads` works without exposing the
  rest of `~/Downloads`) and seeds Citrix's `.ICAClient` region `.ini` files inside
  the sandbox home.
- Optional extra folders (for example for client drive redirection or file upload)
  can be listed one per line in `~/.config/vdi-sandbox/<client>.binds` (append
  `:ro` for read-only) or passed via `VDI_SANDBOX_BINDS`.
- Composes cleanly with [`omarchy/vdi-scaling`](omarchy/vdi-scaling) in either
  order. Re-run `vdi-sandbox install` after a Citrix or Horizon upgrade to pick up
  upstream launcher changes. Undo with `sandbox/vdi-sandbox --remove` (sandbox data
  under `~/.local/share/vdi-sandbox/` is preserved until you remove it manually).

Notes:
- Subscribed Citrix desktop launchers (`Citrix_*.desktop`) created by `selfservice`
  stay inside the sandbox home rather than `~/.local/share/applications`; start
  sessions from Citrix Workspace or your browser portal instead.
- Browser-initiated sign-in (`vmware-view://`, `nsgcepa://`, `receiver://`, `.ica`)
  works normally; if a client tries to spawn your browser from *inside* the sandbox
  for external OAuth, it won't see your host browser profile.

## Omarchy: display scaling (both clients)

With a fractional monitor scale (for example 1.5 on a 1920×1200 laptop panel), both
clients come out at the wrong size, and a scale set inside the remote Windows
desktop resets to 100% at the next logon.

Why: both clients are X11/GTK apps. Omarchy runs X11 apps unscaled
(`xwayland:force_zero_scaling = true`) and derives `GDK_SCALE` from your monitor
settings (`monitors.lua` / `monitor-settings.lua`, defaulting to `2` on HiDPI/fractional
scales). Both clients also send the
local DPI to the remote desktop at every logon (Citrix "DPI matching", Horizon "DPI
Synchronization", which is set by policy on the remote side), so Windows ends up at
200% with `GDK_SCALE=2`, or at 100% with `GDK_SCALE=1`. `GDK_SCALE` only accepts
whole numbers.

The fix is `GDK_SCALE=1 GDK_DPI_SCALE=<monitor scale>`. The clients then report
the matching DPI (144 for 1.5), and the remote desktop comes up at 150% and stays
there. Their own windows (sign-in, toolbars) also match the rest of the desktop.
[`omarchy/vdi-scaling`](omarchy/vdi-scaling) sets this up for your user, using the
scale of the first Hyprland monitor or the one you pass:

```sh
omarchy/vdi-scaling          # or: omarchy/vdi-scaling 1.5
pkill -f '^/opt/Citrix/ICAClient/'   # quit running Citrix helpers so they pick it up
```

It writes per-user copies of the Citrix (`citrix-*.desktop`, `nsgcepa.desktop`)
and Horizon launchers to `~/.local/share/applications`, with the scale settings
added to each `Exec=` line, and also edits any `Citrix_*.desktop` launchers Citrix
generates there for subscribed desktops. Package files aren't touched. Each run
rebuilds from `/usr/share/applications` while preserving any active `vdi-sandbox`
or `horizon-light` wrapper, so re-running after a package upgrade picks up upstream
launcher changes. `omarchy/vdi-scaling --remove` undoes it cleanly.

Run it again:
- after a Citrix or Horizon upgrade, since the copies don't pick up upstream
  launcher changes
- after changing your monitor scale
- if a subscribed Citrix desktop goes back to the wrong scale. Citrix rewrites
  those launchers when it refreshes the store, which drops the settings.

Starting a client from a terminal skips the launchers, so prefix the command with
the same `env` settings. Tested on Omarchy at scale 1.5 on 23 Nov 2026, with Citrix
26.08.0.225 and Horizon 2609-1 installed: the remote desktops came up at the
right size. The launchers had been edited by hand with the same settings; the
script was then checked to produce identical files.

## License

The package recipe in `citrix/icaclient/` comes from the AUR and is 0BSD (see its
`LICENSE`). Citrix and Omnissa software is downloaded from the vendors at build
time and is under their own licenses. None of it is in this repo.
