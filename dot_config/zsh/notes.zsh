# ── Obsidian / Notes ────────────────────────────────────────
export NOTES_DIR="${NOTES_DIR:-$HOME/40_Notes}"
export NOTES_INBOX="$NOTES_DIR/00 Inbox"

# vsync : 볼트를 지금 즉시 커밋+push (수동 백업). 대화형 셸이라 TCC 제약 없음.
alias vsync="$HOME/.local/bin/obsidian-vault-sync.sh"

# gpub : 볼트 공개노트(publish:true) → Astro 블로그 빌드 + Cloudflare 배포 (한 방)
export BLOG_DIR="${BLOG_DIR:-$HOME/src/github.com/ggiho/blog}"
alias gpub='(cd "$BLOG_DIR" && npm run publish:site && npm run deploy)'

# n [제목...] : 새 노트를 00 Inbox에 만들고 nvim으로 편집
n() {
  local title slug file
  title="$*"; [[ -z "$title" ]] && vared -p "제목: " title
  [[ -z "$title" ]] && return
  slug=$(printf '%s' "$title" | tr '[:upper:]' '[:lower:]' \
        | sed 's/[^a-z0-9가-힣]/-/g; s/-\{2,\}/-/g; s/^-//; s/-$//')
  file="$NOTES_INBOX/$(date +%Y-%m-%d)-${slug}.md"
  [[ -f "$file" ]] || printf -- '---\ntitle: %s\ncreated: %s\ntags: []\n---\n\n# %s\n\n' \
      "$title" "$(date '+%Y-%m-%d %H:%M')" "$title" > "$file"
  nvim "$file"
}

# nc [메모...] : 편집기 없이 오늘 데일리 노트에 타임스탬프로 append (초고속 캡처)
nc() {
  local file="$NOTES_INBOX/$(date +%Y-%m-%d).md" line="$*"
  [[ -f "$file" ]] || printf -- '# %s\n\n' "$(date +%Y-%m-%d)" > "$file"
  [[ -z "$line" ]] && vared -p "메모: " line
  [[ -z "$line" ]] && return
  printf -- '- %s  %s\n' "$(date +%H:%M)" "$line" >> "$file"
  echo "✓ 추가됨 → ${file:t}"
}
# nt : 오늘 메모(일일로그) 바로 열기 (nc로 쌓은 메모 확인·편집)
nt() {
  local f="$NOTES_INBOX/$(date +%Y-%m-%d).md"
  [[ -f "$f" ]] || printf -- '# %s\n\n' "$(date +%Y-%m-%d)" > "$f"
  nvim "$f"
}
# nb : 새 블로그 글 (50_Blog에 발행 준비된 frontmatter로 생성 후 nvim). gpub로 발행.
nb() {
  local title slug file
  title="$*"; [[ -z "$title" ]] && vared -p "블로그 제목: " title
  [[ -z "$title" ]] && return
  slug=$(printf '%s' "$title" | tr '[:upper:]' '[:lower:]' \
        | sed 's/[^a-z0-9]/-/g; s/-\{2,\}/-/g; s/^-//; s/-$//')
  [[ -z "$slug" ]] && slug="post-$(date +%Y%m%d)"   # 한글 제목이면 slug 직접 수정
  file="$NOTES_DIR/50_Blog/${slug}.md"
  mkdir -p "$NOTES_DIR/50_Blog"
  [[ -f "$file" ]] || printf -- '---\ntitle: %s\ndescription: \ntags: []\npublishDate: %s\npublish: true\nslug: %s\n---\n\n' \
      "$title" "$(date +%Y-%m-%d)" "$slug" > "$file"
  nvim "$file"
}
# mv -n can report success even when it skips an existing destination.
__note_move() {
  local src="$1" dest="$2/${1:t}"
  if [[ -e "$dest" || -L "$dest" ]]; then
    print -u2 -r -- "같은 이름의 파일이 있어 이동하지 않았습니다: $dest"
    return 1
  fi
  command mv -n -- "$src" "$dest" || return 1
  [[ ! -e "$src" && ! -L "$src" ]]
}

__note_trash() {
  if ! command trash "$1"; then
    print -u2 -r -- "휴지통 이동 실패: $1"
    return 1
  fi
  print -r -- "→ 휴지통으로 이동: ${1:t}"
}

