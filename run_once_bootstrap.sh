#!/bin/bash
set -e

# Brewfile로 패키지 설치
if [ -f "$HOME/.config/brew/Brewfile" ]; then
  echo "Installing packages from Brewfile..."
  # 새 Homebrew 는 공식이 아닌 tap 의 formula 를 신뢰 등록 없이는 로드하지 않는다
  # ("Refusing to load formula ... from untrusted tap"). formula 를 실제로 받는 서드파티 tap
  # 3곳(macism / terraform / ut)만 신뢰한다. 아직 tap 하기 전이어도 등록된다.
  brew trust --tap laishulu/homebrew hashicorp/tap ksdme/tap ||
    echo "  [WARN] brew trust 실패 -- macism, terraform, ut 가 설치되지 않을 수 있습니다"
  # set -e 라서 가드가 없으면 패키지 하나가 실패할 때 스크립트가 여기서 죽고
  # TPM·kanata·Dock 설정이 전부 건너뛰어진다. 실패는 경고로 남기고 계속 간다.
  brew bundle install --file="$HOME/.config/brew/Brewfile" ||
    echo "  [WARN] Brewfile 설치 일부 실패 -- 위 로그에서 실패한 패키지를 확인하세요"
fi

# pgcli / mycli: PyPI 본이 아니라 로컬 포크의 editable 설치다.
#   pgcli  feature/atuin-history                   (atuin 백엔드 히스토리 + Up-arrow 피커)
#   mycli  feature/table-aliases-and-paste-hygiene (\t·\d·\dn·\list 별칭, paste hygiene)
# justfile 의 PGQ_PYTHON 이 pgcli 툴 venv 의 인터프리터를 직접 가리키므로
# (psql 이 없어 psycopg 를 쓴다) redshift-* 레시피가 이 설치에 의존한다.
#
# --with 로 얹는 것들:
#   mycli[all]              \llm / \ai 와 dataframe 변환. 빼면 조용히 사라진다.
#   psycopg, psycopg-binary justfile 의 redshift-* 레시피가 이 인터프리터를 쓴다.
#                           3.3.5 미만은 Redshift 의 client_encoding 'UNICODE' 를 못 읽어
#                           첫 쿼리에서 실패한다 (pgcli pyproject 도 >=3.3.5).
#   catppuccin[pygments]    myclirc/pgcli config 의 syntax_style = catppuccin-mocha
#                           가 실제로 동작하려면 필요하다. 없으면 pygments 가 이름을
#                           못 찾고 경고 없이 native 로 폴백해서, 테마가 반쯤만
#                           적용된 상태가 된다.
#
# 두 repo 는 public 이라 인증 없이 clone 된다. 그래도 실패하면(네트워크 등)
# 경고만 남기고 부트스트랩은 계속 진행한다 -- PyPI 본을 대신 깔지는 않는다.
# 그러면 패치가 없는 채로 조용히 동작해서 더 헷갈린다.
# 체크아웃은 주제별로 분류하지 않고 origin 을 그대로 미러링한다
# ($SRC_ROOT/<호스트>/<org>/<repo>). 분류 판단이 없으니 같은 이름의 포크와
# 업스트림(ggiho/pgcli vs dbcli/pgcli)이 충돌 없이 공존하고, 회사별 경로가
# 공용 설정에 들어갈 일도 없다. SRC_ROOT 는 DOTFILES_SRC_ROOT 로 덮어쓸 수 있다.
SRC_ROOT="${DOTFILES_SRC_ROOT:-$HOME/src}"
if command -v uv &>/dev/null; then
  # 설치 직후 `$tool --version` 워밍업은 PATH 로 도구를 찾는다. apply 도중에는 ~/.local/bin 이
  # PATH 에 없어서 그대로 두면 워밍업이 항상 127 로 실패하고 uv 도 PATH 경고를 낸다.
  if uv_bin="$(uv tool dir --bin 2>/dev/null)" && [ -n "$uv_bin" ]; then export PATH="$uv_bin:$PATH"; fi
  # 4번째 인자부터는 uv tool install 로 그대로 넘어간다 (--with 등).
  # --python 3.14: mycli 의존 sqlglotc 의 미리 빌드된 wheel 은 3.14 까지만 있다. 안 정하면 uv 가
  # brew 의 python@3.15 를 골라 소스 빌드(mypyc, 수 분)로 가다 실패한다. 새 Python 의 wheel 이 나오면 올린다.
  install_editable_tool() {
    local tool=$1 repo=$2 branch=$3
    shift 3
    # https://github.com/ggiho/pgcli.git  와  git@github.com:ggiho/pgcli.git
    # 둘 다 github.com/ggiho/pgcli 로 정규화한다.
    local slug=${repo#*://} dir
    slug=${slug#*@}     # scp 형식의 user@ 와 https 의 자격증명 제거
    slug=${slug/://}    # 첫 ':' 를 '/' 로 (github.com:ggiho -> github.com/ggiho)
    slug=${slug%.git}
    dir="$SRC_ROOT/$slug"
    if [ ! -d "$dir" ]; then
      echo "Cloning $tool ($branch)..."
      mkdir -p "$(dirname "$dir")"
      if ! git clone --branch "$branch" "$repo" "$dir"; then
        echo "  [WARN] $tool clone 실패 -- 네트워크나 repo 상태를 확인하세요."
        echo "         건너뜀. 수동: git clone -b $branch $repo $dir"
        echo "               그 뒤: uv tool install --editable $dir --compile-bytecode --python 3.14 $*"
        return 0
      fi
    fi
    echo "Installing $tool (editable from $dir)..."
    if uv tool install --editable "$dir" --force --compile-bytecode --python 3.14 "$@"; then
      # 첫 DB 접속 전에 Python/native 모듈을 초기화한다. DB 연결은 하지 않는다.
      "$tool" --version >/dev/null 2>&1 ||
        echo "  [WARN] $tool 초기화 실패 -- 설치 상태를 확인하세요"
    else
      echo "  [WARN] $tool editable 설치 실패 -- 수동으로 확인하세요"
    fi
  }

  install_editable_tool pgcli https://github.com/ggiho/pgcli.git feature/atuin-history \
    --with "psycopg>=3.3.5" --with "psycopg-binary>=3.3.5" --with "catppuccin[pygments]"
  install_editable_tool mycli https://github.com/ggiho/mycli.git feature/table-aliases-and-paste-hygiene \
    --with "mycli[all]" --with "catppuccin[pygments]"
fi

# TPM (Tmux Plugin Manager)
if [ ! -d "$HOME/.config/tmux/.tmux/plugins/tpm" ]; then
  echo "Installing TPM..."
  git clone https://github.com/tmux-plugins/tpm ~/.config/tmux/.tmux/plugins/tpm
fi

_tpm_install=~/.config/tmux/.tmux/plugins/tpm/bin/install_plugins
if [ -x "$_tpm_install" ]; then
  echo "Installing tmux plugins..."
  "$_tpm_install" || echo "  [WARN] tmux 플러그인 설치 실패 -- 건너뜀"
else
  echo "  [WARN] TPM 이 없어 tmux 플러그인 설치를 건너뜀"
fi
unset _tpm_install

# kanata launchd 설치는 여기가 아니라 apply 맨 끝(run_once_after_zz-kanata-launchd.sh)에서 한다.
# VHID 시스템 확장 승인을 기다리며 블로킹하기 때문에 중간에 두면 뒤 스크립트가 전부 막힌다.

# Dock 구성
# `dockutil --remove all` 은 기존 Dock 배치를 되돌릴 수 없게 지운다. 예전에는
# dockutil 이 work-only Brewfile 에만 있어서 다른 머신에서 우연히 건너뛰어졌는데,
# Brewfile 게이팅을 없앤 뒤로는 어디서나 설치된다. 그래서 명시적 opt-in 으로 바꾼다.
#   원할 때: DOTFILES_SETUP_DOCK=1 chezmoi apply
if [ "${DOTFILES_SETUP_DOCK:-0}" = "1" ] && command -v dockutil &>/dev/null; then
  echo "Configuring Dock..."
  dockutil --remove all --no-restart

  # 설치된 앱만 넣는다. 없는 경로를 --add 하면 Dock 에 물음표 아이콘이 남고,
  # 이 목록은 머신마다 설치 구성이 다른데도 모든 머신이 공유한다.
  # 나열 순서가 Dock 순서가 된다.
  for app in \
    "/System/Applications/Apps.app" \
    "/System/Applications/System Settings.app" \
    "/Applications/Google Chrome.app" \
    "/Applications/Slack.app" \
    "/Applications/WezTerm.app" \
    "/Applications/DataGrip.app" \
    "/Applications/Obsidian.app" \
    "/System/Applications/Notes.app" \
    "/System/Applications/Utilities/Activity Monitor.app" \
    "/Applications/NoSQL Workbench.app"
  do
    [ -d "$app" ] && dockutil --add "$app" --no-restart
  done

  dockutil --add ~/Downloads --section others --view fan --display folder

  killall Dock 2>/dev/null || true
fi
