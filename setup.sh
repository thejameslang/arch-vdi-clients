#!/bin/bash
# One-shot setup for Citrix Workspace and Omnissa Horizon on Arch / Omarchy.
#
# Builds in a temporary directory under /tmp (cleaned up automatically),
# installs via pacman, protects icaclient with IgnorePkg, disables Omnissa
# telemetry, installs Bubblewrap home isolation (sandbox/vdi-sandbox), and
# applies fractional display scaling (omarchy/vdi-scaling) when needed.
#
# Usage:
#   ./setup.sh [options]
#
# Options:
#   --citrix-only         Install only Citrix Workspace
#   --horizon-only        Install only Omnissa Horizon
#   --no-sandbox          Skip Bubblewrap isolation (sandbox/vdi-sandbox)
#   --no-scaling          Skip fractional scaling check (omarchy/vdi-scaling)
#   --scale SCALE         Force a specific fractional scale (e.g. 1.5)
#   --no-sync             Skip initial 'omarchy update' (or 'sudo pacman -Syu')
#   --keep-pkgs DIR       Save built .pkg.tar.* files to DIR (for other laptops)
#   --from-pkgs DIR       Install pre-built .pkg.tar.* files from DIR (skip build)
#   --dry-run             Show what would run without making any changes
#   -y, --yes             Skip interactive AUR PKGBUILD review prompt
#   -h, --help            Show this help
set -euo pipefail

REPO_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

DO_CITRIX=1
DO_HORIZON=1
DO_SANDBOX=1
DO_SCALING=1
DO_SYNC=1
DRY_RUN=0
ASSUME_YES=0
FORCE_SCALE=""
KEEP_PKGS=""
FROM_PKGS=""

usage() {
  sed -n '2,/^set -/p' "$0" | sed '$d; s/^# \{0,1\}//'
}

die() {
  echo "setup.sh: $*" >&2
  exit 1
}

step() {
  printf '\n==> %s\n' "$*"
}

run_cmd() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
    return 0
  fi
  "$@"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --citrix-only) DO_CITRIX=1; DO_HORIZON=0 ;;
    --horizon-only) DO_CITRIX=0; DO_HORIZON=1 ;;
    --no-citrix) DO_CITRIX=0 ;;
    --no-horizon) DO_HORIZON=0 ;;
    --no-sandbox) DO_SANDBOX=0 ;;
    --no-scaling) DO_SCALING=0 ;;
    --scale)
      [ $# -ge 2 ] || die "--scale requires a value (e.g. --scale 1.5)"
      FORCE_SCALE="$2"
      DO_SCALING=1
      shift
      ;;
    --no-sync) DO_SYNC=0 ;;
    --keep-pkgs)
      [ $# -ge 2 ] || die "--keep-pkgs requires a directory path"
      KEEP_PKGS="$2"
      shift
      ;;
    --from-pkgs)
      [ $# -ge 2 ] || die "--from-pkgs requires a directory path"
      FROM_PKGS="$2"
      shift
      ;;
    --dry-run) DRY_RUN=1 ;;
    -y|--yes) ASSUME_YES=1 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option '$1' (try --help)" ;;
  esac
  shift
done

if [ "$DO_CITRIX" -eq 0 ] && [ "$DO_HORIZON" -eq 0 ]; then
  die "nothing to install (both Citrix and Horizon disabled)"
fi

if [ -n "$FORCE_SCALE" ]; then
  if ! [[ "$FORCE_SCALE" =~ ^[0-9]+(\.[0-9]+)?$ ]] || ! awk -v s="$FORCE_SCALE" 'BEGIN { exit !(s + 0 > 0) }'; then
    die "invalid scale: '$FORCE_SCALE'"
  fi
fi

if [ -n "$FROM_PKGS" ] && [ -n "$KEEP_PKGS" ]; then
  die "--from-pkgs and --keep-pkgs cannot be used together"
fi

if [ -n "$FROM_PKGS" ] && [ ! -d "$FROM_PKGS" ]; then
  die "--from-pkgs directory not found: $FROM_PKGS"
fi

