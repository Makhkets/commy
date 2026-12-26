#!/usr/bin/env bash
#
# A panel and a set of live servers for the app running in an Android emulator.
#
#   XRAY_BIN=/path/to/xray scripts/emulator_stand.sh start   # servers + subscription
#   scripts/emulator_stand.sh links                          # the links, one per line
#   scripts/emulator_stand.sh probe                          # a traffic probe, into the emulator
#   scripts/emulator_stand.sh profile                        # a local split-DNS profile link
#   scripts/emulator_stand.sh profile-lists                  # a local geo/ads profile link
#   scripts/emulator_stand.sh stop
#
# STAND_ISOLATED=1 uses numeric node addresses and blocks all proxy egress
# except the local HTTP and DNS fixtures. In Settings > Ping, set the test URL to
# http://203.0.113.10/generate_204 for a successful, completely local probe.
# /slow?mb=N sends one MiB per second so a transfer can be inspected live.
# Set DNS to udp://203.0.113.53 through the tunnel and udp://10.0.2.2:18553
# directly, then run probe dns <name>.stand.test to check the chosen resolver.
# For profile-lists set the list source to http://10.0.2.2:18555/{tag}.srs
# before activating the profile. Never use public lists for these checks.
#
# Everything listens on 127.0.0.1. Inside the emulator that is 10.0.2.2 — the
# emulator maps its gateway to the host's loopback — so nothing here is reachable
# from the network the machine is on, and the throwaway keys below protect
# nothing on purpose.
#
# What comes up:
#
#   Xray        VLESS REALITY Vision (18443), REALITY gRPC (18444), REALITY
#               XHTTP (18445), TLS XHTTP h2 (18446), Trojan TLS (18447),
#               Shadowsocks 2022 (18448), VMess WebSocket (18449)
#   door        a second front door to the TLS XHTTP inbound (18452): a TCP
#               relay, as a CDN would be, for the node whose downloadSettings
#               sends the download through it. It counts what it carries into
#               door.log — "down" is the download, "up" should stay small.
#   core        Hysteria2 (18450/udp) and TUIC (18451/udp) — our pinned
#               sing-box (core/cmd/devbox), built here from the patched modules
#   panel       http://10.0.2.2:18080/sub/<token> — a subscription the way
#               Remnawave serves one: base64 list, subscription-userinfo,
#               profile-title, announce. Tokens starting with "hwid" behave like
#               a panel with a device limit of one: no x-hwid header gets the
#               "App not supported" stub, a second device gets "device limit".
#               Every request is logged with its headers to panel.log.
#   blob        http://203.0.113.10/blob?mb=N inside the tunnel — a documentation
#               address the servers redirect to a local endpoint that answers
#               with N MiB (/digest gives their SHA-256). Throughput and
#               continuity checks without the internet: this address exists
#               only on the far side of a proxy, so a request that reaches it
#               went through the tunnel, and one that leaked goes nowhere.
#
# Servers are addressed by NAME (10.0.2.2.nip.io, a public wildcard DNS name
# that resolves to 10.0.2.2) unless STAND_HOST says otherwise: a node written
# as an IP never exercises the resolver that turns a node's host into an
# address, and that resolver was the reason the tunnel carried nothing until
# session 11 (docs/17-agent-handoff.md).
#
# The probe (`probe` above) is a static binary pushed to /data/local/tmp. It is
# what makes "did traffic get through, and when did it stop" a measurement
# rather than a look at the screen:
#
#   adb shell /data/local/tmp/probe get 'http://203.0.113.10/blob?mb=16'
#   adb shell /data/local/tmp/probe loop 'http://203.0.113.10/blob?mb=0' 250 60
#
# `get` prints bytes, time, speed and the SHA-256 (compare with
# http://127.0.0.1:18090/digest?mb=16 on the host); `loop` prints one line per
# request, so a network change or a crash in the middle shows up as a run of
# FAIL lines with timestamps. Run it as an ordinary app would be with
# `adb shell su 2000 …` on a rootable image: root is exempt from the always-on
# kill switch, uid 2000 is not.
#
# Where to look while testing:
#   $STAND_DIR/xray-access.log   every connection a client made through Xray,
#                                with its destination — the proof that traffic
#                                went through the tunnel and not beside it
#   $STAND_DIR/core.log          the same for Hysteria2 and TUIC
#   $STAND_DIR/panel.log         subscription requests and their headers
#
# Xray is NOT downloaded here: point XRAY_BIN at a release from
# https://github.com/XTLS/Xray-core/releases. Needs go, python3 and openssl.

