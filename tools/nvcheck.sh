#!/usr/bin/env bash
# nvcheck.sh - Supermicro GPU server check tool (read-only: changes nothing)
#   sudo ./nvcheck.sh        auto language: local console -> English, SSH -> Korean
#   sudo ./nvcheck.sh -e     force English        -k  force Korean
#   sudo ./nvcheck.sh -n     do not save the report file
#   Report file nvcheck-<host>-<date>.txt is saved in Korean (use -e for English).
set -u
export LC_ALL=C
TOOLVER=1.8.0
R=${NVCHECK_ROOT:-}            # test-only path prefix (normally empty)
SAVE=1; LK=1; FORCE_EN=0; MODE=full; COLOR=auto
case "${TERM:-dumb}" in linux|vt100|vt102|vt220|dumb) LK=0 ;; esac   # consoles that cannot draw Korean
HELP=0
PROG=$0; command -v "$(basename "$0")" >/dev/null 2>&1 && PROG=$(basename "$0")   # installed: "nvcheck", local: "./nvcheck.sh"
for a in "$@"; do case $a in
  -n) SAVE=0 ;; -e) LK=0; FORCE_EN=1 ;; -k) LK=1 ;; --summary) MODE=summary ;; --issues) MODE=issues ;; --no-color) COLOR=never ;;
  -h|--help|-help) HELP=1 ;; *) HELP=2 ;; esac; done
usage() {
  if [ $LK = 1 ]; then cat <<U
nvcheck $TOOLVER - Supermicro GPU 서버 점검 (읽기 전용: 서버를 바꾸지 않습니다)

사용법: sudo $PROG [옵션]
  (옵션 없음)   전체 점검 -> 화면 출력 + nvcheck-<호스트>-<날짜>.txt 저장
  --summary     종합 결과와 점검표만 화면에 출력
  --issues      조치가 필요한 항목만 화면에 출력
  --no-color    화면에 색상을 쓰지 않음
  -e            화면과 저장 파일을 모두 영어로
  -k            화면을 한글로 강제 (SSH에서 영어로 나올 때)
  -n            파일을 저장하지 않음
  -h, --help    이 안내

언어: 로컬 콘솔(KVM/IPMI 화면)은 한글이 깨져서 자동으로 영어로 나옵니다. SSH에서는 한글입니다.
      저장 파일은 보고용이라 기본이 한글입니다(PC에서 열어 보세요).
표시: [PASS] 정상  [WARN] 주의  [FAIL] 문제  [UNKN] 확인 못 함  [SKIP] 해당 없음  [INFO] 참고 정보
      저장 파일에는 --summary/--issues와 관계없이 전체 내용이 들어갑니다. 색상은 화면에만 씁니다.
U
  else cat <<U
nvcheck $TOOLVER - Supermicro GPU server check (read-only: changes nothing)

Usage: sudo $PROG [option]
  (no option)   run the full check -> print + save nvcheck-<host>-<date>.txt
  --summary     print only the result and the check overview
  --issues      print only the items that need action
  --no-color    no colors on screen
  -e            English for both the screen and the saved file
  -k            force Korean on screen (garbled on a local console)
  -n            do not save the file
  -h, --help    this help

Language: a local console (KVM/IPMI screen) cannot draw Korean, so it prints English automatically.
          Over SSH it prints Korean. The saved file is Korean by default (open it on a PC).
Marks: [PASS] ok  [WARN] warning  [FAIL] problem  [UNKN] could not be verified  [SKIP] not applicable  [INFO] note
       The saved file always holds the full report, whatever --summary/--issues says. Colors are used on screen only.
U
  fi
}
if [ $HELP != 0 ]; then usage; [ $HELP = 2 ] && exit 1; exit 0; fi
ROOT=0; [ "$(id -u)" = 0 ] && ROOT=1
KO=$(mktemp); EN=$(mktemp); PKF=$(mktemp); TMPF=$(mktemp); DMF=$(mktemp); GPF=$(mktemp)
trap 'rm -f "$KO" "$EN" "$PKF" "$TMPF" "$DMF" "$GPF"' EXIT
FK=(); FE=(); FX=(); WK=(); WE=(); WX=(); UK=(); UE=(); KV=(); FXK=(); FXE=(); RPK=(); RPE=()
CLS=(); CLNK=(); CLNE=(); CLSK=(); CLSE=()
CURK=""; CURE=""; SST=O; SSK=""; SSE=""; SECN=0; LASTT=""; MODELSTR=""; HOSTFULL=""
NOW=$(date '+%F %T')
HR1="================================================================"
HR2="----------------------------------------------------------------"

have() { command -v "$1" >/dev/null 2>&1; }
t()    { timeout "${TMO:-20}" "$@" 2>/dev/null; }
osr()  { sed -n "s/^$1=//p" "$R/etc/os-release" 2>/dev/null | head -1 | tr -d '"'; }
# every message takes (korean, english); english defaults to the korean text when it is plain ASCII
out()  { printf '%s\n' "$1" >>"$KO"; printf '%s\n' "${2:-$1}" >>"$EN"; }
dwid() { local a; a=$(printf '%s' "$1" | tr -d '\200-\377'); echo $(( ${#a} + (${#1} - ${#a}) / 3 * 2 )); }   # width on screen (a Korean letter takes 2 columns)
padr() { local w; w=$(dwid "$1"); printf '%s%*s' "$1" $(( $2 > w ? $2 - w : 0 )) ''; }
stname() { case $1 in O) echo PASS ;; '!') echo WARN ;; X) echo FAIL ;; U) echo UNKN ;; *) echo SKIP ;; esac; }
endsec() { [ -n "$CURK" ] || return 0
  CLS+=("$SST"); CLNK+=("$CURK"); CLNE+=("$CURE"); CLSK+=("$SSK"); CLSE+=("$SSE")
  sed -i "s/@@ST${SECN}@@/[$(stname "$SST")]/" "$KO" "$EN"; }
sec()  { endsec; SECN=$((SECN + 1)); CURK=$1; CURE=$2; SST=O; SSK=""; SSE=""; LASTT=""
         local n; n=$(printf '%02d' "$SECN")
         out "" ""; out "[$n] $(padr "$1" 52) @@ST${SECN}@@" "[$n] $(padr "$2" 52) @@ST${SECN}@@"; out "$HR2"; }
