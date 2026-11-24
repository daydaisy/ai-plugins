#!/usr/bin/env bash
# 독립 시험의 공용 도구. 다른 시험 파일이 source 한다. 혼자 돌리면 아무것도 하지 않는다.
# 스펙: skills/focus/SKILL.md, 그리고 아래 동작 목록. 시험 설명의 "계획 N"은 이 목록의 번호다.
#   작업: 상위 폴더에서 세션을 열었을 때 하위 저장소의 목표 목록을 알리기.
#   1. 세션 폴더에 목표 목록이 없고, 바로 아래 폴더 가운데 목표 목록이 있는 곳이 있으면 그 폴더들을 알린다.
#   2. 폴더마다 한 줄로, 폴더 이름과 목록 경로, 시작한 일을 알린다.
#   3. 다섯 곳까지 이름을 알리고, 넘으면 나머지 곳의 수로 묶는다. (다섯은 [임시])
#   4. 바로 아래 폴더만 본다. 더 깊은 곳은 보지 않는다.
#   5. 세션 폴더에 목표 목록이 있으면 그것만 알린다.
#   6. 어디에도 목록이 없으면 아무것도 내지 않는다.
#   7. 훅은 어떤 경우에도 오류 없이 끝나고 세션을 막지 않는다.

ACC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
R_DIR=$(cd "$ACC_DIR/../.." && pwd)
if command -v cygpath >/dev/null 2>&1; then R_DIR=$(cygpath -m "$R_DIR"); fi
HOOK="$R_DIR/scripts/focus_check.sh"

TROOT=$(mktemp -d)
trap 'rm -rf "$TROOT"' EXIT

PASS=0
FAIL=0
FAILS=""
NOTES=""
TODAY=$(date +%F)
OLD_DATE=$(date -d '-30 days' +%F)
DEFAULT_INPUT='{"session_id":"t","source":"startup"}'

g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }

# 저장소 하나를 만들고 빈 커밋 하나를 둔다 (worktree를 붙이려면 커밋이 있어야 한다).
mkrepo() {
  mkdir -p "$1"
  g init -q "$1"
  g -C "$1" commit -q --allow-empty -m init
}

# cygpath 는 Windows 의 Git Bash 에만 있다. 없으면 경로를 그대로 쓴다
winpath() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi; }
mixpath() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }

# mklist <파일> [시작한 일 이름 [날짜]] ...  날짜를 빼면 오늘.
# 인자 둘씩: 이름 날짜. 이름만 주려면 날짜 자리에 "-".
mklist() {
  local f=$1; shift
  mkdir -p "$(dirname "$f")"
  {
    printf '# 목표 목록\n\n'
    printf -- '- [ ] 큰목표 (완료 기준: 끝)\n'
    while [ $# -gt 0 ]; do
      local name=$1 d=${2:--}
      [ "$d" = "-" ] && d=$TODAY
      printf -- '  - [ ] %s ← 진행 중 (%s) (완료 기준: %s 끝)\n' "$name" "$d" "$name"
      shift; [ $# -gt 0 ] && shift
    done
    printf -- '  - [ ] 안시작한일\n'
    printf '\n## 나중\n'
    printf -- '- [ ] 나중일 (%s, 메모)\n' "$TODAY"
  } > "$f"
}

# run_hook <세션 폴더 문자열> [표준 입력]
run_hook() {
  local dir=$1 input=${2-$DEFAULT_INPUT}
  printf '%s' "$input" | CLAUDE_PROJECT_DIR="$dir" CLAUDE_PLUGIN_ROOT="$R_DIR" bash "$HOOK" >"$TROOT/.out" 2>"$TROOT/.err"
  RC=$?
  OUT=$(cat "$TROOT/.out")
  ERR=$(cat "$TROOT/.err")
}

list_of() { bash "$HOOK" --path "$1" 2>/dev/null | sed -n 's/^list=//p'; }

# 판정 도구
rc0() { [ "$RC" -eq 0 ]; }
noerr() { [ -z "$ERR" ]; }
out_empty() { [ -z "$OUT" ]; }
out_nonempty() { [ -n "$OUT" ]; }
present() { printf '%s\n' "$OUT" | grep -qF -- "$1"; }
absent() { ! present "$1"; }
folder_lines() { printf '%s\n' "$OUT" | grep '^- ' | grep -F -- "$1"; }
folder_count() { folder_lines "$1" | wc -l | tr -d ' '; }
one_line_for() { [ "$(folder_count "$1")" -eq 1 ]; }
no_line_for() { [ "$(folder_count "$1")" -eq 0 ]; }
line_has() { folder_lines "$1" | grep -qF -- "$2"; }
folder_line_total() { printf '%s\n' "$OUT" | grep -c '^- '; }
has_cr() { grep -q $'\r' "$TROOT/.out"; }

show() {
  echo "    rc=$RC"
  echo "    stdout:"; printf '%s\n' "$OUT" | sed 's/^/      | /'
  echo "    stderr:"; printf '%s\n' "$ERR" | sed 's/^/      | /'
}

# check <id> <설명(스펙의 어디)> <판정 명령...>
check() {
  local id=$1 desc=$2; shift 2
  if "$@"; then
    PASS=$((PASS+1))
  else
    FAIL=$((FAIL+1))
    FAILS="$FAILS  $id $desc"$'\n'
    echo "FAIL $id: $desc  [$*]"
    show
  fi
}

# 늘 지켜야 할 것: 종료 코드 0, 표준 오류 없음 (계획 7)
base_ok() {
  check "$1/rc" "계획 7: 종료 코드 0" rc0
  check "$1/err" "계획 7: 오류 출력 없음" noerr
}

# hold <id> <설명> <판정 명령...>
# 스펙의 문구가 글자 그대로인지 뜻인지 갈리는 항목. 어긋나면 실패가 아니라 판정 보류로 센다.
HOLD=0
HOLDS=""
hold() {
  local id=$1 desc=$2; shift 2
  if "$@"; then
    PASS=$((PASS+1))
  else
    HOLD=$((HOLD+1))
    HOLDS="$HOLDS  $id $desc"$'\n'
    echo "HOLD $id: $desc  [$*]"
  fi
}

note() {
  NOTES="$NOTES  $1"$'\n'
  echo "NOTE: $1"
}

summary() {
  echo
  echo "== $(basename "$0"): 통과 $PASS / 실패 $FAIL / 판정 보류 $HOLD"
  [ -n "$FAILS" ] && printf '실패한 항목:\n%s' "$FAILS"
  [ -n "$HOLDS" ] && printf '판정 보류:\n%s' "$HOLDS"
  [ -n "$NOTES" ] && printf '관찰 (판정하지 않음):\n%s' "$NOTES"
  [ "$FAIL" -eq 0 ] || return 1
  [ "$HOLD" -eq 0 ] || return 2
  return 0
}
