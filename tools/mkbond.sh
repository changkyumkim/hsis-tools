#!/usr/bin/env bash
#
# mkbond.sh - network bonding setup for Ubuntu and RHEL
#
#   Ubuntu 22.04 / 24.04 / 26.04         -> netplan
#   RHEL 8 / 9 / 10 (Rocky, Alma, ...)   -> NetworkManager (nmcli)
#
# The OS is detected from /etc/os-release. Both paths ask the same questions:
# bond mode, member interfaces, IP / netmask / gateway (optional: DNS, MTU,
# VLAN ID), show the plan, back up the current config, apply the new one and
# roll back automatically if you do not confirm within 60 seconds.
#
# Ubuntu : moves /etc/netplan/*.yaml to /etc/netplan/bak/<timestamp>/ and
#          writes /etc/netplan/00-installer-config.yaml
# RHEL   : copies all connection profiles to /etc/NetworkManager/bak/<timestamp>/,
#          deletes only the profiles that conflict with the new bond and
#          creates the bond with nmcli (other profiles are left alone)
#
# Usage
#   sudo ./mkbond.sh                  # interactive
#   sudo ./mkbond.sh --dry-run        # show what would be done, change nothing
#   sudo ./mkbond.sh --ifaces "ens1f0 ens1f1" --mode 802.3ad \
#        --ip 192.168.10.10 --netmask 255.255.255.0 --gw 192.168.10.1 --yes
#
# Run with --help for all options.

set -u

VERSION="1.2"
NETPLAN_DIR="${NETPLAN_DIR:-/etc/netplan}"   # override only for testing
OUT_NAME="00-installer-config.yaml"
NM_KEYDIR="/etc/NetworkManager/system-connections"
NM_IFCFGDIR="/etc/sysconfig/network-scripts"
NM_BAK_ROOT="/etc/NetworkManager/bak"
CLOUD_DIR="/etc/cloud/cloud.cfg.d"
CLOUD_CFG="$CLOUD_DIR/99-disable-network-config.cfg"
LOG_FILE="/var/log/mkbond.log"
OS_RELEASE="${OS_RELEASE:-/etc/os-release}"   # override only for testing
SYS_NET="${SYS_NET:-/sys/class/net}"          # override only for testing

# kernel bonding mode numbers 0..6 map to these names
MODES=(balance-rr active-backup balance-xor broadcast 802.3ad balance-tlb balance-alb)

BOND=""; IFACES_RAW=""; MODE_RAW=""; IP=""; NETMASK=""
GW=""; DNS=""; MTU=""; VLAN=""
GW_SET=0; DNS_SET=0; MTU_SET=0; VLAN_SET=0
LACP_RATE=""; HASH=""; PRIMARY=""
RENDERER=""; BACKEND=""
ASSUME_YES=0; DRY_RUN=0; NO_APPLY=0; FORCE=0; KEEP_CLOUD=0
RB_TIMEOUT=60

MODE=""; PREFIX=""
IFACES=(); PHYS=(); DNS_LIST=(); OLD_FILES=(); CMD=()
BAK_DIR=""; OUT_FILE=""; YAML=""; TS=""
DO_CLOUD=0; CLOUD_CREATED=0; BOND_PREEXIST=0
OS_ID=""; OS_LIKE=""; OS_VER=""; OS_MAJOR=""; OS_NAME="unknown"
NM_NEW=0; NM_HAVE=0
NM_DEL_UUIDS=(); NM_DEL_DESC=(); NM_DEL_FILES=(); NM_REUP_UUIDS=(); NM_KEPT_VLANS=(); NM_CREATED=()
SKIP_BOND=0; EXTRA_RAW=""; EX_START=""; EX_MASK=""; EX_STEP=""; EX_MTU=""; EX_MTU_SET=0; EX_PREFIX=""
EX_IF=(); EX_IP=()
TEST_MODE=0
[ "$NETPLAN_DIR" != "/etc/netplan" ] && TEST_MODE=1
INTERACTIVE=0
[ -t 0 ] && INTERACTIVE=1

# ----------------------------------------------------------------- output --
if [ -t 1 ]; then
  C_R=$'\e[31m'; C_Y=$'\e[33m'; C_G=$'\e[32m'; C_B=$'\e[1m'; C_N=$'\e[0m'
else
  C_R=""; C_Y=""; C_G=""; C_B=""; C_N=""