sm()   { SSK=$1; SSE=${2:-$1}; }
na()   { SST=-; }
# state of a line: PASS verified ok / INFO plain fact / WARN review / FAIL problem / UNKN could not be verified
ok()   { out "  [PASS] $1" "  [PASS] ${2:-$1}"; LASTT=ok; }
info() { out "  [INFO] $1" "  [INFO] ${2:-$1}"; LASTT=info; }
wrn()  { out "  [WARN] $1" "  [WARN] ${2:-$1}"; WK+=("$CURK: $1"); WE+=("$CURE: ${2:-$1}"); WX+=(0); [ "$SST" = X ] || SST='!'; LASTT=wrn; }
bad()  { out "  [FAIL] $1" "  [FAIL] ${2:-$1}"; FK+=("$CURK: $1"); FE+=("$CURE: ${2:-$1}"); FX+=(0); SST=X; LASTT=bad; }
unk()  { out "  [UNKN] $1" "  [UNKN] ${2:-$1}"; UK+=("$CURK: $1"); UE+=("$CURE: ${2:-$1}"); case $SST in X|'!') ;; *) SST=U ;; esac; LASTT=unk; }
raw()  { sed 's/^/         /' | tee -a "$KO" >>"$EN"; }
fx()   { # an item "nvfix" can fix: tied to the warning/problem printed just before it, else listed as a recommended setting
  case $LASTT in
    wrn) WX[$(( ${#WX[@]} - 1 ))]=1 ;;
    bad) FX[$(( ${#FX[@]} - 1 ))]=1 ;;
    *)   FXK+=("$1"); FXE+=("${2:-$1}") ;;
  esac; }
kv()   { local v=$2; v=${v%"${v##*[![:space:]]}"}; KV+=("$(printf '%-21s = %s' "$1" "${v:--}")"); }
svc()  { local a e; a=$(systemctl is-active "$1" 2>/dev/null); e=$(systemctl is-enabled "$1" 2>/dev/null)
         echo "${a:-unknown}/${e:-none}"; }
pkgs() { awk -v re="$1" '$1 ~ re {print $1"="$2}' "$PKF" | tr '\n' ' '; }
upv()  { local v=${1#*=}; v=${v#*:}; echo "${v%%-*}"; }
lsmodq() { grep -q "^$1 " "$R/proc/modules" 2>/dev/null; }
rp()   { RPK+=("$1"); RPE+=("${2:-$1}"); }      # parts to consider replacing (location + serial)
nbus() { local b=${1,,}; b=${b#pci:}; [[ ${b%%:*} =~ ^[0-9a-f]{8}$ ]] && b=${b:4}; echo "$b"; }   # PCI address with a 4-digit domain
gpu_ref() { # <PCI address> -> "GPU3 (0000:1b:00.0) S/N 1654..."
  awk -F'|' -v b="$(nbus "$1")" 'index($2, b) == 1 {printf "GPU%s (%s) - S/N %s", $1, $2, ($3 == "" || $3 == "N/A" ? "?" : $3); f = 1; exit}
                                 END {if (!f) printf "GPU (%s) - S/N ?", b}' "$GPF"; }
vchk() { # vchk <name> <version>: a driver-style version must equal the driver; a stand-alone one (2.x) is not compared
  local n=$1 v=$2
  [ -n "$v" ] || return 0
  if [ "${v%%.*}" -lt 100 ] 2>/dev/null; then
    info "$n $v: 드라이버와 별도 버전 체계 -> 버전 비교 생략 (서비스/Fabric 상태로 판정)" "$n $v: versioned independently of the driver -> not compared (judged by service/Fabric state)"
  elif [ "$v" = "$DRV" ]; then ok "$n 버전이 드라이버와 일치: $v" "$n version matches driver: $v"
  else bad "$n($v)와 드라이버($DRV) 버전이 다릅니다." "$n ($v) and driver ($DRV) versions differ."; fi
}
umad_persist() { # is ib_umad loaded at boot? sets UMADSRC
  local f; UMADSRC=""
  for f in "$R"/etc/modules "$R"/etc/modules-load.d/*.conf "$R"/usr/lib/modules-load.d/*.conf "$R"/lib/modules-load.d/*.conf "$R"/etc/rdma/modules/*.conf; do
    [ -f "$f" ] && grep -qE '^[[:space:]]*ib_umad([[:space:]]|$)' "$f" && { UMADSRC=${f#"$R"}; return 0; }
  done
  f=$R/etc/infiniband/openib.conf
  if [ -f "$f" ] && grep -qE '^[[:space:]]*UMAD_LOAD=yes' "$f" && [ "$(systemctl is-enabled openibd 2>/dev/null)" = enabled ]; then
    UMADSRC="openib.conf UMAD_LOAD=yes + openibd"; return 0
  fi
  if grep -rqsE '^[[:space:]]*softdep[[:space:]].*(pre|post):.*[[:space:]]ib_umad([[:space:]]|$)' "$R"/etc/modprobe.d 2>/dev/null; then
    UMADSRC="modprobe.d softdep"; return 0
  fi
  return 1
}

base() {
  HOST=$(hostname -s 2>/dev/null || hostname)
  OS_ID=$(osr ID); OS_VER=$(osr VERSION_ID); OS_NAME=$(osr PRETTY_NAME)
  case " $OS_ID $(osr ID_LIKE) " in
    *" ubuntu "*|*" debian "*) FAM=deb ;;
    *" rhel "*|*" fedora "*|*" centos "*|*" rocky "*|*" almalinux "*) FAM=rpm ;;
    *) FAM=unknown ;;
  esac
  KREL=$(uname -r)
  if [ "$FAM" = deb ]; then
    dpkg-query -W -f='${db:Status-Abbrev}|${binary:Package}|${Version}\n' 2>/dev/null |
      awk -F'|' -v a=":$(dpkg --print-architecture)" '$1 ~ /^[ih]i/ {sub(a"$","",$2); print $2, $3}' > "$PKF"
  elif [ "$FAM" = rpm ]; then
    rpm -qa --qf '%{NAME} %{VERSION}-%{RELEASE}\n' 2>/dev/null | sort > "$PKF"
  fi
  SMI=0; have nvidia-smi && t nvidia-smi -L >/dev/null && SMI=1
  SMIQ=""; [ $SMI = 1 ] && SMIQ=$(TMO=60 t nvidia-smi -q)
}

chk_system() {
  sec "시스템" "System"
  local man prod="" ser board ce=0 ue=0 f up hn x v d lab c u sn nd=0 ns=0 dlu="" dlc=""
  BIOSV=""; BIOSD=""
  hn=$(hostname 2>/dev/null); hn=${hn:-$HOST}; HOSTFULL=$hn
  info "호스트네임: $hn" "Hostname: $hn"; kv HOSTNAME "$hn"
  case $hn in
    localhost|localhost.*|ubuntu|ubuntu-server|debian|rocky|rhel|linux)
      wrn "호스트네임이 기본값 그대로입니다($hn)." "Hostname is still a default name ($hn)." ;;
  esac
  if awk -v h="$hn" -v s="${hn%%.*}" '!/^[[:space:]]*#/ {for (i = 2; i <= NF; i++) if ($i == h || $i == s) f = 1} END {exit !f}' "$R/etc/hosts" 2>/dev/null; then
    ok "/etc/hosts에 호스트네임 등록됨" "Hostname is listed in /etc/hosts"
  elif [ -z "$R" ] && getent hosts "$hn" >/dev/null 2>&1; then
    ok "호스트네임이 이름 해석됨 (/etc/hosts에는 없고 DNS 등으로 해석)" "Hostname resolves (not in /etc/hosts, resolved by DNS or similar)"
  else
    wrn "/etc/hosts에 호스트네임($hn)이 없습니다(sudo가 느려지거나 이름 해석 경고가 날 수 있음)." "Hostname ($hn) is not in /etc/hosts (sudo may be slow or print name-resolution warnings)."
  fi
  if have dmidecode && [ $ROOT = 1 ]; then
    d() { t dmidecode -s "$1" | grep -v '^#' | head -1; }
    man=$(d system-manufacturer); prod=$(d system-product-name); ser=$(d system-serial-number); board=$(d baseboard-product-name)
    BIOSV=$(d bios-version); BIOSD=$(d bios-release-date)
    info "모델: $man $prod / 보드: $board / S/N: $ser" "Model: $man $prod / Board: $board / S/N: $ser"
    [[ $man == *[Ss]uper* ]] || info "제조사가 Supermicro로 표시되지 않습니다($man)." "Manufacturer is not reported as Supermicro ($man)."
    kv MODEL "$prod"; kv BOARD "$board"; kv SERIAL "$ser"; MODELSTR="$man $prod"
  elif have dmidecode; then unk "root가 아니어서 모델/BIOS/DIMM 정보를 읽지 못했습니다." "Not root: cannot read model/BIOS/DIMM info."
  else unk "dmidecode가 없어 모델/BIOS/DIMM 정보를 읽지 못했습니다." "dmidecode not installed: cannot read model/BIOS/DIMM info."; fi
  up=$(uptime -p 2>/dev/null | sed 's/^up //')
  info "OS: $OS_NAME / 커널: $KREL / 가동: $up" "OS: $OS_NAME / Kernel: $KREL / Uptime: $up"
  f=$(lscpu 2>/dev/null | awk -F': +' '/^Model name/{m=$2} /^Socket/{s=$2} END{print m" x"s}')
  info "CPU: $f / 메모리: $(awk '/MemTotal/{printf "%.0f GB", $2/1048576}' /proc/meminfo)" "CPU: $f / Memory: $(awk '/MemTotal/{printf "%.0f GB", $2/1048576}' /proc/meminfo)"
  kv OS "$OS_ID $OS_VER"; kv KERNEL "$KREL"
  # DIMM inventory (dmidecode type 17): location|size|type|speed|vendor|serial|part number
  : > "$DMF"
  if have dmidecode && [ $ROOT = 1 ]; then
    t dmidecode -t 17 | awk -F': *' '
      function vend(m,  u) { u = toupper(m)
        if (u ~ /SAMSUNG/ || u ~ /^(0X)?(00|80)CE/) return "Samsung"
        if (u ~ /HYNIX/   || u ~ /^(0X)?(00|80)AD/) return "SK Hynix"
        if (u ~ /MICRON/  || u ~ /^(0X)?(00|80)2C/) return "Micron"
        return (m == "" ? "?" : m) }
      function gb(s) { if (s ~ /MB$/) return sprintf("%d GB", (s + 0) / 1024); return s }
      function flush() { if (!inb) return; slots++
        if (size != "" && size !~ /No Module|Not Installed|Unknown|^0/) printf "%s|%s|%s|%s|%s|%s|%s\n", loc, gb(size), type, speed, vend(mfr), sn, pn
        inb = 0 }
      /^Memory Device/ { flush(); inb = 1; loc = ""; size = ""; type = ""; speed = ""; mfr = ""; sn = ""; pn = ""; next }
      /^Handle /       { flush(); next }
      inb { k = $1; gsub(/^[ \t]+|[ \t]+$/, "", k); v = $2; gsub(/[ \t]+$/, "", v)
        if (k == "Size") size = v; else if (k == "Locator") loc = v; else if (k == "Type") type = v
        else if (k == "Speed") speed = v; else if (k == "Manufacturer") mfr = v
        else if (k == "Serial Number") sn = v; else if (k == "Part Number") pn = v }
      END { flush(); print "SLOTS|" slots + 0 }' > "$DMF"
    ns=$(sed -n 's/^SLOTS|//p' "$DMF"); sed -i '/^SLOTS|/d' "$DMF"; nd=$(grep -c . "$DMF")
    if [ "${ns:-0}" -gt 0 ]; then
      x=$(awk -F'|' '{c[$2 " " $3 " " $4]++} END {for (k in c) printf "%s x%d, ", k, c[k]}' "$DMF"); x=${x%, }
      v=$(awk -F'|' '{c[$5]++} END {for (k in c) printf "%s x%d, ", k, c[k]}' "$DMF"); v=${v%, }
      info "DIMM: ${nd}개 장착 / 슬롯 ${ns}개 - ${x:-없음} / 제조사: ${v:--}" "DIMM: $nd installed / $ns slots - ${x:-none} / vendor: ${v:--}"
      [ "$(cut -d'|' -f2 "$DMF" | sort -u | grep -c .)" -gt 1 ] && wrn "DIMM 용량이 섞여 있습니다: $(cut -d'|' -f2 "$DMF" | sort | uniq -c | awk '{printf "%s %s x%s  ", $2, $3, $1}')" "Mixed DIMM sizes: $(cut -d'|' -f2 "$DMF" | sort | uniq -c | awk '{printf "%s %s x%s  ", $2, $3, $1}')"
      [ "$(cut -d'|' -f4 "$DMF" | sort -u | grep -c .)" -gt 1 ] && wrn "DIMM 속도가 섞여 있습니다: $(cut -d'|' -f4 "$DMF" | sort | uniq -c | awk '{n=$1; $1=""; printf "%s x%s  ", substr($0,2), n}')" "Mixed DIMM speeds: $(cut -d'|' -f4 "$DMF" | sort | uniq -c | awk '{n=$1; $1=""; printf "%s x%s  ", substr($0,2), n}')"
      [ "$(cut -d'|' -f5 "$DMF" | sort -u | grep -c .)" -gt 1 ] && info "DIMM 제조사가 섞여 있습니다: $v (용량과 속도가 같으면 동작에는 지장 없음)" "Mixed DIMM vendors: $v (no functional issue when size and speed are the same)"
      kv DIMM_COUNT "$nd/$ns"
    fi
  fi
  for f in "$R"/sys/devices/system/edac/mc/mc*/ce_count; do [ -r "$f" ] && ce=$((ce + $(cat "$f"))); done
  for f in "$R"/sys/devices/system/edac/mc/mc*/ue_count; do [ -r "$f" ] && ue=$((ue + $(cat "$f"))); done
  for d in "$R"/sys/devices/system/edac/mc/mc*/dimm*; do
    [ -r "$d/dimm_ue_count" ] || continue
    u=$(cat "$d/dimm_ue_count" 2>/dev/null); c=$(cat "$d/dimm_ce_count" 2>/dev/null); lab=$(cat "$d/dimm_label" 2>/dev/null)
    [ "${u:-0}" -gt 0 ] || [ "${c:-0}" -gt 0 ] || continue
    sn=$(awk -F'|' -v l="$lab" 'BEGIN {l = toupper(l); gsub(/[ _-]/, "", l)} {k = toupper($1); gsub(/[ _-]/, "", k); if (k == l) {print $6; exit}}' "$DMF")
    [ "${u:-0}" -gt 0 ] && dlu="$dlu ${lab:-?}(x$u)"
    [ "${c:-0}" -gt 0 ] && dlc="$dlc ${lab:-?}(x$c)"
    [ "${u:-0}" -gt 0 ] && rp "DIMM ${lab:-?} - S/N ${sn:-?} (정정 불가 메모리 오류 ${u}건)" "DIMM ${lab:-?} - S/N ${sn:-?} (uncorrectable memory errors x$u)"
  done
  [ "$ue" -gt 0 ] && bad "메모리 UE(정정 불가) ${ue}건 (EDAC)${dlu:+ - 위치:$dlu}" "Memory UE (uncorrectable) x$ue (EDAC)${dlu:+ - location:$dlu}"
  [ "$ce" -gt 0 ] && wrn "메모리 CE(정정됨) ${ce}건 (EDAC)${dlc:+ - 위치:$dlc}" "Memory CE (corrected) x$ce (EDAC)${dlc:+ - location:$dlc}"
  [ "$ue$ce" = 00 ] && ok "메모리 ECC 오류 없음 (EDAC)" "No memory ECC errors (EDAC)"
  sm "${prod:-?}, $OS_ID $OS_VER, $KREL"
}

chk_fw() {
  sec "BIOS / BMC" "BIOS / BMC"
  local mc rev="" aux ip
  [ -n "$BIOSV" ] && info "BIOS: $BIOSV ($BIOSD)"; kv BIOS "$BIOSV"
  have ipmicfg && [ $ROOT = 1 ] && info "BMC(ipmicfg): $(t ipmicfg -ver | tr '\n' ' ')"
  if have ipmitool && [ $ROOT = 1 ]; then
    mc=$(t ipmitool mc info)
    if [ -n "$mc" ]; then
      rev=$(awk -F': ' '/^Firmware Revision/{print $2}' <<<"$mc")
      aux=$(awk '/^Aux Firmware Rev Info/{f=1;next} f&&/0x/{sub(/0x/,"",$1); printf "%s ", $1; next} f{exit}' <<<"$mc" | sed 's/ $//')
      ip=$(t ipmitool lan print 1 | awk -F': ' '/^IP Address  /{print $2}')
      info "BMC: 펌웨어 $rev (aux ${aux:--}) / IP ${ip:--}" "BMC: firmware $rev (aux ${aux:--}) / IP ${ip:--}"; kv BMC_FIRMWARE "$rev"
    else wrn "ipmitool로 BMC에 접근하지 못했습니다(ipmi 모듈/장치 확인)." "ipmitool cannot reach the BMC (check ipmi modules/device)."; fi
  elif ! have ipmicfg; then
    unk "ipmitool/ipmicfg가 없거나 root가 아니어서 BMC 펌웨어 버전을 확인하지 못했습니다." "ipmitool/ipmicfg missing or not root: BMC firmware version not verified."
  fi
  sm "BIOS ${BIOSV:-?} / BMC ${rev:-?}"
}

chk_psu() {
  sec "전원 공급 장치 (PSU)" "Power supplies (PSU)"
  local dm="" sdr="" n=0 slots=0 empty=0 nfail=0 nosn=0 i=0 loc name sn pn st pw num live present failed s_k s_e
  have dmidecode && [ $ROOT = 1 ] && dm=$(t dmidecode -t 39)
  have ipmitool && [ $ROOT = 1 ] && sdr=$(TMO=60 t ipmitool sdr type "Power Supply" | grep -iE '^ *(ps|psu|pws|power supply) *[0-9]* *status')
  : > "$TMPF"
  if grep -q '^System Power Supply' <<<"$dm"; then
    awk -F': *' '
      function flush() { if (inb) printf "%s|%s|%s|%s|%s|%s\n", loc, name, sn, pn, st, pw; inb = 0 }
      /^System Power Supply/ { flush(); inb = 1; loc = ""; name = ""; sn = ""; pn = ""; st = ""; pw = ""; next }
      /^Handle /             { flush(); next }
      inb { k = $1; gsub(/^[ \t]+|[ \t]+$/, "", k); v = $2; gsub(/[ \t]+$/, "", v); if (v ~ /To Be Filled|Not Specified|^Unknown$/) v = ""
        if (k == "Location") loc = v; else if (k == "Name") name = v; else if (k == "Serial Number") sn = v
        else if (k == "Model Part Number") pn = v; else if (k == "Status") st = v; else if (k == "Max Power Capacity") pw = v }
      END { flush() }' <<<"$dm" > "$TMPF"
  elif [ -n "$sdr" ]; then
    awk -F'|' '{n = $1; gsub(/^ +| +$/, "", n); sub(/ *[Ss]tatus$/, "", n); printf "%s|||||\n", n}' <<<"$sdr" > "$TMPF"
  fi
  if [ ! -s "$TMPF" ]; then
    unk "PSU 정보를 읽지 못했습니다(root 권한과 dmidecode 또는 ipmitool 필요)." "Cannot read PSU info (needs root and dmidecode or ipmitool)."
    sm "확인 못 함" "not verified"; return
  fi
  info "PSU별 (위치 / 모델 / 용량 / S/N / 상태):" "Per PSU (location / model / capacity / S/N / state):"
  while IFS='|' read -r loc name sn pn st pw; do
    i=$((i + 1)); slots=$((slots + 1))
    num=$(grep -oE '[0-9]+' <<<"$loc" | head -1); num=${num:-$i}
    live=$(awk -F'|' -v n="$num" '{nm = $1; if (match(nm, /[0-9]+/) && substr(nm, RSTART, RLENGTH) + 0 == n + 0) {s = $5; gsub(/^ +| +$/, "", s); print (s == "" ? "-" : s); exit}}' <<<"$sdr")
    present=1; [[ $st == *"Not Present"* ]] && present=0
    [ -z "$st" ] && [ -n "$live" ] && [[ ${live,,} != *"presence detected"* ]] && present=0
    [[ ${live,,} == *"presence detected"* ]] && present=1
    failed=0; [[ $st =~ Critical|Non-recoverable ]] && failed=1
    grep -qiE 'failure detected|predictive failure|ac lost|input lost|config error' <<<"$live" && failed=1
    if [ $present = 0 ]; then
      empty=$((empty + 1))
      out "$(printf '         %-8s (빈 슬롯)' "${loc:-PSU$i}")" "$(printf '         %-8s (empty slot)' "${loc:-PSU$i}")"
      continue
    fi
    n=$((n + 1)); name=${name:-${pn:--}}
    [ -n "$sn" ] || nosn=$((nosn + 1))
    if [ $failed = 1 ]; then
      nfail=$((nfail + 1)); s_k="장애 (${live:-$st})"; s_e="FAILED (${live:-$st})"
      rp "PSU ${loc:-$i} ($name) - S/N ${sn:-?} (전원 장애: ${live:-$st})" "PSU ${loc:-$i} ($name) - S/N ${sn:-?} (power supply fault: ${live:-$st})"
    else s_k="정상"; s_e="OK"; fi
    out "$(printf '         %-8s %-18s %-8s S/N %-18s %s' "${loc:-PSU$i}" "$name" "${pw:--}" "${sn:-?}" "$s_k")" "$(printf '         %-8s %-18s %-8s S/N %-18s %s' "${loc:-PSU$i}" "$name" "${pw:--}" "${sn:-?}" "$s_e")"
  done < "$TMPF"
  if [ $nfail -gt 0 ]; then bad "PSU ${nfail}개 장애 (장착 ${n}개 / 슬롯 ${slots}개)" "$nfail PSU(s) FAILED ($n installed / $slots slots)"
  else ok "PSU ${n}개 정상 (슬롯 ${slots}개, 빈 슬롯 ${empty}개)" "$n PSU(s) OK ($slots slots, $empty empty)"; fi
  [ -z "$sdr" ] && info "ipmitool로 현재 상태를 읽지 못해 부팅 시점 정보(dmidecode)만 반영했습니다." "Live state not available from ipmitool: only boot-time data (dmidecode) is shown."
  [ $nosn -gt 0 ] && info "시리얼 정보를 읽지 못한 PSU ${nosn}개 (BMC의 FRU 정보 확인)" "$nosn PSU(s) without a readable serial (check the FRU data in the BMC)"
  kv PSU_COUNT "$n/$slots"
  sm "${n}개 장착 / 슬롯 ${slots}개$([ $empty -gt 0 ] && echo ", 빈 슬롯 ${empty}개")$([ $nosn -gt 0 ] && echo ", 시리얼 미확인 ${nosn}개")$([ $nfail -gt 0 ] && echo ", 장애 ${nfail}개")" "$n installed / $slots slots$([ $empty -gt 0 ] && echo ", $empty empty")$([ $nosn -gt 0 ] && echo ", $nosn without serial")$([ $nfail -gt 0 ] && echo ", $nfail FAILED")"
}

chk_gpu() {
  sec "GPU" "GPU"
  local npci nsmi=0 q line dev cap sta x y p i bus sn cur tl tls tlm cs cm mem em ep thr su name st dk de
  local tb_k="" tb_e="" tw_k="" tw_e="" cmin="" cmax="" mmin="" lim=""
  local -a all_k=() all_e=()
  NGPU=0; GPUNAME=""; : > "$GPF"
  if have lspci; then npci=$(lspci -n -d 10de: 2>/dev/null | awk '$2 ~ /^030[02]/' | wc -l)
  else npci=-1; unk "lspci(pciutils)가 없어 장치 수와 PCIe 링크를 확인하지 못했습니다." "lspci (pciutils) not installed: device count and PCIe link not verified."; fi
  if [ $SMI = 1 ]; then
    q=$(t nvidia-smi --query-gpu=index,name,vbios_version,temperature.gpu,persistence_mode,ecc.errors.uncorrected.aggregate.total --format=csv,noheader,nounits)
    nsmi=$(grep -c . <<<"$q"); NGPU=$nsmi
    GPUNAME=$(awk -F', ' '{print $2}' <<<"$q" | sort | uniq -c | awk '{n=$1; $1=""; printf "%s x%s ", substr($0,2), n}')
    x=$(awk -F', ' '{print $3}' <<<"$q" | sort | uniq -c | awk '{printf "%s (x%s) ", $2, $1}')
    info "모델: $GPUNAME" "Model: $GPUNAME"
    if [ "$(awk -F', ' '{print $3}' <<<"$q" | sort -u | wc -l)" -gt 1 ] && [ "$(awk -F', ' '{print $2}' <<<"$q" | sort -u | wc -l)" = 1 ]; then
      wrn "같은 모델인데 VBIOS 버전이 서로 다릅니다: $x" "Same GPU model but different VBIOS versions: $x"
    else ok "VBIOS: $x"; fi
    kv GPU_MODEL "$GPUNAME"; kv GPU_VBIOS "$(awk -F', ' '{print $3}' <<<"$q" | sort -u | tr '\n' ' ')"
    if [ "$npci" -ge 0 ]; then
      if [ "$npci" = "$nsmi" ]; then ok "인식: PCI ${npci}개 = nvidia-smi ${nsmi}개" "Detected: PCI $npci = nvidia-smi $nsmi"
      else bad "인식 불일치: PCI ${npci}개 / nvidia-smi ${nsmi}개 (GPU 누락 또는 드라이버 미인식)" "Count mismatch: PCI $npci / nvidia-smi $nsmi (GPU missing or not bound to driver)"; fi
    fi
    # per-GPU record from "nvidia-smi -q":
    #   index|pci|serial|temp|t.limit margin|slowdown margin|max-operating margin|slowdown C|max-operating C|memory temp|ecc mode|ecc pending|sram threshold|sram uncorrectable|name
    awk -F': *' '
      function val(s) { sub(/ *C$/, "", s); return (s ~ /^-?[0-9]+$/) ? s : "" }
      function flush() { if (n >= 0) printf "%d|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n", n, bus, sn, cur, tl, tls, tlm, cs, cm, mem, em, ep, thr, su, name }
      BEGIN { n = -1 }
      /^GPU [0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+\.[0-9A-Fa-f]/ { flush(); n++; bus = tolower($0); sub(/^gpu /, "", bus); sub(/[ \t]+$/, "", bus)
        split(bus, a, ":"); if (length(a[1]) == 8) bus = substr(bus, 5)
        sn = ""; cur = ""; tl = ""; tls = ""; tlm = ""; cs = ""; cm = ""; mem = ""; em = ""; ep = ""; thr = ""; name = ""; su = 0; grp = ""; next }
      n < 0 { next }
      { k = $1; gsub(/^[ \t]+|[ \t]+$/, "", k); v = $2; gsub(/[ \t]+$/, "", v) }
      k == "Product Name"  { name = v; next }
      k == "Serial Number" { sn = v; next }
      k == "GPU Current Temp"               { cur = val(v); next }
      k == "GPU T.Limit Temp"               { tl  = val(v); next }
      k == "GPU Slowdown T.Limit Temp"      { tls = val(v); next }
      k == "GPU Max Operating T.Limit Temp" { tlm = val(v); next }
      k == "GPU Slowdown Temp"              { cs  = val(v); next }
      k == "GPU Max Operating Temp"         { cm  = val(v); next }
      k == "Memory Current Temp"            { mem = val(v); next }
      toupper(k) == "ECC MODE" { grp = "mode"; next }
      grp == "mode" && k == "Current" { em = v; next }
      grp == "mode" && k == "Pending" { ep = v; grp = ""; next }
      k == "ECC Errors" { grp = "ecc"; next }
      (grp == "ecc" || grp == "vol") && k == "Aggregate" { grp = "agg"; next }
      grp == "ecc" && k == "Volatile" { grp = "vol"; next }
      grp == "agg" && k ~ /^SRAM Uncorrectable/ { if (v ~ /^[0-9]+$/ && v != "18446744073709551615") su += v; next }
      k == "SRAM Threshold Exceeded" { thr = v; grp = ""; next }
      END { flush() }' <<<"$SMIQ" > "$GPF"
    # temperature: judged by the margin each GPU reports (T.Limit); else by its own limits in C; else 85/95 C
    # shellcheck disable=SC2034
    while IFS='|' read -r i bus sn cur tl tls tlm cs cm mem em ep thr su name; do
      st=O
      if [ -n "$tl" ]; then
        [ "$tl" -le "${tlm:-0}" ] && st='!'
        [ -n "$tls" ] && [ "$tl" -le "$tls" ] && st=X
        dk="GPU$i ${cur:-?}C (여유 ${tl}C${mem:+, 메모리 ${mem}C})"; de="GPU$i ${cur:-?}C (margin ${tl}C${mem:+, memory ${mem}C})"
        { [ -z "$mmin" ] || [ "$tl" -lt "$mmin" ]; } && mmin=$tl
        [ -n "$cur" ] && [ -z "$lim" ] && lim=$((cur + tl - ${tlm:-0}))
      elif [ -n "$cur" ] && [ -n "$cs$cm" ]; then
        [ -n "$cm" ] && [ "$cur" -ge "$cm" ] && st='!'
        [ -n "$cs" ] && [ "$cur" -ge "$cs" ] && st=X
        dk="GPU$i ${cur}C (한계 ${cm:-$cs}C${mem:+, 메모리 ${mem}C})"; de="GPU$i ${cur}C (limit ${cm:-$cs}C${mem:+, memory ${mem}C})"
      elif [ -n "$cur" ]; then
        [ "$cur" -ge 85 ] && st='!'
        [ "$cur" -ge 95 ] && st=X
        dk="GPU$i ${cur}C"; de=$dk
      else continue; fi
      if [ -n "$cur" ]; then
        { [ -z "$cmin" ] || [ "$cur" -lt "$cmin" ]; } && cmin=$cur
        { [ -z "$cmax" ] || [ "$cur" -gt "$cmax" ]; } && cmax=$cur
      fi
      case $st in X) tb_k="$tb_k$dk  "; tb_e="$tb_e$de  " ;; '!') tw_k="$tw_k$dk  "; tw_e="$tw_e$de  " ;; esac
      all_k+=("$dk"); all_e+=("$de")
    done < "$GPF"
    if [ ${#all_k[@]} -gt 0 ]; then
      [ -n "$tb_k" ] && bad "GPU 온도가 감속(slowdown) 한계를 넘었습니다: ${tb_k}-> 냉각 확인" "GPU temperature is past the slowdown limit: ${tb_e}-> check cooling"
      [ -n "$tw_k" ] && wrn "GPU 온도가 최대 운용 한계에 도달했습니다: ${tw_k}" "GPU temperature has reached the max operating limit: ${tw_e}"
      if [ -z "$tb_k$tw_k" ]; then
        if [ -n "$mmin" ]; then ok "GPU 온도 정상: 현재 ${cmin:-?}~${cmax:-?}C, 한계까지 여유 최소 ${mmin}C${lim:+ (한계 약 ${lim}C)}" "GPU temperature OK: now ${cmin:-?}-${cmax:-?}C, smallest margin to the limit ${mmin}C${lim:+ (limit about ${lim}C)}"
        else ok "GPU 온도 정상: 현재 ${cmin}~${cmax}C" "GPU temperature OK: now ${cmin}-${cmax}C"; fi
      fi
      for ((p = 0; p < ${#all_k[@]}; p += 3)); do
        out "         $(printf '%s   ' "${all_k[@]:p:3}")" "         $(printf '%s   ' "${all_e[@]:p:3}")"
      done
    else
      x=$(awk -F', ' '$4+0 >= 85 {printf "GPU%s %sC ", $1, $4}' <<<"$q")
      [ -n "$x" ] && wrn "온도 85C 이상: $x" "Temperature >= 85C: $x"
    fi
    # throttling (clock slowdown) and power limit
    y=""
    for p in clocks_event_reasons clocks_throttle_reasons; do
      y=$(t nvidia-smi --query-gpu=index,$p.hw_slowdown,$p.hw_thermal_slowdown,$p.hw_power_brake_slowdown,$p.sw_thermal_slowdown,$p.sw_power_cap --format=csv,noheader) || y=""
      grep -qiE 'not a valid|invalid|error' <<<"$y" && y=""
      [ -n "$y" ] && break
    done
    if [ -n "$y" ]; then
      x=$(awk -F', *' '{s = ""; if ($2 == "Active") s = s "hw_slowdown,"; if ($3 == "Active") s = s "hw_thermal_slowdown,"; if ($4 == "Active") s = s "hw_power_brake,"; if ($5 == "Active") s = s "sw_thermal_slowdown,"
                        if (s != "") {sub(/,$/, "", s); printf "GPU%s(%s) ", $1, s}}' <<<"$y")
      if [ -n "$x" ]; then bad "스로틀(강제 감속) 동작 중: $x-> 냉각/전원 확인" "Throttling (forced slowdown) is ACTIVE: $x-> check cooling/power"
      else ok "스로틀(강제 감속) 없음" "No throttling (forced slowdown)"; fi
      x=$(awk -F', *' '$6 == "Active" {printf "GPU%s ", $1}' <<<"$y")
      [ -n "$x" ] && info "소프트웨어 전력 상한 동작 중: $x(부하 중에는 정상일 수 있음)" "Software power cap active: $x(can be normal under load)"
    fi
    y=$(t nvidia-smi --query-gpu=index,power.limit,power.default_limit --format=csv,noheader,nounits)
    x=$(awk -F', *' '$2 ~ /^[0-9.]+$/ && $3 ~ /^[0-9.]+$/ && $2 + 1 < $3 {printf "GPU%s(%d/%dW) ", $1, $2, $3}' <<<"$y")
    [ -n "$x" ] && wrn "전력 제한이 기본값보다 낮게 걸려 있습니다(현재/기본): $x" "Power limit is set below the default (current/default): $x"
    grep -q ', Disabled, ' <<<"$q" && info "persistence mode가 꺼진 GPU가 있습니다(nvidia-persistenced 확인)." "Persistence mode is off on some GPUs (check nvidia-persistenced)."
    # ECC
    x=$(awk -F', ' '$6 ~ /^[0-9]+$/ && $6 != "18446744073709551615" && $6 + 0 > 0 {printf "GPU%s(x%s) ", $1, $6}' <<<"$q")
    if [ -n "$x" ]; then bad "정정 불가 ECC 오류 누적이 있는 GPU: $x(nvidia-smi -q 확인)" "GPUs with uncorrectable ECC errors: $x(see nvidia-smi -q)"
    else ok "GPU ECC 정정 불가 오류 없음" "No uncorrectable GPU ECC errors"; fi
    x=$(awk -F', ' '$6 == "18446744073709551615" {printf "GPU%s ", $1}' <<<"$q")
    [ -n "$x" ] && info "ECC 카운터가 2^64-1로 표시되는 GPU: $x(유효한 값이 아니라 판정에서 제외)" "ECC counter reads 2^64-1 on: $x(not a valid value, excluded from the verdict)"
    x=""
    # shellcheck disable=SC2034
    while IFS='|' read -r i bus sn cur tl tls tlm cs cm mem em ep thr su name; do
      [ "$thr" = Yes ] || continue
      x="${x}GPU$i "
      rp "GPU$i ($bus) - S/N ${sn:-?} (SRAM 오류 임계치 초과)" "GPU$i ($bus) - S/N ${sn:-?} (SRAM error threshold exceeded)"
    done < "$GPF"
    [ -n "$x" ] && bad "SRAM 오류 임계치 초과(SRAM Threshold Exceeded): $x-> RMA 검토" "SRAM error threshold exceeded: $x-> consider RMA"
    x=$(awk -F'|' '$11 == "Disabled" {printf "GPU%s ", $1}' "$GPF")
    [ -n "$x" ] && wrn "ECC가 꺼져 있는 GPU: $x" "ECC is disabled on: $x"
    x=$(awk -F'|' '$11 != "" && $12 != "" && $11 != "N/A" && $12 != "N/A" && $11 != $12 {printf "GPU%s(%s->%s) ", $1, $11, $12}' "$GPF")
    [ -n "$x" ] && wrn "ECC 모드 변경이 대기 중입니다(재부팅 후 적용): $x" "An ECC mode change is pending (applied after reboot): $x"
    q=$(t nvidia-smi --query-remapped-rows=gpu_bus_id,remapped_rows.uncorrectable,remapped_rows.pending,remapped_rows.failure --format=csv,noheader)
    if [ -n "$q" ]; then
      x=""
      for dev in $(awk -F', *' 'tolower($4) ~ /yes/ {print $1}' <<<"$q"); do
        y=$(gpu_ref "$dev"); x="$x${y%% *} "
        rp "$y (row remapping 실패)" "$y (row remapping failure)"
      done
      [ -n "$x" ] && bad "row remapping 실패 GPU: $x-> RMA 검토" "Row remapping FAILED on: $x-> consider RMA"
      x=""
      for dev in $(awk -F', *' 'tolower($3) ~ /yes/ {print $1}' <<<"$q"); do y=$(gpu_ref "$dev"); x="$x${y%% *} "; done
      [ -n "$x" ] && wrn "row remapping 대기 GPU: $x-> GPU 리셋 또는 재부팅 후 적용" "Row remapping pending on: $x-> applied after a GPU reset or reboot"
      awk -F', *' '$2+0 > 0 {f=1} END{exit !f}' <<<"$q" && wrn "정정 불가 오류로 remap된 row가 있는 GPU가 있습니다." "Some GPUs have rows remapped due to uncorrectable errors."
    fi
    if awk -F'|' '$3 != "" && $3 != "N/A" {f = 1} END {exit !f}' "$GPF"; then
      info "GPU 시리얼 (번호 / PCI 주소 / S/N):" "GPU serials (index / PCI address / S/N):"
      awk -F'|' '{printf "GPU%-2s %s  %s\n", $1, $2, ($3 == "" ? "N/A" : $3)}' "$GPF" | raw
    fi
  else
    [ "$npci" -gt 0 ] && bad "GPU ${npci}개가 PCI에는 보이지만 nvidia-smi가 동작하지 않습니다(드라이버 미설치/미로드)." "$npci GPU(s) visible on PCI but nvidia-smi does not work (driver missing/not loaded)."
    [ "$npci" = 0 ] && bad "NVIDIA GPU가 PCI에서 보이지 않습니다." "No NVIDIA GPU visible on PCI."
    NGPU=${npci/-1/0}
  fi
  if [ "$npci" -gt 0 ] && [ $ROOT = 1 ]; then
    : > "$TMPF"
    for dev in $(lspci -D -n -d 10de: | awk '$2 ~ /^030[02]/ {print $1}'); do
      line=$(lspci -s "$dev" -vv 2>/dev/null)
      cap=$(sed -n 's/.*LnkCap:.*Speed \([0-9.]*GT\/s\).*Width \(x[0-9]*\).*/\1 \2/p' <<<"$line" | head -1)
      sta=$(sed -n 's/.*LnkSta:.*Speed \([0-9.]*GT\/s\).*Width \(x[0-9]*\).*/\1 \2/p' <<<"$line" | head -1)
      echo "$dev|$cap|$sta" >> "$TMPF"
    done
    x=$(awk -F'|' '{split($2,c," "); split($3,s," "); if (c[2]!=s[2]) printf "%s(%s->%s) ", $1, c[2], s[2]}' "$TMPF")
    if [ -n "$x" ]; then bad "PCIe 링크 폭 저하: $x" "PCIe link width degraded: $x"
    elif [ "$(cut -d'|' -f3 "$TMPF" | sort -u | wc -l)" -gt 1 ]; then
      x=$(cut -d'|' -f3 "$TMPF" | sort | uniq -c | awk '{printf "%s %s (x%s) ", $2, $3, $1}')
      bad "GPU마다 PCIe 링크 상태가 다릅니다: $x" "PCIe link state differs between GPUs: $x"
    else
      sta=$(cut -d'|' -f3 "$TMPF" | sort -u); cap=$(cut -d'|' -f2 "$TMPF" | sort -u | head -1)
      if [ "$sta" = "$cap" ]; then ok "PCIe 링크: 전부 $sta (최대치)" "PCIe link: all $sta (maximum)"
      else ok "PCIe 링크: 폭 ${sta#* } 정상 / 속도 ${sta% *} (GPU 최대 ${cap% *}. idle 절전이나 플랫폼 세대 한계면 정상)" "PCIe link: width ${sta#* } OK / speed ${sta% *} (GPU max ${cap% *}; normal if idle power saving or platform limit)"; fi
    fi
  fi
  kv GPU_COUNT "$NGPU"
  sm "${GPUNAME:-nvidia-smi 불가}" "${GPUNAME:-nvidia-smi not working}"
  return 0
}

chk_driver() {
  sec "NVIDIA 드라이버" "NVIDIA driver"
  local core lic run=no v1 pol held np ok_k ok_e n; FLAVOR=-; MODPROV=-
  LOADED=$(cat "$R/sys/module/nvidia/version" 2>/dev/null); ONDISK=$(modinfo -F version nvidia 2>/dev/null)
  lic=$(modinfo -F license nvidia 2>/dev/null)
  case "$lic" in *MIT*) KMOD=open ;; NVIDIA) KMOD=proprietary ;; *) KMOD=unknown ;; esac
  DKMS=no; have dkms && dkms status 2>/dev/null | grep -qi '^nvidia' && DKMS=yes
  [ -x "$R/usr/bin/nvidia-uninstall" ] && run=yes
  core='^(nvidia-kernel-common|nvidia-kernel-source|nvidia-dkms|nvidia-driver|nvidia-headless|libnvidia-compute|nvidia-utils|nvidia-open|nvidia-kmod-common|kmod-nvidia|nvidia-x11-drv|xorg-x11-drv-nvidia|akmod-nvidia)'
  PKGDRV=$(awk -v re="$core" '$1 ~ re && $1 !~ /local-repo|pinning/ {v=$2; sub(/^[0-9]+:/,"",v); sub(/-.*/,"",v); print v}' "$PKF" | sort -V | tail -1)
  DRV=${PKGDRV:-${ONDISK:-$LOADED}}
  ORIGIN=-; ok_k=""; ok_e=""
  if [ -n "$PKGDRV" ]; then
    v1=$(awk -v re="$core" -v d="$PKGDRV" '$1 ~ re && index($2,d) {print $1"="$2; exit}' "$PKF")
    if [ "$FAM" = deb ]; then
      pol=$(apt-cache policy "${v1%%=*}" 2>/dev/null | awk '/\*\*\*/{f=1;next} f && /^        /{print;next} f{exit}')
      if   grep -qE '^nvidia.*-server' "$PKF"; then ORIGIN=ubuntu-archive
      elif [[ $pol == *nvidia* || $pol == *cuda* ]]; then ORIGIN=nvidia-repo
      elif [[ $pol == *launchpad* ]]; then ORIGIN=ppa
      elif [[ $pol == *ubuntu.com* || $v1 =~ ubuntu[0-9]+\.[0-9][0-9]\.[0-9][0-9] ]]; then ORIGIN=ubuntu-archive
      else ORIGIN="nvidia-repo?"; fi
    else
      if grep -qE '^(akmod-nvidia|xorg-x11-drv-nvidia)' "$PKF"; then ORIGIN=rpmfusion
      elif grep -qE '^(kmod-nvidia|nvidia-x11-drv).*elrepo' "$PKF"; then ORIGIN=elrepo
      else ORIGIN=nvidia-repo; fi
    fi
  fi
  case $ORIGIN in
    ubuntu-archive) ok_k="Ubuntu 아카이브"; ok_e="Ubuntu archive" ;;
    nvidia-repo)    ok_k="NVIDIA 레포"; ok_e="NVIDIA repo" ;;
    "nvidia-repo?") ok_k="NVIDIA 레포(추정)"; ok_e="NVIDIA repo (guess)" ;;
    *) ok_k=$ORIGIN; ok_e=$ORIGIN ;;
  esac
  if   [ $run = yes ] && [ -n "$PKGDRV" ]; then METHOD=mixed
  elif [ $run = yes ]; then METHOD=run
  elif [ -n "$PKGDRV" ]; then METHOD=$FAM
  elif [ -n "$ONDISK$LOADED" ]; then METHOD=unknown
  else METHOD=none; fi
  # 세부 구분: 모듈 종류 / 패키지 계열 / 모듈 제공 방식
  local meta fl_k fl_e km_k km_e pv_k pv_e
  if [ "$FAM" = deb ]; then meta=$(awk '$1 ~ /^nvidia-(driver|headless|headless-no-dkms|open)(-[0-9]+)?(-server)?(-open)?$/ {print $1}' "$PKF" | tr '\n' ' ')
  else meta=$(awk '$1 ~ /^(nvidia-driver|nvidia-driver-cuda|nvidia-open|kmod-nvidia.*)$/ {print $1}' "$PKF" | tr '\n' ' '); fi
  FLAVOR=standard
  if [[ $meta == *-server* ]]; then FLAVOR=server; fl_k="server 계열 (-server: Ubuntu 서버용 패키지)"; fl_e="server flavor (-server: Ubuntu server packages)"
  elif [ "$ORIGIN" = ubuntu-archive ]; then fl_k="일반 계열 (-server 아님: 데스크톱 포함 기본 패키지)"; fl_e="standard flavor (not -server: default desktop-capable packages)"
  else fl_k="NVIDIA 레포 패키지 (-server 구분 없음)"; fl_e="NVIDIA repo packages (no -server variant)"; fi
  [[ $meta == *headless* && $meta != *nvidia-driver* ]] && { fl_k="$fl_k, headless(화면 출력용 라이브러리 제외)"; fl_e="$fl_e, headless (no display libraries)"; }
  case $KMOD in
    open)        km_k="open (오픈 커널 모듈, MIT/GPL)"; km_e="open (open kernel modules, MIT/GPL)" ;;
    proprietary) km_k="proprietary (비공개 커널 모듈)"; km_e="proprietary (closed kernel modules)" ;;
    *)           km_k="확인 불가(모듈 없음)"; km_e="unknown (no module)" ;;
  esac
  if   [ "$DKMS" = yes ]; then MODPROV=dkms; pv_k="DKMS (커널 헤더로 빌드, 커널이 바뀌면 자동 재빌드)"; pv_e="DKMS (built from kernel headers, rebuilt automatically on kernel change)"
  elif [ "$METHOD" = run ]; then MODPROV=run; pv_k="run 파일이 직접 빌드 (DKMS 아님: 커널이 바뀌면 재설치 필요)"; pv_e="built by the run file (no DKMS: reinstall needed on kernel change)"
  elif grep -q "^linux-modules-nvidia-.*$KREL" "$PKF"; then MODPROV=prebuilt; pv_k="Ubuntu prebuilt 모듈 (커널 버전에 묶여 있음)"; pv_e="Ubuntu prebuilt modules (tied to the kernel version)"
  elif grep -q '^kmod-nvidia' "$PKF"; then MODPROV=precompiled; pv_k="precompiled kmod (커널 버전에 묶여 있음)"; pv_e="precompiled kmod (tied to the kernel version)"
  else MODPROV=unknown; pv_k="확인 불가"; pv_e="unknown"; fi
  case $METHOD in
    none)    bad "NVIDIA 드라이버가 설치되어 있지 않습니다." "NVIDIA driver is not installed." ;;
    mixed)   bad "run 파일과 패키지가 섞여 설치되어 있습니다(버전 $DRV). 한쪽 정리가 필요합니다." "run-file and package installs are mixed (version $DRV). One must be cleaned up." ;;
    unknown) wrn "모듈은 있는데 run/패키지 흔적이 없습니다(GPU Operator 드라이버 컨테이너일 수 있음)." "Module exists but no run/package install found (maybe GPU Operator driver container)." ;;
  esac
  if [ "$METHOD" != none ]; then
    info "버전        : $DRV (브랜치 ${DRV%%.*})" "Version       : $DRV (branch ${DRV%%.*})"
    info "커널 모듈   : $km_k" "Kernel module : $km_e"
    if [ "$METHOD" = run ]; then info "설치 방식   : run 파일 (NVIDIA-Linux-*.run)" "Installed by  : run file (NVIDIA-Linux-*.run)"
    elif [ -n "$PKGDRV" ]; then
      info "설치 방식   : $METHOD 패키지 / 출처: $ok_k" "Installed by  : $METHOD packages / source: $ok_e"
      info "패키지 계열 : $fl_k" "Package flavor: $fl_e"
      info "대표 패키지 : ${meta:--}(관련 패키지 총 $(awk -v d="$PKGDRV" 'index($2,d)' "$PKF" | wc -l)개)" "Main packages : ${meta:--}($(awk -v d="$PKGDRV" 'index($2,d)' "$PKF" | wc -l) related packages)"
    fi
    info "모듈 제공   : $pv_k" "Module build  : $pv_e"
  fi
  if [ -n "$LOADED" ] && [ "$LOADED" = "$ONDISK" ] && [ "$DRV" = "$LOADED" ]; then
    ok "버전 일치: 설치 = 디스크 모듈 = 로드된 모듈 ($LOADED)" "Versions match: installed = on-disk module = loaded module ($LOADED)"
  else
    info "로드된 모듈: ${LOADED:--} / 디스크 모듈: ${ONDISK:--}" "Loaded module: ${LOADED:--} / on-disk module: ${ONDISK:--}"
  fi
  [ -n "$LOADED" ] && [ -n "$ONDISK" ] && [ "$LOADED" != "$ONDISK" ] && wrn "로드된 모듈($LOADED)과 디스크 모듈($ONDISK)이 다릅니다 -> 재부팅 필요 상태." "Loaded module ($LOADED) differs from on-disk module ($ONDISK) -> reboot pending."
  [ -n "$PKGDRV" ] && [ -n "$ONDISK" ] && [ "$PKGDRV" != "$ONDISK" ] && bad "패키지($PKGDRV)와 커널 모듈($ONDISK) 버전이 다릅니다(DKMS 빌드 실패 가능: dkms status)." "Package ($PKGDRV) and kernel module ($ONDISK) versions differ (DKMS build may have failed: dkms status)."
  [ -n "$DRV" ] && [ -z "$LOADED" ] && [ "$METHOD" != none ] && bad "드라이버는 설치돼 있는데 모듈이 로드되지 않았습니다." "Driver is installed but the module is not loaded."
  if [[ $GPUNAME =~ B[23]00|Blackwell ]]; then
    if [ "$KMOD" = open ]; then ok "Blackwell GPU: open 커널 모듈 사용 중 (Blackwell은 open 모듈 필수)" "Blackwell GPU: open kernel modules in use (required on Blackwell)"
    elif [ "$KMOD" = proprietary ]; then bad "Blackwell GPU는 open 커널 모듈이 필수인데 proprietary 모듈이 설치돼 있습니다." "Blackwell GPUs require the open kernel modules, but the proprietary modules are installed."; fi
  elif [ $SMI = 0 ] && [ "$KMOD" = proprietary ] && t dmesg | grep -qi 'requires use of the NVIDIA open kernel modules'; then
    bad "이 GPU는 open 커널 모듈이 필요합니다(커널 로그에 표시됨). 지금은 proprietary 모듈이 설치돼 있습니다." "This GPU requires the open kernel modules (reported in the kernel log), but the proprietary modules are installed."
  fi
  case $ORIGIN in ppa|rpmfusion|elrepo) wrn "출처가 $ORIGIN 입니다. 업데이트는 해당 레포 방식으로 해야 합니다." "Source is $ORIGIN. Updates must follow that repo's method." ;; esac
  if [ "$FAM" = deb ]; then held=$(apt-mark showhold 2>/dev/null | grep -i nvidia | tr '\n' ' ')
  else held=$(t dnf -q versionlock list | grep -i nvidia | tr '\n' ' '); fi
  n=$(wc -w <<<"$held")
  [ "$n" -gt 0 ] && info "드라이버 hold/versionlock ${n}개 (예: $(cut -d' ' -f1-3 <<<"$held") ...) -> 업데이트 시 해제 필요" "Driver hold/versionlock: $n packages (e.g. $(cut -d' ' -f1-3 <<<"$held") ...) -> must be released to update"
  HDR=no; [ -e "$R/lib/modules/$KREL/build/Makefile" ] && HDR=yes
  if [ "$METHOD" = run ] || [ "$DKMS" = yes ]; then
    if [ $HDR = no ]; then bad "현재 커널($KREL) 헤더가 없습니다. 드라이버 재빌드/업데이트가 불가합니다." "Headers for the running kernel ($KREL) are missing. Driver rebuild/update is not possible."
    elif have gcc && have make; then ok "빌드 준비됨: 커널 헤더, gcc, make 있음" "Build ready: kernel headers, gcc, make present"
    else bad "gcc/make가 없습니다. 드라이버 재빌드/업데이트가 불가합니다." "gcc/make missing. Driver rebuild/update is not possible."; fi
  fi
  if [ $SMI = 1 ]; then
    np=$(t nvidia-smi --query-compute-apps=pid --format=csv,noheader | grep -c '[0-9]')
    [ "$np" -gt 0 ] && wrn "GPU 작업 ${np}개 실행 중(업데이트 전 중지 필요)." "$np GPU process(es) running (stop them before updating)."
  fi
  kv DRIVER_VERSION "$DRV"; kv DRIVER_INSTALL "$METHOD"; kv DRIVER_SOURCE "$ORIGIN"; kv DRIVER_MODULE "$KMOD"; kv KERNEL_HEADERS "$HDR"
  kv DRIVER_FLAVOR "$FLAVOR"; kv DRIVER_MODULE_BUILD "$MODPROV"
  sm "${DRV:-없음} / $KMOD / $([ "$FLAVOR" = server ] && echo "server 계열 / ")$MODPROV / $METHOD($ok_k)" "${DRV:-none} / $KMOD / $([ "$FLAVOR" = server ] && echo "server flavor / ")$MODPROV / $METHOD($ok_e)"
}

