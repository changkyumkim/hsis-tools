#!/usr/bin/env bash
# build.sh - builds the hsis-tools .deb and a signed apt repository into ./public
#   REPO_URL   address the repo will be served from (set automatically in GitHub Actions)
#   MAINTAINER "Name <email>" written into the package
#   GPG_KEY_ID signing key (default: first secret key).  ALLOW_UNSIGNED=1 only for local tests.
set -euo pipefail
cd "$(dirname "$0")"
PKG=hsis-tools
VER=$(tr -d ' \n' < VERSION)
MAINT=${MAINTAINER:-"HSIS Tools <changkyumkim@users.noreply.github.com>"}
REPO_URL=${REPO_URL:-https://changkyumkim.github.io/hsis-tools}
SUITE=stable; COMP=main

rm -rf build public; mkdir -p build public

# signing key (needed first: its public half goes inside the package)
KEY=""
if gpg --list-secret-keys --with-colons 2>/dev/null | grep -q '^sec'; then
  KEY=${GPG_KEY_ID:-$(gpg --list-secret-keys --with-colons | awk -F: '/^sec/{print $5; exit}')}
elif [ "${ALLOW_UNSIGNED:-0}" != 1 ]; then
  echo "ERROR: no GPG secret key found. Add the GPG_PRIVATE_KEY secret (see README)."; exit 1
fi

# 1) package ---------------------------------------------------------------
D=build/${PKG}_${VER}_all
install -Dm755 tools/nvcheck.sh       "$D/usr/bin/nvcheck"
install -Dm755 tools/mkbond.sh        "$D/usr/bin/mkbond"
install -Dm755 tools/nvfix.sh         "$D/usr/bin/nvfix"
install -Dm755 tools/hsis-tools.sh    "$D/usr/bin/hsis-tools"
# tool list (with versions read from the scripts) and change log, shown by the hsis-tools command
mkdir -p "$D/usr/share/$PKG"
echo "$VER" > "$D/usr/share/$PKG/VERSION"
NVV=$(sed -n 's/^TOOLVER=//p' tools/nvcheck.sh | head -1)
MBV=$(sed -n 's/^VERSION="\(.*\)"/\1/p' tools/mkbond.sh | head -1)
grep -v '^#' packaging/TOOLS | grep . | awk -F' *[|] *' -v nv="$NVV" -v mb="$MBV" -v nf="$(sed -n 's/^TOOLVER=//p' tools/nvfix.sh | head -1)" \
  '{v = ($1 == "nvcheck") ? nv : ($1 == "mkbond") ? mb : ($1 == "nvfix") ? nf : "-"; printf "%s | %s | %s | %s | %s\n", $1, v, $2, $3, $4}' > "$D/usr/share/$PKG/TOOLS"
grep -v '^#' packaging/CHANGELOG | grep . > "$D/usr/share/$PKG/CHANGELOG"
head -1 "$D/usr/share/$PKG/CHANGELOG" | grep -q "^$VER " || { echo "ERROR: packaging/CHANGELOG has no entry for version $VER at the top"; exit 1; }
install -Dm644 packaging/nvcheck.1    "$D/usr/share/man/man1/nvcheck.1"
gzip -9n "$D/usr/share/man/man1/nvcheck.1"
install -Dm644 README.md              "$D/usr/share/doc/$PKG/README.md"
mkdir -p "$D/DEBIAN"
if [ -n "$KEY" ]; then
  # the package registers this apt repository by itself on first install (only when the server can reach it)
  mkdir -p "$D/usr/share/keyrings"
  gpg --export "$KEY" > "$D/usr/share/keyrings/$PKG.gpg"
  echo "deb [signed-by=/usr/share/keyrings/$PKG.gpg] $REPO_URL $SUITE $COMP" > "$D/usr/share/$PKG/$PKG.list"
fi
cat > "$D/DEBIAN/postinst" <<'PI'
#!/bin/bash
set -e
PKG=hsis-tools
LIST=/etc/apt/sources.list.d/$PKG.list
TPL=/usr/share/$PKG/$PKG.list
if [ "$1" = configure ] && [ -z "$2" ] && [ -f "$TPL" ] && [ ! -e "$LIST" ]; then
  url=$(awk '{for (i=1;i<=NF;i++) if ($i ~ /^https?:\/\//) {print $i; exit}}' "$TPL")
  hp=${url#*://}; hp=${hp%%/*}; host=${hp%%:*}; port=${hp##*:}
  if [ "$port" = "$hp" ]; then case $url in https*) port=443 ;; *) port=80 ;; esac; fi
  if timeout 5 bash -c "exec 3<>/dev/tcp/$host/$port" 2>/dev/null; then
    cp "$TPL" "$LIST"
    echo "$PKG: apt repository registered. Later updates: sudo apt update && sudo apt install $PKG"
  else
    echo "$PKG: no internet access -> apt repository NOT registered (offline install, this is fine)."
    echo "$PKG: to register it later: sudo cp $TPL $LIST"
  fi
