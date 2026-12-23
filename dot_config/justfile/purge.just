# 운영 SQL 레시피. j purge 또는 j chunk로 실행한다.
#   j               레시피 고르기 (fzf)
#   j purge         SQL 실행 : 환경 → 파일 → 표/문장 → 모드 를 차례로 고른다
#     실행기 형식 파일 ("[0] 척추" 절) → pii-runner/purge-spine.sh 로 표 단위 (PK 하한으로 끊어 지움 · 원장 · 배치마다 진행률)
#     그 밖의 파일                    → ~/.config/just/sqlstmt.py 로 문장 단위 (한 트랜잭션 또는 배치별 COMMIT)
#   j chunk "DELETE …" [env mode batch sleep lockwait]   쿼리를 인자로 받아 쪼개 지운다 (아래 chunk 레시피)
#   인자로 건너뛰기 :
#     just -f ~/.config/justfile/purge.just purge prod purge-v2/batch1.sql SCHEMA.TABLE dry 300000
#     just -f ~/.config/justfile/purge.just purge reader audit/restore.sql all dry
#
# 이 PC 에만 두는 값 (공개 저장소에 올리지 않는다) :
#   ~/.config/mysql/hosts       접속 목록. PROD 이름 항목은 TEST 후보에서 빠지고 TEST 호스트 가드에도 쓰인다.
#                               TEST 로 고르면 안 되는 PROD 엔드포인트 정규식은 같은 파일의 '# purge-guard: 정규식' 주석 줄 (한 줄에 하나,
#                               다른 도구는 주석을 건너뛴다). 그 줄이 하나도 없으면 TEST 선택을 거부한다
#   JUST_PURGE_OPS_DIR          operations 폴더 (기본 : ~/20_Work/*/operations 중 첫 번째)
#   JUST_PURGE_USER             DB 계정 (기본 : 로그인 이름)

ops    := env("JUST_PURGE_OPS_DIR", `for d in "$HOME"/20_Work/*/operations; do [ -d "$d" ] && { echo "$d"; break; }; done; :`)
runner := ops / "pii-runner"
stmt   := env("HOME") / ".config/just/sqlstmt.py"
prog   := env("HOME") / ".config/just/progress.py"
# 기록 파일 폴더 — 바꾸려면 JUST_PURGE_LOG_DIR (예 : export JUST_PURGE_LOG_DIR=~/purge-logs)
logdir := env("JUST_PURGE_LOG_DIR", ops / "logs/just-purge")

# 레시피 고르기
default:
    @just --justfile {{ justfile() }} --choose

#   just chunk "DELETE FROM S.T WHERE …"                         환경 고르기 → dry (건수 · 첫 배치 문장 · 실행 계획)
#   just chunk "DELETE FROM S.T WHERE …" prod dry 10000 0.2 5    env mode batch sleep(초) lockwait(초)
#   just chunk "DELETE FROM S.T WHERE …" prod execute            확인 문구(PROD) → 실행
# 쿼리는 $LOGDIR/<시각>-chunk.sql 로 남고, 실행은 purge 의 문장 모드(PROD 확인 · 기록 파일)를 그대로 쓴다.
# NOW() · CURDATE() 는 시작 때 서버 시각으로 고정 · 락 대기 / 데드락은 같은 배치를 다시 시도 · LIMIT / ORDER BY / 여러 표 DELETE 는 거부.
# 어떤 UPDATE · DELETE 든 PK 범위로 쪼개 배치마다 커밋 — 쿼리를 인자로 (서브쿼리 · JOIN · 복합 PK · PK 없음도 된다)
chunk $query env="" mode="dry" batch="10000" sleep="0.2" lockwait="5":
    #!/usr/bin/env bash
    set -euo pipefail
    [[ -n "${query//[[:space:]]/}" ]] || { echo "✗ 쿼리가 비었다" >&2; exit 1; }
    dir="{{ logdir }}"; dir="${dir/#\~/$HOME}"; mkdir -p "$dir"
    f="$dir/$(date +%Y%m%d_%H%M%S)-chunk.sql"
    printf '%s;\n' "$(sed -E 's/[[:space:]]*;[[:space:]]*$//' <<<"$query")" > "$f"
    PURGE_SLEEP="{{ sleep }}" PURGE_LOCK_WAIT="{{ lockwait }}" just --justfile "{{ justfile() }}" purge "{{ env }}" "$f" all "{{ mode }}" "{{ batch }}"

