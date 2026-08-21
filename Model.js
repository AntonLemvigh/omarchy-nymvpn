// Parsing for nym-vpnc output. Everything here is pure: it takes the text the
// CLI printed and returns plain objects, so the shapes can be checked without a
// daemon. nym-vpnc has no JSON mode, so the formats below are transcribed from
// the Display impls in nym-vpn-lib-types (TunnelState) and the println! calls in
// nym-vpnc's command modules.

// ---------------------------------------------------------------- tunnel state

// `nym-vpnc status` prints one "State: <TunnelState>" line, and `--listen`
// keeps printing one per transition. The Display impl has six shapes:
//
//   Disconnected
//   Connecting wg, selecting gateways, try #0
//   Connecting wg [ENTRY] → [EXIT], connecting tunnel, try #0
//   Connecting wg to 1.2.3.4:51820 [ENTRY] → 5.6.7.8:51820 [EXIT], connecting tunnel, try #1
//   Connected mix to 1.2.3.4 [ENTRY] → 5.6.7.8 [EXIT]
//   Disconnecting | Disconnecting to reconnect | Disconnecting because of an error
//   Error state: NoAccountStored
//   Offline | Offline, auto-connect once back online
//
// The wireguard variants can carry a trailing " via bridge <addr>" before the
// comma, which is why the bridge group sits inside the endpoint patterns.

var ARROW = "→"

function emptyState() {
  return {
    phase: "unknown",
    tunnelType: "",
    entryEndpoint: "",
    entryId: "",
    exitEndpoint: "",
    exitId: "",
    bridge: "",
    step: "",
    retry: 0,
    reason: "",
    reconnect: false,
    text: ""
  }
}

