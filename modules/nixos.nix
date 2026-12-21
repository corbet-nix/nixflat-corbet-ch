# SPDX-License-Identifier: MIT OR Apache-2.0
#
# NixOS backend. The APP install itself is byte-identical to modules/arch.nix — Flatpak install
# has no platform divergence, unlike nixmsg/nixoffice's repo/AUR channels, which genuinely need a
# per-platform package name — but the RUNTIME package now does diverge, which is exactly the
# future need this file was kept separate from arch.nix to leave room for (see this file's own
# history: it used to be a bare `imports`, identical to arch.nix, with this comment naming
# `services.flatpak` as the not-yet-made decision).
#
# `services.flatpak.enable`, NOT `environment.systemPackages = [ pkgs.flatpak ]`. This is an
# upstream nixpkgs module (nixos/modules/services/desktops/flatpak.nix), and it is the package
# AND the D-Bus/systemd registration in one step — `cfg.package` lands in
# `environment.systemPackages` as a side effect of enabling it, so there is no second line to add
# for the package itself. The asymmetry with modules/arch.nix's plain pacman name is the same one
# nixdesktop's `portals` role draws between its own two planes: on Arch, installing the package IS
# enabling it; on NixOS, a package alone can be present and still not registered with anything.
#
# GATED ON THE SAME SIGNAL AS EVERYTHING ELSE HERE: `resolvedApps != [ ]`, computed once in
# ./nixflat.nix and re-read here rather than re-derived, so a consumer who imports this flake but
# declares no apps gains nothing extra — this plane's exact counterpart to ./nixflat.nix's own
# `archPackages` for the Arch/system-manager plane.
#
# The polkit rule for non-local Flatpak updates (`nixflat.remoteUpdates`), by contrast, is gated
# ONLY on `remoteUpdates.enable`. The runtime *service* above stays gated on `resolvedApps`,
# because enabling `services.flatpak` with no declared apps would converge nothing; the polkit
# rule is wanted even on a host that declares no apps for the installer to converge, because
# `flatpak update` from a remote session is wanted there too. This is the NixOS counterpart to
# modules/arch.nix's `environment.etc` wiring: the same rendered text (`cfg.remoteUpdates.ruleText`)
# contributed here via upstream `security.polkit.extraConfig`.
{ config, lib, ... }:
let
  cfg = config.nixflat;
in
{
  imports = [ ./install.nix ];

  config = lib.mkMerge [
    (lib.mkIf (cfg.resolvedApps != [ ]) {
      services.flatpak.enable = true;
    })
    (lib.mkIf cfg.remoteUpdates.enable {
      security.polkit.extraConfig = cfg.remoteUpdates.ruleText;
    })
  ];
}
