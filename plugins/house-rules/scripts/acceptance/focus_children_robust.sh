#!/usr/bin/env bash
# 독립 시험: 훅은 어떤 경우에도 오류 없이 끝나고 세션을 막지 않는다 (계획 7, 완료 기준).
# 판정: 종료 코드 0, 표준 오류 없음. 일부는 계획 1, 2도 함께 본다.
# 돌리기: 플러그인 폴더에서 bash scripts/acceptance/focus_children_robust.sh
source "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

# 공용 고정물: 목록 있는 아래 폴더 하나
W="$TROOT/w/ws"
mklist "$W/alpha/FOCUS.local.md" 알파일 -
WW=$(winpath "$W")

# ---------------------------------------------------------------
# R1. 표준 입력이 이상하다
i=0
for input in "" "not json" "{}" '{"source":' '{"session_id":"t","source":"resume"}' '{"session_id":"t","source":"clear"}' '{"session_id":"t","source":"compact"}' "$(head -c 20000 /dev/zero | tr '\0' 'a')"; do
  i=$((i+1))
  run_hook "$WW" "$input"
  base_ok "R1.$i"
  check "R1.$i/1" "계획 1: 입력 꼴과 무관하게 alpha 를 알린다" one_line_for alpha
done
# 표준 입력이 아예 닫혀 있다
CLAUDE_PROJECT_DIR="$WW" CLAUDE_PLUGIN_ROOT="$R_DIR" bash "$HOOK" </dev/null >"$TROOT/.out" 2>"$TROOT/.err"
RC=$?; OUT=$(cat "$TROOT/.out"); ERR=$(cat "$TROOT/.err")
base_ok R1.null

# ---------------------------------------------------------------
# R2. 환경 변수가 이상하다
printf '%s' "$DEFAULT_INPUT" | env -u CLAUDE_PROJECT_DIR CLAUDE_PLUGIN_ROOT="$R_DIR" bash -c 'cd "$1" && bash "$2"' _ "$W" "$HOOK" >"$TROOT/.out" 2>"$TROOT/.err"
RC=$?; OUT=$(cat "$TROOT/.out"); ERR=$(cat "$TROOT/.err")
base_ok R2.unset
note "R2.unset: CLAUDE_PROJECT_DIR 없이 세션 폴더에서 실행. alpha 줄 수=$(folder_count alpha)"

run_hook ""
base_ok R2.empty
run_hook "$TROOT/no/such/dir"
base_ok R2.missing
check R2.missing/1 "계획 6: 없는 폴더면 출력 없음" out_empty
: > "$TROOT/afile"
run_hook "$(winpath "$TROOT/afile")"
base_ok R2.file
check R2.file/1 "계획 6: 파일을 세션 폴더로 주면 출력 없음" out_empty

printf '%s' "$DEFAULT_INPUT" | env -u CLAUDE_PLUGIN_ROOT CLAUDE_PROJECT_DIR="$WW" bash "$HOOK" >"$TROOT/.out" 2>"$TROOT/.err"
RC=$?; OUT=$(cat "$TROOT/.out"); ERR=$(cat "$TROOT/.err")
base_ok R2.noroot

# ---------------------------------------------------------------
# R3. 아래 폴더와 목록 파일이 이상하다
X="$TROOT/x/ws"
mklist "$X/alpha/FOCUS.local.md" 알파일 -
mkdir -p "$X/dirlist/FOCUS.local.md"                      # 목록 자리에 폴더
mkdir -p "$X/binary"; head -c 4096 /dev/urandom > "$X/binary/FOCUS.local.md"
mkdir -p "$X/huge"; { printf '# 목표 목록\n\n'; for k in $(seq 1 5000); do printf -- '- [ ] 일%s ← 진행 중 (%s)\n' "$k" "$TODAY"; done; } > "$X/huge/FOCUS.local.md"
mkdir -p "$X/weird"; printf '# 목표 목록\n\n\t- [ ] 탭들여쓰기 ← 진행 중 (날짜아님)\n      - [ ] 고아 ← 진행 중 ()\n- [ ] ← 진행 중 (2026-13-45)\n- [x] 끝난표시\n' > "$X/weird/FOCUS.local.md"
mkdir -p "$X/nolist"
: > "$X/plainfile"                                         # 폴더가 아닌 파일
mkdir -p "$X/brokengit"; printf 'gitdir: C:/no/such/place/.git\n' > "$X/brokengit/.git"; mklist "$X/brokengit/FOCUS.local.md"
mkdir -p "$X/emptygit/.git"; mklist "$X/emptygit/FOCUS.local.md"
run_hook "$(winpath "$X")"
base_ok R3
check R3/1 "계획 1: 이상한 이웃이 있어도 alpha 를 알린다" one_line_for alpha
note "R3: 폴더 줄 = $(printf '%s\n' "$OUT" | grep '^- ' | cut -c1-30 | tr '\n' '|'), 바이트 수=$(wc -c < "$TROOT/.out")"