set -uo pipefail

readonly REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly CORE_DIR="${REPO_ROOT}/core"
readonly STAND_DIR="${STAND_DIR:-${TMPDIR:-/tmp}/commy-stand}"
readonly ISOLATED="${STAND_ISOLATED:-0}"
case "${ISOLATED}" in
  0) readonly HOST="${STAND_HOST:-10.0.2.2.nip.io}" ;;
  1) readonly HOST="10.0.2.2" ;;
  *) echo "STAND_ISOLATED must be 0 or 1." >&2; exit 1 ;;
esac
readonly SNI="stand.test"

readonly UUID="4f6a3b2c-9d1e-4c5a-8b7f-0123456789ab"
readonly PASSWORD="commy-stand-password"
# 16 random bytes, base64 — the key size 2022-blake3-aes-128-gcm wants.
readonly SS_KEY="bIRlc3RhbmQta2V5LTE2Yg=="
# The same throwaway REALITY pair scripts/xhttp_interop.sh uses.
readonly REALITY_PRIVATE="OM6hs0J8f634S9InrMZ1IHVgiqRD4vtOM48EkKZFPW0"
readonly REALITY_PUBLIC="EDz_uy9HLU1rYpRN9VKIPOpFqCGbvs9oHlxZBwwwWSc"
readonly SHORT_ID="0123456789abcdef"
readonly DECOY_PORT=18440 PANEL_PORT=18080 BLOB_PORT=18090 DOOR_PORT=18452
readonly BLOB_IP="203.0.113.10"
readonly DNS_IP="203.0.113.53" DNS_DIRECT_PORT=18553 DNS_REMOTE_PORT=18554

die() { printf '\n\033[31merror:\033[0m %s\n\n' "$*" >&2; exit 1; }
say() { printf '\033[36m==>\033[0m %s\n' "$*"; }

links() {
  local vmess split
  # The upload straight to an address, the download through the door found by
  # name: the deployment downloadSettings is for, and the one where the
  # transport, not sing-box, has to resolve the download server.
  split="$(python3 -c 'import json, sys, urllib.parse
host, sni, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
route = {"downloadSettings": {"address": host, "port": port, "network": "xhttp",
         "security": "tls", "tlsSettings": {"serverName": sni, "alpn": ["h2"],
         "fingerprint": "chrome", "allowInsecure": True},
         "xhttpSettings": {"path": "/xt"}}}
print(urllib.parse.quote(json.dumps(route, separators=(",", ":")), safe=""))' \
    "${HOST}" "${SNI}" "${DOOR_PORT}")"
  vmess="$(printf '{"v":"2","ps":"🇺🇸 VMess WS","add":"%s","port":"18449","id":"%s","aid":"0","scy":"auto","net":"ws","type":"none","host":"","path":"/vm","tls":""}' \
    "${HOST}" "${UUID}" | base64 -w0)"
  cat <<LINKS
vless://${UUID}@${HOST}:18443?security=reality&encryption=none&pbk=${REALITY_PUBLIC}&fp=chrome&type=tcp&flow=xtls-rprx-vision&sni=${SNI}&sid=${SHORT_ID}#🇳🇱 REALITY Vision
vless://${UUID}@${HOST}:18444?security=reality&encryption=none&pbk=${REALITY_PUBLIC}&fp=chrome&type=grpc&serviceName=grpc&sni=${SNI}&sid=${SHORT_ID}#🇩🇪 REALITY gRPC
vless://${UUID}@${HOST}:18445?security=reality&encryption=none&pbk=${REALITY_PUBLIC}&fp=chrome&type=xhttp&path=%2Fxh&mode=auto&sni=${SNI}&sid=${SHORT_ID}#🇫🇮 REALITY XHTTP
vless://${UUID}@${HOST}:18446?security=tls&encryption=none&type=xhttp&path=%2Fxt&mode=auto&sni=${SNI}&alpn=h2&fp=chrome&allowInsecure=1#🇸🇪 TLS XHTTP
vless://${UUID}@10.0.2.2:18446?security=tls&encryption=none&type=xhttp&path=%2Fxt&mode=packet-up&sni=${SNI}&alpn=h2&fp=chrome&allowInsecure=1&extra=${split}#🇳🇴 TLS XHTTP, download apart
trojan://${PASSWORD}@${HOST}:18447?security=tls&sni=${SNI}&type=tcp&allowInsecure=1#🇫🇷 Trojan
ss://$(printf '2022-blake3-aes-128-gcm:%s' "${SS_KEY}" | base64 -w0)@${HOST}:18448#🇬🇧 Shadowsocks 2022
vmess://${vmess}
hysteria2://${PASSWORD}@${HOST}:18450?sni=${SNI}&insecure=1#🇯🇵 Hysteria2
tuic://${UUID}:${PASSWORD}@${HOST}:18451?sni=${SNI}&alpn=h3&congestion_control=bbr&allow_insecure=1#🇸🇬 TUIC
LINKS
}

