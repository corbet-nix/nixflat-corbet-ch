# nixflat

Declarative Flatpak app delivery for a NixOS / system-manager fleet: one option
(`nixflat.apps`) declares which Flatpak apps a host has and which remote each app comes
from, one systemd oneshot converges the host to that set, and an optional second option
group (`nixflat.remoteUpdates`) renders a polkit rule allowing named users to run
Flatpak updates from a non-local (remote) session.

## What this is

The repository owns three things:

- **The policy layer** (`modules/nixflat.nix`) — the `nixflat.apps` option, deduplication of
  apps and remotes, build-time conflict assertions, and `nixflat.archPackages`, the `flatpak`
  runtime package published as a pacman name.
- **The APP installer** (`modules/install.nix`) — a systemd oneshot that adds the required
  remotes and installs each declared app from its own remote.
- **Per-plane backends** (`modules/nixos.nix`, `modules/arch.nix`) — NixOS and Arch /
  system-manager wrappers around the installer.

An app entry carries its id and its remote together, never a bare id list plus a separate
lookup. The source documents why: a bare id list can only assume Flathub, and not every app
is distributed there.

The installer was extracted from nixmsg's `modules/flatpak-install.nix`; the shared logic now
lives here and takes `pkgs` from the consumer's evaluation rather than pinning a nixpkgs of
its own.

## Flake outputs