function parseState(line) {
  var state = emptyState()
  var raw = String(line || "").trim()
  if (raw === "") return state

  var prefixed = raw.match(/^State:\s*(.*)$/)
  var text = prefixed ? prefixed[1].trim() : raw
  state.text = text
  if (text === "") return state

  if (text === "Disconnected") {
    state.phase = "disconnected"
    return state
  }

  var offline = text.match(/^Offline(,\s*auto-connect once back online)?$/)
  if (offline) {
    state.phase = "offline"
    state.reconnect = !!offline[1]
    return state
  }

  var error = text.match(/^Error state:\s*(.*)$/)
  if (error) {
    state.phase = "error"
    state.reason = error[1].trim()
    return state
  }

  if (text.indexOf("Disconnecting") === 0) {
    state.phase = "disconnecting"
    if (/to reconnect/.test(text)) state.step = "reconnecting"
    else if (/because of an error/.test(text)) state.step = "after an error"
    else if (/because device is offline/.test(text)) state.step = "device offline"
    return state
  }

  var endpoints = "to (\\S+) \\[([^\\]]+)\\] " + ARROW + " (\\S+) \\[([^\\]]+)\\]"
  var bridge = "(?: via bridge (\\S+))?"

  var connected = text.match(new RegExp("^Connected (\\S+) " + endpoints + bridge + "$"))
  if (connected) {
    state.phase = "connected"
    state.tunnelType = connected[1]
    state.entryEndpoint = connected[2]
    state.entryId = connected[3]
    state.exitEndpoint = connected[4]
    state.exitId = connected[5]
    state.bridge = connected[6] || ""
    return state
  }

  var connectingFull = text.match(
    new RegExp("^Connecting (\\S+) " + endpoints + bridge + ", (.+), try #(\\d+)$"))
  if (connectingFull) {
    state.phase = "connecting"
    state.tunnelType = connectingFull[1]
    state.entryEndpoint = connectingFull[2]
    state.entryId = connectingFull[3]
    state.exitEndpoint = connectingFull[4]
    state.exitId = connectingFull[5]
    state.bridge = connectingFull[6] || ""
    state.step = connectingFull[7]
    state.retry = parseInt(connectingFull[8], 10) || 0
    return state
  }

  var connectingIds = text.match(
    new RegExp("^Connecting (\\S+) \\[([^\\]]+)\\] " + ARROW + " \\[([^\\]]+)\\], (.+), try #(\\d+)$"))
  if (connectingIds) {
    state.phase = "connecting"
    state.tunnelType = connectingIds[1]
    state.entryId = connectingIds[2]
    state.exitId = connectingIds[3]
    state.step = connectingIds[4]
    state.retry = parseInt(connectingIds[5], 10) || 0
    return state
  }

  var connectingBare = text.match(/^Connecting (\S+), (.+), try #(\d+)$/)
  if (connectingBare) {
    state.phase = "connecting"
    state.tunnelType = connectingBare[1]
    state.step = connectingBare[2]
    state.retry = parseInt(connectingBare[3], 10) || 0
    return state
  }

  // A shape we have not transcribed. Treat the whole line as the label rather
  // than claiming a phase we did not recognise.
  if (text.indexOf("Connecting") === 0) state.phase = "connecting"
  else if (text.indexOf("Connected") === 0) state.phase = "connected"
  return state
}

function isBusyPhase(phase) {
  return phase === "connecting" || phase === "disconnecting"
}

// ErrorStateReason arrives as Rust's Debug output: bare variants like
// `NoAccountStored`, or tuple variants like `Internal("dns failed")`. Split the
// CamelCase into words and keep any payload as a trailing clause.
function humanizeReason(reason) {
  var text = String(reason || "").trim()
  if (text === "") return "Unknown error"

  var payload = ""
  var tuple = text.match(/^([A-Za-z0-9_]+)\s*\((.*)\)$/)
  if (tuple) {
    text = tuple[1]
    payload = tuple[2].replace(/^"|"$/g, "").trim()
  }

  var words = text.replace(/([a-z0-9])([A-Z])/g, "$1 $2").replace(/_/g, " ").toLowerCase()
  var label = words.charAt(0).toUpperCase() + words.slice(1)
  return payload === "" ? label : label + ": " + payload
}

function tunnelTypeLabel(shortName) {
  if (shortName === "wg") return "2-hop WireGuard"
  if (shortName === "mix") return "5-hop mixnet"
  return shortName === "" ? "" : String(shortName)
}

// One line for the panel hero and the bar tooltip.
function stateSummary(state, twoHop) {
  if (!state) return "Unknown"
  switch (state.phase) {
    case "connected":
      return "Connected"
    case "connecting":
      return state.retry > 0 ? "Connecting, retry " + state.retry : "Connecting"
    case "disconnecting":
      return state.step === "" ? "Disconnecting" : "Disconnecting, " + state.step
    case "disconnected":
      return "Disconnected"
    case "offline":
      return state.reconnect ? "Offline, will reconnect" : "Offline"
    case "error":
      return humanizeReason(state.reason)
    default:
      return state.text === "" ? "Unknown" : state.text
  }
}

// Second line: what the tunnel is actually doing right now.
function stateDetail(state) {
  if (!state) return ""
  if (state.phase === "connecting" && state.step !== "") {
    return state.step.charAt(0).toUpperCase() + state.step.slice(1)
  }
  if (state.phase === "connected") {
    var mode = tunnelTypeLabel(state.tunnelType)
    if (state.bridge !== "") return mode + " via bridge"
    return mode
  }
  return ""
}

// ------------------------------------------------------------ key/value output

// `tunnel get`, `gateway get` and `account get` all print "Label: value" lines.
function parseKeyValues(text) {
  var result = {}
  var lines = String(text || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    var split = line.indexOf(":")
    if (split <= 0) continue
    var key = line.slice(0, split).trim()
    if (key === "" || /\s{2,}/.test(key)) continue
    result[key.toLowerCase()] = line.slice(split + 1).trim()
  }
  return result
}

function onOff(value, fallback) {
  var text = String(value || "").trim().toLowerCase()
  if (text === "on") return true
  if (text === "off") return false
  return fallback === true
}

function parseTunnelConfig(text) {
  var values = parseKeyValues(text)
  return {
    ipv6: onOff(values["ipv6"], true),
    twoHop: onOff(values["two-hop"], false),
    netstack: onOff(values["netstack"], false),
    circumventionTransports: onOff(values["circumvention transports"], false),
    known: values["two-hop"] !== undefined
  }
}

// EntryPoint/ExitPoint print as Rust Debug, so the variant name leads and any
// field shows up as `field: value` inside braces.
function parsePoint(text) {
  var value = String(text || "").trim()
  if (value === "") return { kind: "unknown", value: "", text: "" }

  var country = value.match(/two_letter_iso_country_code:\s*"?([A-Za-z]{2})"?/)
  if (country) return { kind: "country", value: country[1].toUpperCase(), text: value }

  var region = value.match(/region:\s*"([^"]*)"/)
  if (region) return { kind: "region", value: region[1], text: value }

  var identity = value.match(/identity:\s*"?([1-9A-HJ-NP-Za-km-z]{20,})"?/)
  if (identity) return { kind: "gateway", value: identity[1], text: value }

  if (value.indexOf("Random") === 0) return { kind: "random", value: "", text: value }
  if (value.indexOf("Auto") === 0) return { kind: "auto", value: "", text: value }
  if (value.indexOf("Address") === 0) return { kind: "address", value: "", text: value }
  return { kind: "unknown", value: "", text: value }
}

