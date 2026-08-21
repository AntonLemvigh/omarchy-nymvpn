# NymVPN Omarchy Widget

Bar widget for [NymVPN](https://nym.com) on Omarchy Quattro, driven entirely by
the `nym-vpnc` command-line client.

![The NymVPN panel, connected](preview.png)

## Features

- Tunnel state in the bar, pushed live by `nym-vpnc status --listen` rather than polled
- Left click opens the panel, right click connects/disconnects, middle click reconnects
- Switch between the 5-hop mixnet and 2-hop WireGuard
- Pick entry and exit gateways by country, or leave them automatic/random
- Allow or block LAN access while the tunnel is up (printers, NAS, local SSH)
- Toggle ad blocking, IPv6, circumvention transports, and the residential exit
- Desktop notifications on connect, disconnect, and tunnel errors
- Toggles throw the instant you click them and dim while the daemon catches up
- Connection uptime that survives a shell restart without ever inventing a number
- Tells you exactly what is missing — package, group, daemon, polkit rule — and copies the fix command

## Keyboard shortcuts

Inside the panel:

- `j` / `k` or arrows: move cursor
- `enter` / `space`: activate the current row
- `c`: connect or disconnect
- `r`: reconnect
- `m`: switch between 2-hop and 5-hop
- `b`: toggle ad blocking
- `n`: toggle local network access
- `g`: drop the cached gateway lists and refetch
- `a`: open the NymVPN account page
- `tab`: move to the next bar panel
- `esc`: close

## Requirements

- `nym-vpnd` running as a systemd service, and `nym-vpnc` on `PATH`
- Membership of the `nym-vpn` group, and a polkit rule granting it (see below)
- `polkit` — `pkcheck` is how the plugin decides whether it may talk to the daemon
- `libnotify` — `notify-send`, for connect/disconnect notifications (optional; turn
  the `notifications` setting off if you would rather not have them)
- `wl-clipboard` — `wl-copy`, for the copy-the-fix-command action

Everything the plugin runs is a subprocess; it links against nothing and needs no
build step.

### Why the group matters

`nym-vpnd`'s unix socket is guarded by the polkit action
`com.nymvpn.vpnd.unix-access`, which the daemon checks on *every* socket
connection — not once per session. The daemon installs that action itself with
`<allow_active>auth_self</allow_active>`, so out of the box every single
`nym-vpnc` invocation raises an authentication dialog, and one panel open runs
several. The service therefore refuses to run any command until a local probe
says the environment is sane. The probe only reads local state (`command -v`,
`getent`, `id -nG`, `systemctl is-active`), so it can never itself trigger a
prompt.

**Group membership alone is not enough.** Nothing in the official packaging
grants the `nym-vpn` group anything; the exemption has to come from a polkit
rules file:

```javascript
// /usr/share/polkit-1/rules.d/50-nym-vpn.rules
polkit.addRule(function(action, subject) {
  if (action.id == "com.nymvpn.vpnd.unix-access" && subject.isInGroup("nym-vpn")) {
    return polkit.Result.YES;
  }
});
```

The `packaging/nym-vpn-bin` package below ships exactly that.

**No logout is needed after `usermod`.** This is the opposite of the usual
advice, and it is worth being precise about why: polkit resolves
`subject.isInGroup()` from the caller's *uid*, looking the groups up in the
group database. It does not read the calling process's inherited supplementary
groups. So a desktop session that started before the `usermod` is authorized
immediately, even though its own `id -nG` will not list `nym-vpn` until the
next login.

That is why the plugin's probe asks polkit directly rather than trusting
`id -nG`:

```bash
pkcheck --action-id com.nymvpn.vpnd.unix-access --process $$
```

Exit 0 means the action is granted with no prompt — the only state in which
this widget may safely run commands. Exit 2 means polkit would prompt. Exit
127 means the daemon has not registered its action yet, which is not a denial
and is treated as unknown. Asking polkit also sidesteps the fact that
`/etc/polkit-1/rules.d` is root-only: a rule installed there is invisible to
the plugin, but polkit still answers for it.

## Setup

The AUR packages build all of `nym-vpn-core` from source, which needs more RAM
than a 8 GB machine has to spare — the OOM killer ends it. Upstream publishes
the same version prebuilt, so `packaging/nym-vpn-bin` repackages those binaries
(plus the service unit and the polkit rule above) into a normal pacman package:

```bash
cd packaging/nym-vpn-bin && makepkg -f        # downloads upstream binaries, no compilation
sudo pacman -U nym-vpn-bin-*.pkg.tar.xz
sudo usermod -aG nym-vpn "$USER"
sudo systemctl enable --now nym-vpnd.service
nym-vpnc account store-account   # paste the mnemonic from nym.com/account
```

No logout required — see above.

On a machine with room to compile, `yay -S nym-vpnd nym-vpnc` works too — but
add the polkit rule yourself afterwards.

## Settings

| Key                   | Default | Meaning                                                     |
|-----------------------|---------|-------------------------------------------------------------|
| `notifications`       | `true`  | Announce connects, disconnects, and tunnel errors            |
| `gatewayCacheMinutes` | `60`    | How long a fetched gateway list stays fresh                 |
| `cliPath`             | `""`    | Absolute path to `nym-vpnc`; empty means whatever is on PATH |

## IPC

```bash
omarchy-shell io.github.antonlemvigh.nymvpn toggle        # open/close the panel
omarchy-shell io.github.antonlemvigh.nymvpn connect
omarchy-shell io.github.antonlemvigh.nymvpn disconnect
omarchy-shell io.github.antonlemvigh.nymvpn reconnect
omarchy-shell io.github.antonlemvigh.nymvpn toggleTunnel
omarchy-shell io.github.antonlemvigh.nymvpn status
```

## Files

| File         | Role                                                                    |
|--------------|-------------------------------------------------------------------------|
| `Model.js`   | Pure parsing of `nym-vpnc` output — no daemon needed to exercise it      |
| `Service.qml`| Every process that talks to the daemon, plus the environment probe        |
| `Panel.qml`  | Bar button, popup, and keyboard cursor                                   |
| `NymIcon.qml`| The Nym mark, drawn as a scaled `Shape` so it stays crisp at bar size     |
| `nym.svg`    | The same mark as a file, for notifications, which cannot use theme colors |

`nym-vpnc` has no JSON mode, so `Model.js` transcribes the `Display` impls in
`nym-vpn-lib-types` and the `println!` calls in `nym-vpnc`'s command modules.
When NymVPN changes those strings, `Model.js` is the only file that has to move.

## Install

```bash
omarchy plugin add https://github.com/AntonLemvigh/omarchy-nymvpn
omarchy plugin enable io.github.antonlemvigh.nymvpn
omarchy bar move io.github.antonlemvigh.nymvpn      # optional, to reposition
```

Then follow **Setup** above to get `nym-vpnd` running and authorized.

## Removal

```bash
omarchy plugin disable io.github.antonlemvigh.nymvpn
omarchy plugin remove io.github.antonlemvigh.nymvpn
rm -f ~/.cache/omarchy/nymvpn-session
```

That is everything the plugin owns. It writes exactly one file outside its own
directory — the uptime stamp above, in the cache — and it never edits your
configuration on its own: NymVPN settings change only when you click a control,
and the bar entry in `shell.json` is managed by `omarchy plugin enable/disable`.

`nym-vpnd` itself is a separate package and is left alone. To remove that too:

```bash
sudo pacman -R nym-vpn-bin        # or nym-vpnd nym-vpnc, if installed from the AUR
```

## Uptime, honestly

`nym-vpnd` reports no connect time and logs none to the journal, so the only
way to know when a tunnel came up is to have watched it happen. The plugin
mirrors that moment to `~/.cache/omarchy/nymvpn-session`, stamped with the
entry gateway id, so a shell restart under a live tunnel can pick the original
time back up — and a stale file left by a disconnect the shell was not running
to see cannot be mistaken for the current session. When the start time is
genuinely unknown, the panel shows no uptime at all rather than a confident
zero.