fi
if [ "$1" = configure ] && [ -r /usr/share/$PKG/CHANGELOG ]; then
  echo "$PKG $(cat /usr/share/$PKG/VERSION) installed. Recent changes:"
  head -3 /usr/share/$PKG/CHANGELOG | awk -F' *[|] *' '{printf "  %-6s %s\n", $1, $3}'
  echo "$PKG: list of tools and all changes -> run: hsis-tools"
fi
exit 0
PI
cat > "$D/DEBIAN/postrm" <<'PR'
#!/bin/sh
set -e
case "$1" in remove|purge) rm -f /etc/apt/sources.list.d/hsis-tools.list ;; esac
exit 0
PR
chmod 755 "$D/DEBIAN/postinst" "$D/DEBIAN/postrm"
cat > "$D/DEBIAN/control" <<CTL
Package: $PKG
Version: $VER
Section: admin
Priority: optional
Architecture: all
Depends: bash, coreutils
Recommends: pciutils, dmidecode, ipmitool, iproute2
Maintainer: $MAINT
Description: HSIS tools for Supermicro GPU server engineers
 nvcheck - read-only health check of a GPU server: NVIDIA driver,
 Fabric Manager (HGX), CUDA, OFED, GDS, automatic updates, Xid history,
 BMC events, RAID and disks. It changes nothing on the system.
 .
 mkbond - interactive network bonding setup (netplan on Ubuntu, nmcli on
 RHEL) with backup, dry-run and automatic rollback.
 .
 nvfix - fixes the simple problems nvcheck reports (automatic updates,
 kernel hold, Fabric Manager service, CUDA PATH ...), asking before each change.
 .
 hsis-tools - lists the tools in this package and the recent changes.
CTL
POOL=public/pool/$COMP/h/$PKG; mkdir -p "$POOL"
dpkg-deb --root-owner-group --build "$D" "$POOL/${PKG}_${VER}_all.deb" >/dev/null
cp "$POOL/${PKG}_${VER}_all.deb" "public/${PKG}_latest_all.deb"     # fixed name for offline (dpkg -i) download

# 2) apt index -------------------------------------------------------------
cd public
for a in amd64 arm64 all; do
  mkdir -p "dists/$SUITE/$COMP/binary-$a"
  dpkg-scanpackages --multiversion pool 2>/dev/null > "dists/$SUITE/$COMP/binary-$a/Packages"
  gzip -9nk "dists/$SUITE/$COMP/binary-$a/Packages"