function pointLabel(point) {
  if (!point) return "Automatic"
  switch (point.kind) {
    case "country": return countryName(point.value)
    case "region": return point.value
    case "gateway": return "Gateway " + point.value.slice(0, 8)
    case "address": return "Direct address"
    case "random": return "Random"
    case "auto": return "Automatic"
    default: return "Automatic"
  }
}

function parseAdBlock(text) {
  var values = parseKeyValues(text)
  return {
    enabled: onOff(values["ad blocking"], false),
    known: values["ad blocking"] !== undefined
  }
}

// `lan get` prints "Local network policy: allow" or "... : block". Anything
// else is a shape we have not seen, and defaulting to "allowed" there would
// tell the user their printer is reachable when it may not be — so an
// unrecognised value reads as blocked.
function parseLanPolicy(text) {
  var values = parseKeyValues(text)
  var raw = String(values["local network policy"] || "").trim().toLowerCase()
  return { allow: raw === "allow", known: raw === "allow" || raw === "block" }
}

// Coarse on purpose: a tunnel that has been up for hours does not need its
// seconds, and a digit that changes every second in a panel nobody is reading
// is just noise.
function formatDuration(seconds) {
  var total = Math.max(0, Math.floor(Number(seconds) || 0))
  if (total < 60) return total + "s"
  var minutes = Math.floor(total / 60)
  if (minutes < 60) return minutes + "m " + pad2(total % 60) + "s"
  var hours = Math.floor(minutes / 60)
  if (hours < 24) return hours + "h " + pad2(minutes % 60) + "m"
  return Math.floor(hours / 24) + "d " + pad2(hours % 24) + "h"
}

function pad2(n) {
  return n < 10 ? "0" + n : String(n)
}

function parseGatewayConfig(text) {
  var values = parseKeyValues(text)
  return {
    entry: parsePoint(values["entry point"]),
    exit: parsePoint(values["exit point"]),
    residentialExit: onOff(values["residential exit"], false),
    known: values["entry point"] !== undefined
  }
}

function parseAccount(text) {
  var values = parseKeyValues(text)
  var identity = String(values["account identity"] || "").trim()
  var state = String(values["account state"] || "").trim()
  return {
    identity: identity === "unset" ? "" : identity,
    mode: String(values["account mode"] || "").trim(),
    state: state,
    stored: identity !== "" && identity !== "unset",
    known: values["account identity"] !== undefined
  }
}

// ------------------------------------------------------------- gateway listing

// `nym-vpnc --table-style markdown gateway list <type>` prints a count line and
// then a pipe table. The Name column is wrapped at 40 characters, and tabled
// renders a wrapped cell as extra rows whose other columns are blank, so a row
// with no ID is a continuation of the row above it rather than a gateway.
function parseGatewayTable(text) {
  var lines = String(text || "").split("\n")
  var headers = null
  var gateways = []

  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (line.charAt(0) !== "|") continue
    if (/^[|\-:\s]+$/.test(line)) continue

    var cells = splitTableRow(line, headers ? headers.length : undefined)
    if (!headers) {
      headers = []
      for (var h = 0; h < cells.length; h++) headers.push(cells[h].toLowerCase())
      continue
    }

    var row = {}
    for (var c = 0; c < headers.length; c++) row[headers[c]] = cells[c] === undefined ? "" : cells[c]

    var id = String(row["id"] || "")
    if (id === "") {
      if (gateways.length > 0) {
        var previous = gateways[gateways.length - 1]
        var extra = String(row["name"] || "")
        if (extra !== "") previous.name = (previous.name + extra).trim()
      }
      continue
    }

    gateways.push(gatewayFromRow(id, row))
  }

  return gateways
}