# A user must preview, confirm and activate this profile in the app.
# Neither resolver URLs nor the connectivity check are shared by the link.
profile() {
  python3 - "${1:-dns}" <<'PY'
import base64
import json
import sys

profile = {
    "v": 1,
    "lan": True,
    "ads": False,
    "name": "Split DNS",
    "mode": "rules",
    "rules": [
        ["domain:proxy.stand.test", "proxy"],
        ["domain:allowed.deny.stand.test", "proxy"],
        ["domain_suffix:deny.stand.test", "block"],
        ["domain_suffix:stand.test", "direct"],
    ],
}
if sys.argv[1] == "lists":
    profile = {
        "v": 1,
        "lan": False,
        "ads": True,
        "name": "Stand lists",
        "mode": "rules",
        "rules": [
            ["geosite:ru", "block"],
            ["geoip:ru,private", "block"],
            ["ip_cidr:10.0.2.2/32", "direct"],
        ],
    }
data = json.dumps(profile, separators=(",", ":")).encode()
print("commy://routing/" + base64.urlsafe_b64encode(data).decode().rstrip("="))
PY
}

profile_lists() {
  profile lists
}

xray_config() {
  local cert="${STAND_DIR}/cert.pem" key="${STAND_DIR}/key.pem"
  local reality="\"security\": \"reality\", \"realitySettings\": {\"target\": \"127.0.0.1:${DECOY_PORT}\", \"serverNames\": [\"${SNI}\"], \"privateKey\": \"${REALITY_PRIVATE}\", \"shortIds\": [\"${SHORT_ID}\"]}"
  local tls="\"security\": \"tls\", \"tlsSettings\": {\"certificates\": [{\"certificateFile\": \"${cert}\", \"keyFile\": \"${key}\"}]"
  local fallback='{"tag":"direct","protocol":"freedom","settings":{"finalRules":[{"action":"allow"}]}}'
  local fixture='' dns_rule='' dns_outbound=''
  if [[ "${ISOLATED}" == 1 ]]; then
    # Xray uses its first outbound for any destination with no matching rule.
    fallback='{"tag":"blocked","protocol":"blackhole"}'
    fixture='"network":"tcp","port":"80",'
    printf -v dns_rule ', {"type":"field","ip":["%s"],"network":"udp","port":"53","outboundTag":"resolver"}' "${DNS_IP}"
    printf -v dns_outbound ', {"tag":"resolver","protocol":"freedom","settings":{"redirect":"127.0.0.1:%s","finalRules":[{"action":"allow"}]}}' "${DNS_REMOTE_PORT}"
  fi
  cat <<JSON
{ "log": {"loglevel": "info", "access": "${STAND_DIR}/xray-access.log", "error": "${STAND_DIR}/xray.log"},
  "inbounds": [
    { "tag": "reality-vision", "listen": "127.0.0.1", "port": 18443, "protocol": "vless",
      "settings": {"clients": [{"id": "${UUID}", "flow": "xtls-rprx-vision"}], "decryption": "none"},
      "streamSettings": {"network": "tcp", ${reality}} },
    { "tag": "reality-grpc", "listen": "127.0.0.1", "port": 18444, "protocol": "vless",
      "settings": {"clients": [{"id": "${UUID}"}], "decryption": "none"},
      "streamSettings": {"network": "grpc", "grpcSettings": {"serviceName": "grpc"}, ${reality}} },
    { "tag": "reality-xhttp", "listen": "127.0.0.1", "port": 18445, "protocol": "vless",
      "settings": {"clients": [{"id": "${UUID}"}], "decryption": "none"},
      "streamSettings": {"network": "xhttp", "xhttpSettings": {"path": "/xh", "mode": "auto"}, ${reality}} },
    { "tag": "tls-xhttp", "listen": "127.0.0.1", "port": 18446, "protocol": "vless",
      "settings": {"clients": [{"id": "${UUID}"}], "decryption": "none"},
      "streamSettings": {"network": "xhttp", "xhttpSettings": {"path": "/xt", "mode": "auto"}, ${tls}, "alpn": ["h2"]}} },
    { "tag": "trojan", "listen": "127.0.0.1", "port": 18447, "protocol": "trojan",
      "settings": {"clients": [{"password": "${PASSWORD}"}]},
      "streamSettings": {"network": "tcp", ${tls}}} },
    { "tag": "ss2022", "listen": "127.0.0.1", "port": 18448, "protocol": "shadowsocks",
      "settings": {"method": "2022-blake3-aes-128-gcm", "password": "${SS_KEY}", "network": "tcp,udp"} },
    { "tag": "vmess-ws", "listen": "127.0.0.1", "port": 18449, "protocol": "vmess",
      "settings": {"clients": [{"id": "${UUID}"}]},
      "streamSettings": {"network": "ws", "wsSettings": {"path": "/vm"}} }
  ],
  "routing": {"rules": [{"type": "field", "ip": ["${BLOB_IP}"], ${fixture}"outboundTag": "blob"}${dns_rule}]},
  "outbounds": [
    ${fallback},
    {"tag": "blob", "protocol": "freedom",
     "settings": {"redirect": "127.0.0.1:${BLOB_PORT}", "finalRules": [{"action": "allow"}]}}${dns_outbound}
  ] }