chk_hgx() {
  sec "HGX / Fabric Manager" "HGX / Fabric Manager"
  local nsw=0 fab="" fm imex nscq nvlsm nvsdm s bk="" be="" v fmv=""
  have lspci && nsw=$(lspci -n -d 10de: 2>/dev/null | awk '$2 ~ /^0680/' | wc -l)
  [ $SMI = 1 ] && fab=$(awk '/^ +Fabric *$/{f=1;next} f && /State/{sub(/.*: */,""); print; f=0}' <<<"$SMIQ")
  fm=$(pkgs '^nvidia-fabricmanager'); imex=$(pkgs '^nvidia-imex'); nscq=$(pkgs 'nscq'); nvlsm=$(pkgs '^nvlsm'); nvsdm=$(pkgs 'nvsdm')
  HGX=no
  [ "$nsw" -gt 0 ] && { HGX=yes; bk="NVSwitch ${nsw}개"; be="$nsw NVSwitch"; }
  if [ -n "$fab" ] && grep -qv 'N/A' <<<"$fab"; then HGX=yes; bk="${bk:+$bk, }GPU가 Fabric 상태 보고"; be="${be:+$be, }GPUs report Fabric state"; fi
  [ $HGX = no ] && [ $SMI = 0 ] && [ -n "${fm// /}" ] && HGX=unknown
  case $HGX in yes) kv SERVER_TYPE HGX ;; no) kv SERVER_TYPE PCIe ;; *) kv SERVER_TYPE unknown ;; esac
  if [ $HGX = no ]; then
    na
    ok "PCIe 타입 서버입니다 (NVSwitch 없음) -> Fabric Manager 불필요, 점검 대상 아님" "PCIe-type server (no NVSwitch) -> Fabric Manager NOT needed, nothing to check"
    [ -n "${fm// /}" ] && info "참고: 필요 없는 Fabric Manager가 설치돼 있습니다: $fm" "Note: Fabric Manager is installed although not needed: $fm"
    sm "PCIe 타입 - Fabric Manager 불필요" "PCIe type - Fabric Manager not needed"
    return
  fi
  if [ $HGX = unknown ]; then
    unk "드라이버가 동작하지 않아 HGX 여부를 확정하지 못했습니다(FM 패키지는 있음: $fm)." "Driver not working: cannot confirm HGX (FM package present: $fm)."
    sm "판별 불가" "undetermined"; return
  fi
  info "HGX 타입 서버입니다 (근거: $bk) -> Fabric Manager 필수" "HGX-type server (basis: $be) -> Fabric Manager REQUIRED"
  [ -n "${fm// /}" ] && fmv=$(upv "${fm%% *}")
  [ -z "$fmv" ] && have nv-fabricmanager && fmv=$(t nv-fabricmanager -v | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)*' | head -1)
  if [ -z "$fmv" ] && [ "$(systemctl is-active nvidia-fabricmanager 2>/dev/null)" != active ]; then
    bad "HGX인데 Fabric Manager가 설치되어 있지 않습니다." "HGX server but Fabric Manager is not installed."
  else
    vchk "Fabric Manager" "$fmv"
    if [ -n "$fmv" ] && [ "${fmv%%.*}" -lt 100 ] 2>/dev/null && ! ldconfig -p 2>/dev/null | grep -q 'libnvidia-fmdrv'; then
      wrn "libnvidia-fmdrv.so.1 라이브러리가 보이지 않습니다(드라이버가 제공하며, 없으면 Fabric Manager가 시작되지 않음)." "libnvidia-fmdrv.so.1 not found (provided by the driver; Fabric Manager cannot start without it)."
    fi
    s=$(svc nvidia-fabricmanager)
    case $s in active/enabled) ok "nvidia-fabricmanager 서비스: $s" "nvidia-fabricmanager service: $s" ;;
               active/disabled) wrn "nvidia-fabricmanager 서비스가 enable되어 있지 않습니다($s)." "nvidia-fabricmanager service is not enabled ($s)."; fx "Fabric Manager 서비스 켜기" "Start the Fabric Manager service" ;;
               active/*) ok "nvidia-fabricmanager 서비스: $s" "nvidia-fabricmanager service: $s" ;;
               *) bad "nvidia-fabricmanager 서비스가 동작하지 않습니다($s)." "nvidia-fabricmanager service is not running ($s)."
                  [ -n "$fmv" ] && fx "Fabric Manager 서비스 켜기" "Start the Fabric Manager service" ;; esac
  fi
  if [ -n "$fab" ]; then
    if [ "$(sort -u <<<"$fab")" = Completed ]; then ok "Fabric 상태: 전 GPU Completed" "Fabric state: all GPUs Completed"
    else s=$(sort <<<"$fab" | uniq -c | awk '{n=$1; $1=""; printf "%s x%s ", substr($0,2), n}')
         bad "Fabric 상태 이상: $s" "Fabric state abnormal: $s"; fi
  fi
  for v in $imex $nscq $nvsdm; do vchk "${v%%=*}" "$(upv "$v")"; done
  [ -n "${imex// /}" ] && info "nvidia-imex 서비스: $(svc nvidia-imex)" "nvidia-imex service: $(svc nvidia-imex)"
  if { have lspci && [ "$nsw" = 0 ]; } || [[ $GPUNAME =~ B[23]00 ]]; then    # NVLink5 (Blackwell HGX): NVSwitch is reached through the CX7 bridge
    if [ -n "${nvlsm// /}" ]; then ok "nvlsm 설치됨: $nvlsm" "nvlsm installed: $nvlsm"
    else wrn "Blackwell HGX인데 nvlsm이 설치되어 있지 않습니다." "Blackwell HGX but nvlsm is not installed."; fi
    if lsmodq ib_umad; then
      if umad_persist; then ok "ib_umad 모듈 로드됨, 부팅 시 자동 로드 설정 있음 ($UMADSRC)" "ib_umad module loaded and set to load at boot ($UMADSRC)"
      else wrn "ib_umad 모듈이 지금은 로드돼 있지만 부팅 시 자동 로드 설정을 찾지 못했습니다. 재부팅 후 Fabric Manager가 시작되지 않을 수 있습니다." "ib_umad is loaded now, but no load-at-boot setting was found. Fabric Manager may fail to start after a reboot."; fi
    else
      bad "ib_umad 모듈이 로드되지 않았습니다. Blackwell HGX에서는 이 모듈이 없으면 Fabric Manager가 시작되지 않습니다(modprobe ib_umad)." "ib_umad module is not loaded. On Blackwell HGX, Fabric Manager cannot start without it (modprobe ib_umad)."
    fi
  elif [ -n "${nvlsm// /}" ]; then ok "nvlsm 설치됨: $nvlsm" "nvlsm installed: $nvlsm"; fi
  kv FABRIC_MANAGER "${fmv:-not_installed}"
  sm "HGX - FM ${fmv:-없음}" "HGX - FM ${fmv:-none}"
}

chk_cuda() {
  sec "CUDA" "CUDA"
  local d link v jv list="" pk maj need=0 x dmax="" over="" mm
  dmax=$(awk -F': *' '/^CUDA Version/ {print $2; exit}' <<<"$SMIQ" | grep -oE '^[0-9.]+')
  [ -z "$dmax" ] && [ $SMI = 1 ] && dmax=$(t nvidia-smi | grep -oE 'CUDA Version: *[0-9.]+' | grep -oE '[0-9.]+$' | head -1)
  kv DRIVER_MAX_CUDA "${dmax:--}"
  for d in "$R"/usr/local/cuda-*; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    v=${d##*cuda-}
    jv=$(sed -n '/"cuda" *:/,/}/s/.*"version" *: *"\([^"]*\)".*/\1/p' "$d/version.json" 2>/dev/null | head -1)
    [[ $jv =~ ^[0-9]+\.[0-9]+\.[0-9][0-9]?[0-9]?$ ]] && v=$jv
    [ -e "$d/bin/cuda-uninstaller" ] && v="$v(run)"
    list="$list $v"
  done
  pk=$(pkgs '^cuda-toolkit-[0-9]+-[0-9]+$|^cuda-[0-9]+-[0-9]+$')
  if [ -z "$list" ] && [ -z "${pk// /}" ]; then
    na; info "CUDA 툴킷이 설치되어 있지 않습니다." "CUDA toolkit is not installed."; kv CUDA_VERSION none; sm "미설치" "not installed"; return
  fi
  info "설치된 버전:${list:- -}${pk:+ / 패키지: $pk}" "Installed:${list:- -}${pk:+ / packages: $pk}"
  if [ -L "$R/usr/local/cuda" ]; then
    link=$(readlink -f "$R/usr/local/cuda")
    if [ -d "$link" ]; then ok "/usr/local/cuda -> $link"
    else bad "/usr/local/cuda 링크가 깨져 있습니다($link 없음)." "/usr/local/cuda symlink is broken ($link missing)."; fi
  elif [ -d "$R/usr/local/cuda" ]; then info "/usr/local/cuda 는 링크가 아닌 실제 디렉터리입니다." "/usr/local/cuda is a real directory, not a symlink."
  else wrn "/usr/local/cuda 링크가 없습니다(버전 디렉터리 직접 지정 필요)." "/usr/local/cuda symlink missing (version directory must be used directly)."; fi
  local f good="" stale="" typo=""
  for f in "$R/etc/bash.bashrc" "$R/etc/bashrc" "$R"/etc/profile.d/*.sh "$R/etc/environment" "$R/etc/profile" "$R/root/.bashrc" "$R/root/.bash_profile" "$R/root/.profile"; do
    [ -f "$f" ] || continue
    for x in $(grep -v '^ *#' "$f" | grep -oE '/usr/local/cuda[-0-9.]*/bin' | sort -u); do
      if [ -d "$R$x" ]; then good="$good ${f#"$R"}($x)"; else stale="$stale ${f#"$R"}($x)"; fi
    done
    grep -v '^ *#' "$f" | grep -qE 'LD_LIBRARY_PATH=[^#]*:LD_LIBRARY_PATH' && typo="$typo ${f#"$R"}"
  done
  if [ -n "$good" ]; then ok "PATH 설정 있음:$good" "PATH is set:$good"
  else wrn "PATH에 CUDA를 넣는 설정이 없습니다(/etc/bash.bashrc 등). nvcc가 바로 실행되지 않습니다." "No PATH setting for CUDA found (/etc/bash.bashrc ...). nvcc will not run directly."; fi
  [ -n "$stale" ] && wrn "PATH 설정이 없는 경로를 가리킵니다:$stale" "A PATH setting points to a directory that does not exist:$stale"
  [ -n "$typo" ] && wrn "LD_LIBRARY_PATH 줄에 \$ 가 빠져 있습니다(:LD_LIBRARY_PATH -> :\$LD_LIBRARY_PATH):$typo" "A LD_LIBRARY_PATH line lacks the \$ (:LD_LIBRARY_PATH -> :\$LD_LIBRARY_PATH):$typo"
  if [ -z "$good" ] || [ -n "$stale$typo" ]; then fx "CUDA 경로(PATH) 설정" "CUDA PATH setting"; fi
  x=$(grep -rsl -i 'cuda' "$R"/etc/ld.so.conf.d 2>/dev/null | tr '\n' ' ')
  [ -n "$x" ] && info "라이브러리 경로(ld.so.conf.d): $x" "Library path (ld.so.conf.d): $x"
  have nvcc && info "현재 셸의 nvcc: $(command -v nvcc) ($(nvcc --version 2>/dev/null | sed -n 's/.*release \([0-9.]*\).*/\1/p'))" "nvcc in this shell: $(command -v nvcc) ($(nvcc --version 2>/dev/null | sed -n 's/.*release \([0-9.]*\).*/\1/p'))"
  v=$(printf '%s\n' $list | sed 's/(run)//' | sort -V | tail -1); maj=${v%%.*}
  case $maj in 13) need=580 ;; 12) need=525 ;; 11) need=450 ;; esac
  if [ -n "$dmax" ]; then
    for x in $list $(sed -nE 's/.*cuda(-toolkit)?-([0-9]+)-([0-9]+)=.*/\2.\3/p' <<<"${pk// /$'\n'}"); do
      mm=$(cut -d. -f1,2 <<<"${x%"(run)"}")
      [ "$(printf '%s\n' "$mm" "$dmax" | sort -V | tail -1)" != "$dmax" ] && [[ " $over " != *" $mm "* ]] && over="$over $mm"
    done
    if [ -n "$over" ]; then wrn "드라이버($DRV)가 지원하는 CUDA는 ${dmax}까지인데 더 높은 툴킷이 설치돼 있습니다:$over -> 그 툴킷으로 빌드한 프로그램은 실행되지 않을 수 있습니다(드라이버 업데이트 필요)." "The driver ($DRV) supports CUDA up to $dmax, but a newer toolkit is installed:$over -> programs built with it may not run (driver update needed)."
    else ok "드라이버가 지원하는 CUDA 최대 버전 $dmax >= 설치된 툴킷" "Highest CUDA version supported by the driver ($dmax) >= installed toolkit(s)"; fi
  elif [ "$need" -gt 0 ] && [ -n "$DRV" ] && [ "${DRV%%.*}" -lt "$need" ]; then
    wrn "CUDA $v 는 드라이버 $need 이상이 필요합니다(현재 $DRV)." "CUDA $v needs driver >= $need (current $DRV)."
  fi
  kv CUDA_VERSION "$(echo $list)"; sm "$(echo $list)"
}