# ---------------------------------------------------------------
# R4. 셸에 의미 있는 글자가 든 폴더 이름 (주의 사항: 이름이 알림에 그대로 들어간다)
S="$TROOT/s/ws"
for n in "a'quote" 'd$HOME' 'e`id`' 'f;g&h' '-dash'; do
  mklist "$S/$n/FOCUS.local.md" 특수일 -
done
run_hook "$(winpath "$S")"
base_ok R4
for n in "a'quote" 'd$HOME' 'e`id`' 'f;g&h' '-dash'; do
  check "R4/$n" "계획 2: 이름 '$n' 이 그대로 한 줄" one_line_for "$n"
done
S2="$TROOT/s2/ws"
for n in '[br]' 'p%20q' 'semi(1)' '!bang' '#hash'; do
  mklist "$S2/$n/FOCUS.local.md" 특수일 -
done
run_hook "$(winpath "$S2")"
base_ok R4b
for n in '[br]' 'p%20q' 'semi(1)' '!bang' '#hash'; do
  check "R4b/$n" "계획 2: 이름 '$n' 이 그대로 한 줄" one_line_for "$n"
done

# ---------------------------------------------------------------
# R5. 아래 폴더가 아주 많다 (세션을 막지 않는다)
V="$TROOT/v/ws"
for k in $(seq 1 400); do mkdir -p "$V/d$k"; done
for k in 5 50 150 250 350 399; do mklist "$V/d$k/FOCUS.local.md"; done
start=$(date +%s)
run_hook "$(winpath "$V")"
secs=$(( $(date +%s) - start ))
base_ok R5
check R5/1 "계획 3: 목록 여섯 곳이면 나머지 1곳을 수로 묶는다" present "1곳"
check R5/2 "계획 3: 목록 여섯 곳이면 폴더 줄은 다섯" eval '[ "$(folder_line_total)" -eq 5 ]'
note "R5: 아래 폴더 400개(목록 6개)에 걸린 시간 ${secs}초"

V2="$TROOT/v2/ws"
for k in $(seq 1 40); do mkrepo "$V2/r$k"; done
for k in 1 2 3; do mklist "$V2/r$k/FOCUS.local.md"; done
start=$(date +%s)
run_hook "$(winpath "$V2")"
secs=$(( $(date +%s) - start ))
base_ok R5b
note "R5b: 아래 저장소 40개(목록 3개)에 걸린 시간 ${secs}초"

# ---------------------------------------------------------------
# R6. git 이 PATH 에 없다
G="$TROOT/gp/ws"
mkrepo "$G/repoA"
mklist "$G/repoA/FOCUS.local.md" 저장소일 -
mklist "$G/plain/FOCUS.local.md" 그냥일 -
printf '%s' "$DEFAULT_INPUT" | PATH="/usr/bin:/bin" CLAUDE_PROJECT_DIR="$(winpath "$G")" CLAUDE_PLUGIN_ROOT="$R_DIR" /usr/bin/bash "$HOOK" >"$TROOT/.out" 2>"$TROOT/.err"
RC=$?; OUT=$(cat "$TROOT/.out"); ERR=$(cat "$TROOT/.err")
if PATH="/usr/bin:/bin" command -v git >/dev/null 2>&1; then
  note "R6: /usr/bin 에도 git 이 있어 git 없는 경우를 만들지 못했다"
fi
base_ok R6
note "R6: git 없을 때 폴더 줄 = $(printf '%s\n' "$OUT" | grep '^- ' | cut -c1-20 | tr '\n' '|')"

# ---------------------------------------------------------------
# R7. 아래 폴더가 디렉터리 정션(Windows)이다. 대상은 이 시험의 임시 폴더 안.
J="$TROOT/jn"
mklist "$J/target/FOCUS.local.md" 정션일 -
mkdir -p "$J/ws"
mklist "$J/ws/alpha/FOCUS.local.md"
if MSYS2_ARG_CONV_EXCL='*' cmd /c mklink /J "$(winpath "$J/ws/link")" "$(winpath "$J/target")" >/dev/null 2>&1; then
  run_hook "$(winpath "$J/ws")"
  base_ok R7
  check R7/1 "계획 1: 정션 이웃이 있어도 alpha 를 알린다" one_line_for alpha
  note "R7: 정션 폴더 link 줄 수=$(folder_count link)"
  MSYS2_ARG_CONV_EXCL='*' cmd /c rmdir "$(winpath "$J/ws/link")" >/dev/null 2>&1
else
  note "R7: 정션을 만들지 못해 건너뛰었다"
fi

summary