JSON
}

core_config() {
  local fixture='"action":"route-options"' fallback=''
  if [[ "${ISOLATED}" == 1 ]]; then
    # Make the redirect terminal. The catch-all must never go direct.
    fixture='"network":"tcp","port":80,"action":"route","outbound":"direct"'
    printf -v fallback ', {"ip_cidr":["%s/32"],"network":"udp","port":53,"action":"route","outbound":"direct","override_address":"127.0.0.1","override_port":%s}, {"action":"reject"}' \
      "${DNS_IP}" "${DNS_REMOTE_PORT}"
  fi
  local tls="\"tls\": {\"enabled\": true, \"server_name\": \"${SNI}\", \"alpn\": [\"h3\"], \"certificate_path\": \"${STAND_DIR}/cert.pem\", \"key_path\": \"${STAND_DIR}/key.pem\"}"
  cat <<JSON
{ "log": {"level": "info", "timestamp": true, "output": "${STAND_DIR}/core.log"},
  "inbounds": [
    {"type": "hysteria2", "tag": "hysteria2", "listen": "127.0.0.1", "listen_port": 18450,
     "users": [{"password": "${PASSWORD}"}], ${tls}},
    {"type": "tuic", "tag": "tuic", "listen": "127.0.0.1", "listen_port": 18451,
     "users": [{"uuid": "${UUID}", "password": "${PASSWORD}"}], "congestion_control": "bbr", ${tls}}
  ],
  "route": {"rules": [{"ip_cidr": ["${BLOB_IP}/32"], ${fixture},
                       "override_address": "127.0.0.1", "override_port": ${BLOB_PORT}}${fallback}],
            "final": "direct"},
  "outbounds": [{"type": "direct", "tag": "direct"}] }
JSON
}

