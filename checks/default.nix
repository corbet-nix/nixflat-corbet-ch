# SPDX-License-Identifier: MIT OR Apache-2.0
# checks/default.nix
#
# EVAL-TIME checks for modules/nixflat.nix's dedup/conflict logic, modules/install.nix's
# rendering of it, and (since the `flatpak` runtime package became this repo's job too) the two
# plane-specific backends that carry it — the same `lib.evalModules` + stubbed option-surface
# technique nixmsg's own checks/default.nix uses (see that file's own header): no real
# NixOS/system-manager evaluation, because what is under test is only what these files RENDER (an
# option value, a systemd unit script, an assertions list), never whether `flatpak` on a real host
# actually converges.
#
# THE BUG THIS SUITE EXISTS TO CATCH, PERMANENTLY. nixmsg's own flatpak-install.nix once
# hardcoded Flathub as the only remote it would ever `remote-add` or install from — silently
# unable to install its own `threema` entry (`ch.threema.threema-desktop`, which does not exist
# on Flathub at all; the real client is only ever distributed from Threema GmbH's own
# `releases.threema.ch`). Every non-Flathub fixture below proves BOTH directions: the right
# remote gets `remote-add`'d and installed from, AND Flathub does NOT get added when nothing
# declared here needs it — a suite that only checked the first half would pass just as happily on
# a version that added every known remote unconditionally, which is not the property this exists
# to guard. See ../README.md's "Proof the checks are non-vacuous" section for the reintroduce-
# the-bug-and-watch-it-fail run this suite's existence is checked against.
{ pkgs }:
let
  lib = pkgs.lib;

  # Stub of the surface only NixOS/system-manager itself provides — `systemd.services` opaque the
  # same way nixmsg's own checks/default.nix stubs it (a single definition per key is all
  # modules/install.nix ever contributes), plus `assertions`, which modules/nixflat.nix writes to
  # unconditionally (the id/remote-conflict guards) even though most fixtures below never trip it.
  systemSurfaceStub = { lib, ... }: {
    options = {
      systemd.services = lib.mkOption {
        type = lib.types.attrsOf lib.types.attrs;
        default = { };
      };
      assertions = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        default = [ ];
      };
    };
  };

  evalMod =
    extraConfig:
    (lib.evalModules {
      modules = [
        systemSurfaceStub
        { _module.args.pkgs = pkgs; }
        ../modules/nixflat.nix
        ../modules/install.nix
        extraConfig
      ];
    }).config;

  # Stub of the upstream options modules/nixos.nix reaches for, `services.flatpak.enable` and
  # `security.polkit.extraConfig` — same technique as systemSurfaceStub above: a real NixOS
  # evaluation is not under test here, only whether this repo's own module sets the options
  # correctly.
  nixosSurfaceStub =
    { lib, ... }:
    {
      options = {
        services.flatpak.enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
        };
        security.polkit.extraConfig = lib.mkOption {
          type = lib.types.lines;
          default = "";
        };
      };
    };

  evalNixosMod =
    extraConfig:
    (lib.evalModules {
      modules = [
        systemSurfaceStub
        nixosSurfaceStub
        { _module.args.pkgs = pkgs; }
        ../modules/nixflat.nix
        ../modules/install.nix
        ../modules/nixos.nix
        extraConfig
      ];
    }).config;

  # Stub of the Arch / system-manager surface modules/arch.nix reaches for: `environment.etc`.
  archSurfaceStub =
    { lib, ... }:
    {
      options.environment.etc = lib.mkOption {
        type = lib.types.attrsOf lib.types.attrs;
        default = { };
      };
    };

  evalArchMod =
    extraConfig:
    (lib.evalModules {
      modules = [
        systemSurfaceStub
        archSurfaceStub
        { _module.args.pkgs = pkgs; }
        ../modules/nixflat.nix
        ../modules/install.nix
        ../modules/arch.nix
        extraConfig
      ];
    }).config;

  check = name: ok: detail: { inherit name ok detail; };

  scriptOf = cfg: cfg.systemd.services.nixflat-install.script or "";
  linesOf = script: lib.splitString "\n" script;

  flathub = {
    remoteName = "flathub";
    remoteUrl = "https://flathub.org/repo/flathub.flatpakrepo";
  };
  threema = {
    remoteName = "threema-desktop";
    remoteUrl = "https://releases.threema.ch/flatpak/threema-desktop/";
  };

  # ── Fixture 1: ONLY a non-Flathub app declared ──
  cfgNonFlathubOnly = evalMod {
    nixflat.apps = [
      {
        id = "ch.threema.threema-desktop";
        inherit (threema) remoteName remoteUrl;
      }
    ];
  };

  # ── Fixture 2: ONLY a genuine Flathub app declared — the unaffected case the fix must not
  # regress ──
  cfgFlathubOnly = evalMod {
    nixflat.apps = [
      {
        id = "com.discordapp.Discord";
        inherit (flathub) remoteName remoteUrl;
      }
    ];
  };

  # A `.flatpakref` for the same app. Threema publishes one and NO `.flatpakrepo` (four
  # conventional paths probed, all 404), which is why the ref is the only mechanism
  # that carries this remote's signing key.
  threemaRef = "https://releases.threema.ch/flatpak/threema-desktop/ch.threema.threema-desktop.flatpakref";

  # ── Fixture 3: BOTH together — proves no cross-wiring between the two remotes ──
  cfgMixed = evalMod {
    nixflat.apps = [
      {
        id = "ch.threema.threema-desktop";
        inherit (threema) remoteName remoteUrl;
      }
      {
        id = "com.discordapp.Discord";
        inherit (flathub) remoteName remoteUrl;
      }
    ];
  };

  # ── Fixture 4: nothing declared at all — the oneshot must stay a clean no-op ──
  cfgEmpty = evalMod { };

  # ── Fixture: the same "nothing declared" and "one app declared" pair, run through the NixOS
  # backend instead — proves `services.flatpak.enable` tracks `resolvedApps`, not a separate
  # toggle nobody set ──
  cfgNixosEmpty = evalNixosMod { };
  cfgNixosFlathubOnly = evalNixosMod {
    nixflat.apps = [
      {
        id = "com.discordapp.Discord";
        inherit (flathub) remoteName remoteUrl;
      }
    ];
  };

  # ── Fixtures for remoteUpdates on the Arch / system-manager backend ──
  cfgArchRemoteDisabled = evalArchMod { };
  cfgArchRemoteEnabled = evalArchMod {
    nixflat.remoteUpdates = {
      enable = true;
      users = [ "alice" ];
    };
  };
  cfgArchRemoteMultiUser = evalArchMod {
    nixflat.remoteUpdates = {
      enable = true;
      users = [
        "alice"
        "bob"
        "alice"
      ];
    };
  };
  cfgArchRemoteNullGroup = evalArchMod {
    nixflat.remoteUpdates = {
      enable = true;
      users = [ "alice" ];
      group = null;
    };
  };
  cfgArchRemoteCustomRuleName = evalArchMod {
    nixflat.remoteUpdates = {
      enable = true;
      users = [ "alice" ];
      ruleName = "40-custom-flatpak.rules";
    };
  };
  cfgArchRemoteEmptyUsers = evalArchMod {
    nixflat.remoteUpdates = {
      enable = true;
      users = [ ];
    };
  };
  cfgArchRemoteEmptyActions = evalArchMod {
    nixflat.remoteUpdates = {
      enable = true;
      users = [ "alice" ];
      actions = [ ];
    };
  };
  cfgArchRemoteSlashRuleName = evalArchMod {
    nixflat.remoteUpdates = {
      enable = true;
      users = [ "alice" ];
      ruleName = "bad/name.rules";
    };
  };

  # ── Fixtures for remoteUpdates on the NixOS backend ──
  cfgNixosRemoteEnabled = evalNixosMod {
    nixflat.remoteUpdates = {
      enable = true;
      users = [ "alice" ];
    };
  };

  # ── Fixtures: remoteUpdates enabled with an empty apps list, on both planes ──
  cfgArchRemoteNoApps = evalArchMod {
    nixflat.apps = [ ];
    nixflat.remoteUpdates = {
      enable = true;
      users = [ "alice" ];
    };
  };
  cfgNixosRemoteNoApps = evalNixosMod {
    nixflat.apps = [ ];
    nixflat.remoteUpdates = {
      enable = true;
      users = [ "alice" ];
    };
  };

  archRuleTextOf =
    cfg: (cfg.environment.etc."polkit-1/rules.d/49-flatpak-updates.rules" or { }).text or "";

  # ── Fixture 5: two DIFFERENT apps from two (hypothetical) catalogues naming the SAME remote —
  # one `remote-add`, not two ──
  cfgSharedRemote = evalMod {
    nixflat.apps = [
      {
        id = "com.discordapp.Discord";
        inherit (flathub) remoteName remoteUrl;
      }
      {
        id = "org.libreoffice.LibreOffice";
        inherit (flathub) remoteName remoteUrl;
      }
    ];
  };

  # ── Fixture 6: the exact same app declared twice (e.g. by two catalogues that both want it) —
  # one install line, not two ──
  cfgExactDuplicate = evalMod {
    nixflat.apps = [
      {
        id = "com.discordapp.Discord";
        inherit (flathub) remoteName remoteUrl;
      }
      {
        id = "com.discordapp.Discord";
        inherit (flathub) remoteName remoteUrl;
      }
    ];
  };

  # ── Fixture 7: same id, two DIFFERENT remotes — a real conflict, must be refused rather than
  # silently letting one win ──
  cfgIdConflict = evalMod {
    nixflat.apps = [
      {
        id = "com.discordapp.Discord";
        inherit (flathub) remoteName remoteUrl;
      }
      {
        id = "com.discordapp.Discord";
        remoteName = "some-other-remote";
        remoteUrl = "https://example.com/repo";
      }
    ];
  };

  # ── Fixture 8: same remote name, two DIFFERENT urls — a real conflict, must be refused ──
  cfgRemoteConflict = evalMod {
    nixflat.apps = [
      {
        id = "com.discordapp.Discord";
        remoteName = "flathub";
        remoteUrl = "https://flathub.org/repo/flathub.flatpakrepo";
      }
      {
        id = "org.libreoffice.LibreOffice";
        remoteName = "flathub";
        remoteUrl = "https://example.com/not-flathub";
      }
    ];
  };

  # ── Fixture: the ref path, alone. Its remote must NOT be pre-added: `remote-add` against a
  # bare ostree repo imports no key, and `--if-not-exists` would then leave that keyless remote
  # in place for `install --from` to fail against. ──
  cfgRefOnly = evalMod {
    nixflat.apps = [
      {
        id = "ch.threema.threema-desktop";
        inherit (threema) remoteName remoteUrl;
        flatpakref = threemaRef;
      }
    ];
  };

  # ── Fixture: a ref app and a Flathub app together — the real host shape. ──
  cfgRefMixed = evalMod {
    nixflat.apps = [
      {
        id = "ch.threema.threema-desktop";
        inherit (threema) remoteName remoteUrl;
        flatpakref = threemaRef;
      }
      {
        id = "com.discordapp.Discord";
        inherit (flathub) remoteName remoteUrl;
      }
    ];
  };

  # ── Fixture: ONE remote, two apps, only one carrying a ref. The remote must STILL be added --
  # the app without a ref installs by remote name and needs it to exist. "Every app", not "any". ──
  cfgRefPartial = evalMod {
    nixflat.apps = [
      {
        id = "ch.threema.threema-desktop";
        inherit (threema) remoteName remoteUrl;
        flatpakref = threemaRef;
      }
      {
        id = "ch.threema.threema-work-desktop";
        inherit (threema) remoteName remoteUrl;
      }
    ];
  };

  results = [
    # ── the signing-key bug: a bare-repo remote has no key, so the ref is the only way in ──
    (check "flatpakref/installs-with-from"
      (lib.hasInfix "flatpak install --system --noninteractive --from ${threemaRef}" (
        scriptOf cfgRefOnly
      ))
      "script: ${scriptOf cfgRefOnly}"
    )

    # The half that actually fixes it. Pre-adding the remote keyless first is what broke the live
    # host: remote-add succeeded, imported nothing, and every later op failed on an unverifiable
    # summary. A suite checking only the --from line above would pass on that broken version too.
    (check "flatpakref/its-remote-is-not-pre-added" (
      !(lib.hasInfix "remote-add --system --if-not-exists threema-desktop" (scriptOf cfgRefOnly))
    ) "script: ${scriptOf cfgRefOnly}")

    (check "flatpakref/does-not-install-by-remote-name" (
      !(lib.hasInfix "flatpak install --system --noninteractive threema-desktop ch.threema.threema-desktop" (
        scriptOf cfgRefOnly
      ))
    ) "script: ${scriptOf cfgRefOnly}")

    # A ref app must not suppress an unrelated remote that a different app still needs.
    (check "flatpakref/flathub-is-still-added-alongside" (
      lib.hasInfix "flatpak remote-add --system --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo" (
        scriptOf cfgRefMixed
      )
      && !(lib.hasInfix "remote-add --system --if-not-exists threema-desktop" (scriptOf cfgRefMixed))
    ) "script: ${scriptOf cfgRefMixed}")

    (check "flatpakref/flathub-app-still-installs-by-remote-name"
      (lib.hasInfix "flatpak install --system --noninteractive flathub com.discordapp.Discord" (
        scriptOf cfgRefMixed
      ))
      "script: ${scriptOf cfgRefMixed}"
    )

    # The "every app, not any app" boundary: one app on this remote has no ref, so the remote is
    # genuinely needed and must still be added.
    (check "flatpakref/partial-coverage-still-adds-the-remote"
      (lib.hasInfix "flatpak remote-add --system --if-not-exists threema-desktop https://releases.threema.ch/flatpak/threema-desktop/" (
        scriptOf cfgRefPartial
      ))
      "script: ${scriptOf cfgRefPartial}"
    )

    # ── the bug this suite exists to catch, permanently ──
    (check "non-flathub/adds-its-own-remote"
      (lib.hasInfix "flatpak remote-add --system --if-not-exists threema-desktop https://releases.threema.ch/flatpak/threema-desktop/" (
        scriptOf cfgNonFlathubOnly
      ))
      "script: ${scriptOf cfgNonFlathubOnly}"
    )

    (check "non-flathub/does-not-add-flathub" (
      !(lib.hasInfix "remote-add --system --if-not-exists flathub" (scriptOf cfgNonFlathubOnly))
    ) "script: ${scriptOf cfgNonFlathubOnly}")

    (check "non-flathub/installs-from-its-own-remote-not-flathub" (
      lib.hasInfix "flatpak install --system --noninteractive threema-desktop ch.threema.threema-desktop" (
        scriptOf cfgNonFlathubOnly
      )
      && !(lib.hasInfix "flatpak install --system --noninteractive flathub ch.threema.threema-desktop" (
        scriptOf cfgNonFlathubOnly
      ))
    ) "script: ${scriptOf cfgNonFlathubOnly}")

    # ── the flip side: a genuine Flathub app is unaffected ──
    (check "flathub-only/adds-flathub-remote"
      (lib.hasInfix "flatpak remote-add --system --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo" (
        scriptOf cfgFlathubOnly
      ))
      "script: ${scriptOf cfgFlathubOnly}"
    )

    (check "flathub-only/does-not-add-threema-remote" (
      !(lib.hasInfix "threema-desktop" (scriptOf cfgFlathubOnly))
    ) "script: ${scriptOf cfgFlathubOnly}")

    (check "flathub-only/installs-discord-from-flathub"
      (lib.hasInfix "flatpak install --system --noninteractive flathub com.discordapp.Discord" (
        scriptOf cfgFlathubOnly
      ))
      "script: ${scriptOf cfgFlathubOnly}"
    )

    # ── mixed: BOTH remotes present, each app installs from ITS OWN remote, never crossed ──
    (check "mixed/adds-both-remotes" (
      lib.hasInfix "remote-add --system --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo" (
        scriptOf cfgMixed
      )
      && lib.hasInfix "remote-add --system --if-not-exists threema-desktop https://releases.threema.ch/flatpak/threema-desktop/" (
        scriptOf cfgMixed
      )
    ) "script: ${scriptOf cfgMixed}")

    (check "mixed/threema-installs-from-threema-remote"
      (lib.hasInfix "flatpak install --system --noninteractive threema-desktop ch.threema.threema-desktop" (
        scriptOf cfgMixed
      ))
      "script: ${scriptOf cfgMixed}"
    )

    (check "mixed/discord-installs-from-flathub-not-threema-remote" (
      lib.hasInfix "flatpak install --system --noninteractive flathub com.discordapp.Discord" (
        scriptOf cfgMixed
      )
      && !(lib.hasInfix "flatpak install --system --noninteractive threema-desktop com.discordapp.Discord" (
        scriptOf cfgMixed
      ))
    ) "script: ${scriptOf cfgMixed}")

    # ── nothing declared: the oneshot renders no unit at all ──
    (check "empty/unit-absent" (
      !(cfgEmpty.systemd.services ? "nixflat-install")
    ) "systemd.services keys: ${builtins.toJSON (builtins.attrNames cfgEmpty.systemd.services)}")

    # ── the flatpak RUNTIME package, Arch/system-manager plane: nixflat.archPackages tracks
    # resolvedApps, gains nothing when nothing is declared ──
    (check "runtime/arch-empty-publishes-no-package" (
      cfgEmpty.nixflat.archPackages == [ ]
    ) "archPackages: ${builtins.toJSON cfgEmpty.nixflat.archPackages}")

    (check "runtime/arch-with-apps-publishes-flatpak" (
      cfgFlathubOnly.nixflat.archPackages == [ "flatpak" ]
    ) "archPackages: ${builtins.toJSON cfgFlathubOnly.nixflat.archPackages}")

    # ── the flatpak RUNTIME package, NixOS plane: services.flatpak.enable tracks resolvedApps,
    # the exact same signal as the Arch plane's archPackages above and the oneshot's own mkIf ──
    (check "runtime/nixos-empty-does-not-enable-services-flatpak" (
      cfgNixosEmpty.services.flatpak.enable == false
    ) "services.flatpak.enable: ${builtins.toJSON cfgNixosEmpty.services.flatpak.enable}")

    (check "runtime/nixos-with-apps-enables-services-flatpak" (
      cfgNixosFlathubOnly.services.flatpak.enable == true
    ) "services.flatpak.enable: ${builtins.toJSON cfgNixosFlathubOnly.services.flatpak.enable}")

    # ── dedup: same remote named by two different apps produces ONE remote-add ──
    (check "dedup/shared-remote-adds-once" (
      lib.length (
        lib.filter (l: lib.hasInfix "remote-add --system --if-not-exists flathub " l) (
          linesOf (scriptOf cfgSharedRemote)
        )
      ) == 1
    ) "script: ${scriptOf cfgSharedRemote}")

    (check "dedup/shared-remote-still-installs-both-apps" (
      lib.hasInfix "flatpak install --system --noninteractive flathub com.discordapp.Discord" (
        scriptOf cfgSharedRemote
      )
      && lib.hasInfix "flatpak install --system --noninteractive flathub org.libreoffice.LibreOffice" (
        scriptOf cfgSharedRemote
      )
    ) "script: ${scriptOf cfgSharedRemote}")

    # ── dedup: the exact same app declared twice installs ONCE ──
    (check "dedup/exact-duplicate-app-installs-once" (
      lib.length (
        lib.filter (
          l: lib.hasInfix "flatpak install --system --noninteractive flathub com.discordapp.Discord" l
        ) (linesOf (scriptOf cfgExactDuplicate))
      ) == 1
    ) "script: ${scriptOf cfgExactDuplicate}")

    # ── conflicts are refused, not arbitrarily resolved ──
    (check "conflict/same-id-different-remote-is-refused" (lib.any (
      a: a.assertion == false
    ) cfgIdConflict.assertions) "assertions: ${builtins.toJSON cfgIdConflict.assertions}")

    (check "conflict/same-remote-name-different-url-is-refused" (lib.any (
      a: a.assertion == false
    ) cfgRemoteConflict.assertions) "assertions: ${builtins.toJSON cfgRemoteConflict.assertions}")

    # ── the happy-path fixtures above must NOT trip any conflict assertion ──
    (check "no-false-positive/mixed-has-no-assertions" (
      cfgMixed.assertions == [ ]
    ) "assertions: ${builtins.toJSON cfgMixed.assertions}")

    # ── remoteUpdates Arch/system-manager backend wiring ──
    (check "remote-updates/arch-disabled-writes-no-etc" (
      !(cfgArchRemoteDisabled.environment.etc ? "polkit-1/rules.d/49-flatpak-updates.rules")
      && cfgArchRemoteDisabled.nixflat.remoteUpdates.ruleText == ""
      && cfgArchRemoteDisabled.assertions == [ ]
    ) "etc keys: ${builtins.toJSON (builtins.attrNames cfgArchRemoteDisabled.environment.etc)}")

    (check "remote-updates/arch-enabled-writes-rule-file"
      (
        let
          entry = cfgArchRemoteEnabled.environment.etc."polkit-1/rules.d/49-flatpak-updates.rules" or { };
          text = entry.text or "";
        in
        (cfgArchRemoteEnabled.environment.etc ? "polkit-1/rules.d/49-flatpak-updates.rules")
        && (entry.replaceExisting or false) == true
        && lib.hasInfix "polkit.addRule(function(action, subject)" text
        && lib.hasInfix "subject.user == \"alice\"" text
        && lib.hasInfix "subject.isInGroup(\"wheel\")" text
        && lib.hasInfix "return polkit.Result.YES;" text
        && cfgArchRemoteEnabled.assertions == [ ]
      )
      "entry: ${
        builtins.toJSON (
          cfgArchRemoteEnabled.environment.etc."polkit-1/rules.d/49-flatpak-updates.rules" or null
        )
      }"
    )

    (check "remote-updates/default-actions-cover-all-seven-update-actions" (
      let
        text = archRuleTextOf cfgArchRemoteEnabled;
        expectedActions = [
          "org.freedesktop.Flatpak.app-update"
          "org.freedesktop.Flatpak.runtime-update"
          "org.freedesktop.Flatpak.runtime-install"
          "org.freedesktop.Flatpak.update-remote"
          "org.freedesktop.Flatpak.modify-repo"
          "org.freedesktop.Flatpak.appstream-update"
          "org.freedesktop.Flatpak.metadata-update"
        ];
      in
      lib.all (id: lib.hasInfix id text) expectedActions
    ) "text: ${archRuleTextOf cfgArchRemoteEnabled}")

    (check "remote-updates/default-actions-exclude-app-install" (
      !(lib.hasInfix "org.freedesktop.Flatpak.app-install" (archRuleTextOf cfgArchRemoteEnabled))
    ) "text: ${archRuleTextOf cfgArchRemoteEnabled}")

    (check "remote-updates/multiple-users-parenthesized-and-deduped"
      (lib.hasInfix "(subject.user == \"alice\" || subject.user == \"bob\")" (
        archRuleTextOf cfgArchRemoteMultiUser
      ))
      "text: ${archRuleTextOf cfgArchRemoteMultiUser}"
    )

    (check "remote-updates/null-group-omits-group-check" (
      !(lib.hasInfix "subject.isInGroup" (archRuleTextOf cfgArchRemoteNullGroup))
    ) "text: ${archRuleTextOf cfgArchRemoteNullGroup}")

    (check "remote-updates/custom-rule-name" (
      (cfgArchRemoteCustomRuleName.environment.etc ? "polkit-1/rules.d/40-custom-flatpak.rules")
      && !(cfgArchRemoteCustomRuleName.environment.etc ? "polkit-1/rules.d/49-flatpak-updates.rules")
    ) "etc keys: ${builtins.toJSON (builtins.attrNames cfgArchRemoteCustomRuleName.environment.etc)}")

    (check "remote-updates/conflict-empty-users-is-refused" (lib.any (a: a.assertion == false)
      cfgArchRemoteEmptyUsers.assertions
    ) "assertions: ${builtins.toJSON cfgArchRemoteEmptyUsers.assertions}")

    (check "remote-updates/conflict-empty-actions-is-refused" (lib.any (a: a.assertion == false)
      cfgArchRemoteEmptyActions.assertions
    ) "assertions: ${builtins.toJSON cfgArchRemoteEmptyActions.assertions}")

    (check "remote-updates/conflict-slash-in-rule-name-is-refused" (lib.any (a: a.assertion == false)
      cfgArchRemoteSlashRuleName.assertions
    ) "assertions: ${builtins.toJSON cfgArchRemoteSlashRuleName.assertions}")

    # ── remoteUpdates NixOS backend wiring ──
    (check "remote-updates/nixos-disabled-leaves-polkit-empty" (
      cfgNixosEmpty.security.polkit.extraConfig == ""
    ) "extraConfig: ${builtins.toJSON cfgNixosEmpty.security.polkit.extraConfig}")

    (check "remote-updates/nixos-enabled-sets-polkit-extra-config" (
      lib.hasInfix "subject.user == \"alice\"" cfgNixosRemoteEnabled.security.polkit.extraConfig
      && lib.hasInfix "subject.isInGroup(\"wheel\")" cfgNixosRemoteEnabled.security.polkit.extraConfig
      && lib.hasInfix "org.freedesktop.Flatpak.app-update" cfgNixosRemoteEnabled.security.polkit.extraConfig
      && cfgNixosRemoteEnabled.assertions == [ ]
    ) "extraConfig: ${builtins.toJSON cfgNixosRemoteEnabled.security.polkit.extraConfig}")

    # ── remoteUpdates is independent of the apps list: enabling it with no apps still
    # emits the rule on both planes, while the installer unit and the NixOS runtime
    # service stay absent ──
    (check "remote-updates/independent-of-apps-list"
      (
        (cfgArchRemoteNoApps.environment.etc ? "polkit-1/rules.d/49-flatpak-updates.rules")
        && lib.hasInfix "subject.user == \"alice\"" (archRuleTextOf cfgArchRemoteNoApps)
        && !(cfgArchRemoteNoApps.systemd.services ? "nixflat-install")
        && cfgNixosRemoteNoApps.security.polkit.extraConfig != ""
        && lib.hasInfix "subject.user == \"alice\"" cfgNixosRemoteNoApps.security.polkit.extraConfig
        && !(cfgNixosRemoteNoApps.systemd.services ? "nixflat-install")
        && cfgNixosRemoteNoApps.services.flatpak.enable == false
      )
      "arch etc keys: ${builtins.toJSON (builtins.attrNames cfgArchRemoteNoApps.environment.etc)}; nixos extraConfig: ${builtins.toJSON cfgNixosRemoteNoApps.security.polkit.extraConfig}"
    )
  ];

  failed = builtins.filter (r: !r.ok) results;

  report = lib.concatMapStringsSep "\n" (r: "  - ${r.name}: ${r.detail}") failed;

  eval-checks =
    if failed != [ ] then
      throw ''
        nixflat eval-checks FAILED (${toString (builtins.length failed)}/${toString (builtins.length results)}):
        ${report}
      ''
    else
      # Depending on `passedCount` forces `results` (and every `check` assertion above), so the
      # checks genuinely run under `nix flake check` rather than merely being defined.
      pkgs.runCommand "nixflat-eval-checks" { passedCount = toString (builtins.length results); } ''
        echo "all $passedCount nixflat eval checks passed"
        touch $out
      '';
in
{
  inherit eval-checks;
}
