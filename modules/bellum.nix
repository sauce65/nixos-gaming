# Bellum (Astarte Industries) — Wine prefix bootstrap.
# Uses umu-run + GE-Proton for prefix init and runtime, but plain Wine for
# the NSIS installer (pressure-vessel breaks the installer GUI/silent mode).
# GE-Proton bundles DXVK, VKD3D-Proton, and DXVK-NVAPI; no manual layering needed.
#
# Usage:
#   bellum-bootstrap ~/Games/bellum ~/Downloads/AstarteLauncher-amd64-installer.exe
#   bellum            # launch (or click "Bellum" in app menu)
{ config, lib, pkgs, ... }:
let
  cfg = config.programs.bellum;

  prefixDir = "$HOME/Games/bellum";
  launcherExe = "drive_c/users/steamuser/AppData/Local/Astarte Industries/Astarte Launcher/AstarteLauncher.exe";

  # Proton for both prefix init and the game. Pinned because GE-Proton11-14
  # hangs the GPU around map load (Xid 109 CTX SWITCH TIMEOUT + Xid 31 MMU
  # fault, five times in Nov 2026) and 11-12 runs clean. umu looks the name
  # up in ~/.local/share/Steam/compatibilitytools.d and never downloads a
  # named build, so this one must already be there. `PROTONPATH=GE-Proton
  # bellum` still runs the newest GE; once one survives a training-server
  # spawn, set this back to "GE-Proton".
  defaultProton = "GE-Proton11-12-x86_64";

  # Empty when reportedVideoMemoryMiB is unset, so the default wrapper is
  # unchanged. The caller's DXVK_CONFIG goes after ours because DXVK applies
  # entries in order, so whatever is set at launch wins.
  dxvkConfigExport = lib.optionalString (cfg.reportedVideoMemoryMiB != null) ''
    export DXVK_CONFIG="dxgi.maxDeviceMemory = ${toString cfg.reportedVideoMemoryMiB}''${DXVK_CONFIG:+; $DXVK_CONFIG}"
  '';

  bellum-bootstrap = pkgs.writeShellApplication {
    name = "bellum-bootstrap";
    runtimeInputs = with pkgs; [
      umu-launcher
      wineWow64Packages.staging
      winetricks
      cabextract
      coreutils
    ];
    text = ''
      set -euo pipefail

      WINEPREFIX="''${1:?Usage: bellum-bootstrap <prefix-path> <installer.exe>}"
      LAUNCHER_EXE="''${2:?Usage: bellum-bootstrap <prefix-path> <installer.exe>}"

      if [[ ! "$WINEPREFIX" = /* ]]; then
        echo "WINEPREFIX must be an absolute path" >&2; exit 1
      fi
      if [[ -e "$WINEPREFIX" ]]; then
        echo "WINEPREFIX already exists at $WINEPREFIX; delete it first to re-bootstrap" >&2; exit 1
      fi
      if [[ ! -f "$LAUNCHER_EXE" ]]; then
        echo "Installer not found: $LAUNCHER_EXE" >&2; exit 1
      fi

      mkdir -p "$WINEPREFIX"
      export WINEPREFIX WINEARCH="win64" GAMEID="bellum"
      export PROTONPATH="''${PROTONPATH:-${defaultProton}}"

      echo "==> Initializing prefix"
      umu-run wineboot -u

      echo "==> Installing VC++ 2022 runtime"
      umu-run winetricks --unattended vcrun2022

      echo "==> Configuring fullscreen + WM decoration overrides"
      umu-run winetricks grabfullscreen=y windowmanagerdecorated=n

      echo "==> Removing Mono (interferes with Astarte launcher)"
      umu-run winetricks --unattended remove_mono

      echo "==> Running Astarte launcher installer (silent, via Wine)"
      wine "$LAUNCHER_EXE" /S
      echo "==> Waiting for installer to finish..."
      wineserver --wait

      if [[ -f "$WINEPREFIX/${launcherExe}" ]]; then
        echo ""
        echo "Bootstrap complete. Launch with: bellum"
      else
        echo ""
        echo "WARNING: AstarteLauncher.exe not found at expected path." >&2
        echo "Searching prefix for installed files..." >&2
        find "$WINEPREFIX/drive_c" -iname "*astarte*" -o -iname "*bellum*" 2>/dev/null || true
        exit 1
      fi
    '';
  };

  # Sidekick that XDefineCursors an arrow onto the Astarte launcher window so
  # the mouse stays visible over it. See bellum-cursor-fix.py for why.
  bellum-cursor-fix = pkgs.writeShellApplication {
    name = "bellum-cursor-fix";
    runtimeInputs = [ (pkgs.python3.withPackages (ps: [ ps.xlib ])) ];
    text = ''
      exec python3 ${./bellum-cursor-fix.py} "$@"
    '';
  };

  bellum = pkgs.writeShellApplication {
    name = "bellum";
    runtimeInputs = with pkgs; [ umu-launcher bellum-cursor-fix ];
    text = ''
      WINEPREFIX="${prefixDir}"
      LAUNCHER="$WINEPREFIX/${launcherExe}"

      if [[ ! -d "$WINEPREFIX" ]]; then
        echo "Bellum prefix not found at $WINEPREFIX" >&2
        echo "Run bellum-bootstrap first." >&2
        exit 1
      fi
      if [[ ! -f "$LAUNCHER" ]]; then
        echo "Astarte launcher not found at $LAUNCHER" >&2
        echo "Re-run bellum-bootstrap to reinstall." >&2
        exit 1
      fi

      export WINEPREFIX GAMEID="bellum"
      export PROTONPATH="''${PROTONPATH:-${defaultProton}}"
      ${dxvkConfigExport}
      # Sidekick self-exits a few seconds after the launcher window goes away.
      bellum-cursor-fix astarte &

      # gamerun supplies WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS and all the
      # logging knobs via the gamelogs.games.bellum profile declared below.
      exec gamerun bellum "$@" -- umu-run "$LAUNCHER"
    '';
  };

  bellum-desktop = pkgs.makeDesktopItem {
    name = "bellum";
    desktopName = "Bellum";
    comment = "Astarte Industries tactical shooter";
    exec = "bellum";
    icon = "applications-games";
    terminal = false;
    categories = [ "Game" "ActionGame" ];
  };
in
{
  # Self-contained: bellum logs through the gamelogs harness (it declares
  # gamelogs.games.bellum below and the wrapper execs `gamerun`), so it brings
  # gamelogs with it rather than depending on the consumer's import order.
  imports = [ ./gamelogs.nix ];

  options.programs.bellum.reportedVideoMemoryMiB = lib.mkOption {
    type = lib.types.nullOr lib.types.ints.positive;
    default = null;
    example = 12288;
    description = ''
      Video memory, in MiB, that the game is told the GPU has (DXVK's
      `dxgi.maxDeviceMemory`). Bellum sizes part of its streaming memory from
      this figure and otherwise assumes the whole card is its own. NVIDIA's
      Linux driver can't move VRAM out to system RAM, so on a 16 GB card a map
      load can run it out: the picture freezes, or the game quits with "Out of
      video memory". The game plans by this number; it is not a hard limit. A
      DXVK_CONFIG set at launch still overrides it. `null` reports the card's
      real size.
    '';
  };

  config = {
    environment.systemPackages = [
      bellum-bootstrap
      bellum
      bellum-desktop
      pkgs.umu-launcher
      pkgs.wineWow64Packages.staging
      pkgs.winetricks
      pkgs.cabextract
    ];

    # gamelogs harness — declarative log-capture profile. The bellum wrapper
    # `exec gamerun bellum -- umu-run "$LAUNCHER"`s through this; gamerun
    # mirrors the internal log files into the run dir and sets the env knobs.
    gamelogs.games.bellum = {
      wrapperOf = "umu-run";
      engine = "ue5";
      # EAC/EOS-protected competitive shooter: block gamerun from injecting
      # obs-vkcapture/MangoHud Vulkan layers (--record/--bench) that the anti-cheat
      # can flag as tampering. Record via OBS PipeWire compositor capture instead.
      antiCheat = true;
      internalPaths = [
        # UE5 game log + auto-rotated backups.
        "$WINEPREFIX/drive_c/users/steamuser/AppData/Local/Project_Bellum/Saved/Logs/Project_Bellum.log"
        # Astarte launcher logs.
        "$WINEPREFIX/drive_c/users/steamuser/AppData/Roaming/Astarte Industries/Astarte Launcher/logs/out.log"
        "$WINEPREFIX/drive_c/users/steamuser/AppData/Roaming/Astarte Industries/Astarte Launcher/logs/error.log"
        # Bootstrap winetricks log (one-shot, but cheap to mirror).
        "$WINEPREFIX/winetricks.log"
      ];
      crashBundleDirs = [
        # UE5 writes a per-incident UECC-Windows-* dir here on every fatal
        # error, containing CrashContext.runtime-xml + UEMinidump.dmp + a
        # frozen Project_Bellum.log snapshot. gamerun mirrors any bundle
        # whose mtime falls inside the run window.
        "$WINEPREFIX/drive_c/users/steamuser/AppData/Local/Project_Bellum/Saved/Crashes"
      ];
      extraEnv = {
        # WebView2 SIGSYS workaround. The --service-sandbox-type=service flag
        # Chromium 147+ adds to utility subprocesses (e.g. storage.mojom.StorageService)
        # overrides --disable-seccomp-filter-sandbox alone, re-installing the BPF
        # filter that traps wine64-preloader's arch_prctl(ARCH_SET_FS) at _start+38.
        # --no-sandbox disables all sandbox layers globally; we keep the seccomp
        # flag alongside as defense-in-depth.
        WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = "--no-sandbox --disable-seccomp-filter-sandbox";
        # Force wine off the futex-based fsync backend onto eventfd-based
        # esync. fsync's fsync_free_shm_idx hit a shm-index double-free from
        # a raced get_cached_object cache lookup ~2h into a session, killing
        # wineserver and freezing both the launcher and the game (entire
        # prefix's NT kernel was gone, so every futex wait stranded). esync
        # implements the same Windows primitives with no known equivalent
        # race. Cost is one eventfd per kernel object — negligible at our
        # ulimit, sub-1% frame-time impact in practice.
        PROTON_NO_FSYNC = "1";
        # Wine logging off. Since EAC's 2026-11 linux64 module, the gamelogs
        # default WINEDEBUG=+module crashes the game before its first frame:
        # the module calls LdrRegisterDllNotification from inside a unix-side
        # syscall, and that TRACE re-enters __wine_unix_call_dispatcher on the
        # same kernel stack (SEGV in __wine_syscall_dispatcher). `--debug`
        # forces +module back on and crashes the same way.
        WINEDEBUG = "-all";
      };
    };
  };
}