done
{
  echo "Origin: HSIS Tools"; echo "Label: HSIS Tools"; echo "Suite: $SUITE"; echo "Codename: $SUITE"
  echo "Architectures: amd64 arm64 all"; echo "Components: $COMP"
  echo "Description: HSIS tools for Supermicro GPU server engineers"
  echo "Date: $(date -Ru)"
  echo "SHA256:"
  (cd "dists/$SUITE" && for f in "$COMP"/binary-*/Packages*; do
     printf ' %s %s %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "$(stat -c %s "$f")" "$f"; done)
} > "dists/$SUITE/Release"

# 3) sign ------------------------------------------------------------------
if [ -n "$KEY" ]; then
  G=(gpg --batch --yes --pinentry-mode loopback --passphrase "${GPG_PASSPHRASE:-}" -u "$KEY")
  "${G[@]}" --clearsign -o "dists/$SUITE/InRelease"   "dists/$SUITE/Release"
  "${G[@]}" -abs        -o "dists/$SUITE/Release.gpg" "dists/$SUITE/Release"
  gpg --export "$KEY" > hsis-tools.gpg
  gpg --armor --export "$KEY" > hsis-tools.asc
  echo "signed with key $KEY"
else echo "WARNING: repository is NOT signed and the package does not register the repo (local test only)"; fi

# 4) install script + landing page -----------------------------------------
cat > install.sh <<INS
#!/bin/sh
# Registers the HSIS tools apt repository and installs hsis-tools. Run as root.
set -e
URL=$REPO_URL
if command -v curl >/dev/null 2>&1; then curl -fsSL "\$URL/hsis-tools.gpg" -o /usr/share/keyrings/hsis-tools.gpg
else wget -qO /usr/share/keyrings/hsis-tools.gpg "\$URL/hsis-tools.gpg"; fi
echo "deb [signed-by=/usr/share/keyrings/hsis-tools.gpg] \$URL $SUITE $COMP" > /etc/apt/sources.list.d/hsis-tools.list
# refresh only this repository (other package lists on the server are left untouched)
apt-get update -o Dir::Etc::sourcelist=sources.list.d/hsis-tools.list -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0
apt-get install -y $PKG
echo "done. try: sudo nvcheck    (help: nvcheck -h)"
INS
TOOLS_HTML=$(awk -F' *[|] *' '{printf "<li><b>%s</b> %s : %s<br><code>%s</code></li>\n", $1, $2, $5, $3}' "../$D/usr/share/$PKG/TOOLS")
CHANGES_HTML=$(awk -F' *[|] *' '{printf "<li><b>%s</b> (%s) %s</li>\n", $1, $2, $4}' "../$D/usr/share/$PKG/CHANGELOG")
cat > index.html <<HTML
<!doctype html><html lang="ko"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>HSIS Tools</title>
<style>body{font-family:system-ui,sans-serif;max-width:760px;margin:2rem auto;padding:0 1rem;line-height:1.6}
pre{background:#f3f4f6;padding:.8rem;border-radius:6px;overflow-x:auto}h2{margin-top:2rem}</style>
<h1>HSIS Tools $VER</h1>
<p>Supermicro GPU 서버 엔지니어용 도구 모음입니다. 설치 후 <code>hsis-tools</code> 를 치면 같은 목록과 변경 내역을 볼 수 있습니다.</p>
<h2>들어 있는 도구</h2>
<ul>
$TOOLS_HTML
</ul>
<h2>설치 (Ubuntu)</h2>
<p>deb 파일 하나만 설치하면 됩니다. 인터넷이 되는 서버에서는 설치할 때 이 레포가 자동으로 등록됩니다.</p>
<pre>wget $REPO_URL/${PKG}_latest_all.deb
sudo apt install ./${PKG}_latest_all.deb</pre>
<p>이후 새 버전 받기: <code>sudo apt update &amp;&amp; sudo apt install $PKG</code></p>
<h2>폐쇄망</h2>
<p><a href="${PKG}_latest_all.deb">${PKG}_latest_all.deb</a> 를 받아서 반입 후 같은 방법으로 설치합니다. 인터넷이 안 되면 레포는 등록하지 않습니다.</p>
<pre>sudo dpkg -i ${PKG}_latest_all.deb</pre>
<h2>한 줄 설치 (curl)</h2>
<pre>curl -fsSL $REPO_URL/install.sh | sudo sh</pre>
<h2>사용</h2>
<pre>hsis-tools              # 들어 있는 도구와 최근 변경
sudo nvcheck            # 점검
sudo nvfix --dry-run    # 점검에서 나온 간단한 문제 조치: 미리 보기
sudo nvfix              # 하나씩 물어보고 조치
nvcheck -h              # 옵션 안내
sudo mkbond --dry-run   # 본딩: 계획만 보기(아무것도 안 바꿈)
sudo mkbond             # 본딩: 질문에 답하면서 설정
mkbond --help           # 본딩 옵션 안내</pre>
<h2>변경 내역</h2>
<ul>
$CHANGES_HTML
</ul>
</html>
HTML
echo "built: public/ ($(find . -type f | wc -l) files), package ${PKG}_${VER}_all.deb, url $REPO_URL"
