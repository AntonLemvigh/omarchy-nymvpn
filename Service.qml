import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

// Everything that talks to nym-vpnc lives here. The panel binds to the
// properties and calls the functions; it never spawns a process itself.
//
// Two things shape the design:
//
// 1. `nym-vpnc status --listen` streams a "State: ..." line on every tunnel
//    transition, so state is pushed rather than polled. One long-lived process
//    replaces a timer, and the bar reacts the moment the tunnel moves.
//
// 2. nym-vpnd's unix socket is guarded by the polkit action
//    com.nymvpn.vpnd.unix-access, and the daemon checks it on *every* socket
//    connection rather than once per session. The action ships as
//    <allow_active>auth_self</allow_active>, so without an exemption every
//    single nym-vpnc command raises an authentication dialog — and one panel
//    open runs several. `ready` gates all daemon contact behind the local
//    probe for exactly that reason.
//
//    The exemption is a polkit *rules* file granting the action to the
//    `nym-vpn` group; the daemon does not carry one, so membership alone
//    achieves nothing (see 50-nym-vpn.rules in the nym-vpn-bin package). The
//    probe checks group membership and not the rule, because
//    /etc/polkit-1/rules.d is root-only: a rule installed there is invisible
//    to us, and a probe that cannot see it must not claim it is missing.
Item {
  id: root

  property var settings: ({})

  // Environment, from a probe that never touches the daemon.
  property bool installed: false
  property bool groupExists: false
  property bool inGroup: false
  property bool daemonRunning: false
  property bool probed: false

  // What polkit says when asked whether this uid may open the socket without
  // being prompted: "yes", "no", or "unknown" when the daemon has not yet
  // registered its action (pkcheck exit 127), which is not a denial.
  property string authorized: "unknown"

  // Group membership is the fallback signal only. polkit is the authority,
  // and it also covers a rules file in root-only /etc/polkit-1/rules.d that
  // we could never read for ourselves.
  readonly property bool socketAccess: authorized === "yes"
    || (authorized === "unknown" && inGroup)
  readonly property bool ready: installed && daemonRunning && socketAccess

  // Tunnel state, pushed by the listener.
  property var tunnelState: Model.emptyState()
  readonly property string phase: tunnelState ? String(tunnelState.phase) : "unknown"
  property bool listening: false
  property bool transitionsArmed: false

  // Optimistic override so the switch throws on click instead of waiting for
  // the daemon's first transition. -1 follows reality, 0/1 while a command is
  // still catching up.
  property int _desired: -1
  readonly property bool connected: phase === "connected"
  readonly property bool active: _desired === -1
    ? (phase === "connected" || phase === "connecting")
    : (_desired === 1)

  // Configuration, from `tunnel get` and `gateway get`.
  property bool twoHop: false
  property bool ipv6: true
  property bool circumventionTransports: false
  property bool configKnown: false
  property var entryPoint: ({ kind: "unknown", value: "", text: "" })
  property var exitPoint: ({ kind: "unknown", value: "", text: "" })
  property bool residentialExit: false
  property bool adBlock: false
  property bool lanAllowed: false
  property var account: ({ identity: "", mode: "", state: "", stored: false, known: false })

  // Epoch milliseconds of the moment the current tunnel came up, or 0 when we
  // do not know — which is an honest answer, not a failure. nym-vpnd reports
  // no connect time and logs none to the journal, so the only source is having
  // watched the transition ourselves.
  //
  // The value is mirrored to a cache file so it survives a shell restart, and
  // stamped with the entry gateway id: adopting a persisted timestamp only
  // when it belongs to the tunnel that is up right now is what stops a stale
  // file (written before a disconnect the shell was not running to see) from
  // reporting an uptime that never happened.
  property double connectedSince: 0
  property string sessionKey: ""
  property string persistedSession: ""

  // Gateway lists, fetched on demand and cached per gateway type.
  property var gatewayCache: ({})
  property string loadingGatewayType: ""
  readonly property string entryGatewayType: twoHop ? "wg" : "mixnet-entry"
  readonly property string exitGatewayType: twoHop ? "wg" : "mixnet-exit"
  readonly property var entryGateways: gatewayCache[entryGatewayType] || []
  readonly property var exitGateways: gatewayCache[exitGatewayType] || []

  property string actionStatus: ""
  property string lastError: ""

  // Which setting is in flight and what it was asked to become. A toggle paints
  // the pending choice rather than the value the daemon still reports, so the
  // knob throws the moment it is clicked instead of sitting on the old value
  // for the second or two the command takes. Clearing the key on exit is also
  // what reverts the switch when the command failed — no separate rollback.
  property string pendingKey: ""
  property bool pendingValue: false
  readonly property bool settingBusy: settingProcess.running

  function optimistic(key, actual) {
    return pendingKey === key ? pendingValue : actual
  }

  function isPending(key) {
    return pendingKey === key && settingProcess.running
  }

  readonly property bool busy: connectionProcess.running || settingProcess.running
    || Model.isBusyPhase(phase)

  readonly property int gatewayCacheMinutes: intSetting("gatewayCacheMinutes", 60, 1, 1440)
  readonly property string cliPath: String(setting("cliPath", "")).trim()
  readonly property string cli: cliPath === "" ? "nym-vpnc" : cliPath

  // What the user has to do before the plugin can talk to the daemon at all.
  // The daemon comes before the group checks: it registers the polkit action
  // on startup, so until it has run there is nothing for pkcheck to answer
  // about and any authorization verdict would be noise.
  readonly property string blocker: {
    if (!probed) return ""
    if (!installed) return "notInstalled"
    if (!daemonRunning) return "daemonStopped"
    if (!groupExists) return "noGroup"
    if (!inGroup) return "notMember"
    if (!socketAccess) return "notAuthorized"
    return ""
  }

  signal gatewaysLoaded(string gatewayType)

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  // shell.json may carry a real boolean or one of the "On"/"Off" strings the
  // settings UI writes for enum-shaped fields; accept either.
  function boolSetting(name, fallback) {
    var value = setting(name, fallback)
    if (typeof value === "boolean") return value
    var text = String(value).trim().toLowerCase()
    if (text === "on" || text === "true" || text === "1" || text === "yes") return true
    if (text === "off" || text === "false" || text === "0" || text === "no") return false
    return fallback === true
  }

  function intSetting(name, fallback, min, max) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    return Math.max(min, Math.min(max, n))
  }

  function elide(text) {
    var value = String(text || "").replace(/\s+/g, " ").trim()
    return value.length > 140 ? value.substring(0, 137) + "…" : value
  }

  // ------------------------------------------------------------- environment

  function probe() {
    if (probeProcess.running) return
    probeProcess.command = ["bash", "-c", probeScript()]
    probeProcess.running = true
  }

  // Every check here reads local state only, so the probe itself can never
  // raise the authentication dialog it exists to avoid.
  //
  // The membership test queries the group *database* for the user, not this
  // process's groups. That is deliberate, and the opposite of what looks
  // right: polkit resolves `subject.isInGroup()` from the caller's uid, so a
  // session started before the `usermod` is already authorized even though
  // its own `id -nG` will not catch up until the next login. Gating on the
  // process's groups would block a plugin that works.
  //
  // pkcheck is the authority when it can answer. Exit 0 means polkit grants
  // the action outright; 2 means it would prompt; 127 means the daemon has
  // not registered the action yet, which must not be read as a denial.
  function probeScript() {
    return "command -v " + shellQuote(root.cli) + " >/dev/null 2>&1 && echo cli=yes || echo cli=no; "
      + "getent group nym-vpn >/dev/null 2>&1 && echo group=yes || echo group=no; "
      + "id -nG \"$(id -un)\" 2>/dev/null | tr ' ' '\\n' | grep -qx nym-vpn && echo member=yes || echo member=no; "
      + "if command -v pkcheck >/dev/null 2>&1; then "
      + "pkcheck --action-id com.nymvpn.vpnd.unix-access --process $$ >/dev/null 2>&1; "
      + "case $? in 0) echo authorized=yes;; 127) echo authorized=unknown;; *) echo authorized=no;; esac; "
      + "else echo authorized=unknown; fi; "
      + "printf 'session=%s\\n' \"$(cat " + shellQuote(root.sessionFile) + " 2>/dev/null | head -1 | tr ' ' ':')\"; "
      + "systemctl is-active --quiet nym-vpnd.service && echo daemon=yes || echo daemon=no"
  }

  readonly property string sessionFile:
    Quickshell.env("HOME") + "/.cache/omarchy/nymvpn-session"

  // "<epochSeconds>:<entryGatewayId>", or "" when there is no file.
  function rememberSession(entryId) {
    var seconds = Math.floor(Date.now() / 1000)
    sessionProcess.command = ["bash", "-c",
      "mkdir -p \"$(dirname " + shellQuote(root.sessionFile) + ")\" && "
      + "printf '%s %s\\n' " + shellQuote(String(seconds)) + " " + shellQuote(String(entryId))
      + " > " + shellQuote(root.sessionFile)]
    sessionProcess.running = true
  }

  function forgetSession() {
    persistedSession = ""
    sessionProcess.command = ["bash", "-c", "rm -f " + shellQuote(root.sessionFile)]
    sessionProcess.running = true
  }

  function shellQuote(value) {
    return "'" + String(value).replace(/'/g, "'\\''") + "'"
  }

  function applyProbe(text) {
    var values = {}
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var parts = lines[i].trim().split("=")
      if (parts.length === 2) values[parts[0]] = parts[1]
    }
    installed = values["cli"] === "yes"
    groupExists = values["group"] === "yes"
    inGroup = values["member"] === "yes"
    authorized = values["authorized"] === undefined ? "unknown" : String(values["authorized"])
    persistedSession = values["session"] === undefined ? "" : String(values["session"])
    daemonRunning = values["daemon"] === "yes"
    probed = true

    if (ready) {
      startListening()
      refreshConfig()
    } else {
      stopListening()
      tunnelState = Model.emptyState()
      _desired = -1
    }
  }

  // --------------------------------------------------------------- listening

  function startListening() {
    if (!ready || listenProcess.running) return
    listenProcess.command = [root.cli, "status", "--listen"]
    listenProcess.running = true
    listening = true
    transitionsArmed = false
  }

  function stopListening() {
    listening = false
    if (listenProcess.running) listenProcess.running = false
  }

  function handleStatusLine(line) {
    var text = String(line || "")
    if (text.indexOf("State:") !== 0) return
    var next = Model.parseState(text)
    if (next.phase === "unknown" && next.text === "") return

    var previous = phase
    tunnelState = next
    applyTransition(previous, next)
    // Reality caught up with the optimistic override, so stop overriding.
    if (_desired === 1 && (next.phase === "connected" || next.phase === "connecting")) _desired = -1
    if (_desired === 0 && (next.phase === "disconnected" || next.phase === "disconnecting"
      || next.phase === "offline" || next.phase === "error")) _desired = -1

    if (next.phase === "error") lastError = Model.humanizeReason(next.reason)
    else if (next.phase === "connected" || next.phase === "disconnected") lastError = ""

    // A transition can be the result of the daemon picking different gateways
    // than the ones configured, so re-read the configuration on settle.
    if (next.phase === "connected" || next.phase === "disconnected") refreshConfig()

    // Everything before this point in the listener's life was the state as it
    // already stood, not a change. Arming only now is what keeps a shell
    // restart from announcing a connection the user made an hour ago.
    transitionsArmed = true
  }

  function applyTransition(previous, next) {
    if (next.phase === "connected" && previous !== "connected") {
      adoptOrStartSession(next)
    } else if (next.phase !== "connected" && connectedSince !== 0) {
      connectedSince = 0
      sessionKey = ""
      forgetSession()
    }

    if (!transitionsArmed || next.phase === previous) return

    if (next.phase === "connected") {
      notify("normal", "NymVPN connected", connectionSummary(next))
    } else if (next.phase === "error") {
      notify("critical", "NymVPN error", Model.humanizeReason(next.reason))
    } else if (next.phase === "offline") {
      notify("critical", "NymVPN offline",
        next.reconnect ? "Will reconnect once the network is back" : "")
    } else if (next.phase === "disconnected" && previous === "connected") {
      notify("normal", "NymVPN disconnected", "")
    }
  }

  // A persisted timestamp is only worth anything if it belongs to the tunnel
  // that is up right now. Same entry gateway means the shell restarted under a
  // live tunnel and the original start time still holds; anything else means
  // this is a new session and the clock starts here.
  function adoptOrStartSession(next) {
    var key = String(next.entryId || next.entryEndpoint || "")
    var parts = String(persistedSession).split(":")
    if (parts.length === 2 && parts[1] !== "" && parts[1] === key) {
      var seconds = parseInt(parts[0], 10)
      if (isFinite(seconds) && seconds > 0) {
        connectedSince = seconds * 1000
        sessionKey = key
        return
      }
    }
    // No usable stamp. If we actually watched this tunnel come up, now is the
    // start; if the shell merely woke up underneath a tunnel that was already
    // running, we do not know when it began — and 0 renders as no uptime at
    // all rather than as a confident "connected for 0s".
    if (!transitionsArmed) {
      connectedSince = 0
      sessionKey = ""
      return
    }
    connectedSince = Date.now()
    sessionKey = key
    rememberSession(key)
  }

  function connectionSummary(next) {
    var parts = []
    var mode = Model.tunnelTypeLabel(next.tunnelType)
    if (mode !== "") parts.push(mode)
    if (String(next.exitEndpoint || "") !== "") parts.push("exit " + next.exitEndpoint)
    return parts.join(" \u00b7 ")
  }

  // notify-send rather than talking to the shell's notification service
  // directly: going out over the same D-Bus interface every other app uses
  // means the popup is styled, stacked, and dismissed like all the others.
  // The icon ships with the plugin rather than being looked up by name: the
  // themes on this machine have no network-vpn, and a name that does not
  // resolve renders as the daemon's missing-image checkerboard.
  readonly property string notifyIcon:
    String(Qt.resolvedUrl("nym.svg")).replace(/^file:\/\//, "")

  function notify(urgency, title, body) {
    if (!boolSetting("notifications", true)) return
    var args = ["notify-send", "-a", "NymVPN", "-u", String(urgency),
                "-i", root.notifyIcon, String(title)]
    if (String(body || "") !== "") args.push(String(body))
    Quickshell.execDetached(args)
  }

  // ----------------------------------------------------------- configuration

  function refreshConfig() {
    if (!ready) return
    if (!tunnelProcess.running) {
      tunnelProcess.command = [root.cli, "tunnel", "get"]
      tunnelProcess.running = true
    }
    if (!gatewayConfigProcess.running) {
      gatewayConfigProcess.command = [root.cli, "gateway", "get"]
      gatewayConfigProcess.running = true
    }
    if (!accountProcess.running) {
      accountProcess.command = [root.cli, "account", "get"]
      accountProcess.running = true
    }
    if (!adBlockProcess.running) {
      adBlockProcess.command = [root.cli, "ad-block", "get"]
      adBlockProcess.running = true
    }
    if (!lanProcess.running) {
      lanProcess.command = [root.cli, "lan", "get"]
      lanProcess.running = true
    }
  }

  function applyTunnelConfig(text) {
    var config = Model.parseTunnelConfig(text)
    if (!config.known) return
    twoHop = config.twoHop
    ipv6 = config.ipv6
    circumventionTransports = config.circumventionTransports
    configKnown = true
  }

  function applyGatewayConfig(text) {
    var config = Model.parseGatewayConfig(text)
    if (!config.known) return
    entryPoint = config.entry
    exitPoint = config.exit
    residentialExit = config.residentialExit
  }

  // ------------------------------------------------------------- gateway list

  function gatewaysFresh(gatewayType) {
    var entry = gatewayCache[gatewayType]
    if (!entry || entry.length === 0) return false
    var fetched = gatewayCache["_fetched_" + gatewayType] || 0
    return Date.now() - fetched < gatewayCacheMinutes * 60000
  }

  function ensureGateways(gatewayType) {
    if (!ready || gatewayType === "") return
    if (gatewaysFresh(gatewayType)) return
    if (loadingGatewayType !== "" || gatewayListProcess.running) return
    loadingGatewayType = gatewayType
    gatewayListProcess.command = [root.cli, "--table-style", "markdown", "gateway", "list", gatewayType]
    gatewayListProcess.running = true
  }

  function applyGatewayList(gatewayType, text) {
    var parsed = Model.parseGatewayTable(text)
    // Copy-then-assign: QML only notifies on the property write, not on a
    // mutation of the object it already holds.
    var next = {}
    for (var key in gatewayCache) next[key] = gatewayCache[key]
    next[gatewayType] = parsed
    next["_fetched_" + gatewayType] = Date.now()
    gatewayCache = next
    gatewaysLoaded(gatewayType)
  }

  // ----------------------------------------------------------------- actions

  function toggleConnection() {
    if (!ready) return
    if (active) disconnectTunnel()
    else connectTunnel()
  }

  function connectTunnel() {
    _desired = 1
    runConnection(["connect"], "")
  }

  function disconnectTunnel() {
    _desired = 0
    runConnection(["disconnect"], "")
  }

  function reconnectTunnel() {
    if (!connected && phase !== "connecting") {
      connectTunnel()
      return
    }
    runConnection(["reconnect"], "Reconnecting…")
  }

  function runConnection(args, label) {
    if (!ready || connectionProcess.running) return
    actionStatus = label || ""
    connectionProcess.command = [root.cli].concat(args)
    connectionProcess.running = true
  }

  function setTwoHop(enabled) {
    runSetting(["tunnel", "set", "--two-hop", enabled ? "on" : "off"],
      enabled ? "Switching to 2-hop WireGuard…" : "Switching to 5-hop mixnet…", true, "twoHop", enabled)
  }

  function setIpv6(enabled) {
    runSetting(["tunnel", "set", "--ipv6", enabled ? "on" : "off"], "", true, "ipv6", enabled)
  }

  function setCircumventionTransports(enabled) {
    runSetting(["tunnel", "set", "--circumvention-transports", enabled ? "on" : "off"], "", true, "circumvention", enabled)
  }

  // Neither of these needs a reconnect — verified against the daemon, the
  // tunnel stays up while the setting changes — so they pass false and leave a
  // live tunnel alone.
  function setAdBlock(enabled) {
    runSetting(["ad-block", "set", enabled ? "on" : "off"],
      enabled ? "Ad blocking on" : "Ad blocking off", false, "adblock", enabled)
  }

  function setLanAccess(allowed) {
    runSetting(["lan", "set", allowed ? "allow" : "block"],
      allowed ? "Local network allowed" : "Local network blocked", false, "lan", allowed)
  }

  function setResidentialExit(enabled) {
    runSetting(["gateway", "set", "--residential-exit", enabled ? "on" : "off"], "", true, "residential", enabled)
  }

  // `choice` is a country code, or "auto"/"random" for the two non-country
  // selections the CLI offers.
  function choiceLabel(choice) {
    if (choice === "random") return "Random"
    if (choice === "auto" || choice === "") return "Automatic"
    return Model.countryName(choice)
  }

  function setEntryChoice(choice) {
    runSetting(["gateway", "set"].concat(pointArgs("entry", choice)),
      "Entry set to " + choiceLabel(choice), true)
  }

  function setExitChoice(choice) {
    runSetting(["gateway", "set"].concat(pointArgs("exit", choice)),
      "Exit set to " + choiceLabel(choice), true)
  }

  function pointArgs(side, choice) {
    if (choice === "random") return ["--" + side + "-random"]
    // Auto excludes your own jurisdiction, which is the reason to pick auto
    // over random in the first place.
    if (choice === "auto" || choice === "") return ["--" + side + "-auto-exclude-jurisdiction", "on"]
    return ["--" + side + "-country", String(choice).toUpperCase()]
  }

  function runSetting(args, label, reconnectIfConnected, key, value) {
    if (!ready || settingProcess.running) return
    actionStatus = label || ""
    pendingKey = key === undefined ? "" : String(key)
    pendingValue = value === true
    settingProcess.reconnectAfter = reconnectIfConnected === true
    settingProcess.command = [root.cli].concat(args)
    settingProcess.running = true
  }

  function openAccountPage() {
    Quickshell.execDetached(["omarchy-launch-browser", "https://nym.com/account"])
  }

  // ---------------------------------------------------------------- processes

  Component.onCompleted: probe()

  Timer {
    // Cheap local checks only — no daemon contact, so this cannot trigger a
    // polkit prompt. Faster while something is missing, so the panel recovers
    // promptly once the user installs the package or starts the service.
    id: probeTimer
    interval: root.ready ? 60000 : 15000
    repeat: true
    running: true
    onTriggered: root.probe()
  }

  Timer {
    id: listenRestart
    interval: 5000
    repeat: false
    onTriggered: root.startListening()
  }

  Timer {
    id: actionStatusTimer
    interval: 2600
    repeat: false
    onTriggered: root.actionStatus = ""
  }

  Process {
    id: probeProcess
    running: false
    command: []
    stdout: StdioCollector { id: probeStdout; waitForEnd: true }
    onExited: function(exitCode) { root.applyProbe(probeStdout.text) }
  }

  Process {
    id: listenProcess
    running: false
    command: []
    stdout: SplitParser { onRead: function(data) { root.handleStatusLine(data) } }
    stderr: StdioCollector { id: listenStderr; waitForEnd: true }
    onExited: function(exitCode) {
      root.listening = false
      if (exitCode !== 0) {
        var message = String(listenStderr.text || "").trim()
        if (message !== "") root.lastError = root.elide(message)
      }
      // The daemon restarts, the socket closes, the CLI exits. Come back after
      // a beat rather than hammering a socket that may still be down.
      if (root.ready) listenRestart.restart()
    }
  }

  Process {
    id: tunnelProcess
    running: false
    command: []
    stdout: StdioCollector { id: tunnelStdout; waitForEnd: true }
    onExited: function(exitCode) { if (exitCode === 0) root.applyTunnelConfig(tunnelStdout.text) }
  }

  Process {
    id: gatewayConfigProcess
    running: false
    command: []
    stdout: StdioCollector { id: gatewayConfigStdout; waitForEnd: true }
    onExited: function(exitCode) { if (exitCode === 0) root.applyGatewayConfig(gatewayConfigStdout.text) }
  }

  Process {
    id: accountProcess
    running: false
    command: []
    stdout: StdioCollector { id: accountStdout; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) return
      var parsed = Model.parseAccount(accountStdout.text)
      if (parsed.known) root.account = parsed
    }
  }

  Process {
    id: adBlockProcess
    running: false
    command: []
    stdout: StdioCollector { id: adBlockStdout; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) return
      var parsed = Model.parseAdBlock(adBlockStdout.text)
      if (parsed.known) root.adBlock = parsed.enabled
    }
  }

  Process {
    id: lanProcess
    running: false
    command: []
    stdout: StdioCollector { id: lanStdout; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) return
      var parsed = Model.parseLanPolicy(lanStdout.text)
      if (parsed.known) root.lanAllowed = parsed.allow
    }
  }

  // Fire-and-forget: nothing reads the result, and the value it writes is read
  // back by the next probe.
  Process {
    id: sessionProcess
    running: false
    command: []
  }

  Process {
    id: gatewayListProcess
    running: false
    command: []
    stdout: StdioCollector { id: gatewayListStdout; waitForEnd: true }
    stderr: StdioCollector { id: gatewayListStderr; waitForEnd: true }
    onExited: function(exitCode) {
      var gatewayType = root.loadingGatewayType
      root.loadingGatewayType = ""
      if (exitCode === 0) root.applyGatewayList(gatewayType, gatewayListStdout.text)
      else {
        root.lastError = root.elide(gatewayListStderr.text || "Could not list gateways")
        root.actionStatus = root.lastError
        actionStatusTimer.restart()
      }
    }
  }

  Process {
    id: connectionProcess
    running: false
    command: []
    stdout: StdioCollector { id: connectionStdout; waitForEnd: true }
    stderr: StdioCollector { id: connectionStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root._desired = -1
        root.lastError = root.elide(connectionStderr.text || connectionStdout.text || "nym-vpnc failed")
        root.actionStatus = root.lastError
        actionStatusTimer.restart()
      } else if (root.actionStatus !== "") {
        actionStatusTimer.restart()
      }
    }
  }

  Process {
    id: settingProcess
    property bool reconnectAfter: false
    running: false
    command: []
    stdout: StdioCollector { id: settingStdout; waitForEnd: true }
    stderr: StdioCollector { id: settingStderr; waitForEnd: true }
    onExited: function(exitCode) {
      // Dropping the pending key here is what both ends the busy state and,
      // on failure, snaps the switch back to whatever the daemon actually has.
      root.pendingKey = ""
      if (exitCode !== 0) {
        root.lastError = root.elide(settingStderr.text || settingStdout.text || "Could not apply setting")
        root.actionStatus = root.lastError
        actionStatusTimer.restart()
        root.refreshConfig()
        return
      }
      root.lastError = ""
      root.refreshConfig()
      // Gateway and tunnel changes only take effect on the next tunnel, so a
      // live tunnel has to be rebuilt for the change the user just made to mean
      // anything.
      if (settingProcess.reconnectAfter && root.connected) {
        root.actionStatus = "Reconnecting to apply the change…"
        root.runConnection(["reconnect"], root.actionStatus)
      } else if (root.actionStatus !== "") {
        actionStatusTimer.restart()
      }
    }
  }
}