panel_py() {
  cat <<'PY'
import base64, http.server, json, socketserver, sys, time

port, links_file, log_file = int(sys.argv[1]), sys.argv[2], sys.argv[3]
DEVICE_LIMIT = 1
devices = {}

def stub(remark):
    # What Remnawave sends instead of servers: one line at 0.0.0.0:1 whose
    # name is the message (hwidNotSupportedRemarks / hwidMaxDevicesRemarks).
    return ("vless://00000000-0000-0000-0000-000000000000@0.0.0.0:1"
            "?encryption=none&type=tcp#" + remark)

def b64(text):
    return "base64:" + base64.b64encode(text.encode()).decode()

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *args):
        pass
    def do_GET(self):
        headers = {k.lower(): v for k, v in self.headers.items()}
        parts = self.path.split("?")[0].strip("/").split("/")
        token = parts[1] if len(parts) >= 2 and parts[0] == "sub" else None
        verdict = "servers"
        if token is None:
            self.send_response(404); self.send_header("Content-Length", "0"); self.end_headers()
            verdict = "not found"
        else:
            body = open(links_file, encoding="utf-8").read().strip()
            if token.startswith("hwid"):
                hwid = headers.get("x-hwid")
                known = devices.setdefault(token, [])
                if not hwid:
                    body, verdict = stub("App not supported"), "stub: no x-hwid"
                elif hwid not in known and len(known) >= DEVICE_LIMIT:
                    body, verdict = stub("Device limit reached"), "stub: device limit"
                elif hwid not in known:
                    known.append(hwid)
            payload = base64.b64encode(body.encode()).decode().encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("profile-title", b64("🧪 Commy stand"))
            self.send_header("profile-update-interval", "12")
            self.send_header("subscription-userinfo",
                             "upload=1073741824; download=5368709120; "
                             "total=107374182400; expire=%d" % (time.time() + 30 * 86400))
            self.send_header("announce", b64("Test stand on the developer machine"))
            self.send_header("support-url", "https://github.com/Makhkets/commy")
            self.end_headers()
            self.wfile.write(payload)
        with open(log_file, "a", encoding="utf-8") as log:
            log.write(json.dumps({"time": time.strftime("%H:%M:%S"), "path": self.path,
                                  "verdict": verdict, "headers": headers},
                                 ensure_ascii=False) + "\n")

class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

Server(("127.0.0.1", port), Handler).serve_forever()
PY
}

door_py() {
  cat <<'PY'
import socket, sys, threading, time

listen, target, log = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
totals = {"down": 0, "up": 0, "connections": 0}
lock = threading.Lock()

def pump(src, dst, label):
    try:
        while True:
            data = src.recv(1 << 16)
            if not data:
                break
            dst.sendall(data)
            with lock:
                totals[label] += len(data)
    except OSError:
        pass
    try:
        dst.shutdown(socket.SHUT_WR)
    except OSError:
        pass

def report():
    while True:
        with lock:
            text = "".join(f"{k} {v}\n" for k, v in totals.items())
        with open(log, "w") as f:
            f.write(text)
        time.sleep(0.5)

threading.Thread(target=report, daemon=True).start()
server = socket.create_server(("127.0.0.1", listen))
while True:
    client, _ = server.accept()
    try:
        upstream = socket.create_connection(("127.0.0.1", target))
    except OSError:
        client.close()
        continue
    with lock:
        totals["connections"] += 1
    threading.Thread(target=pump, args=(client, upstream, "up"), daemon=True).start()
    threading.Thread(target=pump, args=(upstream, client, "down"), daemon=True).start()
PY
}