fi
info() { printf '%s\n' "$*"; }
ok()   { printf '%s[ OK ]%s %s\n' "$C_G" "$C_N" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$C_Y" "$C_N" "$*"; }
err()  { printf '%s[FAIL]%s %s\n' "$C_R" "$C_N" "$*" >&2; }
die()  { err "$*"; exit 1; }
hr()   { printf '%s\n' "------------------------------------------------------------"; }
record() {   # key events also go to the log file
  [ "$DRY_RUN" = 1 ] && return 0
  printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG_FILE" 2>/dev/null
  return 0
}

usage() {
  cat <<EOF
mkbond v$VERSION - network bonding setup
  Ubuntu 22.04 / 24.04 / 26.04 (netplan), RHEL 8 / 9 / 10 (nmcli)

Usage: sudo $0 [options]
Anything not given as an option is asked interactively.

Required values
  --ifaces "A B"     member interfaces (space or comma separated)
  --mode MODE        bonding mode, name or kernel number:
                       0 balance-rr   1 active-backup  2 balance-xor
                       3 broadcast    4 802.3ad (LACP) 5 balance-tlb
                       6 balance-alb
  --ip ADDR          IPv4 address (192.168.10.10 or 192.168.10.10/24)
  --netmask MASK     255.255.255.0 or 24

Optional values ("none" = leave out)
  --gw ADDR          default gateway
  --dns "A B"        DNS servers
  --mtu N            MTU (e.g. 9000)
  --vlan ID          tagged VLAN on top of the bond (IP goes on bondX.ID)
  --bond NAME        bond name (default: bond0)
  --lacp-rate R      fast | slow            (802.3ad, default: fast)
  --hash POLICY      layer2 | layer2+3 | layer3+4 | encap2+3 | encap3+4
                     (802.3ad / balance-xor, default: layer3+4)
  --primary IFACE    primary member         (active-backup, default: first)

Other interfaces with their own IP, e.g. InfiniBand ports (Ubuntu only)
  --extra "A B"      interfaces: names, numbers, a range like 4-11, or "ib"
                     (= all InfiniBand ports). Sorted by PCI slot.
  --extra-ip ADDR    IP of the first one; the rest follow in order
  --extra-step S     last  = last number +1, same subnet (default)
                     third = third number +1, one subnet per interface
  --extra-mask MASK  netmask for them (default: 24)
  --extra-mtu N      MTU for them
  --no-bond          do not create a bond, only set the IPs above

Behaviour
  --dry-run          show the plan, change nothing
  --yes              no questions: use defaults, apply, keep the result
  --rollback-timeout N   seconds to wait for confirmation after apply
                         (default: 60, 0 = never roll back)
  --keep-cloud-init  do not disable cloud-init network config
  --force            skip the "interface exists" check
  --backend B        netplan | nm (default: detected from /etc/os-release)
  -h, --help         this help

Ubuntu (netplan) only
  --no-apply         write the file but do not run 'netplan apply'
  --renderer R       networkd | NetworkManager (default: auto detect)
  --out NAME         output file name (default: $OUT_NAME)
EOF
}

# ---------------------------------------------------------------- helpers --
trim() {
  local s=$1
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

ask() {   # ask VAR "prompt" [default]
  local __var=$1 __prompt=$2 __def=${3-} __in
  [ -n "$__def" ] && __prompt="$__prompt [$__def]"
  if ! read -r -p "$__prompt: " __in; then
    echo
    die "No input (EOF). For non-interactive runs give all values as options and add --yes."
  fi
  __in=$(trim "$__in")
  printf -v "$__var" '%s' "${__in:-$__def}"
}

confirm() {   # confirm "question" [y|n]  -> 0 = yes
  local q=$1 def=${2:-n} a
  [ "$ASSUME_YES" = 1 ] && return 0
  if [ "$def" = y ]; then
    read -r -p "$q [Y/n]: " a || return 1
    a=${a:-y}
  else
    read -r -p "$q [y/N]: " a || return 1
    a=${a:-n}
  fi
  [[ $a =~ ^[Yy] ]]
}

retry() { [ "$INTERACTIVE" = 1 ] || die "Invalid value in non-interactive mode."; }

in_list() {   # in_list needle item...
  local needle=$1 x
  shift
  for x in "$@"; do [ "$x" = "$needle" ] && return 0; done
  return 1
}

valid_ip4() {
  local o
  [[ $1 =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  for o in "${BASH_REMATCH[@]:1}"; do
    (( 10#$o <= 255 )) || return 1
  done
  return 0
}

ip2int() {
  local a b c d
  IFS=. read -r a b c d <<<"$1"
  echo $(( (10#$a << 24) | (10#$b << 16) | (10#$c << 8) | 10#$d ))
}

mask2prefix() {   # "24", "/24" or "255.255.255.0" -> prints prefix length
  local m=${1#/} n b p=0 seen0=0
  if [[ $m =~ ^[0-9]{1,2}$ ]]; then
    (( 10#$m >= 1 && 10#$m <= 32 )) || return 1
    echo $(( 10#$m ))
    return 0
  fi
  valid_ip4 "$m" || return 1
  n=$(ip2int "$m")
  for (( b = 31; b >= 0; b-- )); do
    if (( (n >> b) & 1 )); then
      (( seen0 )) && return 1      # not a contiguous mask
      p=$(( p + 1 ))
    else
      seen0=1
    fi
  done
  (( p >= 1 )) || return 1
  echo "$p"
}

same_subnet() {   # same_subnet ip1 ip2 prefix
  local mask=$(( (0xFFFFFFFF << (32 - $3)) & 0xFFFFFFFF ))
  (( ($(ip2int "$1") & mask) == ($(ip2int "$2") & mask) ))
}

is_ib() { [ "$(cat "$SYS_NET/$1/type" 2>/dev/null)" = "32" ]; }

on_ssh() {
  [ -n "${SSH_CONNECTION-}${SSH_TTY-}" ] && return 0
  local pid=$$ comm
  while [[ $pid =~ ^[0-9]+$ ]] && (( pid > 1 )); do
    comm=$(cat "/proc/$pid/comm" 2>/dev/null) || break
    [[ $comm == sshd* ]] && return 0
    pid=$(awk '/^PPid:/{print $2}' "/proc/$pid/status" 2>/dev/null)
  done
  return 1
}

print_cmd() {   # prints the command held in CMD, shell-quoted
  local s
  s=$(printf '%q ' "${CMD[@]}")
  info "    ${s% }"
}

detect_os() {
  [ -r "$OS_RELEASE" ] || return 0
  # shellcheck disable=SC1090,SC1091
  OS_ID=$(. "$OS_RELEASE"; echo "${ID-}")
  # shellcheck disable=SC1090,SC1091
  OS_LIKE=$(. "$OS_RELEASE"; echo "${ID_LIKE-}")
  # shellcheck disable=SC1090,SC1091
  OS_VER=$(. "$OS_RELEASE"; echo "${VERSION_ID-}")
  # shellcheck disable=SC1090,SC1091
  OS_NAME=$(. "$OS_RELEASE"; echo "${PRETTY_NAME-unknown}")
  OS_MAJOR=${OS_VER%%.*}
}

# ------------------------------------------------------------- interfaces --
scan_ifaces() {
  local p
  PHYS=()
  for p in "$SYS_NET"/*; do
    [ -e "$p/device" ] || continue      # physical NICs only
    PHYS+=("${p##*/}")
  done
}

show_ifaces() {
  local n p i=1 state speed mac drv master ip4
  printf '  %-3s %-15s %-8s %-7s %-18s %-12s %-8s %s\n' \
    "No" "NAME" "STATE" "SPEED" "MAC" "DRIVER" "MASTER" "IPv4"
  for n in "${PHYS[@]}"; do
    p="$SYS_NET/$n"
    state=$(cat "$p/operstate" 2>/dev/null || echo "?")
    speed=$(cat "$p/speed" 2>/dev/null || echo "")
    if [[ $speed =~ ^[0-9]+$ ]] && (( speed > 0 )); then
      if (( speed % 1000 == 0 )); then speed="$(( speed / 1000 ))G"; else speed="${speed}M"; fi
    else
      speed="-"
    fi
    mac=$(cat "$p/address" 2>/dev/null || echo "-")
    (( ${#mac} > 17 )) && mac="..${mac: -15}"
    drv="-"
    [ -e "$p/device/driver" ] && drv=$(basename "$(readlink -f "$p/device/driver")")
    is_ib "$n" && drv="$drv(IB)"
    master="-"
    [ -e "$p/master" ] && master=$(basename "$(readlink -f "$p/master")")
    ip4=$(ip -4 -o addr show dev "$n" scope global 2>/dev/null | awk '{print $4}' | paste -sd, -)
    printf '  %-3s %-15s %-8s %-7s %-18s %-12s %-8s %s\n' \
      "$i" "$n" "$state" "$speed" "$mac" "$drv" "$master" "${ip4:--}"
    i=$(( i + 1 ))
  done
}

parse_ifaces() {   # "a b" / "a,b" / "1 2" -> IFACES
  local toks tok
  IFACES=()
  read -ra toks <<<"${1//,/ }"
  for tok in "${toks[@]}"; do
    if [[ $tok =~ ^[0-9]+$ ]] && (( tok >= 1 && tok <= ${#PHYS[@]} )); then
      tok=${PHYS[tok-1]}
    fi
    if ! [[ $tok =~ ^[A-Za-z0-9_.:-]{1,15}$ ]]; then
      err "Invalid interface name: $tok"; return 1
    fi
    if [ "$FORCE" = 0 ] && [ ! -e "$SYS_NET/$tok" ]; then
      err "Interface not found: $tok"; return 1
    fi
    if in_list "$tok" "${IFACES[@]}"; then
      err "Interface given twice: $tok"; return 1
    fi
    IFACES+=("$tok")
  done
  (( ${#IFACES[@]} >= 1 )) || { err "No interface given."; return 1; }
  return 0
}

parse_mode() {
  local m=$1 x
  if [[ $m =~ ^[0-6]$ ]]; then MODE=${MODES[m]}; return 0; fi
  [ "$m" = "lacp" ] && m="802.3ad"
  for x in "${MODES[@]}"; do
    [ "$x" = "$m" ] && { MODE=$m; return 0; }
  done
  return 1
}

pci_of() { local d; d=$(readlink -f "$SYS_NET/$1/device" 2>/dev/null); printf '%s' "${d##*/}"; }

card_of() {   # short card name for the list, e.g. ConnectX-8
  local a c=""
  a=$(pci_of "$1")
  if [ -n "$a" ] && command -v lspci >/dev/null 2>&1; then
    c=$(lspci -s "$a" 2>/dev/null | sed -n 's/.*\[\([^]]*\)\]$/\1/p')
  fi
  if [ -z "$c" ] && [ -e "$SYS_NET/$1/device/driver" ]; then
    c=$(basename "$(readlink -f "$SYS_NET/$1/device/driver")")
  fi
  printf '%s' "${c:--}"
}

parse_extra() {   # "4-11" / "ib" / names / numbers -> EX_IF, sorted by PCI slot
  local toks tok lo hi k n sorted
  local list=()
  EX_IF=()
  read -ra toks <<<"${1//,/ }"
  for tok in "${toks[@]}"; do
    if [ "$tok" = "ib" ]; then
      for n in "${PHYS[@]}"; do
        is_ib "$n" && ! in_list "$n" "${IFACES[@]}" && list+=("$n")
      done
    elif [[ $tok =~ ^([0-9]+)-([0-9]+)$ ]]; then
      lo=${BASH_REMATCH[1]}; hi=${BASH_REMATCH[2]}
      if (( lo < 1 || hi > ${#PHYS[@]} || lo > hi )); then err "Invalid range: $tok"; return 1; fi
      for (( k = lo; k <= hi; k++ )); do list+=("${PHYS[k-1]}"); done
    elif [[ $tok =~ ^[0-9]+$ ]] && (( tok >= 1 && tok <= ${#PHYS[@]} )); then
      list+=("${PHYS[tok-1]}")
    else
      list+=("$tok")
    fi
  done
  for n in "${list[@]}"; do
    [[ $n =~ ^[A-Za-z0-9_.:-]{1,15}$ ]] || { err "Invalid interface name: $n"; return 1; }
    if [ "$FORCE" = 0 ] && [ ! -e "$SYS_NET/$n" ]; then err "Interface not found: $n"; return 1; fi
    if in_list "$n" "${IFACES[@]}"; then err "$n is a bond member, it cannot get its own IP."; return 1; fi
    in_list "$n" "${EX_IF[@]}" || EX_IF+=("$n")
  done
  (( ${#EX_IF[@]} >= 1 )) || { err "No interface given."; return 1; }
  # default order: PCI slot order (the physical order), not the name order
  sorted=$(for n in "${EX_IF[@]}"; do printf '%s %s\n' "$(pci_of "$n")" "$n"; done | LC_ALL=C sort | awk '{print $NF}' | paste -sd' ' -)
  read -ra EX_IF <<<"$sorted"
  return 0
}

show_extra_order() {
  local k
  printf '  %-3s %-15s %-14s %-13s %s\n' "No" "NAME" "CARD" "PCI" "STATE"
  for k in "${!EX_IF[@]}"; do
    printf '  %-3s %-15s %-14s %-13s %s\n' "$(( k + 1 ))" "${EX_IF[k]}" "$(card_of "${EX_IF[k]}")" \
      "$(pci_of "${EX_IF[k]}")" "$(cat "$SYS_NET/${EX_IF[k]}/operstate" 2>/dev/null || echo "?")"
  done
}

reorder_extra() {   # "3 1 2" -> new order; every entry must be named exactly once
  local toks tok n=${#EX_IF[@]}
  local new=()
  read -ra toks <<<"${1//,/ }"
  (( ${#toks[@]} == n )) || { err "Give all $n entries, each once (e.g. 2 1 3 ...)."; return 1; }
  for tok in "${toks[@]}"; do
    if [[ $tok =~ ^[0-9]+$ ]] && (( tok >= 1 && tok <= n )); then tok=${EX_IF[tok-1]}; fi
    in_list "$tok" "${EX_IF[@]}" || { err "Not in the list: $tok"; return 1; }
    if in_list "$tok" "${new[@]}"; then err "Given twice: $tok"; return 1; fi
    new+=("$tok")
  done
  EX_IF=("${new[@]}")
  return 0
}

fill_extra_ips() {   # EX_START + EX_STEP -> EX_IP
  local a b c d k v
  EX_IP=()
  IFS=. read -r a b c d <<<"$EX_START"
  for k in "${!EX_IF[@]}"; do
    if [ "$EX_STEP" = "third" ]; then
      v=$(( 10#$c + k ))
      (( v <= 255 )) || { err "The third number would go above 255 at ${EX_IF[k]}."; return 1; }
      EX_IP+=("$(( 10#$a )).$(( 10#$b )).$v.$(( 10#$d ))")
    else
      v=$(( 10#$d + k ))
      (( v <= 254 )) || { err "The last number would go above 254 at ${EX_IF[k]}."; return 1; }
      EX_IP+=("$(( 10#$a )).$(( 10#$b )).$(( 10#$c )).$v")
    fi
  done
  return 0
}

extras_input() {   # optional: other interfaces that get their own IP
  local ans k one dup
  if [ -z "$EXTRA_RAW" ]; then
    [ "$ASSUME_YES" = 1 ] && return 0
    echo
    confirm "Set IP addresses on other interfaces too (e.g. InfiniBand ports)?" n || return 0
  fi
  while :; do
    [ -z "$EXTRA_RAW" ] && ask EXTRA_RAW "Interfaces (No or names; range like 4-11; 'ib' = all InfiniBand ports)"
    if [ -n "$EXTRA_RAW" ] && parse_extra "$EXTRA_RAW"; then break; fi
    retry; EXTRA_RAW=""
  done
  info "Order for the IP addresses (sorted by PCI slot):"
  show_extra_order
  while [ "$ASSUME_YES" = 0 ]; do
    ask ans "Use this order? Enter = yes, or type a new order (e.g. 2 1 3 ...)"
    [ -z "$ans" ] && break
    if reorder_extra "$ans"; then show_extra_order; else retry; fi
  done
  while :; do
    if [ -z "$EX_STEP" ]; then
      if [ "$ASSUME_YES" = 1 ]; then
        EX_STEP="last"
      else
        info "How to give the IPs:"
        info "  1) last number +1, same subnet         10.10.1.11, 10.10.1.12, 10.10.1.13 ..."
        info "  2) third number +1, one subnet each    10.10.1.11, 10.10.2.11, 10.10.3.11 ..."
        info "  3) type every IP yourself"
        ask EX_STEP "Choice" "1"
      fi
    fi
    case "$EX_STEP" in
      1|last)   EX_STEP="last"; break ;;
      2|third)  EX_STEP="third"; break ;;
      3|manual) EX_STEP="manual"; break ;;
    esac
    err "Choose 1, 2 or 3."; retry; EX_STEP=""
  done
  if [ "$EX_STEP" = "manual" ]; then
    [ "$ASSUME_YES" = 1 ] && die "--extra-step manual cannot be used with --yes."
    EX_IP=()
    for k in "${!EX_IF[@]}"; do
      while :; do
        ask one "IP for ${EX_IF[k]}"
        one=${one%%/*}
        valid_ip4 "$one" && break
        err "Invalid IPv4 address: $one"; retry
      done
      EX_IP+=("$one")
    done
  else
    while :; do
      [ -z "$EX_START" ] && ask EX_START "First IP (goes to ${EX_IF[0]})"
      if [[ $EX_START == */* ]]; then
        [ -z "$EX_MASK" ] && EX_MASK=${EX_START#*/}
        EX_START=${EX_START%%/*}
      fi
      if ! valid_ip4 "$EX_START"; then err "Invalid IPv4 address: $EX_START"
      elif fill_extra_ips; then break; fi
      retry; EX_START=""
    done
  fi
  while :; do
    if [ -z "$EX_MASK" ]; then
      if [ "$ASSUME_YES" = 1 ]; then EX_MASK="24"; else ask EX_MASK "Netmask for these interfaces" "24"; fi
    fi
    if EX_PREFIX=$(mask2prefix "$EX_MASK"); then break; fi
    err "Invalid netmask: $EX_MASK"; retry; EX_MASK=""
  done
  while :; do
    if [ "$EX_MTU_SET" = 0 ]; then
      [ "$ASSUME_YES" = 1 ] || ask EX_MTU "MTU for these interfaces (Enter = default)"
      EX_MTU_SET=1
    fi
    [ -z "$EX_MTU" ] && break
    if [[ $EX_MTU =~ ^[0-9]+$ ]] && (( EX_MTU >= 68 && EX_MTU <= 65535 )); then break; fi
    err "Invalid MTU: $EX_MTU"; retry; EX_MTU=""; EX_MTU_SET=0
  done
  dup=$(printf '%s\n' "${EX_IP[@]}" ${IP:+"$IP"} | sort | uniq -d | head -1)
  [ -z "$dup" ] || die "IP address used twice: $dup"
  return 0
}

other_ip_ifaces() {   # interfaces that have an IP now but are not in the new config
  local n addr
  while read -r n addr; do
    [ "$n" = "lo" ] && continue
    in_list "$n" "${IFACES[@]}" && continue
    in_list "$n" "${EX_IF[@]}" && continue
    [ "$n" = "$BOND" ] && continue
    [ -n "$VLAN" ] && [ "$n" = "$BOND.$VLAN" ] && continue
    if [ -e "$SYS_NET/$n/device" ] || [ -d "$SYS_NET/$n/bonding" ] \
       || [ -e "/proc/net/vlan/$n" ]; then
      echo "$n ($addr)"
    fi
  done < <(ip -4 -o addr show scope global 2>/dev/null | awk '{print $2, $4}')
}

show_status() {
  local k
  hr
  if [ "$SKIP_BOND" = 0 ]; then
    ip -br addr show dev "$BOND" 2>/dev/null
    [ -n "$VLAN" ] && ip -br addr show dev "$BOND.$VLAN" 2>/dev/null
    if [ -r "/proc/net/bonding/$BOND" ]; then
      grep -E '^(Bonding Mode|MII Status|Currently Active Slave|Slave Interface|Speed|Aggregator ID|.*Partner Mac Address)' \
        "/proc/net/bonding/$BOND" | sed 's/^/  /'
    else
      warn "/proc/net/bonding/$BOND not found (bond not created?)"
    fi
  fi
  for k in "${!EX_IF[@]}"; do ip -br addr show dev "${EX_IF[k]}" 2>/dev/null; done
  if [ -n "$GW" ]; then
    if ping -c 3 -W 1 -q "$GW" >/dev/null 2>&1; then
      ok "Gateway $GW answers ping."
    else
      warn "Gateway $GW does NOT answer ping."
    fi
  fi
  hr
}

confirm_keep() {   # 0 = keep the new config, 1 = roll back
  local ans=""
  if [ "$ASSUME_YES" = 1 ] || [ "$RB_TIMEOUT" = 0 ]; then
    ok "Applied."
    record "applied (no confirmation requested)"
    return 0
  fi
  printf '%sType "yes" + Enter within %ss to KEEP this config.%s\n' "$C_B" "$RB_TIMEOUT" "$C_N"
  printf 'Anything else, or no answer, restores the previous config: '
  if read -r -t "$RB_TIMEOUT" ans && [[ $ans =~ ^[Yy]([Ee][Ss])?$ ]]; then
    ok "Config kept."
    record "applied and confirmed"
    return 0
  fi
  echo
  return 1
}

write_cloud_cfg() {
  [ "$DO_CLOUD" = 1 ] || return 0
  if echo 'network: {config: disabled}' >"$CLOUD_CFG"; then
    CLOUD_CREATED=1
    ok "Wrote $CLOUD_CFG"
  else
    warn "Could not write $CLOUD_CFG"
  fi
}

# ======================================================== netplan (Ubuntu) ==
emit_l3() {   # emit_l3 "<indent>"
  local ind=$1 joined
  echo "${ind}addresses: [$IP/$PREFIX]"
  if [ -n "$GW" ]; then
    echo "${ind}routes:"
    echo "${ind}  - to: default"
    echo "${ind}    via: $GW"
  fi
  if (( ${#DNS_LIST[@]} > 0 )); then
    joined=$(printf '%s, ' "${DNS_LIST[@]}")
    echo "${ind}nameservers:"
    echo "${ind}  addresses: [${joined%, }]"
  fi
}

build_yaml() {
  local i k joined
  echo "# Generated by mkbond.sh v$VERSION on $(date '+%F %T')"
  echo "network:"
  echo "  version: 2"
  echo "  renderer: $RENDERER"
  echo "  ethernets:"
  for i in "${IFACES[@]}"; do
    echo "    $i:"
    echo "      dhcp4: false"
    echo "      dhcp6: false"
    [ -n "$MTU" ] && echo "      mtu: $MTU"
  done
  for k in "${!EX_IF[@]}"; do
    echo "    ${EX_IF[k]}:"
    echo "      dhcp4: false"
    echo "      dhcp6: false"
    [ -n "$EX_MTU" ] && echo "      mtu: $EX_MTU"
    echo "      addresses: [${EX_IP[k]}/$EX_PREFIX]"
  done
  [ "$SKIP_BOND" = 1 ] && return 0
  joined=$(printf '%s, ' "${IFACES[@]}")
  echo "  bonds:"
  echo "    $BOND:"
  echo "      interfaces: [${joined%, }]"
  [ -n "$MTU" ] && echo "      mtu: $MTU"
  echo "      parameters:"
  echo "        mode: $MODE"
  echo "        mii-monitor-interval: 100"
  case "$MODE" in
    802.3ad)
      echo "        lacp-rate: $LACP_RATE"
      echo "        transmit-hash-policy: $HASH"
      ;;
    balance-xor)
      echo "        transmit-hash-policy: $HASH"
      ;;
    active-backup)
      [ -n "$PRIMARY" ] && echo "        primary: $PRIMARY"
      ;;
  esac
  echo "      dhcp4: false"
  echo "      dhcp6: false"
  if [ -z "$VLAN" ]; then
    emit_l3 "      "
  else
    echo "  vlans:"
    echo "    $BOND.$VLAN:"
    echo "      id: $VLAN"
    echo "      link: $BOND"
    [ -n "$MTU" ] && echo "      mtu: $MTU"
    echo "      dhcp4: false"
    echo "      dhcp6: false"
    emit_l3 "      "
  fi
  return 0
}

np_plan() {
  local f others line k
  YAML=$(build_yaml)
  BAK_DIR="$NETPLAN_DIR/bak/$TS"
  OUT_FILE="$NETPLAN_DIR/$OUT_NAME"
  shopt -s nullglob
  OLD_FILES=("$NETPLAN_DIR"/*.yaml)
  shopt -u nullglob

  if (( ${#OLD_FILES[@]} > 0 )); then
    info "Backup : ${#OLD_FILES[@]} file(s) -> $BAK_DIR/"
    for f in "${OLD_FILES[@]}"; do info "           - ${f##*/}"; done
  else
    info "Backup : no existing *.yaml in $NETPLAN_DIR"
  fi
  info "Write  : $OUT_FILE (mode 600)"
  if (( ${#EX_IF[@]} > 0 )); then
    info "Other  : ${#EX_IF[@]} interface(s) get their own IP (no gateway on these)"
    for k in "${!EX_IF[@]}"; do
      info "$(printf '           - %-15s %s/%s' "${EX_IF[k]}" "${EX_IP[k]}" "$EX_PREFIX")"
    done
  fi
  [ "$DO_CLOUD" = 1 ] && info "Write  : $CLOUD_CFG (stops cloud-init from re-creating its netplan file)"
  hr
  printf '%s\n' "$YAML"
  hr
  others=$(other_ip_ifaces)
  if [ -n "$others" ]; then
    warn "These interfaces have an IP now but are NOT in the new config."
    warn "Their settings are in the files being moved to backup, so they lose their IP:"
    while read -r line; do info "         - $line"; done <<<"$others"
  fi
}

np_restore_files() {
  local f
  [ -n "$OUT_FILE" ] && rm -f "$OUT_FILE"
  if [ -n "$BAK_DIR" ] && [ -d "$BAK_DIR" ]; then
    for f in "$BAK_DIR"/*.yaml; do
      [ -e "$f" ] && mv -f "$f" "$NETPLAN_DIR/"
    done
    rmdir "$BAK_DIR" 2>/dev/null
  fi
  [ "$CLOUD_CREATED" = 1 ] && rm -f "$CLOUD_CFG"
  record "restored previous netplan files"
  return 0
}

np_rollback() {
  warn "Rolling back to the previous configuration..."
  record "rollback started"
  np_restore_files
  if [ "$SKIP_BOND" = 0 ] && [ "$BOND_PREEXIST" = 0 ] && [ -e "$SYS_NET/$BOND" ]; then
    ip link delete "$BOND" 2>/dev/null
  fi
  if netplan apply; then
    record "rollback: netplan apply done"
    ok "Previous configuration restored."
  else
    record "rollback: netplan apply FAILED"
    err "Rollback 'netplan apply' failed. Files are restored; check from the console and reboot if needed."
  fi
}

np_restore_hint() {
  info "To go back manually:"
  info "  sudo rm $OUT_FILE"
  (( ${#OLD_FILES[@]} > 0 )) && info "  sudo mv $BAK_DIR/*.yaml $NETPLAN_DIR/"
  [ "$CLOUD_CREATED" = 1 ] && info "  sudo rm $CLOUD_CFG"
  info "  sudo netplan apply"
}

np_execute() {
  local f i gen_out apply_out
  echo
  confirm "Back up the old files and write the new config?" n \
    || { info "Cancelled. Nothing was changed."; exit 0; }

  if (( ${#OLD_FILES[@]} > 0 )); then
    mkdir -p "$BAK_DIR" || die "Cannot create $BAK_DIR"
    chmod 700 "$NETPLAN_DIR/bak" "$BAK_DIR" 2>/dev/null
    for f in "${OLD_FILES[@]}"; do
      mv "$f" "$BAK_DIR/" || { np_restore_files; die "Backup of $f failed. Nothing was changed."; }
    done
    ok "Old files moved to $BAK_DIR/"
    record "backup: ${OLD_FILES[*]} -> $BAK_DIR"
  fi

  if ! ( umask 077; printf '%s\n' "$YAML" >"$OUT_FILE" ); then
    np_restore_files
    die "Cannot write $OUT_FILE. Previous files restored."
  fi
  chmod 600 "$OUT_FILE"
  ok "Wrote $OUT_FILE"
  record "wrote $OUT_FILE (bond=$BOND mode=$MODE ifaces=${IFACES[*]} ip=$IP/$PREFIX gw=${GW:-none} vlan=${VLAN:-none} other=${#EX_IF[@]})"
  write_cloud_cfg

  if [ "$TEST_MODE" = 1 ]; then
    info "NETPLAN_DIR is overridden (test mode): skipping 'netplan generate' and apply."
    exit 0
  fi

  if gen_out=$(netplan generate 2>&1); then
    ok "'netplan generate' accepted the new config."
  else
    err "'netplan generate' rejected the new config:"
    printf '%s\n' "$gen_out" | sed 's/^/    /' >&2
    np_restore_files
    die "Previous files restored. Nothing was applied."
  fi

  if [ "$NO_APPLY" = 1 ]; then
    info "Not applied (--no-apply). Run 'sudo netplan apply' or reboot when ready."
    np_restore_hint
    exit 0
  fi

  echo
  if on_ssh; then
    warn "You are on an SSH session. Applying may drop this connection."
    if [ "$ASSUME_YES" = 0 ] && [ "$RB_TIMEOUT" != 0 ]; then
      info "       If it drops, the old config comes back automatically after ${RB_TIMEOUT}s."
    fi
  fi
  if ! confirm "Apply now with 'netplan apply'?" n; then
    info "Not applied. Run 'sudo netplan apply' or reboot when ready."
    np_restore_hint
    exit 0
  fi

  trap '' HUP      # keep running (and able to roll back) if the terminal goes away
  record "netplan apply started"
  for i in "${IFACES[@]}"; do
    # a member must not keep its old address next to the bond
    if [ -e "$SYS_NET/$i" ] && [ -n "$(ip -4 -o addr show dev "$i" 2>/dev/null)" ]; then
      ip -4 addr flush dev "$i" 2>/dev/null
    fi
  done
  if ! apply_out=$(netplan apply 2>&1); then
    err "'netplan apply' failed:"
    printf '%s\n' "$apply_out" | sed 's/^/    /' >&2
    np_rollback
    exit 1
  fi
  [ -n "$apply_out" ] && printf '%s\n' "$apply_out" | sed 's/^/    /'

  for _ in 1 2 3 4 5 6 7 8 9 10; do     # wait for the bond to appear
    [ "$SKIP_BOND" = 1 ] && break
    [ -e "$SYS_NET/$BOND" ] && break
    sleep 1
  done
  sleep 5                               # LACP negotiation
  show_status

  if ! confirm_keep; then
    np_rollback
    exit 1
  fi
  [ "$SKIP_BOND" = 0 ] && info "Check : cat /proc/net/bonding/$BOND"
  (( ${#OLD_FILES[@]} > 0 )) && info "Backup: $BAK_DIR/"
  np_restore_hint
}

# ================================================= NetworkManager (RHEL) ==
nm_version_ge() {   # nm_version_ge MAJOR MINOR
  local v maj min
  v=$(nmcli -v 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -1)
  [ -n "$v" ] || return 1
  maj=${v%%.*}; min=${v#*.}
  (( maj > $1 || (maj == $1 && min >= $2) ))
}

nm_bond_opts() {
  local o="mode=$MODE,miimon=100"
  case "$MODE" in
    802.3ad)       o+=",lacp_rate=$LACP_RATE,xmit_hash_policy=$HASH" ;;
    balance-xor)   o+=",xmit_hash_policy=$HASH" ;;
    active-backup) [ -n "$PRIMARY" ] && o+=",primary=$PRIMARY" ;;
  esac
  printf '%s' "$o"
}

nm_l3_args() {
  local joined
  CMD+=(ipv4.method manual ipv4.addresses "$IP/$PREFIX")
  [ -n "$GW" ] && CMD+=(ipv4.gateway "$GW")
  if (( ${#DNS_LIST[@]} > 0 )); then
    joined=$(printf '%s,' "${DNS_LIST[@]}")
    CMD+=(ipv4.dns "${joined%,}")
  fi
  return 0
}

nm_cmd_bond() {
  CMD=(nmcli connection add type bond con-name "$BOND" ifname "$BOND"
       connection.autoconnect yes bond.options "$(nm_bond_opts)")
  [ -n "$MTU" ] && CMD+=(802-3-ethernet.mtu "$MTU")
  if [ -z "$VLAN" ]; then
    nm_l3_args
  else
    CMD+=(ipv4.method disabled ipv6.method ignore)   # the IP lives on the VLAN
  fi
  return 0
}

nm_cmd_port() {   # nm_cmd_port IFACE new|old
  local i=$1 style=$2 t="ethernet" mtuprop="802-3-ethernet.mtu"
  if is_ib "$i"; then t="infiniband"; mtuprop="infiniband.mtu"; fi
  CMD=(nmcli connection add type "$t" con-name "$BOND-port-$i" ifname "$i"
       connection.autoconnect yes)
  if [ "$style" = "new" ]; then
    CMD+=(connection.controller "$BOND" connection.port-type bond)
  else
    CMD+=(connection.master "$BOND" connection.slave-type bond)
  fi
  [ -n "$MTU" ] && CMD+=("$mtuprop" "$MTU")
  return 0
}

nm_cmd_vlan() {
  CMD=(nmcli connection add type vlan con-name "$BOND.$VLAN" ifname "$BOND.$VLAN"
       vlan.parent "$BOND" vlan.id "$VLAN" connection.autoconnect yes)
  [ -n "$MTU" ] && CMD+=(802-3-ethernet.mtu "$MTU")
  nm_l3_args
}

nm_get() {   # nm_get UUID -> _id _type _ifn _ctl
  local out
  out=$(nmcli -g connection.id,connection.type,connection.interface-name,connection.master \
          connection show uuid "$1" 2>/dev/null) \
    || out=$(nmcli -g connection.id,connection.type,connection.interface-name,connection.controller \
          connection show uuid "$1" 2>/dev/null) \
    || return 1
  { IFS= read -r _id; IFS= read -r _type; IFS= read -r _ifn; IFS= read -r _ctl; } <<<"$out"
  _id=${_id//\\:/:}
  return 0
}

nm_scan() {   # find the existing profiles that conflict with the new bond
  local u i k n reason active parent files f
  local dev_uuids=() bond_uuids=() uuids=() ids=() types=() ifns=() ctls=()
  local _id="" _type="" _ifn="" _ctl=""
  NM_DEL_UUIDS=(); NM_DEL_DESC=(); NM_DEL_FILES=(); NM_REUP_UUIDS=(); NM_KEPT_VLANS=()
  active=$(nmcli -g UUID connection show --active 2>/dev/null)
  files=$(nmcli -t -f UUID,FILENAME connection show 2>/dev/null)
  for i in "${IFACES[@]}"; do
    u=$(nmcli -g GENERAL.CON-UUID device show "$i" 2>/dev/null)
    [ -n "$u" ] && dev_uuids+=("$u")
  done
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    nm_get "$u" || continue
    uuids+=("$u"); ids+=("$_id"); types+=("$_type"); ifns+=("$_ifn"); ctls+=("$_ctl")
    if [ "$_ifn" = "$BOND" ] || [ "$_id" = "$BOND" ]; then bond_uuids+=("$u"); fi
  done < <(nmcli -g UUID connection show 2>/dev/null)

  n=${#uuids[@]}
  for (( k = 0; k < n; k++ )); do
    reason=""
    if in_list "${uuids[k]}" "${bond_uuids[@]}"; then
      reason="existing $BOND profile"
    elif [ -n "${ifns[k]}" ] && in_list "${ifns[k]}" "${IFACES[@]}"; then
      reason="uses a member interface"
    elif in_list "${uuids[k]}" "${dev_uuids[@]}"; then
      reason="active on a member interface"
    elif [ -n "$VLAN" ] && { [ "${ifns[k]}" = "$BOND.$VLAN" ] || [ "${ids[k]}" = "$BOND.$VLAN" ]; }; then
      reason="existing $BOND.$VLAN profile"
    elif [ -n "${ctls[k]}" ] && { [ "${ctls[k]}" = "$BOND" ] || in_list "${ctls[k]}" "${bond_uuids[@]}"; }; then
      reason="port of the existing $BOND"
    elif [[ ${ids[k]} == "$BOND-port-"* ]]; then
      reason="name collides with a new port profile"
    fi
    if [ -n "$reason" ]; then
      NM_DEL_UUIDS+=("${uuids[k]}")
      NM_DEL_DESC+=("${ids[k]} (${types[k]}, ${ifns[k]:-any}) - $reason")
      f=$(grep -m1 "^${uuids[k]}:" <<<"$files")
      f=${f#*:}; f=${f//\\:/:}
      NM_DEL_FILES+=("$f")
      grep -qxF "${uuids[k]}" <<<"$active" && NM_REUP_UUIDS+=("${uuids[k]}")
    elif [ "${types[k]}" = "vlan" ]; then
      parent=$(nmcli -g vlan.parent connection show uuid "${uuids[k]}" 2>/dev/null)
      if [ "$parent" = "$BOND" ] || in_list "$parent" "${bond_uuids[@]}"; then
        NM_KEPT_VLANS+=("${ids[k]}")
      fi
    fi
  done
}

nm_plan() {
  local d i v
  local keyfiles=() ifcfgs=()
  BAK_DIR="$NM_BAK_ROOT/$TS"
  shopt -s nullglob
  keyfiles=("$NM_KEYDIR"/*)
  ifcfgs=("$NM_IFCFGDIR"/ifcfg-* "$NM_IFCFGDIR"/route-* "$NM_IFCFGDIR"/route6-* \
          "$NM_IFCFGDIR"/rule-* "$NM_IFCFGDIR"/rule6-*)
  shopt -u nullglob

  info "Backup : copy of all profiles -> $BAK_DIR/"
  info "           - $NM_KEYDIR (${#keyfiles[@]} file(s))"
  info "           - $NM_IFCFGDIR (${#ifcfgs[@]} ifcfg/route file(s))"
  if [ "$NM_HAVE" = 1 ]; then
    nm_scan
    if (( ${#NM_DEL_DESC[@]} > 0 )); then
      info "Delete : profiles that conflict with the new bond"
      for d in "${NM_DEL_DESC[@]}"; do info "           - $d"; done
    else
      info "Delete : nothing (no conflicting profile found)"
    fi
  else
    info "Delete : (nmcli not available here, existing profiles were not checked)"
  fi
  [ "$DO_CLOUD" = 1 ] && info "Write  : $CLOUD_CFG (stops cloud-init from re-creating profiles)"
  info "Other profiles (other interfaces) are left untouched."
  hr
  info "Commands:"
  nm_cmd_bond; print_cmd
  for i in "${IFACES[@]}"; do
    if [ "$NM_NEW" = 1 ]; then nm_cmd_port "$i" new; else nm_cmd_port "$i" old; fi
    print_cmd
  done
  if [ -n "$VLAN" ]; then nm_cmd_vlan; print_cmd; fi
  hr
  for v in "${NM_KEPT_VLANS[@]}"; do
    warn "VLAN profile '$v' sits on $BOND and is kept. Delete it yourself if it is no longer wanted."
  done
}

nm_backup() {
  local f
  local ifcfgs=()
  mkdir -p "$BAK_DIR" || return 1
  chmod 700 "$NM_BAK_ROOT" "$BAK_DIR" 2>/dev/null
  if [ -d "$NM_KEYDIR" ]; then
    mkdir -p "$BAK_DIR/system-connections" || return 1
    cp -a "$NM_KEYDIR/." "$BAK_DIR/system-connections/" || return 1
  fi
  shopt -s nullglob
  ifcfgs=("$NM_IFCFGDIR"/ifcfg-* "$NM_IFCFGDIR"/route-* "$NM_IFCFGDIR"/route6-* \
          "$NM_IFCFGDIR"/rule-* "$NM_IFCFGDIR"/rule6-*)
  shopt -u nullglob
  if (( ${#ifcfgs[@]} > 0 )); then
    mkdir -p "$BAK_DIR/network-scripts" || return 1
    for f in "${ifcfgs[@]}"; do
      cp -a "$f" "$BAK_DIR/network-scripts/" || return 1
    done
  fi
  # profiles kept somewhere else (e.g. /run/NetworkManager/system-connections)
  for f in "${NM_DEL_FILES[@]}"; do
    [ -n "$f" ] && [ -f "$f" ] || continue
    case "$f" in "$NM_KEYDIR"/*|"$NM_IFCFGDIR"/*) continue ;; esac
    mkdir -p "$BAK_DIR/other" || return 1
    cp -a --parents "$f" "$BAK_DIR/other/" || return 1
  done
  return 0
}

nm_add_port() {   # tries the syntax of this NetworkManager first, then the other one
  local i=$1 first="old" second="new" out
  [ "$NM_NEW" = 1 ] && { first="new"; second="old"; }
  nm_cmd_port "$i" "$first"
  if out=$("${CMD[@]}" 2>&1); then return 0; fi
  nm_cmd_port "$i" "$second"
  if out=$("${CMD[@]}" 2>&1); then return 0; fi
  err "Could not create the port profile for $i:"
  printf '%s\n' "$out" | sed 's/^/    /' >&2
  return 1
}

nm_up_if_needed() {   # nm_up_if_needed PROFILE
  local state
  state=$(nmcli -g GENERAL.STATE connection show id "$1" 2>/dev/null)
  [ -n "$state" ] && return 0
  nmcli --wait 20 connection up id "$1" >/dev/null 2>&1
}

nm_rollback() {
  local k u missing=0
  warn "Rolling back to the previous configuration..."
  record "rollback started"
  for (( k = ${#NM_CREATED[@]} - 1; k >= 0; k-- )); do
    nmcli connection delete id "${NM_CREATED[k]}" >/dev/null 2>&1
  done
  if [ "$BOND_PREEXIST" = 0 ] && [ -e "$SYS_NET/$BOND" ]; then
    ip link delete "$BOND" 2>/dev/null
  fi
  if [ -d "$BAK_DIR/system-connections" ]; then
    cp -a "$BAK_DIR/system-connections/." "$NM_KEYDIR/"
  fi
  if [ -d "$BAK_DIR/network-scripts" ]; then
    cp -a "$BAK_DIR/network-scripts/." "$NM_IFCFGDIR/"
  fi
  if [ -d "$BAK_DIR/other" ]; then
    cp -a "$BAK_DIR/other/." /
  fi
  [ "$CLOUD_CREATED" = 1 ] && rm -f "$CLOUD_CFG"
  nmcli connection reload
  for u in "${NM_REUP_UUIDS[@]}"; do
    nmcli --wait 30 connection up uuid "$u" >/dev/null 2>&1 \
      || warn "Could not re-activate profile $u (check with: nmcli connection show)"
  done
  for (( k = 0; k < ${#NM_DEL_UUIDS[@]}; k++ )); do
    if ! nmcli -g connection.uuid connection show uuid "${NM_DEL_UUIDS[k]}" >/dev/null 2>&1; then
      missing=$(( missing + 1 ))
      err "Profile was NOT restored: ${NM_DEL_DESC[k]}"
    fi
  done
  if (( missing > 0 )); then
    record "rollback finished with $missing profile(s) missing"
    err "Rollback incomplete. The backup copies are in $BAK_DIR/"
  else
    record "rollback finished"
    ok "Previous profiles restored from $BAK_DIR/"
  fi
}

nm_restore_hint() {
  local k
  info "To go back manually:"
  for (( k = ${#NM_CREATED[@]} - 1; k >= 0; k-- )); do
    info "  sudo nmcli connection delete '${NM_CREATED[k]}'"
  done
  [ -d "$BAK_DIR/system-connections" ] && info "  sudo cp -a $BAK_DIR/system-connections/. $NM_KEYDIR/"
  [ -d "$BAK_DIR/network-scripts" ] && info "  sudo cp -a $BAK_DIR/network-scripts/. $NM_IFCFGDIR/"
  [ -d "$BAK_DIR/other" ] && info "  sudo cp -a $BAK_DIR/other/. /"
  [ "$CLOUD_CREATED" = 1 ] && info "  sudo rm $CLOUD_CFG"
  info "  sudo nmcli connection reload   (then 'nmcli connection up <old profile>')"
}

nm_execute() {
  local i u out
  echo
  if on_ssh; then
    warn "You are on an SSH session. Applying may drop this connection."
    if [ "$ASSUME_YES" = 0 ] && [ "$RB_TIMEOUT" != 0 ]; then
      info "       If it drops, the old profiles come back automatically after ${RB_TIMEOUT}s."
    fi
  fi
  info "With NetworkManager the change takes effect immediately."
  confirm "Back up the profiles and apply the new bond now?" n \
    || { info "Cancelled. Nothing was changed."; exit 0; }

  trap '' HUP      # keep running (and able to roll back) if the terminal goes away
  nm_backup || die "Backup to $BAK_DIR failed. Nothing was changed."
  ok "Profiles copied to $BAK_DIR/"
  record "backup: NetworkManager profiles -> $BAK_DIR"
  write_cloud_cfg

  for u in "${NM_DEL_UUIDS[@]}"; do
    nmcli connection delete uuid "$u" >/dev/null 2>&1 || warn "Could not delete profile $u"
  done
  (( ${#NM_DEL_UUIDS[@]} > 0 )) && ok "Deleted ${#NM_DEL_UUIDS[@]} conflicting profile(s)."

  nm_cmd_bond
  if ! out=$("${CMD[@]}" 2>&1); then
    err "Could not create the bond profile:"
    printf '%s\n' "$out" | sed 's/^/    /' >&2
    nm_rollback
    exit 1
  fi
  NM_CREATED+=("$BOND")
  for i in "${IFACES[@]}"; do
    if ! nm_add_port "$i"; then
      nm_rollback
      exit 1
    fi
    NM_CREATED+=("$BOND-port-$i")
  done
  if [ -n "$VLAN" ]; then
    nm_cmd_vlan
    if ! out=$("${CMD[@]}" 2>&1); then
      err "Could not create the VLAN profile:"
      printf '%s\n' "$out" | sed 's/^/    /' >&2
      nm_rollback
      exit 1
    fi
    NM_CREATED+=("$BOND.$VLAN")
  fi
  ok "Created profiles: ${NM_CREATED[*]}"
  record "created profiles: ${NM_CREATED[*]} (mode=$MODE ip=$IP/$PREFIX gw=${GW:-none} vlan=${VLAN:-none})"

  sleep 3                               # give autoconnect a moment
  nm_up_if_needed "$BOND" || warn "Could not activate $BOND"
  for i in "${IFACES[@]}"; do
    nm_up_if_needed "$BOND-port-$i" || warn "Port $i did not come up (no link / cable?)"
  done
  if [ -n "$VLAN" ]; then
    nm_up_if_needed "$BOND.$VLAN" || warn "Could not activate $BOND.$VLAN"
  fi
  sleep 5                               # LACP negotiation
  show_status

  if ! confirm_keep; then
    nm_rollback
    exit 1
  fi
  info "Check : cat /proc/net/bonding/$BOND ; nmcli connection show"
  info "Backup: $BAK_DIR/"
  nm_restore_hint
}

# ------------------------------------------------------------------- args --
need_arg() { [ $# -ge 2 ] || die "Option $1 needs a value."; }
while [ $# -gt 0 ]; do
  case "$1" in
    --bond)      need_arg "$@"; BOND=$2; shift 2 ;;
    --ifaces|--interfaces) need_arg "$@"; IFACES_RAW=$2; shift 2 ;;
    --mode)      need_arg "$@"; MODE_RAW=$2; shift 2 ;;
    --ip)        need_arg "$@"; IP=$2; shift 2 ;;
    --netmask|--mask|--prefix) need_arg "$@"; NETMASK=$2; shift 2 ;;
    --gw|--gateway) need_arg "$@"; GW=$2; GW_SET=1; shift 2 ;;
    --dns)       need_arg "$@"; DNS=$2; DNS_SET=1; shift 2 ;;
    --mtu)       need_arg "$@"; MTU=$2; MTU_SET=1; shift 2 ;;
    --vlan)      need_arg "$@"; VLAN=$2; VLAN_SET=1; shift 2 ;;
    --lacp-rate) need_arg "$@"; LACP_RATE=$2; shift 2 ;;
    --hash)      need_arg "$@"; HASH=$2; shift 2 ;;
    --primary)   need_arg "$@"; PRIMARY=$2; shift 2 ;;
    --renderer)  need_arg "$@"; RENDERER=$2; shift 2 ;;
    --backend)   need_arg "$@"; BACKEND=$2; shift 2 ;;
    --out)       need_arg "$@"; OUT_NAME=$2; shift 2 ;;
    --rollback-timeout) need_arg "$@"; RB_TIMEOUT=$2; shift 2 ;;
    --extra)       need_arg "$@"; EXTRA_RAW=$2; shift 2 ;;
    --extra-ip)    need_arg "$@"; EX_START=$2; shift 2 ;;
    --extra-mask)  need_arg "$@"; EX_MASK=$2; shift 2 ;;
    --extra-step)  need_arg "$@"; EX_STEP=$2; shift 2 ;;
    --extra-mtu)   need_arg "$@"; EX_MTU=$2; EX_MTU_SET=1; shift 2 ;;
    --no-bond)     SKIP_BOND=1; shift ;;
    --dry-run)   DRY_RUN=1; shift ;;
    --no-apply)  NO_APPLY=1; shift ;;
    --yes|-y)    ASSUME_YES=1; shift ;;
    --keep-cloud-init) KEEP_CLOUD=1; shift ;;
    --force)     FORCE=1; shift ;;
    -h|--help)   usage; exit 0 ;;
    *)           die "Unknown option: $1 (see --help)" ;;
  esac
done

[[ $RB_TIMEOUT =~ ^[0-9]+$ ]] || die "--rollback-timeout must be a number."
[[ $OUT_NAME =~ ^[A-Za-z0-9_.-]+\.yaml$ ]] || die "--out must be a plain file name ending in .yaml"
# "none" means: explicitly leave this optional value out
[ "$GW" = "none" ] && GW=""
[ "$DNS" = "none" ] && DNS=""
[ "$MTU" = "none" ] && MTU=""
[ "$VLAN" = "none" ] && VLAN=""
# with --yes, optional values that were not given are simply left out
if [ "$ASSUME_YES" = 1 ]; then GW_SET=1; DNS_SET=1; MTU_SET=1; VLAN_SET=1; fi

# ------------------------------------------------------------ OS / backend --
detect_os
case "$BACKEND" in
  "") ;;
  netplan) ;;
  nm|nmcli|networkmanager|NetworkManager) BACKEND="nm" ;;
  *) die "--backend must be netplan or nm." ;;
esac
if [ -z "$BACKEND" ]; then
  case " $OS_ID $OS_LIKE " in
    *" rhel "*|*" fedora "*|*" centos "*|*" rocky "*|*" almalinux "*|*" ol "*) BACKEND="nm" ;;
    *" ubuntu "*|*" debian "*) BACKEND="netplan" ;;
    *)
      if command -v netplan >/dev/null 2>&1; then BACKEND="netplan"
      elif command -v nmcli >/dev/null 2>&1; then BACKEND="nm"
      else die "Unsupported OS ($OS_NAME): neither netplan nor nmcli found. Use --backend to force one."
      fi
      ;;
  esac
fi

if [ "$BACKEND" = "nm" ] && { [ "$SKIP_BOND" = 1 ] || [ -n "$EXTRA_RAW" ]; }; then
  die "--extra / --no-bond are only available on Ubuntu (netplan) for now."
fi
command -v ip >/dev/null 2>&1 || die "'ip' command not found."
if [ "$BACKEND" = "netplan" ]; then
  if [ "$DRY_RUN" = 0 ] && [ "$TEST_MODE" = 0 ]; then
    [ "$(id -u)" = "0" ] || die "Run as root (sudo $0)."
    command -v netplan >/dev/null 2>&1 || die "'netplan' command not found."
  fi
  if [ -z "$RENDERER" ]; then
    RENDERER="networkd"
    if command -v systemctl >/dev/null 2>&1 \
       && ! systemctl is-active -q systemd-networkd 2>/dev/null \
       && systemctl is-active -q NetworkManager 2>/dev/null; then
      RENDERER="NetworkManager"
    fi
  fi
  case "$RENDERER" in networkd|NetworkManager) ;; *) die "--renderer must be networkd or NetworkManager." ;; esac
else
  [ "$NO_APPLY" = 1 ] && die "--no-apply is not available on RHEL: nmcli changes take effect immediately. Use --dry-run to see the commands."
  if command -v nmcli >/dev/null 2>&1 \
     && [ "$(nmcli -t -f RUNNING general 2>/dev/null)" = "running" ]; then
    NM_HAVE=1
  fi
  if [ "$DRY_RUN" = 0 ]; then
    [ "$(id -u)" = "0" ] || die "Run as root (sudo $0)."
    command -v nmcli >/dev/null 2>&1 || die "'nmcli' command not found."
    [ "$NM_HAVE" = 1 ] || die "NetworkManager is not running (systemctl start NetworkManager)."
  fi
  nm_version_ge 1 46 && NM_NEW=1
fi

# ----------------------------------------------------------------- inputs --
info "${C_B}mkbond.sh v$VERSION - network bonding setup${C_N}"
if [ "$BACKEND" = "netplan" ]; then
  info "OS     : $OS_NAME -> netplan"
  case "$OS_MAJOR" in 22|24|26) ;; *) warn "This script was written for Ubuntu 22.04 / 24.04 / 26.04." ;; esac
else
  info "OS     : $OS_NAME -> NetworkManager (nmcli)"
  case "$OS_MAJOR" in 8|9|10) ;; *) warn "This script was written for RHEL 8 / 9 / 10." ;; esac
fi
[ "$DRY_RUN" = 1 ] && info "(dry-run: nothing will be changed)"
hr
scan_ifaces
info "Physical interfaces:"
if (( ${#PHYS[@]} > 0 )); then show_ifaces; else info "  (none found)"; fi
hr

# member interfaces ("none" = no bond, only IPs on other interfaces)
while [ "$SKIP_BOND" = 0 ]; do
  [ -z "$IFACES_RAW" ] && ask IFACES_RAW "Bond member interfaces (names or No, space separated; 'none' = no bond)"
  if [ "$IFACES_RAW" = "none" ]; then
    [ "$BACKEND" = "netplan" ] || die "'none' (no bond) is only available on Ubuntu (netplan) for now."
    SKIP_BOND=1; break
  fi
  if [ -n "$IFACES_RAW" ] && parse_ifaces "$IFACES_RAW"; then break; fi
  retry; IFACES_RAW=""
done

if [ "$SKIP_BOND" = 0 ]; then
# bond name
[ -z "$BOND" ] && { if [ "$ASSUME_YES" = 1 ]; then BOND="bond0"; else ask BOND "Bond name" "bond0"; fi; }
[[ $BOND =~ ^[A-Za-z][A-Za-z0-9_-]{0,14}$ ]] || die "Invalid bond name: $BOND"
[ -e "$SYS_NET/$BOND" ] && BOND_PREEXIST=1

# mode
while :; do
  if [ -z "$MODE_RAW" ]; then
    info "Bonding modes:"
    info "  0) balance-rr      1) active-backup (no switch config needed)"
    info "  2) balance-xor     3) broadcast"
    info "  4) 802.3ad (LACP, switch port-channel required)"
    info "  5) balance-tlb     6) balance-alb"
    ask MODE_RAW "Mode (number or name)" "1"
  fi
  if parse_mode "$MODE_RAW"; then
    bad_ib=0
    if [ "$MODE" != "active-backup" ]; then
      for i in "${IFACES[@]}"; do is_ib "$i" && bad_ib=1; done
    fi
    [ "$bad_ib" = 0 ] && break
    err "InfiniBand interfaces only support active-backup."
  else
    err "Unknown mode: $MODE_RAW"
  fi
  retry; MODE_RAW=""
done

# mode specific options
case "$MODE" in
  802.3ad|balance-xor)
    if [ "$MODE" = "802.3ad" ]; then
      while :; do
        [ -z "$LACP_RATE" ] && { if [ "$ASSUME_YES" = 1 ]; then LACP_RATE="fast"; else ask LACP_RATE "LACP rate (fast/slow, match the switch)" "fast"; fi; }
        [[ $LACP_RATE =~ ^(fast|slow)$ ]] && break
        err "LACP rate must be fast or slow."; retry; LACP_RATE=""
      done
    fi
    while :; do
      [ -z "$HASH" ] && { if [ "$ASSUME_YES" = 1 ]; then HASH="layer3+4"; else ask HASH "Transmit hash policy (layer2/layer2+3/layer3+4)" "layer3+4"; fi; }
      [[ $HASH =~ ^(layer2|layer2\+3|layer3\+4|encap2\+3|encap3\+4)$ ]] && break
      err "Unknown hash policy: $HASH"; retry; HASH=""
    done
    ;;
  active-backup)
    while :; do
      [ -z "$PRIMARY" ] && { if [ "$ASSUME_YES" = 1 ]; then PRIMARY=${IFACES[0]}; else ask PRIMARY "Primary interface (or 'none')" "${IFACES[0]}"; fi; }
      [ "$PRIMARY" = "none" ] && { PRIMARY=""; break; }
      in_list "$PRIMARY" "${IFACES[@]}" && break
      err "Primary must be one of: ${IFACES[*]}"; retry; PRIMARY=""
    done
    ;;
esac

# IP / netmask
while :; do
  [ -z "$IP" ] && ask IP "IP address (e.g. 192.168.10.10 or 192.168.10.10/24)"
  if [[ $IP == */* ]]; then
    [ -z "$NETMASK" ] && NETMASK=${IP#*/}
    IP=${IP%%/*}
  fi
  valid_ip4 "$IP" && break
  err "Invalid IPv4 address: $IP"; retry; IP=""
done
while :; do
  [ -z "$NETMASK" ] && ask NETMASK "Netmask (e.g. 255.255.255.0 or 24)" "24"
  if PREFIX=$(mask2prefix "$NETMASK"); then break; fi
  err "Invalid netmask: $NETMASK"; retry; NETMASK=""
done

# gateway (optional)
while :; do
  if [ "$GW_SET" = 0 ]; then ask GW "Default gateway (Enter = none)"; GW_SET=1; fi
  [ -z "$GW" ] && break
  if ! valid_ip4 "$GW"; then
    err "Invalid gateway: $GW"
  elif [ "$GW" = "$IP" ]; then
    err "Gateway is the same as the IP address."
  elif ! same_subnet "$IP" "$GW" "$PREFIX"; then
    warn "Gateway $GW is not in the same subnet as $IP/$PREFIX."
    confirm "Use it anyway?" n && break
  else
    break
  fi
  retry; GW=""; GW_SET=0
done

# DNS (optional)
while :; do
  if [ "$DNS_SET" = 0 ]; then ask DNS "DNS servers (space separated, Enter = none)"; DNS_SET=1; fi
  DNS_LIST=()
  dns_ok=1
  read -ra dns_toks <<<"${DNS//,/ }"
  for d in "${dns_toks[@]}"; do
    if valid_ip4 "$d"; then DNS_LIST+=("$d"); else err "Invalid DNS server: $d"; dns_ok=0; fi
  done
  [ "$dns_ok" = 1 ] && break
  retry; DNS=""; DNS_SET=0
done

# MTU (optional)
while :; do
  if [ "$MTU_SET" = 0 ]; then ask MTU "MTU (Enter = default 1500, jumbo = 9000)"; MTU_SET=1; fi
  [ -z "$MTU" ] && break
  if [[ $MTU =~ ^[0-9]+$ ]] && (( MTU >= 68 && MTU <= 65535 )); then break; fi
  err "Invalid MTU: $MTU"; retry; MTU=""; MTU_SET=0
done

# VLAN (optional)
while :; do
  if [ "$VLAN_SET" = 0 ]; then ask VLAN "VLAN ID if the switch port is tagged/trunk (Enter = none)"; VLAN_SET=1; fi
  [ -z "$VLAN" ] && break
  if [[ $VLAN =~ ^[0-9]+$ ]] && (( VLAN >= 1 && VLAN <= 4094 )); then break; fi
  err "Invalid VLAN ID: $VLAN"; retry; VLAN=""; VLAN_SET=0
done
else
  BOND=""
fi   # SKIP_BOND

# other interfaces with their own IP (optional, Ubuntu only)
[ "$BACKEND" = "netplan" ] && extras_input
if [ "$SKIP_BOND" = 1 ] && (( ${#EX_IF[@]} == 0 )); then
  die "Nothing to configure: no bond and no other interface."
fi

# ------------------------------------------------------------------- plan --
TS=$(date '+%Y%m%d_%H%M%S')
if [ "$KEEP_CLOUD" = 0 ] && [ -d "$CLOUD_DIR" ] \
   && ! grep -rqsE 'config:[[:space:]]*disabled' "$CLOUD_DIR"; then
  DO_CLOUD=1
fi

echo
info "${C_B}===================== PLAN =====================${C_N}"
if [ "$BACKEND" = "netplan" ]; then np_plan; else nm_plan; fi

# warnings that apply to both backends
(( ${#IFACES[@]} == 1 )) && warn "Only one member interface: no redundancy."
for i in "${IFACES[@]}"; do
  if [ -e "$SYS_NET/$i/master" ]; then
    m=$(basename "$(readlink -f "$SYS_NET/$i/master")")
    [ "$m" != "$BOND" ] && warn "$i is currently a member of $m."
  fi
done
speeds=()
for i in "${IFACES[@]}"; do
  s=$(cat "$SYS_NET/$i/speed" 2>/dev/null || echo "")
  [[ $s =~ ^[0-9]+$ ]] && (( s > 0 )) && speeds+=("$s")
done
if (( ${#speeds[@]} > 0 )) && [ "$(printf '%s\n' "${speeds[@]}" | sort -u | grep -c .)" -gt 1 ]; then
  warn "Member interfaces have different link speeds: ${speeds[*]} (Mb/s)"
fi
[ "$BOND_PREEXIST" = 1 ] && warn "$BOND already exists. A changed bond mode may need a reboot to take effect."
[ "$MODE" = "802.3ad" ] && info "Note: 802.3ad needs a matching LACP port-channel on the switch."
if [ "$EX_STEP" = "last" ] && (( ${#EX_IF[@]} > 1 )); then
  info "Note: several interfaces share one subnet. Replies may leave through another port (ARP flux);"
  info "      use one subnet per port, or set arp_ignore/arp_announce, if that matters here."
fi
if [ "$SKIP_BOND" = 0 ] && (( PREFIX < 31 )); then
  hostmask=$(( 0xFFFFFFFF >> PREFIX ))
  hostbits=$(( $(ip2int "$IP") & hostmask ))
  (( hostbits == 0 )) && warn "$IP is the network address of /$PREFIX."
  (( hostbits == hostmask )) && warn "$IP is the broadcast address of /$PREFIX."
fi

if [ "$DRY_RUN" = 1 ]; then
  info "Dry-run finished. Nothing was changed."
  exit 0
fi

# ---------------------------------------------------------------- execute --
if [ "$BACKEND" = "netplan" ]; then np_execute; else nm_execute; fi
exit 0