| Output | Value |
|---|---|
| `nixosModules.default` | `modules/nixos.nix` — installer plus `services.flatpak.enable` |
| `nixosModules.install` | `modules/nixos.nix` (same file as `default`) |
| `nixosModules.nixflat` | `modules/nixflat.nix` — policy only, no installer |
| `systemManagerModules.default` | `modules/arch.nix` — installer; runtime package is `nixflat.archPackages` |
| `systemManagerModules.nixflat` | `modules/nixflat.nix` — policy only, no installer |
| `checks.x86_64-linux.eval-checks` | Evaluation checks; see [Checks and tests](#checks-and-tests) |
| `formatter.x86_64-linux` | `nixfmt-rfc-style` |

The flake declares only `x86_64-linux` for `checks` and `formatter`. The modules themselves
take `pkgs` from whatever evaluation imports them, so they are not system-scoped.

## Options

All options live under the `nixflat` namespace in `modules/nixflat.nix`.

### `nixflat`

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixflat.apps` | `listOf` app entry (see below) | `[ ]` | Flatpak apps to converge onto the host, each with its own remote. |
| `nixflat.resolvedApps` | `listOf` app entry | computed | `apps`, deduplicated by exact entry; read-only and internal. This is what the installer installs. |
| `nixflat.remotes` | `listOf` remote entry | computed | Every distinct remote the resolved apps need, deduplicated by name; read-only and internal. |
| `nixflat.remotesNeedingAdd` | `listOf` remote entry | computed | The subset of `remotes` the installer must `remote-add` itself, i.e. remotes not fully covered by `.flatpakref` installs; read-only and internal. |
| `nixflat.archPackages` | `listOf str` | computed | `[ "flatpak" ]` when `resolvedApps != [ ]`, `[ ]` otherwise; read-only. Published for a consumer's package reconciler. |
| `nixflat.remoteUpdates.enable` | `bool` | `false` | Render and wire the polkit rule allowing non-local Flatpak updates. Independent of `nixflat.apps`. |
| `nixflat.remoteUpdates.users` | `listOf str` | `[ ]` | Usernames allowed to perform the update actions non-locally. Must not be empty (and must contain no empty names) when enabled. |
| `nixflat.remoteUpdates.group` | `nullOr str` | `"wheel"` | Group the subject must also be in, or `null` to skip the group check. |
| `nixflat.remoteUpdates.actions` | `listOf str` | seven update actions (below) | Flatpak polkit action IDs the rule allows. Must not be empty when enabled. |
| `nixflat.remoteUpdates.ruleName` | `str` | `"49-flatpak-updates.rules"` | Filename (no path separators) of the rendered rule on the Arch / system-manager plane. |
| `nixflat.remoteUpdates.ruleText` | `str` | computed | Rendered polkit JavaScript rule, or `""` when disabled; read-only and internal. Consumed by both backends. |

`apps` is deduplicated by exact `(id, remoteName, remoteUrl)` match. Two entries that share an
`id` but name different remotes, or two remotes that share a `name` but point at different
URLs, produce a failed build assertion; they are not silently resolved.

### App entry (`nixflat.apps.*`)

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixflat.apps.*.id` | `str` | required | Flatpak application ID, for example `com.discordapp.Discord`. |
| `nixflat.apps.*.remoteName` | `str` | required | Name to register the app's remote under. |
| `nixflat.apps.*.remoteUrl` | `str` | required | The remote's `.flatpakrepo` URL, or a bare ostree repository URL. |
| `nixflat.apps.*.flatpakref` | `nullOr str` | `null` | URL of the app's `.flatpakref` when `remoteUrl` is a bare repository without an embedded signing key. The app is then installed with `flatpak install --from`. |

### Remote entry (`nixflat.remotes.*`, `nixflat.remotesNeedingAdd.*`)

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixflat.remotes.*.name` | `str` | required | Remote name. |
| `nixflat.remotes.*.url` | `str` | required | Remote URL. |

### Remote updates (`nixflat.remoteUpdates.*`)

A Flatpak update started from a remote session (for example over SSH) is denied by the
default polkit policy, because there is no local interactive seat to authorize it. Setting
`nixflat.remoteUpdates.enable = true` with a list of usernames renders a polkit rule that
returns `polkit.Result.YES` for those users (and, by default, members of the `wheel` group)
performing the update actions.

The seven default action IDs are `org.freedesktop.Flatpak.app-update`,
`org.freedesktop.Flatpak.runtime-update`, `org.freedesktop.Flatpak.runtime-install`,
`org.freedesktop.Flatpak.update-remote`, `org.freedesktop.Flatpak.modify-repo`,
`org.freedesktop.Flatpak.appstream-update` and
`org.freedesktop.Flatpak.metadata-update`. `org.freedesktop.Flatpak.app-install`
deliberately stays on the default policy, so a remote session still cannot silently install
a new application.

Plane wiring: the Arch / system-manager backend writes the rendered text to
`/etc/polkit-1/rules.d/<ruleName>` through `environment.etc` with
`replaceExisting = true`; the NixOS backend contributes the same text through upstream
`security.polkit.extraConfig`. Enabling `remoteUpdates` is independent of `nixflat.apps`:
the rule is emitted even when no apps are declared, while the installer unit and the NixOS
`services.flatpak.enable` service remain gated on `resolvedApps != [ ]`.

## Installer behaviour

`modules/install.nix` renders `systemd.services.nixflat-install` only when
`nixflat.resolvedApps != [ ]`. The unit is a `oneshot` with `RemainAfterExit = true`, ordered
after `network-online.target`, with `pkgs.flatpak` on its own `PATH`.

Its script:

1. Runs `flatpak remote-add --system --if-not-exists <name> <url>` for every entry in
   `nixflat.remotesNeedingAdd`.
2. For each resolved app not already present according to `flatpak info --system <id>`:
   - with `flatpakref` set, runs `flatpak install --system --noninteractive --from <flatpakref>`;
   - otherwise runs `flatpak install --system --noninteractive <remoteName> <id>`.

A remote every one of whose apps carries a `flatpakref` is deliberately not pre-added:
`remote-add` against a bare repository URL imports no signing key, and an existing keyless
remote would then break the later `--from` install.

The unit is idempotent but does not prune: an app removed from `nixflat.apps` is not
uninstalled, and updates are left to Flatpak's own mechanism.

The NixOS backend (`modules/nixos.nix`) additionally sets `services.flatpak.enable = true`
under the same `resolvedApps != [ ]` condition. That is an upstream nixpkgs option which
installs the `flatpak` package and registers it with D-Bus and systemd. The Arch backend
(`modules/arch.nix`) sets nothing itself for the runtime package; the package name is
`nixflat.archPackages`, for the consumer to wire into its own reconciler.

The `remoteUpdates` polkit rule is wired separately on each plane and is not gated on
`resolvedApps`: Arch / system-manager writes `/etc/polkit-1/rules.d/<ruleName>` via
`environment.etc` with `replaceExisting = true`, while NixOS contributes the same rendered
text via `security.polkit.extraConfig`. Enabling `remoteUpdates` therefore works on a host
that declares no apps for the installer to converge.

## Usage

NixOS:

```nix
{ inputs, ... }:
{
  imports = [ inputs.nixflat.nixosModules.default ];

  nixflat.apps = [
    {
      id = "com.discordapp.Discord";
      remoteName = "flathub";
      remoteUrl = "https://flathub.org/repo/flathub.flatpakrepo";
    }
    {
      id = "ch.threema.threema-desktop";
      remoteName = "threema-desktop";
      remoteUrl = "https://releases.threema.ch/flatpak/threema-desktop/";
      flatpakref = "https://releases.threema.ch/flatpak/threema-desktop/ch.threema.threema-desktop.flatpakref";
    }
  ];
}
```

Arch / system-manager:

```nix
{ inputs, config, ... }:
{
  imports = [ inputs.nixflat.systemManagerModules.default ];

  nixflat.apps = [ /* same shape as above */ ];

  # Hand the runtime package name to the host's own package reconciler.
  nixarch.packages.pacman = config.nixflat.archPackages;
}
```

To use the policy layer without the installer, import
`inputs.nixflat.nixosModules.nixflat` or `inputs.nixflat.systemManagerModules.nixflat`
instead.

To allow Flatpak updates from a remote session, on either plane:

```nix
nixflat.remoteUpdates = {
  enable = true;
  users = [ "alice" ];
};
```

This is independent of `nixflat.apps`: it may be set on a host that declares no apps.

The flake input itself is whatever location the flake is fetched from, for example
`inputs.nixflat.url = "git+https://example.org/nixflat.git";`.

## Integration with sibling repositories

- This flake takes no family repositories as inputs. Its only input is `nixpkgs`, used for
  the `checks` and `formatter` outputs; the modules take `pkgs` from the consumer's
  evaluation.
- No sibling `nix*` flake lists this repository as an input. Integration is at the module
  level: a consumer imports one of the outputs above and populates `nixflat.apps` from its
  own configuration.
- The module documentation describes composing `nixflat.apps` from catalogue options that
  emit the same `{ id; remoteName; remoteUrl; }` shape, using `++`, and handing
  `nixflat.archPackages` to a package reconciler (for example a `nixarch.packages.pacman`
  list). Both are ordinary option assignments in the consumer's configuration.

## Checks and tests

`checks/default.nix` returns one output, `eval-checks`, so `nix flake check` builds
`checks.x86_64-linux.eval-checks`. The checks are evaluated with `lib.evalModules` against
stubs of `systemd.services`, `assertions`, `services.flatpak.enable`,
`security.polkit.extraConfig` and `environment.etc`; no NixOS or system-manager system is
built and no Flatpak operation runs. The derivation throws with a report of every failing
check; otherwise it succeeds.

The 39 named checks cover:

| Group | What it verifies |
|---|---|
| `flatpakref/*` | An app with a `flatpakref` installs with `--from`; its remote is not pre-added; it does not also install by remote name; unrelated remotes still get added alongside; an app without a ref still installs by remote name; a remote that is only partially ref-covered is still added. |
| `non-flathub/*` | A non-Flathub app adds its own remote, does not add Flathub, and installs from its own remote rather than Flathub. |
| `flathub-only/*` | A genuine Flathub app adds Flathub, does not add the non-Flathub remote, and installs from Flathub. |
| `mixed/*` | Both remotes are added; each app installs from its own remote and never from the other. |
| `empty/*` | With no apps declared, the installer unit is absent. |
| `runtime/arch-*` | `nixflat.archPackages` is `[ ]` with no apps and `[ "flatpak" ]` with apps. |
| `runtime/nixos-*` | `services.flatpak.enable` is `false` with no apps and `true` with apps. |
| `dedup/*` | A remote shared by two apps produces one `remote-add` and installs both apps; an exact duplicate app installs once. |
| `conflict/*` | Same id with different remotes, and same remote name with different URLs, produce failing assertions. |
| `no-false-positive/mixed-has-no-assertions` | The mixed happy-path fixture trips no conflict assertion. |
| `remote-updates/*` | The rendered polkit rule covers the seven default update actions and excludes `app-install`; the Arch plane writes `/etc/polkit-1/rules.d/<ruleName>` with `replaceExisting = true`, the NixOS plane sets `security.polkit.extraConfig`, both only when enabled; multi-user, null-group, custom-rule-name and conflict (empty users/actions, slash in rule name) cases hold; and enabling `remoteUpdates` with no apps still emits the rule on both planes while the installer unit and `services.flatpak.enable` stay off. |

CI runs these through the shared `ccid` runner, configured in `.ci/ccid.toml`:

- `.forgejo/workflows/ci.yml` — job `verify`, on push to `main`, pull requests and manual
  dispatch, with check selections `native` and `list`.
- `.forgejo/workflows/heavy.yml` — job `heavy`, manual dispatch only, with the `all-systems`
  selection.

Both workflows run `bash .ci/run-cached.sh`, which checks out the selected Nix checks with
content-keyed result reuse.

## Repository layout

| Path | Purpose |
|---|---|
| `flake.nix` | Flake entry point: `nixosModules`, `systemManagerModules`, `checks`, `formatter`. |
| `modules/nixflat.nix` | Policy: `nixflat.apps`, dedup, conflict assertions, `resolvedApps`, `remotes`, `remotesNeedingAdd`, `archPackages`. |
| `modules/install.nix` | Shared APP installer (systemd oneshot); imports `modules/nixflat.nix`. |
| `modules/nixos.nix` | NixOS backend: imports the installer, sets `services.flatpak.enable`, and contributes the `remoteUpdates` rule via `security.polkit.extraConfig`. |
| `modules/arch.nix` | Arch / system-manager backend: imports the installer; runtime package comes from `archPackages`; the `remoteUpdates` rule is written via `environment.etc`. |
| `checks/default.nix` | The `eval-checks` output. |
| `.ci/ccid.toml` | Check selections and CI job definitions; `.forgejo/workflows/*` are generated from it. |
| `.ci/run-cached.sh` | Runs the selected checks with cached results in CI. |
| `experiments/README.md` | Open questions about defaults and inferences. |
| `studies/README.md` | Written-up findings (no entries yet). |

## Licence

Outbound licence is `MIT OR Apache-2.0`. See `LICENSE-MIT` and `LICENSE-APACHE`; every source file carries `SPDX-License-Identifier: MIT OR Apache-2.0`.
