import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "Model.js" as Model

// Bar button plus popup for NymVPN. All daemon contact lives in Service.qml;
// this file only renders its properties and calls its functions.
//
// The cursor is a single index into `rows`, a flat list of the row ids that
// are actually on screen right now. Sections appear and disappear with the
// environment (no CLI, no account, not connected), so deriving the navigable
// set from the same conditions that draw the rows is what keeps the keyboard
// cursor from landing on something invisible.
Panel {
  id: root
  moduleName: "io.github.antonlemvigh.nymvpn"
  ipcTarget: "io.github.antonlemvigh.nymvpn"
  manageIpc: false

  property bool cursorActive: false
  property int cursorIndex: 0
  property int phraseIndex: 0
  property string copyStatus: ""

  // Re-read only while the panel is open and there is something to count: a
  // timer ticking behind a closed popup buys nothing.
  property double nowMs: Date.now()
  readonly property string uptimeText: nym.connectedSince > 0
    ? Model.formatDuration((nowMs - nym.connectedSince) / 1000) : ""

  readonly property var activePhrases: [
    "Mixing packets",
    "Shuffling hops",
    "Shedding metadata",
    "Layering onions",
    "Padding traffic",
    "Scattering routes",
    "Blending in",
    "Losing the tail",
    "Cover traffic flowing",
    "Anonymity loading"
  ]
  readonly property string heroPhraseText: activePhrases[phraseIndex % activePhrases.length]

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property bool warned: nym.probed && nym.blocker !== ""
  readonly property color iconColor: nym.connected ? foreground : dim
  readonly property color barIconColor: nym.active ? barForeground : Qt.darker(barForeground, 1.55)
  readonly property string toggleHint: nym.active ? "Disconnect NymVPN" : "Connect NymVPN"
  readonly property string modeLabel: nym.twoHop ? "2-HOP" : "5-HOP"

  // The hero's second line. A blocker outranks the tunnel state: with no CLI
  // or no daemon there is no tunnel to describe, and "Unknown" tells the user
  // nothing they can act on.
  readonly property string blockerSummary: {
    switch (nym.blocker) {
      case "notInstalled": return "Not installed"
      case "noGroup": return "Group missing"
      case "notMember": return "Not in nym-vpn group"
      case "notAuthorized": return "Polkit rule missing"
      case "daemonStopped": return "Daemon stopped"
    }
    return ""
  }
  readonly property string heroMeta: {
    if (nym.connected) return heroPhraseText
    if (!nym.probed) return "Checking"
    if (blockerSummary !== "") return blockerSummary
    return Model.stateSummary(nym.tunnelState)
  }

  // ------------------------------------------------------------------ cursor

  readonly property var rows: buildRows()
  readonly property string currentRowId: cursorActive && cursorIndex >= 0 && cursorIndex < rows.length
    ? String(rows[cursorIndex]) : ""

  function buildRows() {
    var list = []
    if (nym.ready) list.push("header")
    if (nym.blocker !== "") list.push("setup")
    if (nym.ready && nym.account.known && !nym.account.stored) list.push("account")
    if (nym.ready) {
      list.push("mode")
      list.push("entry")
      list.push("exit")
      list.push("residential")
      list.push("lan")
      list.push("adblock")
      list.push("ipv6")
      list.push("circumvention")
    }
    return list
  }

  // Rows come and go with the environment; keep the cursor inside the list
  // rather than letting it point past the end after a section disappears.
  onRowsChanged: if (cursorIndex >= rows.length) cursorIndex = Math.max(0, rows.length - 1)

  function hasCursorOn(id) { return currentRowId === id }

  function focusRow(id) {
    var index = rows.indexOf(id)
    if (index < 0) return
    cursorActive = true
    cursorIndex = index
  }

  function moveCursor(dx, dy) {
    cursorActive = true
    if (rows.length === 0) return
    if (dy === 0) return
    cursorIndex = Math.max(0, Math.min(rows.length - 1, cursorIndex + dy))
  }

  function activateCursor() {
    switch (currentRowId) {
      case "header": nym.toggleConnection(); break
      case "setup": copyCommand(setupInfo.command); break
      case "account": nym.openAccountPage(); break
      case "mode": nym.setTwoHop(!nym.twoHop); break
      case "entry": entryDropdown.toggle(); break
      case "exit": exitDropdown.toggle(); break
      case "residential": nym.setResidentialExit(!nym.residentialExit); break
      case "lan": nym.setLanAccess(!nym.lanAllowed); break
      case "adblock": nym.setAdBlock(!nym.adBlock); break
      case "ipv6": nym.setIpv6(!nym.ipv6); break
      case "circumvention": nym.setCircumventionTransports(!nym.circumventionTransports); break
    }
  }

  function scrollItemIntoView(item) {
    if (!panelFlick || !item) return
    Qt.callLater(function() {
      if (!item) return
      var margin = Style.space(6)
      var point = item.mapToItem(panelFlick.contentItem, 0, 0)
      var top = point.y
      var bottom = top + item.height
      var viewTop = panelFlick.contentY
      var viewBottom = viewTop + panelFlick.height
      var maxY = Math.max(0, panelFlick.contentHeight - panelFlick.height)
      if (top < viewTop + margin) panelFlick.contentY = Math.max(0, top - margin)
      else if (bottom > viewBottom - margin) panelFlick.contentY = Math.min(maxY, bottom + margin - panelFlick.height)
    })
  }

  // ------------------------------------------------------------------- setup

  // What to tell the user, and the one command that fixes it. The commands
  // need root, which the shell will not take: the row copies the line so it
  // can be pasted into a terminal the user owns.
  readonly property var setupInfo: {
    switch (nym.blocker) {
      case "notInstalled":
        return {
          title: "NymVPN is not installed",
          detail: "Install the daemon and the command-line client",
          command: "yay -S nym-vpnd nym-vpnc"
        }
      case "noGroup":
        return {
          title: "The nym-vpn group is missing",
          detail: "The daemon's polkit rule grants socket access to this group",
          command: "sudo groupadd -f nym-vpn"
        }
      case "notMember":
        return {
          title: "You are not in the nym-vpn group",
          detail: "Without it every command opens a polkit prompt. Takes effect at once — polkit reads the group database, not your session",
          command: "sudo usermod -aG nym-vpn $USER"
        }
      case "notAuthorized":
        return {
          title: "The nym-vpn group grants nothing yet",
          detail: "polkit still wants a password for every command. Nothing in NymVPN's own packaging exempts the group; a rule has to",
          command: "sudo sh -c 'printf %s \"polkit.addRule(function(a,s){if(a.id==\\\"com.nymvpn.vpnd.unix-access\\\"&&s.isInGroup(\\\"nym-vpn\\\"))return polkit.Result.YES;});\" > /etc/polkit-1/rules.d/50-nym-vpn.rules'"
        }
      case "daemonStopped":
        return {
          title: "nym-vpnd is not running",
          detail: "Start the daemon and enable it at boot",
          command: "sudo systemctl enable --now nym-vpnd.service"
        }
    }
    return { title: "", detail: "", command: "" }
  }

  function copyCommand(command) {
    if (String(command || "") === "") return
    Quickshell.execDetached(["wl-copy", "--", String(command)])
    copyStatus = "Command copied to the clipboard"
    copyStatusTimer.restart()
  }

  // ---------------------------------------------------------------- gateways

  // Automatic and Random lead the list; the countries the daemon actually has
  // gateways in follow, which is why the options only fill in once a gateway
  // list has been fetched.
  function gatewayOptions(gateways) {
    var options = Model.countryOptions(gateways, true)
    options.splice(1, 0, {
      value: "random",
      label: "Random",
      description: "Any gateway, including your own jurisdiction"
    })
    return options
  }

  function pointChoice(point) {
    if (!point) return ""
    if (point.kind === "country") return String(point.value)
    if (point.kind === "random") return "random"
    return ""
  }

  // One list at a time: the service refuses a second fetch while one is in
  // flight, so entry is asked for first and exit follows on gatewaysLoaded.
  // In 2-hop mode both sides are the same "wg" list, and the second request
  // finds it fresh and does nothing.
  function requestGateways() {
    if (!nym.ready || !root.opened) return
    if (!nym.gatewaysFresh(nym.entryGatewayType)) { nym.ensureGateways(nym.entryGatewayType); return }
    if (!nym.gatewaysFresh(nym.exitGatewayType)) nym.ensureGateways(nym.exitGatewayType)
  }

  // ------------------------------------------------------------------ layout

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    cursorActive = false
    cursorIndex = 0
    copyStatus = ""
    nowMs = Date.now()
    if (panelFlick) panelFlick.contentY = 0
    nym.probe()
    nym.refreshConfig()
    requestGateways()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  Service {
    id: nym
    settings: root.settings
  }

  Connections {
    target: nym
    function onGatewaysLoaded(gatewayType) { root.requestGateways() }
    function onTwoHopChanged() { root.requestGateways() }
    function onReadyChanged() {
      root.cursorIndex = 0
      root.requestGateways()
    }
  }

  Timer {
    id: uptimeTimer
    interval: 1000
    repeat: true
    running: root.opened && nym.connected && nym.connectedSince > 0
    onTriggered: root.nowMs = Date.now()
  }

  Timer {
    id: copyStatusTimer
    interval: 2600
    repeat: false
    onTriggered: root.copyStatus = ""
  }

  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function connect(): string { nym.connectTunnel(); return "ok" }
    function disconnect(): string { nym.disconnectTunnel(); return "ok" }
    function reconnect(): string { nym.reconnectTunnel(); return "ok" }
    function toggleTunnel(): string { nym.toggleConnection(); return "ok" }
    function status(): string { return Model.stateSummary(nym.tunnelState) }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    tooltipText: "NymVPN — " + Model.stateSummary(nym.tunnelState)
    iconComponent: Component {
      Item {
        NymIcon {
          anchors.centerIn: parent
          iconSize: Style.space(12)
          color: root.barIconColor
          badgeColor: root.bar ? root.bar.urgent : Color.urgent
          warning: root.warned
          opacity: nym.active ? 1.0 : 0.6
        }
      }
    }
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) nym.toggleConnection()
      else if (buttonCode === Qt.MiddleButton) nym.reconnectTunnel()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(600))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // A dropdown popup owns its own search field and list; typing into it
      // must not also drive the panel cursor.
      blocked: entryDropdown.popupOpen || exitDropdown.popupOpen
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        root.moveCursor(dx, dy)
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        var key = String(t).toLowerCase()
        if (key === "c") nym.toggleConnection()
        else if (key === "r") nym.reconnectTunnel()
        else if (key === "m") nym.setTwoHop(!nym.twoHop)
        else if (key === "g") { nym.gatewayCache = ({}); root.requestGateways() }
        else if (key === "a") nym.openAccountPage()
        else if (key === "b") nym.setAdBlock(!nym.adBlock)
        else if (key === "n") nym.setLanAccess(!nym.lanAllowed)
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          Item {
            id: header
            width: parent.width
            implicitHeight: hero.implicitHeight
            // Exposed for the hero's trailingControl, whose `root` resolves to
            // PanelHero (not this Panel) — reach panel state via `header`.
            readonly property bool ringVisible: root.hasCursorOn("header")
            function focusHero() {
              root.focusRow("header")
              if (panelFlick) panelFlick.contentY = 0
            }

            PanelHero {
              id: hero
              width: parent.width
              title: "NymVPN"
              detail: nym.ready && nym.configKnown ? root.modeLabel : ""
              meta: root.heroMeta
              foreground: root.foreground
              fontFamily: root.fontFamily
              iconOpacity: nym.connected ? 1.0 : 0.5
              // Status only — the switch owns connecting, mouse and keyboard alike.
              iconComponent: Component {
                NymIcon {
                  iconSize: Style.font.display
                  color: root.iconColor
                  badgeColor: root.urgent
                  warning: root.warned
                }
              }

              trailingControl: Component {
                ToggleSwitch {
                  id: tunnelSwitch
                  visible: nym.ready
                  checked: nym.active
                  busy: nym.busy
                  hasCursor: header.ringVisible
                  foreground: hero.foreground
                  onHovered: function(on) { if (on) header.focusHero() }
                  onToggled: nym.toggleConnection()

                  PanelToolTip {
                    visible: tunnelSwitch.containsMouse
                    text: root.toggleHint
                    fontFamily: hero.fontFamily
                  }
                }
              }
            }
          }

          Text {
            id: statusLine
            visible: text !== ""
            width: parent.width
            text: {
              if (root.copyStatus !== "") return root.copyStatus
              if (nym.actionStatus !== "") return nym.actionStatus
              if (nym.lastError !== "") return nym.lastError
              return Model.stateDetail(nym.tunnelState)
            }
            color: nym.lastError !== "" && nym.actionStatus === "" && root.copyStatus === ""
              ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          SetupRow {
            visible: nym.blocker !== ""
            width: parent.width
          }

          AccountRow {
            visible: nym.ready && nym.account.known && !nym.account.stored
            width: parent.width
          }

          // ------------------------------------------------------ connection

          Column {
            visible: nym.connected
            width: parent.width
            spacing: Style.space(10)

            PanelSeparator { foreground: root.foreground }

            Item {
              width: parent.width
              implicitHeight: Math.max(connectionHeader.implicitHeight, reconnectButton.implicitHeight)

              PanelSectionHeader {
                id: connectionHeader
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: "CONNECTION"
                foreground: root.foreground
                fontFamily: root.fontFamily
              }

              PanelActionButton {
                id: reconnectButton
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                iconText: "󰑓"
                tooltipText: "Reconnect"
                foreground: root.foreground
                fontFamily: root.fontFamily
                enabled: !nym.busy
                onClicked: nym.reconnectTunnel()
              }
            }

            Column {
              width: parent.width
              spacing: Style.spacing.labelGap

              InfoPair {
                label: "Mode"
                value: Model.tunnelTypeLabel(nym.tunnelState.tunnelType)
              }
              InfoPair {
                // Absent rather than zero when the start time is unknown —
                // the shell came up under a tunnel it did not watch begin.
                visible: root.uptimeText !== ""
                label: "Connected for"
                value: root.uptimeText
              }
              InfoPair {
                label: "Entry"
                value: nym.tunnelState.entryEndpoint !== "" ? nym.tunnelState.entryEndpoint : nym.tunnelState.entryId
              }
              InfoPair {
                label: "Exit"
                value: nym.tunnelState.exitEndpoint !== "" ? nym.tunnelState.exitEndpoint : nym.tunnelState.exitId
              }
              InfoPair {
                visible: nym.tunnelState.bridge !== ""
                label: "Bridge"
                value: nym.tunnelState.bridge
              }
            }
          }

          // ------------------------------------------------------------ mode

          Column {
            visible: nym.ready
            width: parent.width
            spacing: Style.space(10)

            PanelSeparator { foreground: root.foreground }

            PanelSectionHeader {
              text: "TUNNEL"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Toggle {
              id: modeToggle
              width: parent.width
              label: "2-hop WireGuard"
              description: "Faster. Off means the 5-hop mixnet, which also hides traffic patterns."
              // The value the user just chose, not the one the daemon still
              // reports — the knob throws now and settles into the real answer
              // when the command lands, or snaps back if it failed.
              checked: nym.optimistic("twoHop", nym.twoHop)
              // Every toggle goes inert while any setting is in flight, because
              // runSetting drops a second command outright; dimming just the one
              // that is working says which.
              enabled: !nym.settingBusy
              opacity: nym.isPending("twoHop") ? 0.55 : 1.0
              Behavior on opacity { NumberAnimation { duration: 120 } }
              hasCursor: root.hasCursorOn("mode")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: nym.setTwoHop(!nym.twoHop)
              onHovered: function(on) { if (on) root.focusRow("mode") }
              onHasCursorChanged: if (hasCursor) root.scrollItemIntoView(this)
            }
          }

          // -------------------------------------------------------- gateways

          Column {
            visible: nym.ready
            width: parent.width
            spacing: Style.space(10)

            PanelSeparator { foreground: root.foreground }

            PanelSectionHeader {
              text: nym.loadingGatewayType !== "" ? "GATEWAYS — LOADING…" : "GATEWAYS"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            SearchableDropdown {
              id: entryDropdown
              width: parent.width
              label: "Entry"
              placeholderText: "Search countries..."
              emptyText: "No gateways found"
              fontFamily: root.fontFamily
              options: root.gatewayOptions(nym.entryGateways)
              value: root.pointChoice(nym.entryPoint)
              hasCursor: root.hasCursorOn("entry")
              onChanged: function(value) { nym.setEntryChoice(value) }
              onHovered: function(on) { if (on) root.focusRow("entry") }
              onHasCursorChanged: if (hasCursor) root.scrollItemIntoView(this)
            }

            SearchableDropdown {
              id: exitDropdown
              width: parent.width
              label: "Exit"
              placeholderText: "Search countries..."
              emptyText: "No gateways found"
              fontFamily: root.fontFamily
              options: root.gatewayOptions(nym.exitGateways)
              value: root.pointChoice(nym.exitPoint)
              hasCursor: root.hasCursorOn("exit")
              onChanged: function(value) { nym.setExitChoice(value) }
              onHovered: function(on) { if (on) root.focusRow("exit") }
              onHasCursorChanged: if (hasCursor) root.scrollItemIntoView(this)
            }

            Toggle {
              width: parent.width
              label: "Residential exit"
              description: "Leave the mixnet through a residential IP rather than a datacentre one."
              // The value the user just chose, not the one the daemon still
              // reports — the knob throws now and settles into the real answer
              // when the command lands, or snaps back if it failed.
              checked: nym.optimistic("residential", nym.residentialExit)
              // Every toggle goes inert while any setting is in flight, because
              // runSetting drops a second command outright; dimming just the one
              // that is working says which.
              enabled: !nym.settingBusy
              opacity: nym.isPending("residential") ? 0.55 : 1.0
              Behavior on opacity { NumberAnimation { duration: 120 } }
              hasCursor: root.hasCursorOn("residential")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: nym.setResidentialExit(!nym.residentialExit)
              onHovered: function(on) { if (on) root.focusRow("residential") }
              onHasCursorChanged: if (hasCursor) root.scrollItemIntoView(this)
            }
          }

          // --------------------------------------------------------- options

          Column {
            visible: nym.ready
            width: parent.width
            spacing: Style.space(10)

            PanelSeparator { foreground: root.foreground }

            PanelSectionHeader {
              text: "OPTIONS"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Toggle {
              width: parent.width
              label: "Local network access"
              description: "Reach printers, NAS, and other machines on your LAN while the tunnel is up. Blocked by default."
              // The value the user just chose, not the one the daemon still
              // reports — the knob throws now and settles into the real answer
              // when the command lands, or snaps back if it failed.
              checked: nym.optimistic("lan", nym.lanAllowed)
              // Every toggle goes inert while any setting is in flight, because
              // runSetting drops a second command outright; dimming just the one
              // that is working says which.
              enabled: !nym.settingBusy
              opacity: nym.isPending("lan") ? 0.55 : 1.0
              Behavior on opacity { NumberAnimation { duration: 120 } }
              hasCursor: root.hasCursorOn("lan")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: nym.setLanAccess(!nym.lanAllowed)
              onHovered: function(on) { if (on) root.focusRow("lan") }
              onHasCursorChanged: if (hasCursor) root.scrollItemIntoView(this)
            }

            Toggle {
              width: parent.width
              label: "Ad blocking"
              description: "Drop known ad and tracker domains at NymVPN's resolver."
              // The value the user just chose, not the one the daemon still
              // reports — the knob throws now and settles into the real answer
              // when the command lands, or snaps back if it failed.
              checked: nym.optimistic("adblock", nym.adBlock)
              // Every toggle goes inert while any setting is in flight, because
              // runSetting drops a second command outright; dimming just the one
              // that is working says which.
              enabled: !nym.settingBusy
              opacity: nym.isPending("adblock") ? 0.55 : 1.0
              Behavior on opacity { NumberAnimation { duration: 120 } }
              hasCursor: root.hasCursorOn("adblock")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: nym.setAdBlock(!nym.adBlock)
              onHovered: function(on) { if (on) root.focusRow("adblock") }
              onHasCursorChanged: if (hasCursor) root.scrollItemIntoView(this)
            }

            Toggle {
              width: parent.width
              label: "IPv6"
              description: "Carry IPv6 through the tunnel."
              // The value the user just chose, not the one the daemon still
              // reports — the knob throws now and settles into the real answer
              // when the command lands, or snaps back if it failed.
              checked: nym.optimistic("ipv6", nym.ipv6)
              // Every toggle goes inert while any setting is in flight, because
              // runSetting drops a second command outright; dimming just the one
              // that is working says which.
              enabled: !nym.settingBusy
              opacity: nym.isPending("ipv6") ? 0.55 : 1.0
              Behavior on opacity { NumberAnimation { duration: 120 } }
              hasCursor: root.hasCursorOn("ipv6")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: nym.setIpv6(!nym.ipv6)
              onHovered: function(on) { if (on) root.focusRow("ipv6") }
              onHasCursorChanged: if (hasCursor) root.scrollItemIntoView(this)
            }

            Toggle {
              width: parent.width
              label: "Circumvention transports"
              description: "Disguise the tunnel to get through networks that block VPNs."
              // The value the user just chose, not the one the daemon still
              // reports — the knob throws now and settles into the real answer
              // when the command lands, or snaps back if it failed.
              checked: nym.optimistic("circumvention", nym.circumventionTransports)
              // Every toggle goes inert while any setting is in flight, because
              // runSetting drops a second command outright; dimming just the one
              // that is working says which.
              enabled: !nym.settingBusy
              opacity: nym.isPending("circumvention") ? 0.55 : 1.0
              Behavior on opacity { NumberAnimation { duration: 120 } }
              hasCursor: root.hasCursorOn("circumvention")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: nym.setCircumventionTransports(!nym.circumventionTransports)
              onHovered: function(on) { if (on) root.focusRow("circumvention") }
              onHasCursorChanged: if (hasCursor) root.scrollItemIntoView(this)
            }
          }

          Text {
            visible: !nym.probed
            width: parent.width
            text: "Checking for NymVPN…"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            horizontalAlignment: Text.AlignHCenter
          }
        }
      }
    }
  }

  Timer {
    id: phraseTimer
    interval: 2800
    running: root.opened && nym.connected
    repeat: true
    onTriggered: phraseSwap.restart()
  }

  SequentialAnimation {
    id: phraseSwap
    PropertyAnimation {
      target: hero; property: "metaOpacity"
      to: 0.0; duration: 180; easing.type: Easing.OutQuad
    }
    ScriptAction {
      script: root.phraseIndex = (root.phraseIndex + 1) % root.activePhrases.length
    }
    PropertyAnimation {
      target: hero; property: "metaOpacity"
      to: 1.0; duration: 260; easing.type: Easing.InQuad
    }
  }

  // -------------------------------------------------------------- components

  component SetupRow: CursorSurface {
    id: setupRow

    hasCursor: root.hasCursorOn("setup")
    foreground: root.foreground
    implicitHeight: setupContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.focusRow("setup")
      onClicked: root.copyCommand(root.setupInfo.command)
    }

    RowLayout {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(8)

      Text {
        text: "󰒃"
        color: root.urgent
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        id: setupContent
        Layout.fillWidth: true
        spacing: Style.space(1)

        Text {
          Layout.fillWidth: true
          text: root.setupInfo.title
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }

        Text {
          Layout.fillWidth: true
          text: root.setupInfo.detail
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        Text {
          Layout.fillWidth: true
          text: root.setupInfo.command
          color: root.foreground
          opacity: 0.8
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      PanelActionButton {
        iconText: "󰅌"
        tooltipText: "Copy the command"
        foreground: root.foreground
        fontFamily: root.fontFamily
        Layout.alignment: Qt.AlignVCenter
        onClicked: root.copyCommand(root.setupInfo.command)
      }
    }
  }

  component AccountRow: CursorSurface {
    id: accountRow

    hasCursor: root.hasCursorOn("account")
    foreground: root.foreground
    implicitHeight: accountContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.focusRow("account")
      onClicked: nym.openAccountPage()
    }

    RowLayout {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(8)

      Text {
        text: "󰌋"
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        id: accountContent
        Layout.fillWidth: true
        spacing: Style.space(1)

        Text {
          Layout.fillWidth: true
          text: "No NymVPN account stored"
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }

        Text {
          Layout.fillWidth: true
          // The mnemonic is a secret; it is handed to the CLI in a terminal
          // the user controls, never typed into a bar popup.
          text: "Open the account page, then run: nym-vpnc account store-account"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }

      PanelActionButton {
        iconText: "󰅂"
        tooltipText: "Open nym.com/account"
        foreground: root.foreground
        fontFamily: root.fontFamily
        Layout.alignment: Qt.AlignVCenter
        onClicked: nym.openAccountPage()
      }
    }
  }

  component InfoPair: Row {
    property string label: ""
    property string value: ""

    width: parent.width
    spacing: Style.space(8)

    InfoLabel { text: label }
    Item {
      width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth - parent.spacing * 2)
      height: 1
    }
    InfoValue { text: value }
  }

  component InfoLabel: Text {
    color: root.foreground
    opacity: 0.6
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  component InfoValue: Text {
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
    elide: Text.ElideRight
  }
}