// tabled joins cells with "|" and does not escape a "|" that appears inside
// one, and gateway operators do use it: "\u{1F4A5}Petroff Staking |AM#8\u{1F4A5}" is a real
// name on the mainnet list. Splitting naively shifts every later column on
// that row, so the gateway ends up with no country and drops out of the
// picker — silently, taking its whole country with it if it is the only one.
//
// Only Name is free text; the other columns are an identity, a place, a
// performance clause, two addresses and a version. So when a row splits into
// more cells than there are headers, the surplus can only have come from
// Name: keep the first column and the trailing ones, and glue the middle back
// together with the separator that split it.
function splitTableRow(line, columnCount) {
  var trimmed = line.replace(/^\|/, "").replace(/\|$/, "")
  var parts = trimmed.split("|")

  if (columnCount === undefined || columnCount < 3 || parts.length <= columnCount) {
    var plain = []
    for (var i = 0; i < parts.length; i++) plain.push(parts[i].trim())
    return plain
  }

  var tailStart = parts.length - (columnCount - 2)
  var cells = [parts[0].trim(), parts.slice(1, tailStart).join("|").trim()]
  for (var j = tailStart; j < parts.length; j++) cells.push(parts[j].trim())
  return cells
}

function gatewayFromRow(id, row) {
  var location = parseLocation(row["location"])
  var performance = parsePerformance(row["performance"])
  return {
    id: id,
    name: String(row["name"] || ""),
    place: location.place,
    country: location.country,
    score: performance.score,
    load: performance.load,
    uptime: performance.uptime
  }
}

// "Zurich [CH]" or "Frankfurt, Hesse [DE]", "N/A" when the gateway has no
// location on file.
function parseLocation(text) {
  var value = String(text || "").trim()
  var match = value.match(/^(.*?)\s*\[([A-Za-z]{2})\]$/)
  if (!match) return { place: value === "N/A" ? "" : value, country: "" }
  return { place: match[1].trim(), country: match[2].toUpperCase() }
}

// "High (load: Low, uptime: 99%)"
function parsePerformance(text) {
  var value = String(text || "").trim()
  var match = value.match(/^(\w+)\s*\(load:\s*(\w+),\s*uptime:\s*(\d+)%\)$/)
  if (!match) return { score: "", load: "", uptime: -1 }
  return { score: match[1], load: match[2], uptime: parseInt(match[3], 10) }
}

var SCORE_RANK = { High: 3, Medium: 2, Low: 1, Offline: 0 }

function scoreRank(score) {
  var rank = SCORE_RANK[String(score || "")]
  return rank === undefined ? -1 : rank
}

// Collapse a gateway list into the country picker's options, best-scoring
// country first is not what you want here — the list is browsed by name.
function countryOptions(gateways, includeAutomatic) {
  var counts = {}
  var list = gateways || []
  for (var i = 0; i < list.length; i++) {
    var code = String(list[i].country || "")
    if (code === "") continue
    counts[code] = (counts[code] || 0) + 1
  }

  var codes = Object.keys(counts).sort(function(a, b) {
    return countryName(a).localeCompare(countryName(b))
  })

  var options = []
  if (includeAutomatic) {
    options.push({ value: "", label: "Automatic", description: "Let NymVPN choose" })
  }
  for (var c = 0; c < codes.length; c++) {
    options.push({
      value: codes[c],
      label: countryName(codes[c]),
      description: counts[codes[c]] === 1 ? "1 gateway" : counts[codes[c]] + " gateways"
    })
  }
  return options
}

