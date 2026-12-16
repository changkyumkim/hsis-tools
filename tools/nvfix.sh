#!/usr/bin/env bash
# nvfix - fixes the simple problems that nvcheck reports. It asks before every change.
#   sudo nvfix             show what can be fixed and ask for each item
#   sudo nvfix --dry-run   only show what would be done, change nothing
#   sudo nvfix --yes       apply everything without asking
#   -e English, -k Korean  (default: English on a local console, Korean over SSH)
# Changed files are copied to /var/backups/nvfix/<time>/ first. Log: /var/log/nvfix.log
set -u
export LC_ALL=C
TOOLVER=1.0
R=${NVFIX_ROOT:-}             # test-only path prefix (normally empty)
LK=1; case "${TERM:-dumb}" in linux|vt100|vt102|vt220|dumb) LK=0 ;; esac
DRY=0; YES=0
for a in "$@"; do
  case $a in
    --dry-run) DRY=1 ;; --yes|-y) YES=1 ;; -e) LK=0 ;; -k) LK=1 ;;
    -h|--help|-help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $a (see nvfix -h)"; exit 1 ;;
  esac
done
say()  { if [ $LK = 1 ]; then printf '%s\n' "$1"; else printf '%s\n' "${2:-$1}"; fi; }
have() { command -v "$1" >/dev/null 2>&1; }
osr()  { sed -n "s/^$1=//p" "$R/etc/os-release" 2>/dev/null | head -1 | tr -d '"'; }
[ $DRY = 1 ] || [ "$(id -u)" = 0 ] || { say "root로 실행하세요: sudo nvfix  (미리 보기만: nvfix --dry-run)" "Run as root: sudo nvfix  (preview only: nvfix --dry-run)"; exit 1; }

case " $(osr ID) $(osr ID_LIKE) " in
  *" ubuntu "*|*" debian "*) FAM=deb ;;
  *" rhel "*|*" fedora "*|*" centos "*|*" rocky "*|*" almalinux "*) FAM=rpm ;;
  *) FAM=unknown ;;
