# SPDX-License-Identifier: MIT OR Apache-2.0
#
# Arch / system-manager backend. The APP install is identical to modules/nixos.nix's — Flatpak
# install has no platform divergence to backend around — see that file's own header for why this
# stays a separate file rather than collapsing both flake outputs onto one path, and for the
# runtime package divergence.
#
# The `flatpak` runtime package still arrives via ./nixflat.nix's published `archPackages` option
# for the consumer's `nixarch.packages.pacman` (or equivalent) reconciler, because this backend
# has no pacman reconciler of its own to hand it to — the same "publish a package list, let the
# consumer wire it in" boundary nixbmc's own `archPackages` draws for itself.
#
# The polkit rule for non-local Flatpak updates (`nixflat.remoteUpdates`), by contrast, IS wired
# here as `/etc/polkit-1/rules.d/<ruleName>` with `replaceExisting = true` using the rule text
# rendered by ./nixflat.nix.
#
{ config, lib, ... }:
let
  cfg = config.nixflat;
in
{
  imports = [ ./install.nix ];

  config = lib.mkIf cfg.remoteUpdates.enable {
    environment.etc."polkit-1/rules.d/${cfg.remoteUpdates.ruleName}" = {
      text = cfg.remoteUpdates.ruleText;
      replaceExisting = true;
    };
  };
}
