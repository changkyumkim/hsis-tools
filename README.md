# hsis-tools

Supermicro GPU 서버 엔지니어용 도구 모음 (apt 패키지 + apt 레포).

- `nvcheck` : GPU 서버 점검 (읽기 전용). `sudo nvcheck`, 옵션은 `nvcheck -h`

## 처음 한 번 설정

1. GitHub에 **공개(Public)** 저장소 `hsis-tools`를 만들고 이 폴더의 파일을 전부 올립니다(`.github` 폴더 포함).
2. 서명 키를 만듭니다. gpg가 있는 리눅스(테스트 서버 등)에서:

       gpg --batch --passphrase '' --quick-gen-key "HSIS Tools <본인 이메일>" rsa4096 sign never
       gpg --armor --export-secret-keys "HSIS Tools" > hsis-tools-private.asc

3. 저장소 **Settings → Secrets and variables → Actions → New repository secret**
   이름 `GPG_PRIVATE_KEY`, 값은 `hsis-tools-private.asc` 파일 내용 전체.
   등록 후 이 파일은 안전한 곳에 보관하고 서버에서는 지웁니다(키를 잃으면 새 키로 다시 배포해야 함).
4. 저장소 **Settings → Pages → Source** 를 **GitHub Actions** 로 바꿉니다.
5. **Actions** 탭에서 `Publish apt repo` 를 실행(Run workflow)하거나 파일을 한 번 더 push 합니다.

끝나면 `https://<GitHub ID>.github.io/hsis-tools/` 에 설치 안내 페이지가 열립니다.

## 서버에 설치

    curl -fsSL https://<GitHub ID>.github.io/hsis-tools/install.sh | sudo sh

폐쇄망은 안내 페이지의 `hsis-tools_latest_all.deb` 를 받아 `sudo dpkg -i` 로 설치합니다.

## 새 버전 내기

1. `tools/nvcheck.sh` 를 고칩니다(도구를 추가하려면 `tools/` 에 넣고 `build.sh` 의 install 줄을 추가).
2. `VERSION` 숫자를 올립니다(올리지 않으면 서버의 apt가 새 버전으로 인식하지 못함).
3. push 하면 자동으로 다시 배포됩니다. 서버에서는 `sudo apt update && sudo apt install hsis-tools`.

## 로컬에서 빌드만 해 보기

    ALLOW_UNSIGNED=1 ./build.sh     # 결과: public/