decoy_py() {
  cat <<'PY'
import socket, socketserver, ssl, sys

port, cert, key = int(sys.argv[1]), sys.argv[2], sys.argv[3]
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.minimum_version = ssl.TLSVersion.TLSv1_3
context.load_cert_chain(cert, key)
BODY = b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"

class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(15)
        try:
            with context.wrap_socket(self.request, server_side=True) as tls:
                tls.recv(4096)
                tls.sendall(BODY)
        except (OSError, ssl.SSLError):
            pass

class Server(socketserver.ThreadingMixIn, socketserver.TCPServer):
    daemon_threads = True
    allow_reuse_address = True

Server(("127.0.0.1", port), Handler).serve_forever()
PY
}

probe_go() {
  cat <<'GO'
// probe runs inside the emulator and says whether traffic gets through, how
// fast, and when it stops and starts again. URLs carry an IP because Android
// has no /etc/resolv.conf. Only the dns command performs explicit lookups.
package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
)

func main() {
	if len(os.Args) < 3 {
		fmt.Fprintln(os.Stderr, "usage: probe dns <name>.stand.test | probe get <url> | probe body <url> [host] | probe loop <url> <every-ms> <seconds>")
		os.Exit(2)
	}
	switch os.Args[1] {
	case "dns":
		os.Exit(lookup(os.Args[2]))
	case "get":
		os.Exit(get(os.Args[2]))
	case "body":
		host := ""
		if len(os.Args) > 3 {
			host = os.Args[3]
		}
		os.Exit(body(os.Args[2], host))
	case "loop":
		if len(os.Args) != 5 {
			fmt.Println("usage: probe loop <url> <every-ms> <seconds>")
			os.Exit(2)
		}
		every, _ := strconv.Atoi(os.Args[3])
		seconds, _ := strconv.Atoi(os.Args[4])
		if every <= 0 || seconds <= 0 {
			fmt.Println("FAIL interval and duration must be positive")
			os.Exit(2)
		}
		loop(os.Args[2], time.Duration(every)*time.Millisecond, time.Duration(seconds)*time.Second)
	default:
		fmt.Println("FAIL unknown command")
		os.Exit(2)
	}
}

// DNS is directed only to the local TUN resolver. A rooted emulator must
// run this as uid 2000, just like a real application's DNS traffic.
func lookup(name string) int {
	name = strings.TrimSuffix(strings.ToLower(name), ".")
	if !strings.HasSuffix(name, ".stand.test") {
		fmt.Println("FAIL expected a name below stand.test")
		return 2
	}
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	resolver := &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, "172.19.0.2:53")
		},
	}
	answers, err := resolver.LookupIP(ctx, "ip4", name+".")
	if err != nil || len(answers) == 0 {
		fmt.Println("FAIL no IPv4 answer")
		return 1
	}
	fmt.Println("OK", answers[0])
	return 0
}

func client(timeout time.Duration) *http.Client {
	return &http.Client{Timeout: timeout, Transport: &http.Transport{DisableKeepAlives: true}}
}

func get(url string) int {
	start := time.Now()
	resp, err := client(120 * time.Second).Get(url)
	if err != nil {
		fmt.Printf("FAIL %v after %s\n", err, time.Since(start).Round(time.Millisecond))
		return 1
	}
	defer resp.Body.Close()
	hash := sha256.New()
	n, err := io.Copy(hash, resp.Body)
	took := time.Since(start)
	if err != nil {
		fmt.Printf("FAIL after %d bytes: %v\n", n, err)
		return 1
	}
	fmt.Printf("OK %d bytes in %s, %.2f MB/s, sha256 %s\n", n, took.Round(time.Millisecond),
		float64(n)/took.Seconds()/1e6, hex.EncodeToString(hash.Sum(nil)))
	return 0
}