if [ "$EUID" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
  die "do not run as root; makepkg must run unprivileged (sudo is used only where needed)"
fi

for cmd in pacman sudo; do
  command -v "$cmd" >/dev/null || die "required command not found: $cmd"
done
if [ -z "$FROM_PKGS" ]; then
  for cmd in makepkg git; do
    command -v "$cmd" >/dev/null || die "required command not found: $cmd"
  done
fi

WORK_DIR=""
cleanup() {
  if [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
    rm -rf -- "$WORK_DIR"
  fi
}
trap cleanup EXIT

if [ -z "$FROM_PKGS" ] && [ "$DRY_RUN" -eq 0 ]; then
  WORK_DIR=$(mktemp -d /tmp/arch-vdi-setup.XXXXXX)
fi

if [ -n "$KEEP_PKGS" ]; then
  run_cmd mkdir -p -- "$KEEP_PKGS"
fi

# Find the newest matching built package (excluding .sig and -debug packages).
find_pkg() {
  local dir="$1" prefix="$2"
  shopt -s nullglob
  local candidates=() f
  for f in "$dir"/"$prefix"-[0-9]*.pkg.tar*; do
    case "$f" in
      *.sig|*-debug-*) continue ;;
    esac
    candidates+=("$f")
  done
  if [ ${#candidates[@]} -eq 0 ]; then
    return 1
  fi
  ls -1t -- "${candidates[@]}" | head -n 1
}

detect_fractional_scale() {
  command -v hyprctl >/dev/null || return 1
  local raw
  raw=$(hyprctl monitors 2>/dev/null | awk '/^\tscale:/ {print $2; exit}') || return 1
  [[ "$raw" =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
  # Only return a scale if it has a non-zero fractional part (e.g. 1.5, 1.25).
  if awk -v s="$raw" 'BEGIN { exit !(s > 0 && s != int(s)) }'; then
    printf '%s\n' "$raw"
    return 0
  fi
  return 1
}

install_citrix() {
  step "Citrix Workspace (icaclient)"
  local pkg=""

  if [ -n "$FROM_PKGS" ]; then
    pkg=$(find_pkg "$FROM_PKGS" "icaclient") || die "no icaclient-*.pkg.tar.* found in $FROM_PKGS"
    echo "Installing pre-built package: $pkg"
    run_cmd sudo pacman -U -- "$pkg"
  else
    local build_dir="${WORK_DIR:-/tmp/arch-vdi-setup.XXXXXX}/citrix"
    run_cmd cp -a -- "$REPO_DIR/citrix/icaclient" "$build_dir"
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "[dry-run] (cd $build_dir && makepkg -s)"
      echo "[dry-run] sudo pacman -U $build_dir/icaclient-*.pkg.tar.*"
      if [ -n "$KEEP_PKGS" ]; then
        echo "[dry-run] cp $build_dir/icaclient-*.pkg.tar.* $KEEP_PKGS/"
      fi
      echo "[dry-run] rm -rf $build_dir"
    else
      (
        cd "$build_dir"
        makepkg -s
      )
      pkg=$(find_pkg "$build_dir" "icaclient") || die "makepkg succeeded but no icaclient package was found"
      if [ -n "$KEEP_PKGS" ]; then
        cp -f -- "$pkg" "$KEEP_PKGS/"
        echo "Saved package: $KEEP_PKGS/$(basename -- "$pkg")"
      fi
      sudo pacman -U -- "$pkg"
      # Free /tmp tmpfs space before building Horizon.
      rm -rf -- "$build_dir"
    fi
  fi

  # Protect custom icaclient build from AUR helpers (yay/paru).
  if pacman-conf IgnorePkg 2>/dev/null | grep -qx 'icaclient'; then
    echo "IgnorePkg already includes icaclient."
  else
    echo "Adding 'IgnorePkg = icaclient' to /etc/pacman.conf"
    run_cmd sudo sed -i '/^\[options\]/a IgnorePkg = icaclient' /etc/pacman.conf
  fi

  # Seed ~/.ICAClient only when not using vdi-sandbox (which seeds its own sandbox home).
  if [ "$DO_SANDBOX" -eq 0 ]; then
    echo "Seeding ~/.ICAClient/ region configs (no-clobber)"
    run_cmd mkdir -p "$HOME/.ICAClient/cache"
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "[dry-run] cp -n /opt/Citrix/ICAClient/config/{All_Regions,Trusted_Region,Unknown_Region,canonicalization,regions}.ini $HOME/.ICAClient/"
    elif [ -d /opt/Citrix/ICAClient/config ]; then
      local ini
      for ini in All_Regions.ini Trusted_Region.ini Unknown_Region.ini canonicalization.ini regions.ini; do
        if [ -f "/opt/Citrix/ICAClient/config/$ini" ] && [ ! -e "$HOME/.ICAClient/$ini" ]; then
          cp -n -- "/opt/Citrix/ICAClient/config/$ini" "$HOME/.ICAClient/$ini"
        fi
      done
    fi
  fi
}

install_horizon() {
  step "Omnissa Horizon Client (omnissa-horizon-client)"
  local pkg=""

  if [ -n "$FROM_PKGS" ]; then
    pkg=$(find_pkg "$FROM_PKGS" "omnissa-horizon-client") || die "no main omnissa-horizon-client-[0-9]*.pkg.tar.* found in $FROM_PKGS"
    echo "Installing pre-built package: $pkg"
    run_cmd sudo pacman -U -- "$pkg"
  else
    local build_dir="${WORK_DIR:-/tmp/arch-vdi-setup.XXXXXX}/horizon"
    run_cmd git clone https://aur.archlinux.org/omnissa-horizon-client.git "$build_dir"

    if [ "$DRY_RUN" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ] && [ -t 0 ]; then
      while true; do
        printf 'AUR omnissa-horizon-client cloned. [v]iew PKGBUILD, [c]ontinue build, [s]kip Horizon? [v/c/s]: '
        read -r ans
        case "$ans" in
          v|V) "${PAGER:-less}" "$build_dir/PKGBUILD" ;;
          c|C|"") break ;;
          s|S)
            echo "Skipping Omnissa Horizon."
            rm -rf -- "$build_dir"
            DO_HORIZON=0
            return 0
            ;;
          *) echo "Please answer v, c, or s." ;;
        esac
      done
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
      echo "[dry-run] (cd $build_dir && makepkg -s)"
      echo "[dry-run] sudo pacman -U $build_dir/omnissa-horizon-client-[0-9]*.pkg.tar.*"
      if [ -n "$KEEP_PKGS" ]; then
        echo "[dry-run] cp $build_dir/omnissa-horizon-client-[0-9]*.pkg.tar.* $KEEP_PKGS/"
      fi
      echo "[dry-run] rm -rf $build_dir"
    else
      (
        cd "$build_dir"
        makepkg -s
      )
      pkg=$(find_pkg "$build_dir" "omnissa-horizon-client") || die "makepkg succeeded but no main omnissa-horizon-client package was found"
      if [ -n "$KEEP_PKGS" ]; then
        cp -f -- "$pkg" "$KEEP_PKGS/"
        echo "Saved package: $KEEP_PKGS/$(basename -- "$pkg")"
      fi
      # Install ONLY the main package (excludes -usb, -scanner-client, -html5mmr, etc.).
      sudo pacman -U -- "$pkg"
      rm -rf -- "$build_dir"
    fi
  fi

  # Disable telemetry before first launch.
  local cfg="/etc/omnissa/horizon-mandatory-config"
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] sudo install -d -m755 /etc/omnissa"
    echo "[dry-run] ensure 'view.enableDataSharing = \"FALSE\"' in $cfg"
  else
    sudo install -d -m755 /etc/omnissa
    if [ -f "$cfg" ] && grep -qE '^[[:space:]]*view\.enableDataSharing[[:space:]]*=' "$cfg"; then
      sudo sed -i -E 's|^[[:space:]]*view\.enableDataSharing[[:space:]]*=.*|view.enableDataSharing = "FALSE"|' "$cfg"
    else
      printf 'view.enableDataSharing = "FALSE"\n' | sudo tee -a "$cfg" >/dev/null
    fi
    sudo chmod 644 "$cfg"
    echo "Telemetry disabled in $cfg"
  fi
}