chk_nic() {
  sec "네트워크 카드 (NIC)" "Network cards (NIC)"
  local p n pci model drv fw psid st cur ip4 x y cnt=0 vpd pn rated ibs
  : > "$TMPF"
  for p in "$R"/sys/class/net/*; do
    [ -e "$p/device" ] || continue            # physical ports only
    n=${p##*/}; cnt=$((cnt + 1))
    pci=$(basename "$(readlink -f "$p/device")")
    drv="-"; [ -e "$p/device/driver" ] && drv=$(basename "$(readlink -f "$p/device/driver")")
    model=""; pn=""; rated=""
    if have lspci && [[ $pci =~ ^[0-9a-f]{4}: ]]; then
      x=$(lspci -s "$pci" 2>/dev/null | head -1 | cut -d' ' -f2- | sed 's/^[^:]*: //; s/ (rev [0-9a-f]*)$//')
      if [[ $x == *"["*"]" ]]; then model="${x%% *} ${x##*[}"; model=${model%]}
      else model=$(sed 's/ Corporation//; s/ Technologies//; s/ Inc\. and subsidiaries//; s/ Limited//; s/Ethernet Controller //' <<<"$x"); fi
      if [ $ROOT = 1 ]; then                  # part number and rated speed from the card's VPD
        vpd=$(t lspci -vv -s "$pci")
        pn=$(sed -nE 's/.*\[PN\][^:]*: *([A-Za-z0-9._\/-]+).*/\1/p' <<<"$vpd" | head -1)
        x=$(grep -i 'product name' <<<"$vpd" | grep -oiE '[0-9]+ ?(Gb/s|GbE|Gbps)' | grep -oE '[0-9]+' | sort -n | tail -1)
        [ -n "$x" ] && rated=$((x * 1000))
      fi
    fi
    if [ -z "$model" ]; then
      case $drv in rndis_host|cdc_ether) model="USB NIC to BMC ($drv)" ;; *) model="($drv)" ;; esac
    fi
    fw=""
    if have ethtool; then
      fw=$(t ethtool -i "$n" | sed -n 's/^firmware-version: *//p')
      x=$(t ethtool "$n" | awk '/Supported link modes:/{f=1} f && /Supported pause|Supports auto|Supported FEC|Advertised/{f=0} f' | grep -oE '[0-9]+base' | grep -oE '[0-9]+' | sort -n | tail -1)
      [ -n "$x" ] && rated=$x
    fi
    [ -n "$fw" ] || fw=$(cat "$p"/device/infiniband/*/fw_ver 2>/dev/null | head -1)
    psid=$(cat "$p"/device/infiniband/*/board_id 2>/dev/null | head -1)
    ibs=""; x=$(ls "$p/device/infiniband" 2>/dev/null | head -1)
    if [ -n "$x" ]; then                      # state of the RDMA (InfiniBand/RoCE) port behind this interface
      y=$(cat "$p/dev_port" 2>/dev/null); [[ $y =~ ^[0-9]+$ ]] || y=0
      [ -d "$p/device/infiniband/$x/ports/$((y + 1))" ] || y=0
      ibs=$(cut -d' ' -f2 "$p/device/infiniband/$x/ports/$((y + 1))/state" 2>/dev/null)
    fi
    st=$(cat "$p/operstate" 2>/dev/null); cur=$(cat "$p/speed" 2>/dev/null)
    { [[ $cur =~ ^[0-9]+$ ]] && [ "$cur" -gt 0 ]; } || cur=0
    ip4=$(ip -4 -o addr show dev "$n" scope global 2>/dev/null | awk '{print $4}' | paste -sd, -)
    printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$n" "$model" "${psid:--}" "${fw:--}" "$drv" "${st:-?}" "$cur" "$ip4" "${pn:--}" "${rated:-0}" "${ibs:--}" >> "$TMPF"
  done
  if [ $cnt = 0 ]; then na; info "물리 네트워크 포트를 찾지 못했습니다." "No physical network port found."; sm "없음" "none"; return; fi
  info "포트별 (이름 / 모델 / 펌웨어 / OS 링크 / RDMA 포트 / 속도 현재/정격 / IP):" "Per port (name / model / firmware / OS link / RDMA port / speed now/rated / IP):"
  sort -V "$TMPF" | awk -F'|' 'function g(s) {return s + 0 == 0 ? "-" : (s >= 1000 && s % 1000 == 0 ? s / 1000 "G" : s "M")}
    {sp = g($7); if ($10 + 0 > 0) sp = sp "/" g($10); printf "%-16s %-30s fw %-24s %-5s %-7s %-10s %s\n", $1, substr($2,1,30), $4, $6, $11, sp, $8}' | raw
  info "모델별 요약 (모델 [파트 넘버] / 포트 수 / 펌웨어):" "By model (model [part number] / ports / firmware):"
  awk -F'|' '{k = $2 ($3 != "-" ? " (PSID " $3 ")" : "") ($9 != "-" ? " [" $9 "]" : ""); c[k]++
              if (index("," f[k] ",", "," $4 ",") == 0) f[k] = f[k] (f[k] == "" ? "" : ",") $4}
       END {for (k in c) printf "%-58s x%-3d fw %s\n", k, c[k], f[k]}' "$TMPF" | sort | raw
  x=$(awk -F'|' '$4 != "-" {k = $2 ($3 != "-" ? " (PSID " $3 ")" : "") ($9 != "-" ? " [" $9 "]" : ""); if (!((k, $4) in s)) {s[k, $4] = 1; n[k]++}}
       END {for (k in n) if (n[k] > 1) printf "%s; ", k}' "$TMPF")
  if [ -n "$x" ]; then wrn "같은 모델인데 펌웨어 버전이 서로 다릅니다: ${x%; }" "Same model but different firmware versions: ${x%; }"
  else ok "같은 모델끼리 펌웨어 버전 일치" "Firmware is consistent within each model"; fi
  # link speed below the rated speed of the card: a warning for fast ports (25G and above), a note for the rest
  x=$(awk -F'|' 'function g(s) {return s >= 1000 && s % 1000 == 0 ? s / 1000 "G" : s "M"}
       $6 == "up" && $7 + 0 > 0 && $10 + 0 >= 25000 && $7 + 0 < $10 + 0 {printf "%s %s/%s  ", $1, g($7), g($10)}' "$TMPF")
  y=$(awk -F'|' 'function g(s) {return s >= 1000 && s % 1000 == 0 ? s / 1000 "G" : s "M"}
       $6 == "up" && $7 + 0 > 0 && $10 + 0 > 0 && $10 + 0 < 25000 && $7 + 0 < $10 + 0 {printf "%s %s/%s  ", $1, g($7), g($10)}' "$TMPF")
  [ -n "$x" ] && wrn "정격보다 낮은 속도로 연결된 고속 포트(현재/정격): ${x}-> 케이블, 스위치 포트 설정 확인" "Fast ports linked below their rated speed (now/rated): ${x}-> check cable and switch port settings"
  [ -n "$y" ] && info "정격보다 낮은 속도로 연결된 포트(현재/정격): ${y}(1G 스위치에 연결한 것이면 정상)" "Ports linked below their rated speed (now/rated): ${y}(normal when connected to a 1G switch)"
  x=$(awk -F'|' '$6 != "up" && $11 == "ACTIVE" {printf "%s ", $1}' "$TMPF")
  [ -n "$x" ] && info "OS 링크는 down인데 RDMA(IB) 포트는 ACTIVE: $x-> 케이블은 연결됨, OS에서 인터페이스를 올리지 않은 상태(IPoIB를 안 쓰면 정상)" "OS link down but RDMA (IB) port ACTIVE: $x-> cable is connected, the interface is just not brought up in the OS (normal when IPoIB is unused)"
  x=$(cut -d'|' -f2 "$TMPF" | sort -u | grep -c .); y=$(awk -F'|' '$11 != "-"' "$TMPF" | grep -c .)
  sm "포트 ${cnt}개, 모델 ${x}종, OS 링크 up $(awk -F'|' '$6 == "up"' "$TMPF" | grep -c .)개$([ "$y" -gt 0 ] && echo ", RDMA 포트 ACTIVE $(awk -F'|' '$11 == "ACTIVE"' "$TMPF" | grep -c .)/$y")" "$cnt ports, $x models, OS link up: $(awk -F'|' '$6 == "up"' "$TMPF" | grep -c .)$([ "$y" -gt 0 ] && echo ", RDMA ports ACTIVE: $(awk -F'|' '$11 == "ACTIVE"' "$TMPF" | grep -c .)/$y")"
  kv NIC_PORTS "$cnt"
}

chk_ofed() {
  sec "Mellanox / OFED" "Mellanox / OFED"
  local n=0 ofed doca path d p st ib=0 act tot x
  have lspci && n=$(lspci -n -d 15b3: 2>/dev/null | awk '$2 ~ /^02/' | wc -l)
  if [ "$n" = 0 ] && [ ! -d "$R/sys/class/infiniband" ]; then
    na; info "Mellanox 장치 없음 -> 점검 대상 아님" "No Mellanox device -> nothing to check"; kv OFED_VERSION none; sm "장치 없음" "no device"; return
  fi
  have lspci && lspci -d 15b3: 2>/dev/null | grep -vi bridge | cut -d' ' -f2- | sort | uniq -c | sed 's/^ *//' | raw
  ofed=$(t ofed_info -s | tr -d ':'); doca=$(pkgs '^(doca-host|doca-ofed|doca-all|mlnx-ofed-all)$')
  path=$(modinfo -n mlx5_core 2>/dev/null)
  case $path in
    */updates/*|*/extra/*) info "드라이버: OFED/DOCA 설치됨 (${ofed:-?}) / mlx5_core $(modinfo -F version mlx5_core 2>/dev/null)" "Driver: OFED/DOCA installed (${ofed:-?}) / mlx5_core $(modinfo -F version mlx5_core 2>/dev/null)" ;;
    */kernel/*) info "드라이버: 커널 내장(inbox) mlx5_core, OFED 미설치${ofed:+ (ofed_info: $ofed)}" "Driver: in-kernel (inbox) mlx5_core, OFED not installed${ofed:+ (ofed_info: $ofed)}" ;;
    *) bad "mlx5_core 모듈을 찾을 수 없습니다." "mlx5_core module not found." ;;
  esac
  [ -n "${doca// /}" ] && info "패키지: $doca" "Packages: $doca"
  if [ -n "$path" ]; then
    if lsmodq mlx5_core; then ok "mlx5_core 모듈 로드됨" "mlx5_core module loaded"
    else bad "mlx5_core 모듈이 로드되지 않았습니다." "mlx5_core module is not loaded."; fi
  fi
  kv OFED_VERSION "${ofed:-inbox}"
  for d in "$R"/sys/class/infiniband/*; do
    [ -d "$d" ] || continue
    for p in "$d"/ports/*; do
      [ -d "$p" ] || continue
      st=$(cut -d' ' -f2 "$p/state" 2>/dev/null); x=$(cat "$p/link_layer" 2>/dev/null)
      [ "$x" = InfiniBand ] && ib=1
      echo "$(basename "$d")/$(basename "$p") $(cat "$d/hca_type" 2>/dev/null) $(cat "$d/board_id" 2>/dev/null) fw=$(cat "$d/fw_ver" 2>/dev/null) $x ${st:-?} $([ "$st" = ACTIVE ] && tr -d ' ' < "$p/rate")"
    done
  done | sort -V > "$TMPF"
  if [ -s "$TMPF" ]; then
    raw < "$TMPF"
    tot=$(wc -l < "$TMPF"); act=$(grep -c ' ACTIVE' "$TMPF")
    if [ "$act" = 0 ]; then wrn "전 포트 DOWN (${tot}개). 케이블/스위치 연결을 확인하세요." "All $tot ports DOWN. Check cables/switch."
    elif [ "$act" = "$tot" ]; then ok "포트 ${tot}개 전부 ACTIVE" "All $tot ports ACTIVE"
    else ok "포트 ACTIVE ${act}개 / DOWN $((tot-act))개 (DOWN은 미연결 포트면 정상)" "Ports: $act ACTIVE / $((tot-act)) DOWN (DOWN is normal for unused ports)"; fi
    sm "${ofed:-inbox}, ACTIVE $act/$tot"
  elif [ "$n" -gt 0 ]; then
    lsmodq mlx5_ib || bad "RDMA 장치가 보이지 않습니다(mlx5_ib 미로드: linux-modules-extra 또는 OFED 확인)." "No RDMA device (mlx5_ib not loaded: check linux-modules-extra or OFED)."
    sm "${ofed:-inbox}"
  fi
  [ $ib = 1 ] && ! lsmodq ib_umad && info "InfiniBand 포트가 있으나 ib_umad 모듈이 로드되지 않았습니다." "InfiniBand ports present but ib_umad module is not loaded."
  return 0
}

chk_gds() {
  sec "GDS (cufile)" "GDS (cufile)"
  local cf="" def="" f mod=no own nfs gc nfsl=0 g sup=""
  nfs=$(pkgs '^(nvidia-fs|nvidia-gds)')
  { lsmodq nvidia_fs || [ -e "$R/proc/driver/nvidia-fs/version" ]; } && nfsl=1
  for f in "$R"/usr/local/cuda/gds/cufile.json "$R"/usr/local/cuda-*/gds/cufile.json; do [ -f "$f" ] && { def=$f; break; }; done
  if [ -f "$R/etc/cufile.json" ]; then
    cf=$R/etc/cufile.json
    if [ "$FAM" = deb ] && own=$(dpkg-query -S "$cf" 2>/dev/null | head -1 | cut -d: -f1) && [ -n "$own" ]; then
      dpkg --verify "$own" 2>/dev/null | grep -q "$cf" && mod=yes
    elif [ "$FAM" = rpm ] && rpm -qf "$cf" >/dev/null 2>&1; then
      rpm -Vf "$cf" 2>/dev/null | grep -q "$cf" && mod=yes
    elif [ -n "$def" ]; then cmp -s "$cf" "$def" || mod=yes
    fi
  elif [ -n "$def" ]; then
    cf=$def; g=$(dirname "$(dirname "$def")")/version.json     # no baseline: compare modify time with install time
    [ -f "$g" ] && [ $(( $(stat -c %Y "$def") - $(stat -c %Y "$g") )) -gt 86400 ] && mod=yes
  fi
  kv GDS_CUFILE_MODIFIED "$mod"; kv GDS_NVIDIA_FS_LOADED "$([ $nfsl = 1 ] && echo yes || echo no)"
  if [ $mod = no ] && [ -z "${nfs// /}" ] && [ $nfsl = 0 ]; then
    na; ok "GDS 미사용: cufile.json 수정 흔적 없음, nvidia-fs 없음 -> 점검 대상 아님" "GDS not in use: cufile.json unmodified, no nvidia-fs -> nothing to check"
    sm "미사용" "not used"; return
  fi
  if [ $mod = yes ]; then
    info "cufile.json 수정 흔적 있음: $cf" "cufile.json has been modified: $cf"
    [ -n "$def" ] && [ "$def" != "$cf" ] && diff <(grep -v '^ *//' "$def") <(grep -v '^ *//' "$cf") 2>/dev/null | grep '^[<>]' | head -12 | raw
  else info "cufile.json은 기본값 그대로: ${cf:--}" "cufile.json is default: ${cf:--}"; fi
  [ -n "${nfs// /}" ] && info "패키지: $nfs" "Packages: $nfs"
  if [ $nfsl = 1 ]; then ok "nvidia-fs 모듈 로드됨 ($(head -1 "$R/proc/driver/nvidia-fs/version" 2>/dev/null))" "nvidia-fs module loaded ($(head -1 "$R/proc/driver/nvidia-fs/version" 2>/dev/null))"
  else wrn "nvidia-fs 모듈이 로드되지 않았습니다(GDS는 호환 모드로만 동작)." "nvidia-fs module not loaded (GDS works in compat mode only)."; fi
  gc=$(ls "$R"/usr/local/cuda/gds/tools/gdscheck.py "$R"/usr/local/cuda-*/gds/tools/gdscheck.py 2>/dev/null | head -1)
  if [ -n "$gc" ] && have python3; then
    g=$(TMO=60 t python3 "$gc" -p)
    sup=$(grep -E '^ *(NVMe|NVMeOF|SCSI|NFS|BeeGFS|WekaFS|Lustre|GPFS|IBM Spectrum Scale|DDN EXAScaler|Userspace RDMA|NVMe P2PDMA|NVMesh|ScaleFlux CSD|ScaTeFS) *:' <<<"$g" | grep -vc Unsupported)
    grep -E ': *(Supported|Unsupported)|use_compat_mode' <<<"$g" | head -18 | raw
    if [ "$sup" -gt 0 ]; then ok "gdscheck: 지원되는 스토리지 ${sup}종" "gdscheck: $sup storage type(s) supported"
    elif [ $mod = yes ]; then wrn "gdscheck: 지원되는 스토리지가 없습니다(GDS 직접 경로 불가, 호환 모드로만 동작)." "gdscheck: no storage type supported (no direct path, compat mode only)."
    else info "gdscheck: 지원되는 스토리지 없음 -> GDS는 호환 모드로만 동작(미사용이면 무관)" "gdscheck: no storage type supported -> compat mode only (irrelevant if GDS unused)"; fi
  else info "gdscheck.py를 찾지 못해 지원 항목 확인은 건너뜁니다." "gdscheck.py not found: support matrix skipped."; fi
  sm "cufile 수정=$mod, nvidia-fs=$([ $nfsl = 1 ] && echo 로드 || echo 없음)$([ "$sup" = 0 ] && echo ", 호환 모드만(지원 스토리지 없음)")" "cufile modified=$mod, nvidia-fs=$([ $nfsl = 1 ] && echo loaded || echo none)$([ "$sup" = 0 ] && echo ", compat mode only (no supported storage)")"
}

chk_autoupd() {
  sec "자동 업데이트 / 커널 고정" "Auto update / kernel pinning"
  local un up dl f newest s on="" st_k st_e
  if [ "$FAM" = deb ]; then
    ap() { apt-config dump 2>/dev/null | sed -n "s/^APT::Periodic::$1 \"\(.*\)\";/\1/p" | tail -1; }
    un=$(ap Unattended-Upgrade); up=$(ap Update-Package-Lists); dl=$(ap Download-Upgradeable-Packages)
    for f in /etc/apt/apt.conf.d/10periodic /etc/apt/apt.conf.d/20auto-upgrades; do
      [ -f "$f" ] && { echo "$(basename "$f"):"; grep -v '^ *//' "$f" | grep . | sed 's/^/  /'; } | raw
    done
    if [ "${un:-0}" = 0 ]; then ok "자동 업그레이드 꺼짐 (Unattended-Upgrade=${un:-unset})" "Automatic upgrade is OFF (Unattended-Upgrade=${un:-unset})"; st_k="꺼짐"; st_e="off"
    else bad "자동 업그레이드가 켜져 있습니다(Unattended-Upgrade=$un). 커널/드라이버가 자동으로 바뀔 수 있습니다." "Automatic upgrade is ON (Unattended-Upgrade=$un). Kernel/driver may change by itself."; st_k="켜짐"; st_e="ON"
         grep -sE 'nvidia|linux-' /etc/apt/apt.conf.d/50unattended-upgrades | grep -v '^ *//' | head -5 | raw; fi
    if [ "${un:-0}" != 0 ] || [ "${up:-0}" != 0 ] || [ "${dl:-0}" != 0 ]; then fx "자동 업데이트 끄기" "Turn off automatic updates"; fi
    if [ "${up:-0}" = 0 ]; then ok "패키지 목록 자동 갱신 꺼짐 (Update-Package-Lists=${up:-unset})" "Automatic package-list update is OFF (Update-Package-Lists=${up:-unset})"
    else info "패키지 목록 자동 갱신은 켜져 있습니다(Update-Package-Lists=$up, 설치는 안 함)." "Automatic package-list update is on (Update-Package-Lists=$up, installs nothing)."; fi
    [ "${dl:-0}" != 0 ] && wrn "업그레이드 패키지 자동 다운로드가 켜져 있습니다(Download-Upgradeable-Packages=$dl)." "Automatic download of upgrades is on (Download-Upgradeable-Packages=$dl)."
    info "타이머: apt-daily $(svc apt-daily.timer), apt-daily-upgrade $(svc apt-daily-upgrade.timer) (위 값이 0이면 타이머가 돌아도 설치하지 않음)" "Timers: apt-daily $(svc apt-daily.timer), apt-daily-upgrade $(svc apt-daily-upgrade.timer) (with the values above at 0 the timers install nothing)"
    s=$(apt-mark showhold 2>/dev/null | grep -E '^linux-' | tr '\n' ' ')
    if [ -n "$s" ]; then ok "커널 hold 설정됨: $s" "Kernel packages on hold: $s"; st_k="$st_k, 커널 hold"; st_e="$st_e, kernel held"
    else info "커널 hold 없음: 누가 apt upgrade를 치면 커널이 올라갑니다(고정하려면 apt-mark hold)." "No kernel hold: a manual apt upgrade will move the kernel (pin with apt-mark hold)."; st_k="$st_k, 커널 hold 없음"; st_e="$st_e, kernel not held"; fx "커널 고정(hold)" "Pin the kernel (hold)"; fi
    kv AUTO_UPGRADE "$([ "${un:-0}" = 0 ] && echo off || echo on)"
  elif [ "$FAM" = rpm ]; then
    for f in dnf-automatic-install.timer dnf-automatic.timer dnf-automatic-download.timer; do
      [ "$(systemctl is-enabled "$f" 2>/dev/null)" = enabled ] && on="$on $f"
    done
    if [[ $on == *install* ]] || { [[ $on == *"dnf-automatic.timer"* ]] && grep -qsiE '^apply_updates *= *(yes|true|1)' /etc/dnf/automatic.conf; }; then
      bad "dnf-automatic 자동 설치가 켜져 있습니다:$on" "dnf-automatic automatic install is ON:$on"; st_k="켜짐"; st_e="ON"
    elif [ -n "$on" ]; then info "dnf-automatic 타이머 켜짐(설치는 안 함):$on" "dnf-automatic timer on (no install):$on"; st_k="꺼짐"; st_e="off"
    else ok "dnf-automatic 꺼짐" "dnf-automatic is OFF"; st_k="꺼짐"; st_e="off"; fi
    s=$(grep -shE '^ *exclude(pkgs)? *=' /etc/dnf/dnf.conf /etc/yum.conf | tr '\n' ' ')
    [ -n "$s" ] && info "dnf exclude: $s"
    s=$(t dnf -q versionlock list | grep -c '^kernel')
    if [ "${s:-0}" -gt 0 ]; then ok "커널 versionlock ${s}건" "Kernel versionlock: $s entries"
    else info "커널 versionlock 없음: 누가 dnf upgrade를 치면 커널이 올라갑니다." "No kernel versionlock: a manual dnf upgrade will move the kernel."; fi
    kv AUTO_UPGRADE "$([ "$st_e" = ON ] && echo on || echo off)"
  else st_k="?"; st_e="?"; fi
  newest=$(ls "$R"/boot/vmlinuz-* 2>/dev/null | sed 's/.*vmlinuz-//' | grep -v rescue | sort -V | tail -1)
  if [ -n "$newest" ] && [ "$newest" != "$KREL" ]; then
    if modinfo -k "$newest" nvidia >/dev/null 2>&1; then wrn "더 새 커널($newest)이 설치돼 있습니다. 재부팅 시 커널이 바뀔 수 있습니다(nvidia 모듈은 있음)." "A newer kernel ($newest) is installed. A reboot may switch kernels (nvidia module exists for it)."
    else bad "더 새 커널($newest)이 설치돼 있는데 그 커널용 nvidia 모듈이 없습니다. 재부팅하면 GPU가 안 올라올 수 있습니다." "A newer kernel ($newest) is installed with NO nvidia module for it. GPUs may not come up after reboot."; fi
  elif [ -n "$newest" ]; then ok "현재 커널이 설치된 커널 중 최신 (재부팅해도 커널 안 바뀜)" "Running kernel is the newest installed (a reboot will not change it)"; fi
  sm "자동 업그레이드 $st_k" "auto upgrade $st_e"
}

chk_errors() {
  sec "오류 이력 (최근 30일)" "Error history (last 30 days)"
  local log="" x crit s="" dev src="" first="" days cov_k="" cov_e=""
  if have journalctl; then      # "_TRANSPORT=kernel" covers earlier boots too ("-k" would show the current boot only)
    log=$(TMO=60 t journalctl _TRANSPORT=kernel --since "30 days ago" --no-pager -o short-iso | grep -v '^-- ')
    [ -n "$log" ] && { src=journal; first=$(TMO=30 t journalctl _TRANSPORT=kernel --no-pager -o short-iso | grep -m1 -oE '^[0-9]{4}-[0-9]{2}-[0-9]{2}'); }
  fi
  [ -n "$log" ] || { log=$(t dmesg -T); src=dmesg; }
  [ -n "$log" ] || { unk "커널 로그가 비어 있거나 읽지 못했습니다(root 필요)." "Kernel log empty or unreadable (root needed)."; sm "로그 확인 못 함" "log not verified"; return; }
  if [ "$src" = journal ] && [ -n "$first" ]; then
    days=$(( ( $(date +%s) - $(date -d "$first" +%s 2>/dev/null || date +%s) ) / 86400 )); [ "$days" -lt 1 ] && days=1
    if [ "$days" -lt 30 ]; then
      info "커널 로그는 ${first}부터 약 ${days}일치만 남아 있습니다. 그 이전은 확인할 수 없습니다." "The kernel log only goes back to $first (about $days days). Nothing earlier can be checked."
      cov_k="로그 ${days}일치"; cov_e="log covers $days days"
    else
      info "커널 로그: 최근 30일 전체 확인 (재부팅 이전 기록 포함)" "Kernel log: the full last 30 days were checked (earlier boots included)"
      cov_k="로그 30일 확인"; cov_e="30 days of log checked"
    fi
  elif [ "$src" = dmesg ]; then
    info "journalctl 기록이 없어 현재 부팅 이후 로그(dmesg)만 확인했습니다." "No journalctl records: only the log since the current boot (dmesg) was checked."
    cov_k="현재 부팅 이후만"; cov_e="current boot only"
  fi
  x=$(grep 'NVRM: Xid' <<<"$log" | sed -n 's/.*Xid ([^)]*): \([0-9]*\).*/\1/p' | sort -n | uniq -c | awk '{printf "Xid %s x%s  ", $2, $1}')
  if [ -z "$x" ]; then ok "Xid 없음" "No Xid"; s="Xid 없음"
  else
    crit=$(grep 'NVRM: Xid' <<<"$log" | sed -n 's/.*Xid ([^)]*): \([0-9]*\).*/\1/p' | grep -cxE '48|62|64|74|79|94|95|119|120|140')
    if [ "$crit" -gt 0 ]; then bad "Xid 발생: $x(하드웨어성 Xid 포함)" "Xid seen: $x(includes hardware-type Xid)"
    else wrn "Xid 발생: $x(13/31/43 등은 주로 애플리케이션 원인)" "Xid seen: $x(13/31/43 are usually application-caused)"; fi
    grep 'NVRM: Xid' <<<"$log" | tail -3 | cut -c1-160 | raw; s=$x
  fi
  x=$(grep -c 'SXid' <<<"$log")
  if [ "$x" -gt 0 ]; then wrn "NVSwitch SXid ${x}건" "NVSwitch SXid x$x"; grep 'SXid' <<<"$log" | tail -2 | cut -c1-160 | raw; fi
  x=$(grep -ci 'fallen off the bus' <<<"$log")
  if [ "$x" -gt 0 ]; then
    bad "GPU fallen off the bus ${x}건" "GPU fallen off the bus x$x"
    for dev in $(grep -i 'fallen off the bus' <<<"$log" | grep -oiE 'PCI:[0-9a-f]{4,8}:[0-9a-f]{2}:[0-9a-f]{2}(\.[0-9a-f])?' | sort -u); do
      rp "$(gpu_ref "$dev") (버스에서 이탈: fallen off the bus. S/N이 ?이면 슬롯 위치로 확인)" "$(gpu_ref "$dev") (fallen off the bus; if S/N is ?, identify it by slot)"
    done
  fi
  x=$(grep -cE 'AER:.*(Uncorrect|Fatal)|PCIe Bus Error: severity=Uncorrect' <<<"$log")
  if [ "$x" -gt 0 ]; then bad "PCIe AER 정정 불가 오류 ${x}건" "PCIe AER uncorrectable errors x$x"; else ok "PCIe AER 정정 불가 오류 없음" "No PCIe AER uncorrectable errors"; fi
  x=$(grep -cE 'PCIe Bus Error: severity=Correct' <<<"$log"); [ "$x" -gt 20 ] && wrn "PCIe AER 정정 오류 ${x}건(특정 슬롯 반복 여부 확인)" "PCIe AER corrected errors x$x (check for a repeating slot)"
  x=$(grep -ciE 'Hardware Error|Machine check' <<<"$log")
  if [ "$x" -gt 0 ]; then wrn "Hardware Error/MCE 로그 ${x}건" "Hardware Error/MCE log lines x$x"; else ok "Hardware Error/MCE 없음" "No Hardware Error/MCE"; fi
  sm "$s${cov_k:+ ($cov_k)}" "${s/Xid 없음/no Xid}${cov_e:+ ($cov_e)}"
}

chk_bmclog() {
  sec "BMC 이벤트 / 센서" "BMC events / sensors"
  local si pct sel n ab cut recent old ent sdr res="" nr=0
  if ! have ipmitool || [ $ROOT = 0 ]; then unk "ipmitool이 없거나 root가 아니어서 BMC 이벤트와 센서를 확인하지 못했습니다." "ipmitool missing or not root: BMC events and sensors not verified."; sm "확인 못 함" "not verified"; return; fi
  si=$(t ipmitool sel info) || { unk "SEL을 읽지 못했습니다(BMC 접근 불가)." "Cannot read the SEL (BMC not reachable)."; sm "확인 못 함" "not verified"; return; }
  pct=$(awk -F': ' '/Percent Used/{print $2+0}' <<<"$si"); ent=$(awk -F': ' '/^Entries/{print $2}' <<<"$si")
  [ "${pct:-0}" -ge 90 ] && wrn "SEL이 거의 가득 찼습니다(${pct}%)." "SEL is almost full (${pct}%)."
  sel=$(TMO=90 t ipmitool sel elist)
  sdr=$(TMO=60 t ipmitool sdr elist)
  cut=$(date -d '30 days ago' +%y%m%d)
  local re='critical|uncorrectable|non-recoverable|fail|AC lost|Upper Non|Lower Non|Bus Fatal|PERR|SERR|IERR|Thermal Trip'
  recent=$(awk -F'|' -v c="$cut" '{d=$2; gsub(/ /,"",d); n=split(d,a,"/"); if (n!=3) next; if (length(a[3])==4) a[3]=substr(a[3],3); k=a[3] a[1] a[2]; if (length(k)==6 && k+0 >= c+0) print}' <<<"$sel" |
           grep -E '\| *Asserted *$' | grep -iE "$re")
  old=$(grep -E '\| *Asserted *$' <<<"$sel" | grep -ciE "$re")
  # a threshold event whose sensor reads "ok" now is resolved history, not an open problem
  if [ -n "$recent" ] && [ -n "$sdr" ]; then
    res=$(awk -F'|' 'NR == FNR {n = $1; gsub(/^ +| +$/, "", n); s = $3; gsub(/ /, "", s); if (length(n) > 2) st[n] = s; next}
                     $5 ~ /going (high|low)/ {for (n in st) if (st[n] == "ok" && index($4, n)) {print; next}}' <(printf '%s\n' "$sdr") <(printf '%s\n' "$recent"))
    if [ -n "$res" ]; then nr=$(grep -c . <<<"$res"); recent=$(grep -vxF -f <(printf '%s\n' "$res") <<<"$recent"); fi
  fi
  n=$(grep -c . <<<"$recent")
  if [ "$n" -gt 0 ]; then
    wrn "최근 30일 SEL 주요 이벤트 ${n}건:" "SEL critical events in the last 30 days: $n"
    tail -5 <<<"$recent" | cut -c1-150 | raw
  else ok "최근 30일 SEL 주요 이벤트 없음 (전체 ${ent}건 중 과거 주요 이벤트 ${old}건)" "No critical SEL events in the last 30 days ($ent entries total, $old older critical events)"; fi
  [ "$nr" -gt 0 ] && info "최근 30일 임계치 이벤트 ${nr}건은 해당 센서가 지금 정상이라 해소된 이력으로 봅니다." "$nr threshold event(s) in the last 30 days are treated as resolved history: their sensors read ok now."
  ab=$(awk -F'|' '{s=$3; gsub(/ /,"",s)} s!="ok" && s!="ns" && s!="" {print $1 "(" s ")"}' <<<"$sdr" | tr -s ' ' | tr '\n' ' ')
  if [ -n "${ab// /}" ]; then bad "비정상 센서: $ab" "Abnormal sensors: $ab"; else ok "센서 전부 정상(ok)" "All sensors ok"; fi
  sm "센서 $([ -n "${ab// /}" ] && echo 이상 || echo 정상), 최근 SEL ${n}건" "sensors $([ -n "${ab// /}" ] && echo ABNORMAL || echo ok), recent SEL $n"
}

chk_raid() {
  sec "RAID 구성" "RAID"
  local d n lvl mv st deg sa sz mem typ_k typ_e c nsw=0 nvroc=0 nhw=0 x cli vd hwst=""
  declare -A CT=()
  # 1) md 장치: mdadm S/W RAID 인지 VROC(Intel IMSM) 인지 메타데이터로 구분
  for d in "$R"/sys/block/md*; do            # 컨테이너 먼저
    [ -d "$d/md" ] || continue
    [ "$(cat "$d/md/level" 2>/dev/null)" = container ] && { mv=$(cat "$d/md/metadata_version" 2>/dev/null); CT[$(basename "$d")]=${mv#external:}; }
  done
  for d in "$R"/sys/block/md*; do
    [ -d "$d/md" ] || continue
    n=$(basename "$d"); lvl=$(cat "$d/md/level" 2>/dev/null); [ "$lvl" = container ] && continue
    mv=$(cat "$d/md/metadata_version" 2>/dev/null); st=$(cat "$d/md/array_state" 2>/dev/null)
    deg=$(cat "$d/md/degraded" 2>/dev/null); sa=$(cat "$d/md/sync_action" 2>/dev/null)
    sz=$(( $(cat "$d/size" 2>/dev/null || echo 0) / 2097152 ))G
    mem=$(ls "$d/slaves" 2>/dev/null | tr '\n' ' ')
    if [[ $mv == external:/* ]]; then
      c=${mv#external:/}; c=${c%%/*}
      case ${CT[$c]:-} in
        imsm) typ_k="VROC (Intel IMSM)"; typ_e="VROC (Intel IMSM)"; nvroc=$((nvroc+1)) ;;
        ddf)  typ_k="DDF 펌웨어 RAID"; typ_e="DDF firmware RAID"; nvroc=$((nvroc+1)) ;;
        *)    typ_k="펌웨어 RAID(외부 메타데이터)"; typ_e="firmware RAID (external metadata)"; nvroc=$((nvroc+1)) ;;
      esac
    else typ_k="S/W RAID (mdadm, 메타데이터 ${mv:-?})"; typ_e="S/W RAID (mdadm, metadata ${mv:-?})"; nsw=$((nsw+1)); fi
    x="/dev/$n  $lvl  $sz  상태 $st  멤버: $mem"
    if [ "${deg:-0}" -gt 0 ]; then bad "$typ_k: $x-> 디스크 ${deg}개 빠짐(degraded)" "$typ_e: /dev/$n  $lvl  $sz  state $st  members: $mem-> DEGRADED ($deg disk(s) missing)"
    elif [[ $sa == resync || $sa == recover || $sa == reshape ]]; then wrn "$typ_k: $x-> 동기화 중($sa)" "$typ_e: /dev/$n  $lvl  $sz  state $st  members: $mem-> syncing ($sa)"
    else ok "$typ_k: $x" "$typ_e: /dev/$n  $lvl  $sz  state $st  members: $mem"; fi
  done
  # 2) 컨트롤러 (lspci): VMD = VROC용, RAID 컨트롤러 = H/W RAID, SAS HBA = RAID 아님
  if have lspci; then
    x=$(lspci -nn 2>/dev/null)
    c=$(grep -ci 'Volume Management Device' <<<"$x")
    if [ "$c" -gt 0 ]; then
      if [ $nvroc -gt 0 ]; then info "Intel VMD 컨트롤러 ${c}개 (VROC가 이 위에서 동작)" "Intel VMD controllers: $c (VROC runs on these)"
      else info "Intel VMD 컨트롤러 ${c}개 켜져 있음, VROC 배열은 없음 (NVMe를 그냥 쓰는 중)" "Intel VMD controllers: $c enabled, but no VROC array (NVMe used as plain disks)"; fi
    fi
    grep -i '\[0104\]' <<<"$x" | grep -vi 'Volume Management Device' | grep -i 'Intel' | cut -d' ' -f2- | cut -c1-110 > "$TMPF"
    [ -s "$TMPF" ] && { info "Intel SATA RAID 모드(VROC SATA/RSTe) 컨트롤러:" "Intel SATA RAID mode (VROC SATA/RSTe) controller:"; raw < "$TMPF"; }
    grep -i '\[0104\]' <<<"$x" | grep -vi 'Intel' | cut -d' ' -f2- | cut -c1-110 > "$TMPF"
    nhw=$(grep -c . "$TMPF")
    if [ "$nhw" -gt 0 ]; then info "H/W RAID 컨트롤러 ${nhw}개:" "H/W RAID controllers: $nhw"; raw < "$TMPF"; fi
    grep -i '\[0107\]' <<<"$x" | grep -vi 'Switch management endpoint' | cut -d' ' -f2- | cut -c1-110 > "$TMPF"
    [ -s "$TMPF" ] && { info "SAS HBA (RAID 아님, 디스크를 그대로 OS에 전달):" "SAS HBA (not RAID, passes disks straight to the OS):"; raw < "$TMPF"; }
    grep -i '\[0108\]' <<<"$x" | grep -i 'Marvell' | cut -d' ' -f2- | cut -c1-110 > "$TMPF"
    [ -s "$TMPF" ] && { nhw=$((nhw+1)); info "Marvell NVMe RAID 컨트롤러 (M.2 부트용 H/W RAID 가능):" "Marvell NVMe RAID controller (possible H/W RAID for M.2 boot):"; raw < "$TMPF"; }
  fi
  # 3) H/W RAID 가상 디스크와 상태
  if have lsblk; then
    vd=$(t lsblk -d -n -o NAME,SIZE,VENDOR,MODEL 2>/dev/null | grep -iE 'AVAGO|LSI|BROADCOM|MegaRAID| MR[0-9]|SMC[0-9]|Adaptec|LOGICAL VOLUME|PERC|ASR|Marvell')
    [ -n "$vd" ] && { info "H/W RAID 가상 디스크(OS에 보이는 장치):" "H/W RAID virtual drives (as seen by the OS):"; raw <<<"$vd"; }
  fi
  if [ "$nhw" -gt 0 ] && [ $ROOT != 1 ]; then
    hwst=unk; unk "root가 아니어서 H/W RAID 상태(Optimal/Degraded)를 확인하지 못했습니다." "Not root: H/W RAID state (Optimal/Degraded) not verified."
  elif [ "$nhw" -gt 0 ]; then
    cli=$(command -v storcli64 storcli storcli2 perccli64 2>/dev/null | head -1)
    [ -n "$cli" ] || cli=$(ls /opt/MegaRAID/storcli/storcli64 /opt/MegaRAID/storcli2/storcli2 2>/dev/null | head -1)
    if [ -n "$cli" ]; then
      x=$(TMO=30 t "$cli" /call/vall show | grep -E '^ *[0-9]+/[0-9]+ +RAID')
      if [ -n "$x" ]; then
        info "storcli 가상 디스크 상태 (VD / RAID 레벨 / State):" "storcli virtual drive state (VD / RAID level / State):"
        raw <<<"$x"
        hwst=ok
        if grep -qvE ' Optl ' <<<"$x"; then hwst=bad; bad "H/W RAID 가상 디스크 중 Optimal이 아닌 것이 있습니다(위 목록의 State 확인)." "Some H/W RAID virtual drives are not Optimal (see State above)."
        else ok "H/W RAID 가상 디스크 전부 Optimal" "All H/W RAID virtual drives are Optimal"; fi
      else hwst=unk; unk "storcli로 가상 디스크 목록을 읽지 못해 H/W RAID 상태를 확인하지 못했습니다." "storcli returned no virtual drive list: H/W RAID state not verified."; fi
    else hwst=unk; unk "H/W RAID 컨트롤러는 있는데 storcli가 없어 RAID 상태(Optimal/Degraded)를 확인하지 못했습니다." "A H/W RAID controller is present but storcli is not installed: RAID state (Optimal/Degraded) not verified."; fi
  fi
  # 4) ZFS
  if have zpool; then
    x=$(t zpool list -H -o name,size,health)
    if [ -n "$x" ]; then
      raw <<<"$x"
      if grep -qvE 'ONLINE$' <<<"$x"; then bad "ZFS 풀 상태가 ONLINE이 아닙니다." "A ZFS pool is not ONLINE."; else ok "ZFS 풀 전부 ONLINE" "All ZFS pools ONLINE"; fi
    fi
  fi
  if [ $((nsw + nvroc + nhw)) = 0 ]; then
    na; ok "RAID 구성 없음 (S/W RAID, VROC, H/W RAID 컨트롤러 모두 없음)" "No RAID (no S/W RAID, VROC or H/W RAID controller)"
    sm "없음" "none"; kv RAID none
  else
    sm "S/W RAID ${nsw}개, VROC ${nvroc}개, H/W RAID 컨트롤러 ${nhw}개$([ "$hwst" = unk ] && echo " (H/W RAID 상태 미검증)")" "S/W RAID: $nsw, VROC: $nvroc, H/W RAID controllers: $nhw$([ "$hwst" = unk ] && echo " (H/W RAID state not verified)")"
    kv RAID "sw=$nsw vroc=$nvroc hw_controllers=$nhw"
  fi
}

chk_disk() {
  sec "디스크 / 마운트" "Disks / mounts"
  local avail usep mp u flagged=0 s="" lb d sz model st parts f nun=0 ndisk=0 dk de
  # 1) 마운트 현황
  t df -hPT -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs > "$TMPF"
  info "마운트 현황 (전체 / 사용 / 남음 / 사용률):" "Mounted filesystems (size / used / free / use%):"
  awk 'NR>1 {printf "%-26s %-6s %6s %6s %6s %5s  %s\n", $1, $2, $3, $4, $5, $6, $7}' "$TMPF" | raw
  while read -r _ _ _ _ avail usep mp; do
    u=${usep%\%}; [[ $u =~ ^[0-9]+$ ]] || continue
    if   [ "$u" -ge 95 ]; then flagged=1; bad "$mp 사용률 ${u}% (남은 용량 $avail)" "$mp is ${u}% used ($avail free)"
    elif [ "$u" -ge 85 ]; then flagged=1; wrn "$mp 사용률 ${u}% (남은 용량 $avail)" "$mp is ${u}% used ($avail free)"; fi
    case $mp in /|/boot|/var|/home|/data*) s="$s $mp ${u}%(남음 $avail)" ;; esac
  done < <(awk 'NR>1' "$TMPF")
  if mountpoint -q /boot 2>/dev/null; then
    u=$(df -Pm /boot | awk 'NR==2{print $4}')
    [ "${u:-9999}" -lt 200 ] && { flagged=1; wrn "/boot 남은 용량 ${u} MB (커널/initramfs 갱신 시 부족할 수 있음)" "/boot has ${u} MB free (may be too small for kernel/initramfs updates)"; }
  fi
  [ $flagged = 0 ] && ok "사용률 85% 넘는 파일시스템 없음" "No filesystem above 85% usage"
  # 2) 사용하지 않는(마운트 안 된) 디스크
  if have lsblk; then
    lb=$(t lsblk -P -e 7,11 -o KNAME,PKNAME,TYPE,SIZE,FSTYPE,MOUNTPOINT,MODEL)
    lb=$(grep -vE 'KNAME="(zram|ram|loop|sr|fd|nbd)[0-9]' <<<"$lb")     # 가상 장치 제외
    ndisk=$(grep -c 'TYPE="disk"' <<<"$lb")
    awk '
      function val(k,  r) { if (match($0, k "=\"[^\"]*\"")) { r=substr($0, RSTART+length(k)+2, RLENGTH-length(k)-3); return r } return "" }
      { k=val("KNAME"); p=val("PKNAME"); n++; ck[n]=k; cp[n]=p
        if (!(k in typ)) { typ[k]=val("TYPE"); sz[k]=val("SIZE"); fst[k]=val("FSTYPE"); model[k]=val("MODEL"); order[++m]=k }
        if (val("MOUNTPOINT") != "") used[k]=1 }
      END {
        for (it=0; it<12; it++) for (i=1; i<=n; i++) if (used[ck[i]] && cp[i] != "") used[cp[i]]=1
        for (j=1; j<=m; j++) { d=order[j]; if (typ[d] != "disk" || used[d]) continue
          split("", desc); desc[d]=1; parts=0; f=""; member=0
          for (it=0; it<6; it++) for (i=1; i<=n; i++) if (cp[i] in desc) desc[ck[i]]=1
          for (x in desc) { if (x != d && typ[x] == "part") parts++
            if (fst[x] != "") { if (fst[x] ~ /_member|bluestore/) member=1; if (index("," f ",", "," fst[x] ",") == 0) f = (f == "" ? fst[x] : f "," fst[x]) } }
          st = (f == "" && parts == 0) ? "EMPTY" : (member ? "MEMBER" : "UNMOUNTED")
          gsub(/ +$/, "", model[d]); printf "%s|%s|%s|%s|%d|%s\n", d, sz[d], model[d], st, parts, f }
      }' <<<"$lb" > "$TMPF"
    nun=$(grep -c . "$TMPF")
    if [ "$nun" = 0 ]; then ok "디스크 ${ndisk}개 모두 사용 중 (마운트 안 된 디스크 없음)" "All $ndisk disks are in use (no unmounted disk)"
    else
      info "마운트 안 된 디스크 ${nun}개 (전체 ${ndisk}개 중):" "Disks with nothing mounted: $nun (of $ndisk):"
      while IFS='|' read -r d sz model st parts f; do
        case $st in
          EMPTY)     dk="빈 디스크: 파티션/파일시스템 없음 -> $sz 전부 미사용"; de="empty: no partition/filesystem -> all $sz unused" ;;
          UNMOUNTED) dk="파일시스템($f)은 있는데 마운트 안 됨 (파티션 ${parts}개) -> $sz 미사용"; de="has filesystem ($f) but not mounted ($parts partitions) -> $sz unused" ;;
          MEMBER)    dk="RAID/LVM/ZFS 멤버($f), 마운트된 곳 없음 -> 볼륨에서 쓰는지 확인"; de="RAID/LVM/ZFS member ($f), nothing mounted -> check whether a volume uses it" ;;
        esac
        out "$(printf '         /dev/%-10s %7s  %-24s %s' "$d" "$sz" "${model:--}" "$dk")" "$(printf '         /dev/%-10s %7s  %-24s %s' "$d" "$sz" "${model:--}" "$de")"
      done < "$TMPF"
    fi
  else unk "lsblk가 없어 마운트 안 된 디스크를 확인하지 못했습니다." "lsblk not installed: unmounted disks not verified."; fi
  kv UNMOUNTED_DISKS "$nun"
  sm "${s# } / 미마운트 디스크 ${nun}개" "$(sed 's/남음/free/g' <<<"${s# }") / unmounted disks: $nun"
}

chk_boot() {
  sec "부팅 / 모듈 설정" "Boot / module settings"
  local sb s
  if lsmodq nouveau; then bad "nouveau 모듈이 로드되어 있습니다." "nouveau module is loaded."
  elif grep -rqs 'blacklist *nouveau' /etc/modprobe.d /usr/lib/modprobe.d /lib/modprobe.d; then ok "nouveau 차단 설정 있음" "nouveau is blacklisted"
  else info "nouveau는 로드되지 않았지만 blacklist 설정은 없습니다." "nouveau is not loaded, but no blacklist entry exists."; fx "nouveau 차단" "Block nouveau"; fi
  sb=unknown; have mokutil && sb=$(mokutil --sb-state 2>/dev/null | awk '/SecureBoot/{print $2; exit}')
  case ${sb:-unknown} in
    enabled)  wrn "Secure Boot 켜짐: 드라이버 업데이트 시 모듈 서명(MOK)이 필요합니다." "Secure Boot is ON: driver updates need module signing (MOK)." ;;
    disabled) ok "Secure Boot 꺼짐 (모듈 서명 불필요)" "Secure Boot is off (no module signing needed)" ;;
    *)        info "Secure Boot 상태 확인 불가" "Secure Boot state unknown" ;;
  esac
  s=$(svc nvidia-persistenced)
  case $s in
    active/disabled) info "nvidia-persistenced 서비스: $s (부팅 때 자동 시작 안 됨)" "nvidia-persistenced service: $s (not started at boot)"; fx "nvidia-persistenced 서비스 켜기" "Start the nvidia-persistenced service" ;;
    active/*) ok "nvidia-persistenced 서비스: $s" "nvidia-persistenced service: $s" ;;
    */none|unknown/*) info "nvidia-persistenced 서비스: $s" "nvidia-persistenced service: $s" ;;
    *) info "nvidia-persistenced 서비스가 꺼져 있습니다: $s" "nvidia-persistenced service is not running: $s"; fx "nvidia-persistenced 서비스 켜기" "Start the nvidia-persistenced service" ;;
  esac
  info "cmdline: $(cut -c1-200 /proc/cmdline)"
  kv SECURE_BOOT "${sb:-unknown}"
  sm "SecureBoot ${sb:-unknown}"
}

chk_stack() {
  sec "컨테이너 / 모니터링" "Containers / monitoring"
  local v any=0 s=""
  v=$(pkgs '^nvidia-container-toolkit$'); [ -n "${v// /}" ] && { any=1; s="container-toolkit"; info "nvidia-container-toolkit: $(upv "$v")"; }
  if have docker; then any=1; s="$s docker"
    v=$(grep -qs nvidia /etc/docker/daemon.json && echo yes || echo no)
    info "docker: $(docker --version 2>/dev/null | sed 's/Docker version //; s/,.*//') / nvidia 런타임 설정: $v" "docker: $(docker --version 2>/dev/null | sed 's/Docker version //; s/,.*//') / nvidia runtime configured: $v"
  fi
  v=$(pkgs '^datacenter-gpu-manager(-[0-9]+-core)?$')
  [ -n "${v// /}" ] && { any=1; s="$s DCGM(service $(svc nvidia-dcgm))"; info "DCGM: $v/ 서비스: $(svc nvidia-dcgm)" "DCGM: $v/ service: $(svc nvidia-dcgm)"; }
  if [ $any = 0 ]; then na; info "해당 없음 (docker, container-toolkit, DCGM 없음)" "None found (no docker, container-toolkit, DCGM)"; s="-"; fi
  sm "${s# }"
  return 0
}

render() { # render <ko|en> [full|summary|issues]
  local l=$1 mode=${2:-full} x i n=0 nf=${#FK[@]} nw=${#WK[@]} nu=${#UK[@]} c_p=0 c_w=0 c_f=0 c_u=0 c_s=0 res tag auto=0 man nfix=0
  for x in "${CLS[@]+"${CLS[@]}"}"; do
    case $x in O) c_p=$((c_p + 1)) ;; '!') c_w=$((c_w + 1)) ;; X) c_f=$((c_f + 1)) ;; U) c_u=$((c_u + 1)) ;; *) c_s=$((c_s + 1)) ;; esac
  done
  for x in "${FX[@]+"${FX[@]}"}" "${WX[@]+"${WX[@]}"}"; do [ "$x" = 1 ] && nfix=$((nfix + 1)); done
  nfix=$((nfix + ${#FXK[@]}))
  if [ "$l" = ko ]; then
    if   [ "$nf" -gt 0 ]; then res="조치 후 업데이트 권장"
    elif [ "$nw" -gt 0 ]; then res="확인 후 업데이트 가능"
    elif [ "$nu" -gt 0 ]; then res="문제 없음. 확인 못 한 항목을 본 뒤 업데이트 가능"
    else res="양호 -> 업데이트 가능"; fi
  else
    if   [ "$nf" -gt 0 ]; then res="fix the problems before updating"
    elif [ "$nw" -gt 0 ]; then res="review the warnings, then update is possible"
    elif [ "$nu" -gt 0 ]; then res="no problem found; review the unverified items, then update is possible"
    else res="GOOD -> ready to update"; fi
  fi
  echo "$HR1"
  echo " NVCHECK v$TOOLVER  -  GPU Server Health & Configuration Check"
  echo "$HR1"
  echo " Hostname   : ${HOSTFULL:-$HOST}"
  echo " Model      : ${MODELSTR:--}"
  echo " Check Time : $NOW"
  echo "$HR2"
  echo " Checks     : ${#CLS[@]}   PASS $c_p   WARN $c_w   FAIL $c_f   UNKNOWN $c_u   SKIP $c_s"
  echo " Findings   : FAIL $nf   WARN $nw   UNKNOWN $nu   (nvfix: $nfix)"
  echo " RESULT     : $res"
  echo "$HR1"
  if [ "$mode" != issues ]; then
    echo; if [ "$l" = ko ]; then echo "[점검표]"; else echo "[CHECK OVERVIEW]"; fi
    echo "$HR2"
    for i in "${!CLS[@]}"; do
      if [ "$l" = ko ]; then printf ' %02d  [%s]  %s %s\n' $((i + 1)) "$(stname "${CLS[i]}")" "$(padr "${CLNK[i]}" 28)" "${CLSK[i]}"
      else printf ' %02d  [%s]  %s %s\n' $((i + 1)) "$(stname "${CLS[i]}")" "$(padr "${CLNE[i]}" 30)" "${CLSE[i]}"; fi
    done
    echo "$HR2"
  fi
  if [ "$mode" != summary ]; then
    if [ $((nf + nw + nu + ${#FXK[@]})) -gt 0 ]; then
      echo; if [ "$l" = ko ]; then echo "[조치 필요 항목]"; tag="  <- nvfix로 자동 수정 가능"; else echo "[ACTION REQUIRED]"; tag="  <- nvfix can fix this"; fi
      echo "$HR2"
      for i in "${!FK[@]}"; do n=$((i + 1))
        if [ "$l" = ko ]; then x=${FK[i]}; else x=${FE[i]}; fi
        [ "${FX[i]:-0}" = 1 ] && { x="$x$tag"; auto=$((auto + 1)); }
        printf ' F%02d | %s\n' "$n" "$x"; done
      for i in "${!WK[@]}"; do n=$((i + 1))
        if [ "$l" = ko ]; then x=${WK[i]}; else x=${WE[i]}; fi
        [ "${WX[i]:-0}" = 1 ] && { x="$x$tag"; auto=$((auto + 1)); }
        printf ' W%02d | %s\n' "$n" "$x"; done
      for i in "${!UK[@]}"; do n=$((i + 1))
        if [ "$l" = ko ]; then x=${UK[i]}; else x=${UE[i]}; fi
        printf ' U%02d | %s\n' "$n" "$x"; done
      if [ ${#FXK[@]} -gt 0 ]; then
        if [ "$l" = ko ]; then echo " --- 권장 설정 (문제는 아님, nvfix로 적용 가능)"; else echo " --- Recommended settings (not a problem; nvfix can apply them)"; fi
        for i in "${!FXK[@]}"; do n=$((i + 1))
          if [ "$l" = ko ]; then x=${FXK[i]}; else x=${FXE[i]}; fi
          printf ' A%02d | %s\n' "$n" "$x"; done
      fi
      echo "$HR2"
      man=$((nf + nw + nu - auto)); auto=$((auto + ${#FXK[@]}))
      if [ "$l" = ko ]; then
        echo " F = 문제, W = 주의, U = 확인 못 함, A = 권장 설정"
        echo " 직접 확인 필요 : ${man}건"
        [ "$auto" -gt 0 ] && echo " nvfix 적용 가능 : ${auto}건   (미리 보기: sudo nvfix --dry-run / 적용: sudo nvfix)"
      else
        echo " F = problem, W = warning, U = not verified, A = recommended setting"
        echo " Manual review needed : $man"
        [ "$auto" -gt 0 ] && echo " nvfix can apply      : $auto   (preview: sudo nvfix --dry-run / apply: sudo nvfix)"
      fi
    fi
    if [ ${#RPK[@]} -gt 0 ]; then
      echo; if [ "$l" = ko ]; then echo "[교체 검토 대상 부품]  위치와 시리얼"; else echo "[PARTS TO CONSIDER REPLACING]  location and serial"; fi
      echo "$HR2"
      for i in "${!RPK[@]}"; do if [ "$l" = ko ]; then echo "  - ${RPK[i]}"; else echo "  - ${RPE[i]}"; fi; done
    fi
  fi
  if [ "$mode" = full ]; then
    echo; echo "$HR1"
    if [ "$l" = ko ]; then echo " 상세"; echo "$HR1"; cat "$KO"; echo; echo "$HR1"; echo " 요약값 (이름 = 값, 다른 도구가 읽어 가는 용도)"
    else echo " DETAILS"; echo "$HR1"; cat "$EN"; echo; echo "$HR1"; echo " Summary values (name = value, read by other tools)"; fi
    echo "$HR1"
    printf '  %s\n' "${KV[@]+"${KV[@]}"}"
  fi
  return 0
}
colorize() { # colors for the screen only (never written to the saved file)
  local e=$'\033'
  sed -e "s/\[PASS\]/${e}[1;32m[PASS]${e}[0m/g" -e "s/\[WARN\]/${e}[1;33m[WARN]${e}[0m/g" -e "s/\[FAIL\]/${e}[1;31m[FAIL]${e}[0m/g" \
      -e "s/\[UNKN\]/${e}[1;35m[UNKN]${e}[0m/g" -e "s/\[SKIP\]/${e}[2m[SKIP]${e}[0m/g" -e "s/\[INFO\]/${e}[36m[INFO]${e}[0m/g" \
      -e "s/^ \(F[0-9][0-9]\) |/ ${e}[1;31m\1${e}[0m |/" -e "s/^ \(W[0-9][0-9]\) |/ ${e}[1;33m\1${e}[0m |/" -e "s/^ \(U[0-9][0-9]\) |/ ${e}[1;35m\1${e}[0m |/" \
      -e "s/\( PASS [0-9][0-9]*\)/${e}[1;32m\1${e}[0m/" -e "s/\( WARN [1-9][0-9]*\)/${e}[1;33m\1${e}[0m/" -e "s/\( FAIL [1-9][0-9]*\)/${e}[1;31m\1${e}[0m/" -e "s/\( UNKNOWN [1-9][0-9]*\)/${e}[1;35m\1${e}[0m/"
}

base
[ $ROOT = 1 ] || { WK+=("실행: root가 아니어서 일부 항목(BIOS, BMC, PSU, DIMM, PCIe 링크, 커널 로그)을 확인하지 못합니다. sudo로 다시 실행하세요."); WE+=("Run: not root, some checks (BIOS, BMC, PSU, DIMM, PCIe link, kernel log) cannot be verified. Run again with sudo."); WX+=(0); }
chk_system; chk_fw; chk_psu; chk_gpu; chk_driver; chk_hgx; chk_cuda; chk_nic; chk_ofed; chk_gds
chk_autoupd; chk_errors; chk_bmclog; chk_raid; chk_disk; chk_boot; chk_stack
endsec
UC=0; [ "$COLOR" = auto ] && [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ] && UC=1
LANGSEL=en; [ $LK = 1 ] && LANGSEL=ko
if [ $UC = 1 ]; then render "$LANGSEL" "$MODE" | colorize; else render "$LANGSEL" "$MODE"; fi
if [ $SAVE = 1 ]; then
  file=nvcheck-$HOST-$(date +%Y%m%d-%H%M).txt
  if [ $FORCE_EN = 1 ]; then render en > "$file"; else render ko > "$file"; fi
  if [ $LK = 1 ]; then printf '\n저장: %s\n' "$PWD/$file"
  elif [ $FORCE_EN = 1 ]; then printf '\nSaved: %s\n' "$PWD/$file"
  else printf '\nSaved: %s  (the file is in Korean for reporting; open it on a PC. Use -e for an English file.)\n' "$PWD/$file"; fi
fi
if [ $LK = 1 ]; then echo "옵션 안내: $PROG -h"; else echo "Options/help: $PROG -h"; fi