// body prints what one GET answers, with the Host header set by hand and no
// redirect followed — how a probe that resolves no names asks an address
// echo which server the traffic left through:
//
//	probe body 'http://208.95.112.1/line/?fields=query,country' ip-api.com
func body(url, host string) int {
	req, err := http.NewRequest(http.MethodGet, url, nil)
	if err != nil {
		fmt.Println("FAIL", err)
		return 1
	}
	if host != "" {
		req.Host = host
	}
	c := client(15 * time.Second)
	c.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := c.Do(req)
	if err != nil {
		fmt.Println("FAIL", err)
		return 1
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(resp.Body, 600))
	fmt.Printf("HTTP %d\n%s\n", resp.StatusCode, data)
	return 0
}

func loop(url string, every, total time.Duration) {
	c := client(every*4 + time.Second)
	deadline := time.Now().Add(total)
	for time.Now().Before(deadline) {
		start := time.Now()
		resp, err := c.Get(url)
		stamp := start.Format("15:04:05.000")
		if err != nil {
			fmt.Printf("%s FAIL %v\n", stamp, err)
		} else {
			n, _ := io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
			fmt.Printf("%s OK %d %s\n", stamp, n, time.Since(start).Round(time.Millisecond))
		}
		if rest := every - time.Since(start); rest > 0 {
			time.Sleep(rest)
		}
	}
}
GO
}

probe() {
  command -v adb >/dev/null 2>&1 || die "adb is not on PATH."
  local dir="${STAND_DIR}/probe"
  mkdir -p "${dir}"
  probe_go > "${dir}/main.go"
  printf 'module probe\n\ngo 1.24\n' > "${dir}/go.mod"
  # linux/amd64, static: the x86_64 emulator runs it as it is.
  ( cd "${dir}" && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath \
      -ldflags "-s -w" -o probe . ) || die "the probe did not build."
  adb push "${dir}/probe" /data/local/tmp/probe >/dev/null || die "adb push failed."
  adb shell chmod 755 /data/local/tmp/probe
  say "probe is at /data/local/tmp/probe"
}