esac
KREL=$(uname -r)
TS=$(date +%Y%m%d_%H%M%S); BAK=$R/var/backups/nvfix/$TS; LOG=$R/var/log/nvfix.log
TMPD=$(mktemp -d); trap 'rm -rf "$TMPD"' EXIT
log()    { [ $DRY = 1 ] || printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG" 2>/dev/null; return 0; }
run()    { [ $DRY = 1 ] && return 0; log "run: $*"; "$@"; }
backup() { [ -e "$1" ] || return 0; [ $DRY = 1 ] && return 0
           mkdir -p "$BAK$(dirname "${1#"$R"}")" && cp -a "$1" "$BAK${1#"$R"}"; }
show_diff() { local old=$1; [ -e "$old" ] || old=/dev/null
              diff -u "$old" "$2" | sed -n '3,$p' | grep -E '^[-+@]' | sed 's/^/    /'; }
put_file() { backup "$1"; [ $DRY = 1 ] && return 0
             mkdir -p "$(dirname "$1")" && cp "$2" "$1" && chmod 644 "$1" && log "wrote $1"; }
confirm() { [ $YES = 1 ] && return 0; local a
            if [ $LK = 1 ]; then read -r -p "  적용할까요? [y/N]: " a || return 1; else read -r -p "  Apply? [y/N]: " a || return 1; fi
            [[ $a == [yY]* ]]; }
unit_exists() { systemctl cat "$1" >/dev/null 2>&1; }

# ───────── 1. automatic upgrade ─────────
eff() {   # effective APT::Periodic value
  if [ -n "$R" ]; then cat "$R"/etc/apt/apt.conf.d/* 2>/dev/null | sed -n "s/^ *APT::Periodic::$1 *\"\(.*\)\";.*/\1/p" | tail -1
  else apt-config dump 2>/dev/null | sed -n "s/^APT::Periodic::$1 \"\(.*\)\";/\1/p" | tail -1; fi
}
det_autoupd() {
  if [ "$FAM" = deb ]; then
    AU_UN=$(eff Unattended-Upgrade); AU_UP=$(eff Update-Package-Lists); AU_DL=$(eff Download-Upgradeable-Packages)
    [ "${AU_UN:-0}" != 0 ] || [ "${AU_UP:-0}" != 0 ] || [ "${AU_DL:-0}" != 0 ]
  elif [ "$FAM" = rpm ]; then
    AU_TIMERS=""; local f
    for f in dnf-automatic-install.timer dnf-automatic.timer dnf-automatic-download.timer; do
      [ "$(systemctl is-enabled "$f" 2>/dev/null)" = enabled ] && AU_TIMERS="$AU_TIMERS $f"
    done
    [ -n "$AU_TIMERS" ]
  else return 1; fi
}
show_autoupd() {
  say "자동 업데이트 끄기" "Turn off automatic updates"
  if [ "$FAM" = deb ]; then
    say "  현재: 자동 설치=${AU_UN:-0}, 목록 자동 갱신=${AU_UP:-0}, 자동 다운로드=${AU_DL:-0} (0이 꺼짐)" "  Now: auto install=${AU_UN:-0}, list update=${AU_UP:-0}, auto download=${AU_DL:-0} (0 = off)"
    say "  켜져 있으면 커널이나 드라이버가 저절로 바뀔 수 있습니다. 두 파일을 아래처럼 바꿉니다:" "  If on, the kernel or driver can change by itself. These two files will be changed:"
    printf 'APT::Periodic::Update-Package-Lists "0";\nAPT::Periodic::Download-Upgradeable-Packages "0";\nAPT::Periodic::AutocleanInterval "0";\n' > "$TMPD/10periodic"
    printf 'APT::Periodic::Update-Package-Lists "0";\nAPT::Periodic::Unattended-Upgrade "0";\n' > "$TMPD/20auto-upgrades"
    echo "    /etc/apt/apt.conf.d/10periodic";       show_diff "$R/etc/apt/apt.conf.d/10periodic" "$TMPD/10periodic"
    echo "    /etc/apt/apt.conf.d/20auto-upgrades";  show_diff "$R/etc/apt/apt.conf.d/20auto-upgrades" "$TMPD/20auto-upgrades"
  else
    say "  dnf-automatic 타이머가 켜져 있습니다:$AU_TIMERS" "  dnf-automatic timers are enabled:$AU_TIMERS"
    echo "    \$ systemctl disable --now$AU_TIMERS"
  fi
}
fix_autoupd() {
  if [ "$FAM" = deb ]; then
    put_file "$R/etc/apt/apt.conf.d/10periodic" "$TMPD/10periodic" && put_file "$R/etc/apt/apt.conf.d/20auto-upgrades" "$TMPD/20auto-upgrades" || return 1
    [ $DRY = 1 ] && return 0
    if [ "$(eff Unattended-Upgrade)" = 0 ] && [ "$(eff Update-Package-Lists)" = 0 ]; then return 0; fi
    say "  다른 설정 파일이 값을 다시 켜고 있습니다. 확인: grep -r Periodic /etc/apt/apt.conf.d/" "  Another config file turns it back on. Check: grep -r Periodic /etc/apt/apt.conf.d/"
    return 1
  else
    # shellcheck disable=SC2086
    run systemctl disable --now $AU_TIMERS
  fi
}

# ───────── 2. kernel hold (Ubuntu) ─────────
det_kernelhold() {
  [ "$FAM" = deb ] || return 1
  apt-mark showhold 2>/dev/null | grep -q '^linux-' && return 1
  KH=$(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 2>/dev/null | awk '$1 == "ii" {print $2}' |
       grep -E "^linux-(generic|image-generic|headers-generic)(-hwe-[0-9.]+)?$|^linux-(image|headers|modules|modules-extra)-$KREL$" | tr '\n' ' ')
  [ -n "${KH// /}" ]
}
show_kernelhold() {
  say "커널 고정 (hold)" "Pin the kernel (hold)"
  say "  커널 패키지에 hold가 없어서 누가 apt upgrade를 치면 커널이 올라갑니다. 현재 커널($KREL)로 고정합니다:" "  No kernel package is on hold, so a manual apt upgrade would move the kernel. Pin the running kernel ($KREL):"
  echo "    \$ apt-mark hold $KH"
  say "  (풀 때: apt-mark unhold <패키지>)" "  (to undo: apt-mark unhold <package>)"
}
fix_kernelhold() {
  # shellcheck disable=SC2086
  run apt-mark hold $KH >/dev/null
}

# ───────── 3. Fabric Manager (HGX) ─────────
det_fm() {
  unit_exists nvidia-fabricmanager || return 1
  local nsw=0 fab=""
  have lspci && nsw=$(lspci -n -d 10de: 2>/dev/null | awk '$2 ~ /^0680/' | wc -l)
  have nvidia-smi && fab=$(timeout 20 nvidia-smi -q 2>/dev/null | awk '/^ +Fabric *$/{f=1;next} f && /State/{sub(/.*: */,""); print; f=0}')
  if [ "$nsw" -eq 0 ] && ! grep -qv 'N/A' <<<"${fab:-N/A}"; then return 1; fi      # not an HGX server
  FM_ACT=$(systemctl is-active nvidia-fabricmanager 2>/dev/null); FM_EN=$(systemctl is-enabled nvidia-fabricmanager 2>/dev/null)
  [ "$FM_ACT" != active ] || [ "$FM_EN" = disabled ]
}
show_fm() {
  say "Fabric Manager 서비스 켜기" "Start the Fabric Manager service"
  say "  HGX 서버인데 서비스 상태가 $FM_ACT / $FM_EN 입니다. 시작하고 부팅 때 자동으로 켜지게 합니다:" "  HGX server but the service is $FM_ACT / $FM_EN. Start it and enable it at boot:"
  echo "    \$ systemctl enable --now nvidia-fabricmanager"
}
fix_fm() {
  run systemctl enable --now nvidia-fabricmanager || return 1
  [ $DRY = 1 ] && return 0
  sleep 10
  say "  서비스: $(systemctl is-active nvidia-fabricmanager) / Fabric 상태: $(timeout 20 nvidia-smi -q 2>/dev/null | awk '/^ +Fabric *$/{f=1;next} f && /State/{sub(/.*: */,""); print; f=0}' | sort | uniq -c | awk '{n=$1; $1=""; printf "%s x%s ", substr($0,2), n}')" \
      "  service: $(systemctl is-active nvidia-fabricmanager) / Fabric state: $(timeout 20 nvidia-smi -q 2>/dev/null | awk '/^ +Fabric *$/{f=1;next} f && /State/{sub(/.*: */,""); print; f=0}' | sort | uniq -c | awk '{n=$1; $1=""; printf "%s x%s ", substr($0,2), n}')"
  [ "$(systemctl is-active nvidia-fabricmanager)" = active ]
}

# ───────── 4. nvidia-persistenced ─────────
det_persist() {
  unit_exists nvidia-persistenced || return 1
  PS_ACT=$(systemctl is-active nvidia-persistenced 2>/dev/null); PS_EN=$(systemctl is-enabled nvidia-persistenced 2>/dev/null)
  [ "$PS_ACT" != active ] || [ "$PS_EN" = disabled ]
}
show_persist() {
  say "nvidia-persistenced 서비스 켜기" "Start the nvidia-persistenced service"
  say "  서비스 상태가 $PS_ACT / $PS_EN 입니다 (GPU를 항상 초기화된 상태로 유지하는 서비스):" "  The service is $PS_ACT / $PS_EN (keeps the GPUs initialised):"
  if [ "$PS_EN" = disabled ]; then echo "    \$ systemctl enable --now nvidia-persistenced"; else echo "    \$ systemctl start nvidia-persistenced"; fi
}
fix_persist() {
  if [ "$PS_EN" = disabled ]; then run systemctl enable --now nvidia-persistenced; else run systemctl start nvidia-persistenced; fi
}

# ───────── 5. CUDA PATH in bash.bashrc ─────────
det_cudapath() {
  local d f p valid=0
  RC=$R/etc/bash.bashrc; [ "$FAM" = rpm ] && RC=$R/etc/bashrc
  [ -f "$RC" ] || return 1
  CU_VER=""
  for d in $(ls -d "$R"/usr/local/cuda-* 2>/dev/null | sort -V); do
    [ -d "$d/bin" ] && [ ! -L "$d" ] && CU_VER=${d##*cuda-}        # newest real install
  done
  [ -n "$CU_VER" ] || return 1
  # a PATH entry that points to an existing CUDA bin directory, anywhere it is usually set
  for f in "$RC" "$R"/etc/profile.d/*.sh "$R/etc/environment" "$R/etc/profile"; do
    [ -f "$f" ] || continue
    for p in $(grep -v '^ *#' "$f" | grep -oE '/usr/local/cuda[-0-9.]*/bin' | sort -u); do
      [ -d "$R$p" ] && valid=1
    done
  done
  CU_STALE=""
  for p in $(grep -v '^ *#' "$RC" | grep -oE '/usr/local/cuda-[0-9.]+' | sort -u); do
    [ -d "$R$p" ] || CU_STALE="$CU_STALE $p"
  done
  CU_TYPO=0; grep -v '^ *#' "$RC" | grep -qE 'LD_LIBRARY_PATH=[^#]*:LD_LIBRARY_PATH' && CU_TYPO=1
  CU_ADD=0; [ $valid = 0 ] && CU_ADD=1
  # build the new file
  cp "$RC" "$TMPD/rc"
  for p in $CU_STALE; do sed -i -E "\\|^ *[^#].*$p(/\|:\|\$\| )| s|^|# nvfix: this path does not exist: |" "$TMPD/rc"; done
  [ $CU_TYPO = 1 ] && sed -i -E '/^ *#/! s/(LD_LIBRARY_PATH=[^#]*):LD_LIBRARY_PATH/\1:$LD_LIBRARY_PATH/' "$TMPD/rc"
  if [ $CU_ADD = 1 ] || [ -n "$CU_STALE" ]; then
    if ! grep -v '^ *#' "$TMPD/rc" | grep -q "/usr/local/cuda-$CU_VER/bin"; then
      { echo ""; echo "# CUDA $CU_VER (added by nvfix $(date +%F))"
        echo "export PATH=/usr/local/cuda-$CU_VER/bin:\$PATH"
        echo "export LD_LIBRARY_PATH=/usr/local/cuda-$CU_VER/lib64:\$LD_LIBRARY_PATH"; } >> "$TMPD/rc"
    fi
  fi
  ! cmp -s "$RC" "$TMPD/rc"
}
show_cudapath() {
  say "CUDA 경로(PATH) 설정" "CUDA PATH setting"
  [ $CU_ADD = 1 ] && say "  CUDA $CU_VER 이 설치돼 있는데 PATH 설정이 없어서 nvcc 등이 바로 실행되지 않습니다." "  CUDA $CU_VER is installed but PATH is not set, so nvcc etc. do not run directly."
  [ -n "$CU_STALE" ] && say "  없는 경로를 가리키는 줄이 있습니다:$CU_STALE (주석 처리)" "  Lines point to paths that do not exist:$CU_STALE (will be commented out)"
  [ $CU_TYPO = 1 ] && say "  LD_LIBRARY_PATH 줄 끝에 \$ 가 빠져 있습니다(:LD_LIBRARY_PATH -> :\$LD_LIBRARY_PATH)." "  A LD_LIBRARY_PATH line lacks the \$ (:LD_LIBRARY_PATH -> :\$LD_LIBRARY_PATH)."
  say "  ${RC#"$R"} 를 아래처럼 바꿉니다:" "  ${RC#"$R"} will be changed like this:"
  show_diff "$RC" "$TMPD/rc"
  say "  (새로 로그인하거나 'source ${RC#"$R"}' 해야 적용됩니다)" "  (takes effect at the next login or after 'source ${RC#"$R"}')"
}
fix_cudapath() { put_file "$RC" "$TMPD/rc"; }

# ───────── 6. nouveau ─────────
det_nouveau() {
  have lspci && [ "$(lspci -n -d 10de: 2>/dev/null | awk '$2 ~ /^030[02]/' | wc -l)" -gt 0 ] || [ -n "$R" ] || return 1
  NV_LOADED=0; grep -q '^nouveau ' "$R/proc/modules" 2>/dev/null && NV_LOADED=1
  NV_BL=0; grep -rqs 'blacklist *nouveau' "$R/etc/modprobe.d" "$R/usr/lib/modprobe.d" "$R/lib/modprobe.d" && NV_BL=1
  [ $NV_LOADED = 1 ] || [ $NV_BL = 0 ]
}
show_nouveau() {
  say "nouveau(누보) 차단" "Block nouveau"
  if [ $NV_LOADED = 1 ]; then say "  nouveau 모듈이 지금 로드되어 있습니다. NVIDIA 드라이버가 GPU를 잡지 못하게 됩니다." "  The nouveau module is loaded right now. It keeps the NVIDIA driver from taking the GPUs."
  else say "  nouveau 차단 설정이 없습니다. 지금은 로드되지 않았지만, 드라이버를 지우거나 올리는 도중에 끼어들 수 있습니다." "  nouveau is not blacklisted. It is not loaded now, but it can step in while the driver is removed or updated."; fi
  if [ $NV_BL = 0 ]; then
    printf 'blacklist nouveau\noptions nouveau modeset=0\n' > "$TMPD/bl"
    echo "    /etc/modprobe.d/blacklist-nouveau.conf"; show_diff /dev/null "$TMPD/bl"
  fi
  if [ "$FAM" = rpm ]; then echo "    \$ dracut -f"; else echo "    \$ update-initramfs -u"; fi
  say "  (부팅 이미지를 다시 만듭니다. 1~2분 걸리고, 재부팅해야 적용됩니다)" "  (rebuilds the boot image: takes a minute or two, effective after a reboot)"
}
fix_nouveau() {
  [ $NV_BL = 0 ] && { put_file "$R/etc/modprobe.d/blacklist-nouveau.conf" "$TMPD/bl" || return 1; }
  [ -n "$R" ] && return 0
  if [ "$FAM" = rpm ]; then run dracut -f; else run update-initramfs -u; fi
}

# ───────── main ─────────
say "== nvfix $TOOLVER | $(hostname -s 2>/dev/null || hostname) | $(date '+%F %T') =="
[ $DRY = 1 ] && say "(미리 보기: 아무것도 바꾸지 않습니다)" "(dry-run: nothing will be changed)"
found=()
for id in autoupd kernelhold fm persist cudapath nouveau; do "det_$id" && found+=("$id"); done
if [ ${#found[@]} = 0 ]; then
  say "조치할 항목이 없습니다. (자동 업데이트, 커널 고정, Fabric Manager, persistenced, CUDA 경로, nouveau 모두 정상)" "Nothing to fix. (automatic updates, kernel hold, Fabric Manager, persistenced, CUDA PATH, nouveau are all fine)"
  exit 0
fi
say "조치할 수 있는 항목 ${#found[@]}개를 찾았습니다. 하나씩 보여드리고 물어봅니다." "Found ${#found[@]} item(s) that can be fixed. Each one is shown and asked separately."
n=0; done_n=0; skip_n=0; fail_n=0
for id in "${found[@]}"; do
  n=$((n + 1)); echo; printf '[%s/%s] ' "$n" "${#found[@]}"; "show_$id"
  if [ $DRY = 1 ]; then continue; fi
  if confirm; then
    if "fix_$id"; then done_n=$((done_n + 1)); say "  -> 완료" "  -> done"; log "fixed: $id"
    else fail_n=$((fail_n + 1)); say "  -> 실패 (위 메시지 확인)" "  -> FAILED (see the message above)"; log "FAILED: $id"; fi
  else skip_n=$((skip_n + 1)); say "  -> 건너뜀" "  -> skipped"; fi
done
echo
if [ $DRY = 1 ]; then say "미리 보기 끝. 실제로 적용하려면: sudo nvfix" "Dry-run finished. To apply: sudo nvfix"
else
  say "결과: 적용 ${done_n}건, 건너뜀 ${skip_n}건, 실패 ${fail_n}건" "Result: $done_n applied, $skip_n skipped, $fail_n failed"
  [ -d "$BAK" ] && say "바꾸기 전 파일: $BAK/" "Files before the change: $BAK/"
  say "다시 확인: sudo nvcheck" "Check again: sudo nvcheck"
fi
[ "$fail_n" = 0 ]
