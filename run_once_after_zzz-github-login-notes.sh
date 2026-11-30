#!/bin/zsh
# chezmoi run_once (apply 맨 마지막): GitHub 로그인(gh auth login) 후 노트 볼트를 받는다.
# ggiho/obsidian-vault 는 비공개 repo 라서 새 PC 에서는 로그인 없이 clone 이 안 되고, git 이
# 자격증명을 물으며 멈춘다. 대화형(브라우저/코드 입력)이라 다른 스크립트가 다 끝난 뒤 마지막에 한다.
# 로그인을 끝내지 않거나 볼트를 못 받으면 실패로 끝나고 chezmoi 가 기록하지 않아 다음 apply 에서
# 다시 시도한다. 실제 로직은 dot_local/bin/executable_notes-bootstrap.sh (수동 재실행 가능, 멱등).
set -e

if ! command -v gh >/dev/null 2>&1; then
  echo "  [WARN] gh 가 없어 노트 볼트를 받을 수 없습니다 (brew bundle 실패?). 설치 후 다시 apply 하세요" >&2
  exit 1
fi

if ! gh auth status --hostname github.com >/dev/null 2>&1; then
  echo "[chezmoi run_once] GitHub 로그인 (노트 볼트가 비공개 repo 라서 필요)…"
  gh auth login --hostname github.com --git-protocol https --web
fi
# git 이 gh 토큰으로 인증하도록 한다 (멱등).
gh auth setup-git --hostname github.com

echo "[chezmoi run_once] 노트 워크플로우 부트스트랩…"
# 인증이 풀려 있어도 git 이 자격증명 프롬프트에서 멈추지 않게 한다.
GIT_TERMINAL_PROMPT=0 "$HOME/.local/bin/notes-bootstrap.sh"

# notes-bootstrap.sh 는 clone 이 실패해도 "완료"로 끝나므로 여기서 확인해 실패로 만든다.
if [[ ! -d "${NOTES_DIR:-$HOME/40_Notes}/.git" ]]; then
  echo "  [WARN] 노트 볼트를 받지 못했습니다. gh auth login 후 다시 apply 하세요" >&2
  exit 1
fi
