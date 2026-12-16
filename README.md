# hsis-tools

Supermicro GPU 서버 엔지니어용 도구 모음 (apt 패키지 + apt 레포).

- `nvcheck` : GPU 서버 점검 (읽기 전용). `sudo nvcheck`, 옵션은 `nvcheck -h`
- `nvfix` : nvcheck에서 나온 간단한 문제 조치(항목마다 물어봄). `sudo nvfix --dry-run`
- `mkbond` : 네트워크 본딩과 다른 인터페이스 IP 설정. `sudo mkbond --dry-run`
- `hsis-tools` : 들어 있는 도구와 변경 내역 보기

## 처음 한 번 설정

1. GitHub에 **공개(Public)** 저장소 `hsis-tools`를 만들고 이 폴더의 파일을 전부 올립니다(`.github` 폴더 포함).
2. 서명 키를 만듭니다. gpg가 있는 리눅스(테스트 서버 등)에서:

       gpg --batch --passphrase '' --quick-gen-key "HSIS Tools <changkyumkim@users.noreply.github.com>" rsa4096 sign never
       gpg --armor --export-secret-keys "HSIS Tools" > hsis-private.asc

3. 저장소 **Settings → Secrets and variables → Actions → New repository secret**
   이름 `GPG_PRIVATE_KEY`, 값은 `hsis-private.asc` 파일 내용 전체.
   등록 후 이 파일은 안전한 곳에 보관하고 서버에서는 지웁니다(키를 잃으면 새 키로 다시 배포해야 함).
4. 저장소 **Settings → Pages → Source** 를 **GitHub Actions** 로 바꿉니다.
5. **Actions** 탭에서 `Publish apt repo` 를 실행(Run workflow)하거나 파일을 한 번 더 push 합니다.

끝나면 `https://changkyumkim.github.io/hsis-tools/` 에 설치 안내 페이지가 열립니다.

## 서버에 설치

    curl -fsSL https://changkyumkim.github.io/hsis-tools/install.sh | sudo sh

폐쇄망은 안내 페이지의 `hsis-tools_latest_all.deb` 를 받아 `sudo dpkg -i` 로 설치합니다.

## 새 버전 내기

1. `tools/` 안의 스크립트를 고칩니다.
2. `VERSION` 숫자를 올립니다(올리지 않으면 서버의 apt가 새 버전으로 인식하지 못함).
3. `packaging/CHANGELOG` 맨 위에 그 버전의 줄을 하나 추가합니다. 형식: `버전 | 날짜 | 영어 설명 | 한글 설명`
   (이 줄이 없으면 배포가 실패합니다. 엔지니어가 `hsis-tools` 명령과 설치 화면에서 보는 내용입니다.)
4. 도구를 새로 추가했다면 `packaging/TOOLS`에 한 줄, `build.sh`에 install 줄을 추가합니다.
5. push 하면 자동으로 다시 배포됩니다. 서버에서는 `sudo apt update && sudo apt install hsis-tools`.

## 로컬에서 빌드만 해 보기

    ALLOW_UNSIGNED=1 ./build.sh     # 결과: public/