IS_OMARCHY=0
if command -v omarchy >/dev/null 2>&1; then
  IS_OMARCHY=1
fi

install_sandbox() {
  step "Bubblewrap home isolation (sandbox/vdi-sandbox)"
  local missing_pkgs=()
  command -v bwrap >/dev/null || missing_pkgs+=(bubblewrap)
  command -v xdg-dbus-proxy >/dev/null || missing_pkgs+=(xdg-dbus-proxy)
  if [ ${#missing_pkgs[@]} -gt 0 ]; then
    echo "Installing ${missing_pkgs[*]}..."
    if [ "$IS_OMARCHY" -eq 1 ]; then
      run_cmd omarchy pkg add "${missing_pkgs[@]}"
    else
      run_cmd sudo pacman -S --needed "${missing_pkgs[@]}"
    fi
  fi
  local target="all"
  if [ "$DO_CITRIX" -eq 1 ] && [ "$DO_HORIZON" -eq 0 ]; then
    target="citrix"
  elif [ "$DO_CITRIX" -eq 0 ] && [ "$DO_HORIZON" -eq 1 ]; then
    target="horizon"
  fi
  run_cmd "$REPO_DIR/sandbox/vdi-sandbox" install "$target"
}

install_scaling() {
  step "Fractional display scaling (omarchy/vdi-scaling)"
  local scale="$FORCE_SCALE"
  if [ -z "$scale" ]; then
    if scale=$(detect_fractional_scale); then
      echo "Detected fractional Hyprland monitor scale: $scale"
    else
      echo "No fractional Hyprland monitor scale detected (integer scale or not on Hyprland); skipping vdi-scaling."
      return 0
    fi
  fi
  run_cmd "$REPO_DIR/omarchy/vdi-scaling" "$scale"
}

verify_setup() {
  step "Quick verification"
  [ "$DRY_RUN" -eq 1 ] && { echo "[dry-run] would check installed packages, IgnorePkg, telemetry, and view-localhost"; return 0; }

  if [ "$DO_CITRIX" -eq 1 ]; then
    pacman -Q icaclient || true
    printf 'IgnorePkg: %s\n' "$(pacman-conf IgnorePkg 2>/dev/null | tr '\n' ' ')"
    if [ -f /opt/Citrix/ICAClient/config/module.ini ]; then
      grep -E '^(EnableCeip|DisableHeartBeat)=' /opt/Citrix/ICAClient/config/module.ini || true
    fi
  fi
  if [ "$DO_HORIZON" -eq 1 ]; then
    pacman -Q omnissa-horizon-client || true
    if command -v getent >/dev/null; then
      printf 'view-localhost: %s\n' "$(getent hosts view-localhost 2>/dev/null || echo 'not resolved (check systemd-resolved)')"
    fi
    if [ -f /etc/omnissa/horizon-mandatory-config ]; then
      grep -E 'enableDataSharing' /etc/omnissa/horizon-mandatory-config || true
    fi
  fi
  echo
  echo "Done. If either client was already running, quit it completely before launching:"
  if [ "$DO_CITRIX" -eq 1 ]; then
    echo "  pkill -f '^/opt/Citrix/ICAClient/'"
  fi
  if [ "$DO_HORIZON" -eq 1 ]; then
    echo "  Quit Omnissa Horizon from the system tray (or pkill -x horizon-client)"
  fi
}

# --- Main ---
if [ "$DO_SYNC" -eq 1 ]; then
  if [ "$IS_OMARCHY" -eq 1 ]; then
    step "Updating Omarchy and system packages (omarchy update)"
    if [ "$ASSUME_YES" -eq 1 ]; then
      run_cmd omarchy update -y
    else
      run_cmd omarchy update
    fi
  else
    step "Syncing system packages (pacman -Syu)"
    run_cmd sudo pacman -Syu
  fi
fi

if [ "$DO_CITRIX" -eq 1 ]; then
  install_citrix
fi

if [ "$DO_HORIZON" -eq 1 ]; then
  install_horizon
fi

if [ "$DO_CITRIX" -eq 0 ] && [ "$DO_HORIZON" -eq 0 ]; then
  echo "Nothing installed; skipping post-install steps."
  exit 0
fi

if [ "$DO_SANDBOX" -eq 1 ]; then
  install_sandbox
fi

if [ "$DO_SCALING" -eq 1 ]; then
  install_scaling
fi

verify_setup