# npub : 지금 보는(또는 지정) 볼트 노트를 블로그로 승격 — 50_Blog로 이동 + publish:true 보강
npub() {
  local f="$1"; [[ -z "$f" ]] && { echo "사용법: npub <노트경로>"; return 1; }
  [[ -f "$f" ]] || { echo "파일 없음: $f"; return 1; }
  mkdir -p "$NOTES_DIR/50_Blog" || return 1
  __note_move "$f" "$NOTES_DIR/50_Blog" || return 1
  f="$NOTES_DIR/50_Blog/${f:t}"
  grep -q '^publish:' "$f" || sed -i '' '1a\
publish: true
' "$f" || return 1
  echo "✓ 블로그로 승격 → 50_Blog/${f:t}  (slug/description 확인 후 gpub)"
}
# ndel : 발행된 블로그 글 삭제 — 볼트 50_Blog에서 제거 후 gpub하면 사이트에서도 사라짐
ndel() {
  local slug="${1%.md}"
  [[ -z "$slug" ]] && { echo "사용법: ndel <slug>   (예: ndel my-post)"; return 1; }
  local blog="$NOTES_DIR/50_Blog"
  local f="$blog/${slug}.md"
  [[ ${f:A} == "${blog:A}/"* ]] || { print -u2 '블로그 폴더 외부입니다.'; return 1; }
  [[ -f "$f" ]] || { echo "없음: 50_Blog/${slug}.md  (nf로 파일명 확인)"; return 1; }
  __note_trash "$f"
}
# ns <시리즈> : 한 주제(책 등)를 시리즈로 묶어 챕터를 순번대로 쌓는다. 블로그에서 시리즈로 수집됨.
#   50_Blog/<시리즈>/NN 소제목.md 를 series/seriesOrder/publish:true 로 생성. gpub로 발행.
ns() {
  local topic="$*"; [[ -z "$topic" ]] && vared -p "시리즈(책 제목): " topic
  [[ -z "$topic" ]] && return
  local dir="$NOTES_DIR/50_Blog/$topic"
  mkdir -p "$dir"
  # 다음 순번 = 기존 챕터의 최대 seriesOrder + 1
  local last=0 o _f
  for _f in "$dir"/*.md(N); do
    o=$(awk -F': *' '/^seriesOrder:/{print $2; exit}' "$_f")
    [[ "$o" == <-> ]] && (( o > last )) && last=$o
  done
  local n=$(( last + 1 )) nn; nn=$(printf '%02d' "$n")
  local sub; vared -p "소제목 (${nn}장): " sub
  [[ -z "$sub" ]] && return
  local slug; slug=$(printf '%s' "$topic $nn $sub" | tr '[:upper:]' '[:lower:]' \
        | sed 's/[^a-z0-9가-힣]/-/g; s/-\{2,\}/-/g; s/^-//; s/-$//')
  [[ -z "$slug" ]] && slug="series-$(date +%Y%m%d%H%M%S)"
  local file="$dir/$nn $sub.md"
  [[ -f "$file" ]] || printf -- '---\ntitle: "%s"\ndescription: ""\ntags: []\nseries: "%s"\nseriesOrder: %d\npublishDate: %s\npublish: true\nslug: %s\n---\n\n# %s\n\n' \
      "$sub" "$topic" "$n" "$(date +%Y-%m-%d)" "$slug" "$sub" > "$file"
  nvim "$file"
}

# ── Zettelkasten 흐름 (ZazenCodes 방식 응용) ──────────────────────────
# or : 00 Inbox 노트를 하나씩 리뷰 → 보관(Fleeting)/삭제/편집
zk_review() {
  local inbox="$NOTES_DIR/00 Inbox" keep="$NOTES_DIR/40 Zettelkasten/41 Fleeting Notes"
  mkdir -p "$keep" || return 1
  local files=("$inbox"/*.md(N))
  (( ${#files} == 0 )) && { echo "Inbox가 비어있다"; return; }
  local f a
  for f in $files; do
    clear
    echo "── ${f:t} ──   [k]보관  [d]삭제  [o]편집  [s]건너뜀  [q]종료"
    echo "────────────────────────────────────────────"
    bat -p --color=always --line-range=:40 "$f" 2>/dev/null || sed -n '1,40p' "$f"
    echo "────────────────────────────────────────────"
    read -k 1 "a?선택> " || return 1
    echo
    case "$a" in
      k) __note_move "$f" "$keep" && echo "→ 보관 (41 Fleeting Notes)" ;;
      d) __note_trash "$f" ;;
      o) nvim "$f" ;;
      q) break ;;
      *) ;;  # s/기타 = 건너뜀
    esac
  done
  echo "리뷰 끝."
}
alias or='zk_review'

# og : frontmatter 첫 태그 기준으로 노트를 Permanent Notes/<tag>/ 로 자동 정리
og() {
  local src="${1:-$NOTES_DIR/40 Zettelkasten/41 Fleeting Notes}"
  local base="$NOTES_DIR/40 Zettelkasten/43 Permanent Notes"
  local f tag
  for f in "$src"/*.md(N); do
    tag=$(awk '
      /^tags:/{ if($0 ~ /\[/){ l=$0; sub(/.*\[/,"",l); sub(/\].*/,"",l); split(l,a,","); t=a[1]; gsub(/[" ]/,"",t); print t; exit } inb=1; next }
      inb && /^[[:space:]]*-[[:space:]]/{ t=$0; sub(/^[[:space:]]*-[[:space:]]*/,"",t); gsub(/["]/,"",t); print t; exit }
      inb{ exit }' "$f")
    if [[ -z "$tag" ]]; then echo "태그 없음, 건너뜀: ${f:t}"; continue; fi
    local dest="$base/$tag"
    if [[ ${dest:A} != "${base:A}/"* ]]; then
      print -u2 -r -- "보관 폴더 밖의 태그는 건너뜁니다: $tag"
      continue
    fi
    mkdir -p "$dest" || continue
    __note_move "$f" "$dest" && echo "→ 43 Permanent/$tag/  (${f:t})"
  done
}

# oh : 주제 허브(MOC) 노트 생성/열기 (노트 간 연결의 중심)
oh() {
  local title="$*"; [[ -z "$title" ]] && vared -p "허브 주제: " title
  [[ -z "$title" ]] && return
  local dir="$NOTES_DIR/40 Zettelkasten/44 MOCs" f
  mkdir -p "$dir"; f="$dir/${title}.md"
  [[ -f "$f" ]] || printf -- '---\ntitle: %s\ntype: MOC\ntags: [moc]\n---\n\n# %s (MOC)\n\n## 관련 노트\n\n- \n' "$title" "$title" > "$f"
  nvim "$f"
}

# nh : 노트/블로그/제텔카스텐 명령 치트시트 (헷갈리면 nh)
nh() {
  print -P "%F{cyan}── 노트 & 블로그 명령 ──────────────────────────%f"
  print -P "%F{yellow}[캡처]%f"
  print    "  n  <제목>    새 노트 (00 Inbox)"
  print    "  nc <메모>    오늘 일일로그에 한 줄 추가"
  print    "  nt           오늘 메모(일일로그) 열기"
  print -P "%F{yellow}[탐색]%f"
  print    "  nf           노트 찾아 열기 (fzf 미리보기)"
  print    "  ng <키워드>  내용 검색해서 그 줄로 열기"
  print    "  ob           Obsidian 앱 열기"
  print -P "%F{yellow}[Zettelkasten]  캡처→리뷰→정리→연결%f"
  print    "  or           Inbox 리뷰 → k보관 / d삭제 / o편집 / q종료"
  print    "  og           보관 노트를 태그별 폴더로 자동 정리"
  print    "  oh <주제>    허브(MOC) 노트 생성/열기 → [[링크]]로 연결"
  print -P "%F{yellow}[블로그]%f"
  print    "  nb <제목>    새 블로그 글 (50_Blog, 발행 준비 상태)"
  print    "  ns <시리즈>  책 등 주제를 챕터별로 쌓기 (블로그 시리즈로 수집)"
  print    "  npub <경로>  기존 노트를 블로그로 승격"
  print    "  ndel <slug>  발행 글 삭제 (→ gpub)"
  print    "  gpub         블로그 변환+빌드+배포 (한 방)"
  print -P "%F{yellow}[백업]%f"
  print    "  vsync        볼트 즉시 커밋+push"
  print -P "%F{cyan}────────────────────────────────  (헷갈리면 nh)%f"
}

# nf : 볼트 전체에서 파일명으로 찾아 열기 (fzf + bat 미리보기)
nf() {
  local f; f=$(cd "$NOTES_DIR" && rg --files -g '*.md' \
    | fzf --prompt="note> " --height=80% --reverse \
          --preview 'bat -p --color=always '"$NOTES_DIR"'/{}' --preview-window=right:60%)
  [[ -n "$f" ]] && nvim "$NOTES_DIR/$f"
}

# ng [검색어] : 노트 내용 전문검색 → 매칭 줄에서 바로 열기 (ripgrep + fzf)
ng() {
  local m; m=$(cd "$NOTES_DIR" && rg --line-number --no-heading --color=always --smart-case "${*:-}" -g '*.md' \
    | fzf --ansi --prompt="grep> " --height=80% --reverse -d: \
          --preview 'bat -p --color=always --highlight-line {2} '"$NOTES_DIR"'/{1}' \
          --preview-window='right:60%:+{2}-/2')
  [[ -z "$m" ]] && return
  local f="${m%%:*}" l="${m#*:}"; l="${l%%:*}"   # file:line:text → file, line
  nvim "+${l}" "$NOTES_DIR/$f"
}
