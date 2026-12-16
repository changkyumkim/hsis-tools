#!/usr/bin/env bash
# build.sh - builds the hsis-tools .deb and a signed apt repository into ./public
#   REPO_URL   address the repo will be served from (set automatically in GitHub Actions)
#   MAINTAINER "Name <email>" written into the package
#   GPG_KEY_ID signing key (default: first secret key).  ALLOW_UNSIGNED=1 only for local tests.
set -euo pipefail
cd "$(dirname "$0")"
PKG=hsis-tools
VER=$(tr -d ' \n' < VERSION)
MAINT=${MAINTAINER:-"HSIS Solution Service Team <hsis-tools@users.noreply.github.com>"}
REPO_URL=${REPO_URL:-https://YOUR-ID.github.io/hsis-tools}
SUITE=stable; COMP=main

rm -rf build public; mkdir -p build public

# 1) package ---------------------------------------------------------------
D=build/${PKG}_${VER}_all
install -Dm755 tools/nvcheck.sh       "$D/usr/bin/nvcheck"
install -Dm644 packaging/nvcheck.1    "$D/usr/share/man/man1/nvcheck.1"
gzip -9n "$D/usr/share/man/man1/nvcheck.1"
install -Dm644 README.md              "$D/usr/share/doc/$PKG/README.md"
mkdir -p "$D/DEBIAN"
cat > "$D/DEBIAN/control" <<CTL
Package: $PKG
Version: $VER
Section: admin
Priority: optional
Architecture: all
Depends: bash, coreutils
Recommends: pciutils, dmidecode, ipmitool
Maintainer: $MAINT
Description: HSIS tools for Supermicro GPU server engineers
 nvcheck - read-only health check of a GPU server: NVIDIA driver,
 Fabric Manager (HGX), CUDA, OFED, GDS, automatic updates, Xid history,
 BMC events and more. It changes nothing on the system.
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
if gpg --list-secret-keys --with-colons 2>/dev/null | grep -q '^sec'; then
  KEY=${GPG_KEY_ID:-$(gpg --list-secret-keys --with-colons | awk -F: '/^sec/{print $5; exit}')}
  G=(gpg --batch --yes --pinentry-mode loopback --passphrase "${GPG_PASSPHRASE:-}" -u "$KEY")
  "${G[@]}" --clearsign -o "dists/$SUITE/InRelease"   "dists/$SUITE/Release"
  "${G[@]}" -abs        -o "dists/$SUITE/Release.gpg" "dists/$SUITE/Release"
  gpg --export "$KEY" > hsis-tools.gpg
  gpg --armor --export "$KEY" > hsis-tools.asc
  echo "signed with key $KEY"
elif [ "${ALLOW_UNSIGNED:-0}" = 1 ]; then echo "WARNING: repository is NOT signed (local test only)"
else echo "ERROR: no GPG secret key found. Add the GPG_PRIVATE_KEY secret (see README)."; exit 1; fi

# 4) install script + landing page -----------------------------------------
cat > install.sh <<INS
#!/bin/sh
# Registers the HSIS tools apt repository and installs hsis-tools. Run as root.
set -e
URL=$REPO_URL
curl -fsSL "\$URL/hsis-tools.gpg" -o /usr/share/keyrings/hsis-tools.gpg
echo "deb [signed-by=/usr/share/keyrings/hsis-tools.gpg] \$URL $SUITE $COMP" > /etc/apt/sources.list.d/hsis-tools.list
# refresh only this repository (other package lists on the server are left untouched)
apt-get update -o Dir::Etc::sourcelist=sources.list.d/hsis-tools.list -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0
apt-get install -y $PKG
echo "done. try: sudo nvcheck    (help: nvcheck -h)"
INS
cat > index.html <<HTML
<!doctype html><html lang="ko"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>HSIS Tools</title>
<style>body{font-family:system-ui,sans-serif;max-width:760px;margin:2rem auto;padding:0 1rem;line-height:1.6}
pre{background:#f3f4f6;padding:.8rem;border-radius:6px;overflow-x:auto}h2{margin-top:2rem}</style>
<h1>HSIS Tools $VER</h1>
<p>Supermicro GPU 서버 엔지니어용 도구 모음입니다. 현재 포함: <b>nvcheck</b> (GPU 서버 점검, 읽기 전용).</p>
<h2>설치 (Ubuntu, 인터넷 되는 서버)</h2>
<pre>curl -fsSL $REPO_URL/install.sh | sudo sh</pre>
<p>이후 업데이트: <code>sudo apt update &amp;&amp; sudo apt install $PKG</code></p>
<h2>직접 등록하려면</h2>
<pre>sudo curl -fsSL $REPO_URL/hsis-tools.gpg -o /usr/share/keyrings/hsis-tools.gpg
echo "deb [signed-by=/usr/share/keyrings/hsis-tools.gpg] $REPO_URL $SUITE $COMP" | sudo tee /etc/apt/sources.list.d/hsis-tools.list
sudo apt update &amp;&amp; sudo apt install $PKG</pre>
<h2>폐쇄망 (파일로 반입)</h2>
<p><a href="${PKG}_latest_all.deb">${PKG}_latest_all.deb</a> 를 받아서 반입 후:</p>
<pre>sudo dpkg -i ${PKG}_latest_all.deb</pre>
<h2>사용</h2>
<pre>sudo nvcheck        # 점검
nvcheck -h          # 옵션 안내</pre>
</html>
HTML
echo "built: public/ ($(find . -type f | wc -l) files), package ${PKG}_${VER}_all.deb, url $REPO_URL"