start() {
  [[ -x "${XRAY_BIN:-}" ]] || die "XRAY_BIN must point at an xray binary.
   Get one from https://github.com/XTLS/Xray-core/releases — this script
   downloads nothing."
  for tool in go python3 openssl; do
    command -v "${tool}" >/dev/null 2>&1 || die "${tool} is not on PATH."
  done
  [[ -f "${STAND_DIR}/pids" ]] && die "already running — scripts/emulator_stand.sh stop"
  mkdir -p "${STAND_DIR}"

  say "building the pinned core from the patched modules"
  local tags modfile
  tags="$(grep -oP '(?<=^readonly TAGS=")[^"]+' "${REPO_ROOT}/scripts/build_core.sh")"
  modfile="$(cd "${CORE_DIR}" && go run ./cmd/overlaygen)" || die "overlaygen failed."
  ( cd "${CORE_DIR}" && go build -modfile="${modfile}" -tags "${tags}" \
      -ldflags "-checklinkname=0" -o "${STAND_DIR}/devbox" ./cmd/devbox ) || die "the core did not build."
  if [[ "${ISOLATED}" == 1 ]]; then
    ( cd "${CORE_DIR}" && go build -modfile="${modfile}" -tags "${tags}" \
        -ldflags "-checklinkname=0" -o "${STAND_DIR}/standrules" ./cmd/standrules ) || die "the list server did not build."
  fi

  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "${STAND_DIR}/key.pem" -out "${STAND_DIR}/cert.pem" -days 30 -subj "/CN=${SNI}" \
    -addext "subjectAltName=DNS:${SNI},DNS:${HOST}" 2>/dev/null || die "openssl failed."
  links > "${STAND_DIR}/links.txt"
  xray_config > "${STAND_DIR}/xray.json"
  core_config > "${STAND_DIR}/core.json"
  panel_py > "${STAND_DIR}/panel.py"
  cp "${REPO_ROOT}/scripts/stand_http.py" "${STAND_DIR}/blob.py" || die "could not stage the HTTP fixture."
  decoy_py > "${STAND_DIR}/decoy.py"
  door_py > "${STAND_DIR}/door.py"

  local pids=()
  # What REALITY borrows its handshake from: any TLS 1.3 server will do — as
  # long as it serves more than one connection at a time. `openssl s_server`
  # does not: a session cut off mid-handshake (a phone losing Wi-Fi) held it
  # until Xray timed out, and every REALITY handshake behind it waited ~75 s.
  # That looked exactly like a tunnel that does not survive a network change.
  setsid python3 "${STAND_DIR}/decoy.py" "${DECOY_PORT}" "${STAND_DIR}/cert.pem" \
    "${STAND_DIR}/key.pem" > "${STAND_DIR}/decoy.out" 2>&1 < /dev/null & pids+=($!)
  setsid "${XRAY_BIN}" run -c "${STAND_DIR}/xray.json" > "${STAND_DIR}/xray.out" 2>&1 < /dev/null & pids+=($!)
  setsid "${STAND_DIR}/devbox" "${STAND_DIR}/core.json" > "${STAND_DIR}/core.out" 2>&1 < /dev/null & pids+=($!)
  setsid python3 "${STAND_DIR}/panel.py" "${PANEL_PORT}" "${STAND_DIR}/links.txt" \
    "${STAND_DIR}/panel.log" > "${STAND_DIR}/panel.out" 2>&1 < /dev/null & pids+=($!)
  setsid python3 "${STAND_DIR}/blob.py" "${BLOB_PORT}" > "${STAND_DIR}/blob.out" 2>&1 < /dev/null & pids+=($!)
  setsid python3 "${STAND_DIR}/door.py" "${DOOR_PORT}" 18446 "${STAND_DIR}/door.log" \
    > "${STAND_DIR}/door.out" 2>&1 < /dev/null & pids+=($!)
  if [[ "${ISOLATED}" == 1 ]]; then
    setsid python3 "${REPO_ROOT}/scripts/stand_dns.py" "${DNS_DIRECT_PORT}" "${DNS_REMOTE_PORT}" \
      > "${STAND_DIR}/dns.out" 2>&1 < /dev/null & pids+=($!)
    setsid "${STAND_DIR}/standrules" > "${STAND_DIR}/standrules.out" 2>&1 < /dev/null & pids+=($!)
  fi
  printf '%s\n' "${pids[@]}" > "${STAND_DIR}/pids"
  sleep 2

  local pid dead=0
  for pid in "${pids[@]}"; do kill -0 "${pid}" 2>/dev/null || dead=1; done
  if [[ ${dead} -eq 1 ]]; then
    tail -n 5 "${STAND_DIR}"/*.out >&2
    stop
    die "a server did not stay up; the lines above say which."
  fi
  say "Xray: $("${XRAY_BIN}" version | head -1)"
  if [[ "${ISOLATED}" == 1 ]]; then
    say "local fixtures only. In Settings > Ping set http://${BLOB_IP}/generate_204"
    echo "    DNS            udp://${DNS_IP} (tunnel), udp://10.0.2.2:${DNS_DIRECT_PORT} (direct)"
    echo "    lists          http://10.0.2.2:18555/{tag}.srs"
  fi
  say "up. In the emulator:"
  echo "    subscription   http://10.0.2.2:${PANEL_PORT}/sub/stand"
  echo "    with HWID      http://10.0.2.2:${PANEL_PORT}/sub/hwid-stand"
  echo "    through it     http://${BLOB_IP}/blob?mb=8  (only reachable through a proxy)"
  echo "    logs           ${STAND_DIR}/{xray-access,core,panel,door}.log"
}

stop() {
  [[ -f "${STAND_DIR}/pids" ]] || { say "not running"; return 0; }
  local pid
  while read -r pid; do
    [[ -n "${pid}" ]] && kill -- "-${pid}" 2>/dev/null
  done < "${STAND_DIR}/pids"
  rm -f "${STAND_DIR}/pids"
  say "stopped"
}

# The contract tests source the configuration builders without starting servers.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
  return 0
fi

case "${1:-}" in
  start) start ;;
  stop) stop ;;
  links) links ;;
  probe) probe ;;
  profile) profile ;;
  profile-lists) profile_lists ;;
  *) die "usage: scripts/emulator_stand.sh start | stop | links | probe | profile | profile-lists" ;;
esac