function gatewaysInCountry(gateways, code) {
  var wanted = String(code || "").toUpperCase()
  var result = []
  var list = gateways || []
  for (var i = 0; i < list.length; i++) {
    if (wanted === "" || String(list[i].country) === wanted) result.push(list[i])
  }
  result.sort(function(a, b) {
    var rank = scoreRank(b.score) - scoreRank(a.score)
    if (rank !== 0) return rank
    return String(a.place || a.name).localeCompare(String(b.place || b.name))
  })
  return result
}

function gatewayLabel(gateway) {
  if (!gateway) return ""
  if (gateway.place !== "") return gateway.place
  if (gateway.name !== "") return gateway.name
  return gateway.id.slice(0, 12)
}

function gatewayMeta(gateway) {
  if (!gateway) return ""
  var parts = []
  if (gateway.score !== "") parts.push(gateway.score)
  if (gateway.uptime >= 0) parts.push(gateway.uptime + "% uptime")
  return parts.join(" · ")
}

// -------------------------------------------------------------------- countries

// ISO 3166-1 alpha-2 names, so a country code from the daemon renders as a name
// without the plugin depending on iso-codes being installed. Unknown codes fall
// back to the code itself.
var COUNTRY_NAMES = {
  AD: "Andorra", AE: "United Arab Emirates", AF: "Afghanistan", AG: "Antigua and Barbuda",
  AI: "Anguilla", AL: "Albania", AM: "Armenia", AO: "Angola", AQ: "Antarctica",
  AR: "Argentina", AS: "American Samoa", AT: "Austria", AU: "Australia", AW: "Aruba",
  AX: "Åland Islands", AZ: "Azerbaijan", BA: "Bosnia and Herzegovina", BB: "Barbados",
  BD: "Bangladesh", BE: "Belgium", BF: "Burkina Faso", BG: "Bulgaria", BH: "Bahrain",
  BI: "Burundi", BJ: "Benin", BL: "Saint Barthélemy", BM: "Bermuda",
  BN: "Brunei Darussalam", BO: "Bolivia", BQ: "Bonaire, Sint Eustatius and Saba",
  BR: "Brazil", BS: "Bahamas", BT: "Bhutan", BV: "Bouvet Island", BW: "Botswana",
  BY: "Belarus", BZ: "Belize", CA: "Canada", CC: "Cocos (Keeling) Islands",
  CD: "Congo, The Democratic Republic of the", CF: "Central African Republic", CG: "Congo",
  CH: "Switzerland", CI: "Côte d'Ivoire", CK: "Cook Islands", CL: "Chile", CM: "Cameroon",
  CN: "China", CO: "Colombia", CR: "Costa Rica", CU: "Cuba", CV: "Cabo Verde",
  CW: "Curaçao", CX: "Christmas Island", CY: "Cyprus", CZ: "Czechia", DE: "Germany",
  DJ: "Djibouti", DK: "Denmark", DM: "Dominica", DO: "Dominican Republic", DZ: "Algeria",
  EC: "Ecuador", EE: "Estonia", EG: "Egypt", EH: "Western Sahara", ER: "Eritrea",
  ES: "Spain", ET: "Ethiopia", FI: "Finland", FJ: "Fiji",
  FK: "Falkland Islands (Malvinas)", FM: "Micronesia, Federated States of",
  FO: "Faroe Islands", FR: "France", GA: "Gabon", GB: "United Kingdom", GD: "Grenada",
  GE: "Georgia", GF: "French Guiana", GG: "Guernsey", GH: "Ghana", GI: "Gibraltar",
  GL: "Greenland", GM: "Gambia", GN: "Guinea", GP: "Guadeloupe", GQ: "Equatorial Guinea",
  GR: "Greece", GS: "South Georgia and the South Sandwich Islands", GT: "Guatemala",
  GU: "Guam", GW: "Guinea-Bissau", GY: "Guyana", HK: "Hong Kong",
  HM: "Heard Island and McDonald Islands", HN: "Honduras", HR: "Croatia", HT: "Haiti",
  HU: "Hungary", ID: "Indonesia", IE: "Ireland", IL: "Israel", IM: "Isle of Man",
  IN: "India", IO: "British Indian Ocean Territory", IQ: "Iraq", IR: "Iran", IS: "Iceland",
  IT: "Italy", JE: "Jersey", JM: "Jamaica", JO: "Jordan", JP: "Japan", KE: "Kenya",
  KG: "Kyrgyzstan", KH: "Cambodia", KI: "Kiribati", KM: "Comoros",
  KN: "Saint Kitts and Nevis", KP: "North Korea", KR: "South Korea", KW: "Kuwait",
  KY: "Cayman Islands", KZ: "Kazakhstan", LA: "Laos", LB: "Lebanon", LC: "Saint Lucia",
  LI: "Liechtenstein", LK: "Sri Lanka", LR: "Liberia", LS: "Lesotho", LT: "Lithuania",
  LU: "Luxembourg", LV: "Latvia", LY: "Libya", MA: "Morocco", MC: "Monaco", MD: "Moldova",
  ME: "Montenegro", MF: "Saint Martin (French part)", MG: "Madagascar",
  MH: "Marshall Islands", MK: "North Macedonia", ML: "Mali", MM: "Myanmar", MN: "Mongolia",
  MO: "Macao", MP: "Northern Mariana Islands", MQ: "Martinique", MR: "Mauritania",
  MS: "Montserrat", MT: "Malta", MU: "Mauritius", MV: "Maldives", MW: "Malawi",
  MX: "Mexico", MY: "Malaysia", MZ: "Mozambique", NA: "Namibia", NC: "New Caledonia",
  NE: "Niger", NF: "Norfolk Island", NG: "Nigeria", NI: "Nicaragua", NL: "Netherlands",
  NO: "Norway", NP: "Nepal", NR: "Nauru", NU: "Niue", NZ: "New Zealand", OM: "Oman",
  PA: "Panama", PE: "Peru", PF: "French Polynesia", PG: "Papua New Guinea",
  PH: "Philippines", PK: "Pakistan", PL: "Poland", PM: "Saint Pierre and Miquelon",
  PN: "Pitcairn", PR: "Puerto Rico", PS: "Palestine, State of", PT: "Portugal",
  PW: "Palau", PY: "Paraguay", QA: "Qatar", RE: "Réunion", RO: "Romania", RS: "Serbia",
  RU: "Russian Federation", RW: "Rwanda", SA: "Saudi Arabia", SB: "Solomon Islands",
  SC: "Seychelles", SD: "Sudan", SE: "Sweden", SG: "Singapore",
  SH: "Saint Helena, Ascension and Tristan da Cunha", SI: "Slovenia",
  SJ: "Svalbard and Jan Mayen", SK: "Slovakia", SL: "Sierra Leone", SM: "San Marino",
  SN: "Senegal", SO: "Somalia", SR: "Suriname", SS: "South Sudan",
  ST: "Sao Tome and Principe", SV: "El Salvador", SX: "Sint Maarten (Dutch part)",
  SY: "Syria", SZ: "Eswatini", TC: "Turks and Caicos Islands", TD: "Chad",
  TF: "French Southern Territories", TG: "Togo", TH: "Thailand", TJ: "Tajikistan",
  TK: "Tokelau", TL: "Timor-Leste", TM: "Turkmenistan", TN: "Tunisia", TO: "Tonga",
  TR: "Türkiye", TT: "Trinidad and Tobago", TV: "Tuvalu", TW: "Taiwan", TZ: "Tanzania",
  UA: "Ukraine", UG: "Uganda", UM: "United States Minor Outlying Islands",
  US: "United States", UY: "Uruguay", UZ: "Uzbekistan",
  VA: "Holy See (Vatican City State)", VC: "Saint Vincent and the Grenadines",
  VE: "Venezuela", VG: "Virgin Islands, British", VI: "Virgin Islands, U.S.",
  VN: "Vietnam", VU: "Vanuatu", WF: "Wallis and Futuna", WS: "Samoa", YE: "Yemen",
  YT: "Mayotte", ZA: "South Africa", ZM: "Zambia", ZW: "Zimbabwe"
}

function countryName(code) {
  var key = String(code || "").toUpperCase()
  if (key === "") return "Automatic"
  return COUNTRY_NAMES[key] || key
}