# SQL 실행 — env: prod | reader | test:HOST[:PORT[:USER]] | none · file: operations 기준 경로 · pick: 표(S.T,…)/문장 번호(1,3,…) | all · mode: list | dry | count | execute · batch: 실행기 한 번에 지울 행 (기본 300000) · 문장 모드는 none(한 트랜잭션) | N(PK 범위로 N행씩 · 배치마다 커밋)
purge env="" file="" pick="" mode="" batch="":
    #!/usr/bin/env bash
    set -euo pipefail
    OPS="{{ ops }}"; RUNNER="{{ runner }}"; STMT="{{ stmt }}"; PROG="{{ prog }}"; LOGDIR="{{ logdir }}"
    ENV_="{{ env }}"; FILE="{{ file }}"; SEL="{{ pick }}"; MODE="{{ mode }}"; BATCH="{{ batch }}"
    SLOG=""
    DEFAULT_USER="${JUST_PURGE_USER:-$(id -un)}"
    die(){ echo "✗ $*" >&2; [[ -n "$SLOG" ]] && echo "✗ $*" >> "$SLOG"; exit 1; }
    L(){ printf '%s\n' "$*"; [[ -n "$SLOG" ]] && printf '%s\n' "$*" >> "$SLOG"; return 0; }   # 화면 + 기록 파일
    # 기록 파일 — list 를 뺀 모든 실행. $LOGDIR/<날짜_시각>-<환경>-<모드>.log (비밀번호는 남기지 않는다)
    startlog(){ [[ "$MODE" == list ]] && return 0
      LOGDIR="${LOGDIR/#\~/$HOME}"; mkdir -p "$LOGDIR" || die "기록 폴더를 만들 수 없다 : $LOGDIR"
      SLOG="$LOGDIR/$(date +%Y%m%d_%H%M%S)-${ENV_%%:*}-$MODE.log"
      { echo "# just purge 기록 — $(date '+%F %T %Z') · $(whoami)@$(hostname -s)"
        echo "# 환경 $ENV_  (계정 ${PURGE_USER:-})"
        echo "# 파일 $FILE  sha256 $(shasum -a 256 "$FILE" | cut -d' ' -f1)"
        echo "# 고른 것 $SEL · 모드 $MODE · 배치 ${BATCH:-기본}"; } >> "$SLOG"; }
    pick(){ local p="$1"; shift; fzf --height=50% --reverse --no-sort --prompt="$p > " "$@" || die "취소"; }
    [[ -d "$OPS" ]] || die "operations 폴더를 찾지 못했다 : '${OPS}' (JUST_PURGE_OPS_DIR 로 지정)"
    cd "$RUNNER"

    # ── 1. 환경 ────────────────────────────────────────────────────────────
    if [[ -z "$ENV_" ]]; then
      L=$'prod\tPROD writer (점프호스트 터널 13307)\nreader\tPROD reader — 문장 모드 dry 전용 (터널 23306)\nnone\t접속 없음 (목록만)'
      # ~/.config/mysql/hosts 의 MySQL 항목 중 PROD 이름 · 로컬 터널(127.0.0.1) 은 TEST 후보에서 뺀다
      while IFS=: read -r name host port user typ _; do
        [[ -z "$name" || "$name" == \#* || "$typ" == pg* || "$name" =~ PROD || "$host" == 127.0.0.1 ]] && continue
        L+=$'\n'"test:$host:${port:-3306}:${user}"$'\t'"TEST — $name"
      done < "$HOME/.config/mysql/hosts"
      # 실행기 시험용 TEST 클러스터 (pii-runner/tests/lib.sh)
      th=$(sed -n 's/^T_HOST=//p' "$RUNNER/tests/lib.sh"); tu=$(sed -n 's/^T_USER=//p' "$RUNNER/tests/lib.sh")
      [[ -n "$th" ]] && L+=$'\n'"test:$th:3306:$tu"$'\t'"TEST — ${th%%.*} (실행기 시험 클러스터)"
      L+=$'\n'$'test:\tTEST — 호스트 직접 입력'
      ENV_=$(printf '%s\n' "$L" | pick "환경" --delimiter=$'\t' --with-nth=2 | cut -f1)
      if [[ "$ENV_" == "test:" ]]; then read -r -p "TEST 호스트[:포트[:계정]] : " h </dev/tty; ENV_="test:$h"; fi
    fi
    CONN=(); case "$ENV_" in
      prod|reader) export PURGE_USER="$DEFAULT_USER"; [[ "$ENV_" == prod ]] && CONN=(--writer) ;;
      none)   ;;
      test:?*) IFS=: read -r _ th tp tu <<<"$ENV_"
              # PROD 엔드포인트 · 로컬 터널만 막는다 (TEST 클러스터 이름에도 prod 가 들어 있다). 서버 SID 는 실행기 · sqlstmt 가 다시 본다
              # PROD 엔드포인트 패턴은 공개 저장소에 둘 수 없어 이 PC 의 ~/.config/mysql/hosts 안 '# purge-guard: 정규식' 주석 줄에서 읽는다
              # (줄이 하나도 없거나 정규식이 깨졌으면 거부). PROD 이름 항목으로 등록된 호스트는 그것대로 아래에서 막는다
              [[ -n "$th" ]] || die "TEST 호스트가 비었다"
              [[ "$th" =~ ^127\.|^localhost$ ]] && die "TEST 로 고른 호스트가 PROD 다 ($th)"
              source "$HOME/.local/lib/db-hosts.sh" || die "db-hosts.sh 를 읽지 못했다"
              [[ -r "$DB_HOSTS_FILE" ]] || die "mysql/hosts 가 없다 : $DB_HOSTS_FILE"
              npat=0
              while IFS= read -r pat; do
                [[ -z "${pat//[[:space:]]/}" ]] && continue
                npat=$((npat+1))
                rc=0; [[ "$th" =~ $pat ]] || rc=$?
                (( rc == 0 )) && die "TEST 로 고른 호스트가 PROD 다 ($th)"
                (( rc == 2 )) && die "mysql/hosts 의 purge-guard 정규식이 잘못됐다 : $pat"
              done < <(/usr/bin/sed -nE 's/^[[:space:]]*#[[:space:]]*purge-guard:[[:space:]]*(.*[^[:space:]])[[:space:]]*$/\1/p' "$DB_HOSTS_FILE")
              (( npat > 0 )) || die "mysql/hosts 에 '# purge-guard: 정규식' 줄이 하나도 없다 — 없으면 TEST 를 고를 수 없다"
              # PROD 이름이 붙은 항목(대소문자 구분 부분 일치 · 공용 db_is_prod 의 단어 일치 중 하나)의 호스트도 막는다
              while IFS=: read -r gname ghost _; do
                if [[ "$th" == "$ghost" ]] && { [[ "$gname" =~ PROD ]] || db_is_prod "$gname"; }; then die "TEST 로 고른 호스트가 PROD 다 ($th = $gname)"; fi
              done < <(db_hosts_entries)
              export PURGE_HOST="$th" PURGE_PORT="${tp:-3306}" PURGE_USER="${tu:-$DEFAULT_USER}" ;;
      *) die "환경은 prod | reader | test:HOST[:PORT[:USER]] | none" ;;
    esac
    load_password() {
      PURGE_PASS=$(security find-generic-password -s mysql-db-connect -a "$PURGE_USER" -w) || die "키체인에 $PURGE_USER 비밀번호가 없습니다."
      export PURGE_PASS
    }

    # ── 2. 파일 — operations 아래 .sql 전부, 최근에 고친 것부터 ([실행기] [문장] [읽기] [DDL] [루틴]) ──
    if [[ -z "$FILE" ]]; then
      FILE=$(python3 "$STMT" scan "$OPS" | awk -F'\t' -v env="$ENV_" 'env=="reader" && $2 ~ /실행기/ {next} {printf "%s\t%s  [%s] %s  (쓰기 %s)\n",$1,$4,$2,$1,$3}' \
             | pick "파일" --delimiter=$'\t' --with-nth=2 --preview "grep -nE '^-- [0-9]+\\. |^ *(UPDATE|DELETE|INSERT)' $OPS/{1} | cut -c1-150" | cut -f1)
    fi
    [[ "$FILE" == /* ]] || FILE="$OPS/$FILE"
    [[ -f "$FILE" ]] || die "파일이 없다 : $FILE"
    SHA=$(shasum -a 256 "$FILE" | cut -c1-16)
    KIND=statement; grep -q '\[0\] 척추' "$FILE" && KIND=executor
    OLDV=""; [[ "$FILE" =~ \.v[0-9]+\.sql$ ]] && OLDV="${FILE%.v[0-9]*.sql}.sql"   # 옛 판 — 요약 · 확인에서 한 번 더 알린다
    confirm(){ local want=DELETE; [[ "$ENV_" == prod ]] && want=PROD
      if [[ -n "$OLDV" ]]; then
        read -r -p "⚠ 옛 판 파일이다 (새 판 : ${OLDV#$OPS/}). 그래도 옛 판으로 돌리려면 '옛 판' 입력 : " ov </dev/tty
        [[ -n "$SLOG" ]] && echo "옛 판 확인 입력 : $ov" >> "$SLOG"
        [[ "$ov" == "옛 판" ]] || die "옛 판 확인이 다르다 — 중단 (새 판 ${OLDV#$OPS/} 을 고른다)"
      fi
      read -r -p "실제로 바꾼다. 계속하려면 '$want' 입력 : " ok </dev/tty; [[ -n "$SLOG" ]] && echo "확인 문구 입력 : $ok" >> "$SLOG"
      [[ "$ok" == "$want" ]] || die "확인 문구가 다르다 — 중단"; }

    if [[ $KIND == executor ]]; then
      # ══ 실행기 형식 — 표 단위 ═══════════════════════════════════════════════
      [[ "$ENV_" == reader ]] && die "실행기는 reader 에 붙지 않는다 — 단계 확인은 none 의 list, 대상 수는 prod 의 count"
      export PURGE_SQL="$FILE"
      PLAN=$(PURGE_HOST= PURGE_USER= PURGE_PASS= ./purge-spine.sh --plan) || die "실행기가 파일을 읽지 못했다"
      N=$(grep -c . <<<"$PLAN")
      if [[ -z "$SEL" ]]; then
        SEL=$( { awk -F'\t' '{printf "%s\t%2s. %s  (%s)\n",$2,$1,$2,$3}' <<<"$PLAN"; printf 'all\t파일 전체 (%s단계, 파일 순서대로)\n' "$N"; } \
               | pick "Table (Tab 다중 선택)" --multi --delimiter=$'\t' --with-nth=2 | cut -f1 | paste -sd, -)
      fi
      [[ ",$SEL," != *",all,"* || "$SEL" == all ]] || die "전체와 개별 항목은 함께 선택할 수 없습니다."
      if [[ "$SEL" == all ]]; then STEPS="$PLAN"
      else
        STEPS=$(awk -F'\t' -v want=",$SEL," 'index(want, "," $2 ",") > 0' <<<"$PLAN")   # 고른 순서와 상관없이 파일 순서
        for t in ${SEL//,/ }; do awk -F'\t' -v t="$t" '$2 == t {f=1} END {exit !f}' <<<"$PLAN" || die "파일에 없는 표 : $t"; done
      fi
      [[ -n "$STEPS" ]] || die "고른 표가 없다"
      if [[ -z "$MODE" ]]; then
        if [[ "$ENV_" == none ]]; then MODE=list
        else MODE=$(printf 'dry\tdry-run — 판정 · 첫 배치 문장만 (삭제 안 함)\ncount\tcount — 대상 건수만 (삭제 안 함)\nlist\t단계 목록만\nexecute\t★실제 삭제\n' \
                    | pick "모드" --delimiter=$'\t' --with-nth=2 | cut -f1); fi
      fi
      [[ "$ENV_" == none && "$MODE" != list ]] && die "접속 없음은 list 만 된다"
      case "$MODE" in list|dry|count|execute) ;; *) die "모드는 list, dry, count, execute 중 하나여야 합니다." ;; esac
      # 배치(청크) 크기 — 실행기 --batch. TEST 실측 : 10만 862행/s · 30만 2521행/s(최적) · 50만 2475행/s
      if [[ "$MODE" == dry || "$MODE" == execute ]]; then
        if [[ -z "$BATCH" ]]; then
          BATCH=$(printf '300000\t300,000 — 기본 · 실측 최적\n100000\t100,000\n50000\t50,000 — 바쁜 시간 · 잠금 짧게\n10000\t10,000 — 아주 조심스럽게\ncustom\t직접 입력\n' \
                  | pick "배치 크기" --delimiter=$'\t' --with-nth=2 | cut -f1)
          [[ "$BATCH" == custom ]] && read -r -p "배치 크기 (1000~1000000) : " BATCH </dev/tty
        fi
        [[ "$BATCH" =~ ^[0-9]+$ ]] && (( BATCH >= 1000 && BATCH <= 1000000 )) || die "배치 크기는 1000~1000000 사이 정수 ($BATCH)"
        CONN+=(--batch "$BATCH")
      fi
      startlog
      L "────────────────────────────────────────────────────────────"
      L " [실행기] 환경 : $ENV_   파일 : ${FILE#$OPS/}  (sha256 $SHA)   모드 : $MODE${BATCH:+   배치 : $(printf "%'d" "$BATCH")행}"
      [[ -n "$OLDV" ]] && L " ⚠ 옛 판 파일 — 새 판은 ${OLDV#$OPS/}"
      L "$(awk -F'\t' '{printf "   %2s. %-55s %s\n",$1,$2,$3}' <<<"$STEPS")"
      L "────────────────────────────────────────────────────────────"
      [[ "$MODE" == list ]] && exit 0
      load_password
      [[ "$MODE" == execute ]] && confirm
      while IFS=$'\t' read -r n tb pl; do
        L ""; L "▶ $n. $tb ($pl) — $MODE"
        MARK=$(mktemp); ELOG=""
        export PURGE_EXPECT_MODE="$pl"
        case "$MODE" in
          dry)   ./purge-spine.sh "${CONN[@]}" --table "$tb" </dev/null ;;   # 입력을 막는다 — ssh 터널이 남은 단계 목록을 먹지 않게
          count) ./purge-spine.sh "${CONN[@]}" --count --table "$tb" </dev/null ;;
          execute)
            # 실행기는 프로세스 그룹 리더여야 실행한다 (비상 정지 그룹 SIGKILL 이 mysql 자식까지 닿게) → 새 그룹으로 띄운다
            perl -e 'setpgrp(0,0) or die "setpgrp: $!\n"; exec @ARGV or die "exec: $!\n"' -- ./purge-spine.sh "${CONN[@]}" --execute --table "$tb" </dev/null &
            PG=$!
            caffeinate -i -w "$PG" &   # 실행기가 끝날 때까지 잠자기 방지
            L "   실행기 pid/pgid $PG — 비상 정지 : kill -9 -$PG   (Ctrl-C 로는 멈추지 않는다)"
            # 진행률 — 실행기 로그를 옆에서 따라 읽는다 (실행기 출력은 건드리지 않으므로 이게 죽어도 실행기는 그대로)
            if [[ "$ENV_" == prod ]]; then PH=127.0.0.1; PP=13307; else PH="$PURGE_HOST"; PP="$PURGE_PORT"; fi
            MYSQL_PWD="$PURGE_PASS" python3 "$PROG" --pid "$PG" --dir "$RUNNER" --host "$PH" --port "$PP" --user "$PURGE_USER" --log "$SLOG" &
            PRG=$!
            trap 'echo; echo "   ★실행기는 계속 돈다. 멈추려면 : kill -9 -'"$PG"'"' INT
            rc=0; wait "$PG" || rc=$?
            while kill -0 "$PG" 2>/dev/null; do rc=0; wait "$PG" || rc=$?; done   # INT 로 wait 가 풀려도 끝까지 기다린다
            trap - INT
            wait "$PRG" 2>/dev/null || true   # 진행률은 실행기가 끝나면 0.5초 안에 끝난다
            ELOG=$(/bin/ls "$RUNNER"/spine-*-"$PG".log 2>/dev/null | head -1)
            [[ -n "$ELOG" ]] && { L "   실행기 로그 : $ELOG"; { echo "## ── 실행기 로그 $ELOG ──"; cat "$ELOG"; echo "## ── 끝 ──"; } >> "$SLOG"; }
            (( rc == 0 )) || die "$tb 실행기 종료 코드 $rc — 다음 표로 가지 않는다" ;;
          *) die "모드는 list | dry | count | execute" ;;
        esac
        if [[ "$MODE" != execute ]]; then   # dry · count : 이 단계에서 새로 생긴 실행기 로그를 덧붙인다
          ELOG=$(find "$RUNNER" -maxdepth 1 -name 'spine-*.log' -newer "$MARK" | head -1)
          [[ -n "$ELOG" ]] && { L "   실행기 로그 : $ELOG"; { echo "## ── 실행기 로그 $ELOG ──"; cat "$ELOG"; echo "## ── 끝 ──"; } >> "$SLOG"; }
        fi
        rm -f "$MARK"
      done <<<"$STEPS"
      L ""; L "✓ 끝 — $MODE · $(grep -c . <<<"$STEPS")단계"; [[ -n "$SLOG" ]] && echo "   기록 : $SLOG"
      exit 0
    fi

    # ══ 문장 모드 — UPDATE · DELETE · INSERT (+ SELECT) 를 골라 한 트랜잭션 ══════════════
    LIST=$(python3 "$STMT" list "$FILE")
    if [[ -z "$SEL" ]]; then
      SEL=$( { awk -F'\t' '$2 != "SET" && $2 != "OTHER" {printf "%s\t%3s. %-7s %-42s 줄%-4s %s\n",$1,$1,$2,$3,$4,$5}' <<<"$LIST"; printf 'all\t★ SQL 전체 (SET은 항상 포함)\n'; } \
             | pick "SQL (Tab 다중 선택)" --multi --delimiter=$'\t' --with-nth=2 | cut -f1 | paste -sd, -)
    fi
    [[ ",$SEL," != *",all,"* || "$SEL" == all ]] || die "전체와 개별 항목은 함께 선택할 수 없습니다."
    if [[ -z "$MODE" ]]; then
      if [[ "$ENV_" == none ]]; then MODE=list
      elif [[ "$ENV_" == reader ]]; then MODE=dry
      else MODE=$(printf 'dry\tDry run · 대상 건수와 실행 계획 확인\nlist\t문장 목록만\nexecute\tExecute · 다음 단계에서 트랜잭션 또는 배치 커밋 선택\n' \
                  | pick "모드" --delimiter=$'\t' --with-nth=2 | cut -f1); fi
    fi
    case "$MODE" in list|dry|execute) ;; *) die "문장 모드는 list | dry | execute" ;; esac
    [[ "$ENV_" == none && "$MODE" != list ]] && die "접속 없음은 list 만 된다"
    [[ "$ENV_" == reader && "$MODE" == execute ]] && die "reader 에서는 execute 하지 않는다"
    # 배치 — 없음 : 한 트랜잭션(끝에 COMMIT/ROLLBACK, 5만 행까지) · N : 한 표짜리 UPDATE · DELETE 를 PK 범위로 N행씩, 배치마다 커밋
    if [[ "$MODE" == dry || "$MODE" == execute ]]; then
      if [[ -z "$BATCH" ]]; then
        single="한 트랜잭션 · 마지막에 COMMIT 또는 ROLLBACK 선택 (최대 5만 행)"
        per_batch="배치마다 COMMIT"
        if [[ "$MODE" == dry ]]; then
          single="배치 없이 검사"
          per_batch="배치 계획만 확인"
        fi
        BATCH=$(printf 'none\t%s\n10000\t10,000 · %s\n50000\t50,000 · %s\n100000\t100,000 · %s\ncustom\t직접 입력\n' \
                  "$single" "$per_batch" "$per_batch" "$per_batch" \
                | pick "Batch" --delimiter=$'\t' --with-nth=2 | cut -f1)
        [[ "$BATCH" == custom ]] && read -r -p "배치 크기 (1000~1000000) : " BATCH </dev/tty
      fi
      [[ "$BATCH" == none ]] && BATCH=0
      [[ "$BATCH" =~ ^[0-9]+$ ]] && (( BATCH == 0 || (BATCH >= 1000 && BATCH <= 1000000) )) || die "배치는 none(0) 또는 1000~1000000 사이 정수 ($BATCH)"
    fi
    BLABEL="한 트랜잭션 · 마지막에 COMMIT 또는 ROLLBACK 선택"; [[ "${BATCH:-0}" != 0 ]] && BLABEL="$(printf "%'d" "$BATCH")행씩 · 배치마다 커밋 (되돌릴 수 없음)${PURGE_SLEEP:+ · 배치 사이 ${PURGE_SLEEP}초}${PURGE_LOCK_WAIT:+ · 락 대기 ${PURGE_LOCK_WAIT}초}"
    if [[ "$MODE" == dry ]]; then BLABEL="검사만 · 변경 없음 (batch=${BATCH:-0})"; fi
    if [[ "$MODE" == list ]]; then BLABEL="목록만"; fi
    startlog
    L "────────────────────────────────────────────────────────────"
    L " [문장] 환경 : $ENV_   파일 : ${FILE#$OPS/}  (sha256 $SHA)   모드 : $MODE   선택한 SQL : $SEL   배치 : $BLABEL"
    [[ -n "$OLDV" ]] && L " ⚠ 옛 판 파일 — 새 판은 ${OLDV#$OPS/}"
    if [[ "$SEL" == all ]]; then L "$(awk -F'\t' '$2 != "OTHER" {printf "   %3s. %-7s %-42s %s\n",$1,$2,$3,substr($5,1,70)}' <<<"$LIST")"
    else L "$(awk -F'\t' -v want=",$SEL," '$2 == "SET" || index(want, "," $1 ",") > 0 {printf "   %3s. %-7s %-42s %s\n",$1,$2,$3,substr($5,1,70)}' <<<"$LIST")"; fi
    L "────────────────────────────────────────────────────────────"
    [[ "$MODE" == list ]] && exit 0
    load_password
    case "$ENV_" in
      prod)   ./tun-writer.sh >/dev/null || die "writer 터널을 열지 못했다"; H=127.0.0.1; P=13307; EXP=prod ;;
      reader) "$OPS/purge-v2/measure/tun-reader.sh" || die "reader 터널을 열지 못했다"; H=127.0.0.1; P=23306; EXP=reader ;;
      test:*) H="$PURGE_HOST"; P="$PURGE_PORT"; EXP=test ;;
    esac
    [[ "$MODE" == execute ]] && confirm
    MYSQL_PWD="$PURGE_PASS" python3 "$STMT" run --expect "$EXP" --host "$H" --port "$P" --user "$PURGE_USER" --mode "$MODE" --ids "$SEL" --batch "${BATCH:-0}" --sleep "${PURGE_SLEEP:-0}" --lock-wait "${PURGE_LOCK_WAIT:-10}" --log "$SLOG" "$FILE"
    [[ -n "$SLOG" ]] && echo "   기록 : $SLOG"
