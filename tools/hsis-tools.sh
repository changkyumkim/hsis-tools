#!/usr/bin/env bash
# hsis-tools - shows which tools this package contains and what changed recently
#   hsis-tools              tools + the latest changes
#   hsis-tools changelog    every change
#   -e English, -k Korean (default: English on a local console, Korean over SSH)
set -u
D=${HSIS_SHARE:-/usr/share/hsis-tools}
LK=1; case "${TERM:-dumb}" in linux|vt100|vt102|vt220|dumb) LK=0 ;; esac
ALL=0
for a in "$@"; do
  case $a in
    -e) LK=0 ;; -k) LK=1 ;; changelog|-a|--all) ALL=1 ;;
    -h|--help|-help) sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  esac
done
ver=$(cat "$D/VERSION" 2>/dev/null || echo "?")
[ -r "$D/TOOLS" ] || { echo "hsis-tools: $D/TOOLS not found (package not installed correctly?)"; exit 1; }
if [ $LK = 1 ]; then
  echo "hsis-tools $ver - Supermicro GPU 서버 엔지니어용 도구 모음"; echo; echo "[들어 있는 도구]"
  awk -F' *[|] *' '{printf "  %-8s %-7s 실행: %s\n      %s\n", $1, $2, $3, $5}' "$D/TOOLS"
  echo; if [ $ALL = 1 ]; then echo "[변경 내역 전체]"; else echo "[최근 변경]"; fi
else
  echo "hsis-tools $ver - tools for Supermicro GPU server engineers"; echo; echo "[Tools]"
  awk -F' *[|] *' '{printf "  %-8s %-7s run: %s\n      %s\n", $1, $2, $3, $4}' "$D/TOOLS"
  echo; if [ $ALL = 1 ]; then echo "[All changes]"; else echo "[Recent changes]"; fi
fi
awk -F' *[|] *' -v c="$([ $LK = 1 ] && echo 4 || echo 3)" -v n="$([ $ALL = 1 ] && echo 9999 || echo 3)" \
  'NR <= n {printf "  %-6s (%s)  %s\n", $1, $2, $c}' "$D/CHANGELOG" 2>/dev/null
echo
if [ $LK = 1 ]; then
  echo "전체 변경 내역: hsis-tools changelog"
  echo "새 버전 받기  : sudo apt update && sudo apt install hsis-tools"
else
  echo "All changes : hsis-tools changelog"
  echo "Update      : sudo apt update && sudo apt install hsis-tools"
fi
