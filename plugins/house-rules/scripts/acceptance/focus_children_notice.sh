#!/usr/bin/env bash
# 독립 시험: 상위 폴더에서 세션을 열었을 때 바로 아래 폴더들의 목표 목록을 알린다.
# 판정 근거: _lib.sh 머리의 동작 목록 1~6, 구현 쪽이 넘긴 주의 사항, skills/focus/SKILL.md "자리".
# 돌리기: 플러그인 폴더에서 bash scripts/acceptance/focus_children_notice.sh
source "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

# ---------------------------------------------------------------
# A. 기본: 세션 폴더(저장소 아님)에 목록이 없고, 아래 폴더 둘에 목록이 있다 (계획 1, 2)
A="$TROOT/a/ws"
mklist "$A/alpha/FOCUS.local.md" 로그인화면 -
mklist "$A/bravo/FOCUS.local.md"
mkdir -p "$A/charlie"
run_hook "$(winpath "$A")"
base_ok A
check A1 "계획 1: 목록이 있는 아래 폴더를 알린다" out_nonempty
check A2 "계획 2: alpha 는 한 줄" one_line_for alpha
check A3 "계획 2: bravo 는 한 줄" one_line_for bravo
check A4 "계획 2: alpha 줄에 목록 경로" line_has alpha "$(list_of "$A/alpha")"
check A5 "계획 2: bravo 줄에 목록 경로" line_has bravo "$(list_of "$A/bravo")"
check A6 "계획 2: alpha 줄에 시작한 일" line_has alpha 로그인화면
check A7 "계획 1: 목록 없는 charlie 는 알리지 않는다" absent charlie
check A8 "계획 2: 시작 안 한 일은 시작한 일로 내지 않는다(bravo 줄에 '안시작한일' 없음)" eval '! line_has bravo 안시작한일'

# A-p. 세션 폴더 경로의 꼴이 달라도 같은 결과 (계획 1. 실제 세션은 Windows 경로를 준다)
for form in posix mixed; do
  case $form in
    posix) p=$A ;;
    mixed) p=$(mixpath "$A") ;;
  esac
  run_hook "$p"
  base_ok "A-$form"
  check "A-$form/1" "계획 1: $form 경로에서도 alpha 를 알린다" one_line_for alpha
  check "A-$form/2" "계획 1: $form 경로에서도 bravo 를 알린다" one_line_for bravo
done
run_hook "$(winpath "$A")\\"
base_ok A-trail
check A-trail/1 "계획 1: 끝에 \\ 붙은 경로에서도 alpha 를 알린다" one_line_for alpha

# ---------------------------------------------------------------
# B. 어디에도 목록이 없으면 아무것도 내지 않는다 (계획 6)
B="$TROOT/b/ws"
mkdir -p "$B/x1" "$B/x2/sub"
run_hook "$(winpath "$B")"
base_ok B
check B1 "계획 6: 목록이 없으면 출력 없음" out_empty
B2="$TROOT/b2/ws"; mkdir -p "$B2"
run_hook "$(winpath "$B2")"
base_ok B2
check B2/1 "계획 6: 빈 폴더에서 출력 없음" out_empty

# ---------------------------------------------------------------
# C. 세션 폴더에 목록이 있으면 그것만 알린다 (계획 5)
C="$TROOT/c/ws"
mklist "$C/FOCUS.local.md" 세션일 -
mklist "$C/alpha/FOCUS.local.md" 하위일 -
run_hook "$(winpath "$C")"
base_ok C
check C1 "계획 5: 세션 폴더의 목록 경로를 알린다" present "$(list_of "$C")"
check C2 "계획 5: 아래 폴더 alpha 는 알리지 않는다" absent alpha
check C3 "계획 5: 아래 폴더의 시작한 일도 내지 않는다" absent 하위일

# ---------------------------------------------------------------
# D. 바로 아래 폴더만 본다 (계획 4)
D="$TROOT/d/ws"
mklist "$D/nolist/grandkid/FOCUS.local.md" 손자일 -
run_hook "$(winpath "$D")"
base_ok D
check D1 "계획 4: 손자 폴더의 목록은 알리지 않는다" absent grandkid
check D2 "계획 4, 6: 볼 목록이 없으므로 출력 없음" out_empty
D3="$TROOT/d3/ws"
mklist "$D3/alpha/FOCUS.local.md"
mklist "$D3/delta/deepdir/FOCUS.local.md" 깊은일 -
run_hook "$(winpath "$D3")"
base_ok D3
check D3/1 "계획 1: 바로 아래 alpha 는 알린다" one_line_for alpha
check D3/2 "계획 4: 더 깊은 deepdir 은 알리지 않는다" absent deepdir
check D3/3 "계획 4: 더 깊은 목록의 시작한 일은 내지 않는다" absent 깊은일

# ---------------------------------------------------------------
# E. 다섯 곳까지 이름, 넘으면 나머지 곳의 수 (계획 3, 주의: 다섯과 여섯)
NAMES="alpha bravo charlie delta echo foxtrot golf"
names_shown() { local n c=0; for n in $NAMES; do [ "$(folder_count "$n")" -ge 1 ] && c=$((c+1)); done; echo $c; }
shown_is() { [ "$(names_shown)" -eq "$1" ]; }

E5="$TROOT/e5/ws"
for n in alpha bravo charlie delta echo; do mklist "$E5/$n/FOCUS.local.md"; done
run_hook "$(winpath "$E5")"
base_ok E5
check E5/1 "계획 3: 다섯 곳이면 다섯 이름 모두" shown_is 5
check E5/2 "계획 3: 다섯 곳이면 묶음 표시 없음" absent "외 "

E6="$TROOT/e6/ws"
for n in alpha bravo charlie delta echo foxtrot; do mklist "$E6/$n/FOCUS.local.md"; done
run_hook "$(winpath "$E6")"
base_ok E6
check E6/1 "계획 3: 여섯 곳이면 이름은 다섯" shown_is 5
check E6/2 "계획 3: 여섯 곳이면 나머지 1곳을 수로 묶는다" present "1곳"

E7="$TROOT/e7/ws"
for n in $NAMES; do mklist "$E7/$n/FOCUS.local.md"; done
mkdir -p "$E7/hotel" "$E7/india" "$E7/juliet"
run_hook "$(winpath "$E7")"
base_ok E7
check E7/1 "계획 3: 일곱 곳(목록 없는 셋 별도)이면 이름은 다섯" shown_is 5
check E7/2 "계획 3: 일곱 곳이면 나머지 2곳 (목록 없는 폴더는 세지 않는다)" present "2곳"

# ---------------------------------------------------------------
# F. 시작한 일이 여럿이어도 폴더마다 한 줄 (계획 2, 주의: 시작한 일 여럿)
F="$TROOT/f/ws"
mklist "$F/multi/FOCUS.local.md" 첫째일 - 둘째일 - 셋째일 - 넷째일 -
mklist "$F/single/FOCUS.local.md" 하나일 -
run_hook "$(winpath "$F")"
base_ok F
check F1 "계획 2: 시작한 일이 넷이어도 multi 는 한 줄" one_line_for multi
check F2 "계획 2: multi 줄에 시작한 일이 하나 이상" eval 'line_has multi 첫째일 || line_has multi 둘째일 || line_has multi 셋째일 || line_has multi 넷째일'
check F3 "계획 2: single 은 한 줄, 시작한 일 포함" line_has single 하나일
check F4 "계획 2: 폴더 줄은 모두 둘" eval '[ "$(folder_line_total)" -eq 2 ]'

# ---------------------------------------------------------------
# G. 폴더 이름: 공백, 한글, 아주 긴 이름 (주의 사항)
G="$TROOT/g/ws"
LONG="long$(printf 'x%.0s' $(seq 1 120))"
mklist "$G/my proj/FOCUS.local.md" 공백일 -
mklist "$G/한글프로젝트/FOCUS.local.md" 한글일 -
mklist "$G/$LONG/FOCUS.local.md" 긴일 -
run_hook "$(winpath "$G")"
base_ok G
check G1 "계획 2: 공백 이름이 그대로 한 줄" one_line_for "my proj"
check G2 "계획 2: 공백 이름 줄에 목록 경로" line_has "my proj" "$(list_of "$G/my proj")"
check G3 "계획 2: 한글 이름이 그대로 한 줄" one_line_for 한글프로젝트
check G4 "계획 2: 한글 이름 줄에 시작한 일" line_has 한글프로젝트 한글일
check G5 "계획 2: 긴 이름이 한 줄" one_line_for "$LONG"
check G6 "계획 2: 긴 이름 줄에 시작한 일" line_has "$LONG" 긴일

# ---------------------------------------------------------------
# H. 목록 파일의 꼴: CRLF, 빈 파일, 항목 없는 파일 (주의 사항)
H="$TROOT/h/ws"
mklist "$H/crlf/FOCUS.local.md" 씨알엘에프일 -
sed -i 's/$/\r/' "$H/crlf/FOCUS.local.md"
run_hook "$(winpath "$H")"
base_ok H
check H1 "계획 2: CRLF 목록도 한 줄로 알린다" one_line_for crlf
check H2 "계획 2: CRLF 목록의 시작한 일" line_has crlf 씨알엘에프일
has_cr && note "H: CRLF 목록을 읽은 알림에 CR 문자가 섞여 나온다"

H2="$TROOT/h2/ws"
mkdir -p "$H2/empty0" "$H2/headeronly"
: > "$H2/empty0/FOCUS.local.md"
printf '# 목표 목록\n\n## 나중\n' > "$H2/headeronly/FOCUS.local.md"
mklist "$H2/normal/FOCUS.local.md"
run_hook "$(winpath "$H2")"
base_ok H2
check H2/1 "계획 1: 같은 세션의 정상 목록 normal 은 알린다" one_line_for normal
note "H2: 빈 파일 폴더 empty0 줄 수=$(folder_count empty0), 항목 없는 파일 폴더 headeronly 줄 수=$(folder_count headeronly)"

# ---------------------------------------------------------------
# I. 시작한 일의 날짜가 2주 넘게 지난 것 (주의 사항: 멈춘 일은 따로 센다)
I="$TROOT/i/ws"
mklist "$I/stale/FOCUS.local.md" 멈춘일 "$OLD_DATE"
mklist "$I/mixed/FOCUS.local.md" 새일 - 묵은일 "$OLD_DATE"
run_hook "$(winpath "$I")"
base_ok I
check I1 "계획 1, 2: 멈춘 일만 있어도 목록이 있으니 한 줄" one_line_for stale
check I2 "계획 2: 새 일과 멈춘 일이 섞이면 새 일이 시작한 일로 나온다" line_has mixed 새일
note "I: stale 줄 = $(folder_lines stale | sed 's/.*FOCUS.local.md//')"
note "I: mixed 줄 = $(folder_lines mixed | sed 's/.*FOCUS.local.md//')"

# ---------------------------------------------------------------
# J. git 저장소의 하위 폴더에서 연 세션 (주의 사항, SKILL.md 자리: 저장소 안이면 저장소 루트)
J="$TROOT/j/repo"
mkrepo "$J"
mklist "$J/FOCUS.local.md" 루트일 -
mklist "$J/sub/kid/FOCUS.local.md" 엉뚱한일 -
run_hook "$(winpath "$J/sub")"
base_ok J
check J1 "계획 5, SKILL 자리: 저장소 루트의 목록을 알린다" present "$(list_of "$J/sub")"
check J2 "SKILL 자리: --path 가 루트 목록을 가리킨다" eval '[ "$(list_of "$J/sub")" = "$(list_of "$J")" ]'
check J3 "계획 5: 아래 폴더 kid 는 알리지 않는다" absent kid
check J4 "계획 5: kid 의 파일 내용은 내지 않는다" absent 엉뚱한일

J5="$TROOT/j5/repo"
mkrepo "$J5"
mklist "$J5/sub/kid/FOCUS.local.md" 엉뚱한일 -
run_hook "$(winpath "$J5/sub")"
base_ok J5
check J5/1 "주의 사항: 저장소 안의 그냥 폴더에 놓인 파일은 그 폴더의 목록이 아니다 -> 출력 없음" out_empty

# ---------------------------------------------------------------
# K. 아래 폴더가 제 git 저장소 (주의 사항)
K="$TROOT/k/ws"
mkrepo "$K/repoA"
mklist "$K/repoA/FOCUS.local.md" 저장소일 -
mkrepo "$K/repoB"
run_hook "$(winpath "$K")"
base_ok K
check K1 "계획 1: 저장소인 repoA 의 목록을 알린다" one_line_for repoA
check K2 "계획 2: repoA 줄에 목록 경로" line_has repoA "$(list_of "$K/repoA")"
check K3 "계획 2: repoA 줄에 시작한 일" line_has repoA 저장소일
check K4 "계획 1: 목록 없는 저장소 repoB 는 알리지 않는다" absent repoB

# K5. 세션 폴더가 저장소(목록 없음)이고 아래 폴더가 그 안의 독립 저장소(목록 있음)
K5="$TROOT/k5/ws"
mkrepo "$K5"
mkrepo "$K5/nested"
mklist "$K5/nested/FOCUS.local.md" 중첩일 -
run_hook "$(winpath "$K5")"
base_ok K5
check K5/1 "SKILL 자리: 중첩 저장소의 --path 는 그 저장소의 목록" eval '[ "$(list_of "$K5/nested")" = "$(mixpath "$K5/nested")/FOCUS.local.md" ]'
check K5/2 "계획 1: 제 저장소인 아래 폴더 nested 의 목록을 알린다" one_line_for nested

# ---------------------------------------------------------------
# L. 세션 폴더가 저장소이고 아래는 그냥 폴더 / 아래 폴더가 다른 저장소의 worktree (주의 사항)
L="$TROOT/l/ws"
mkrepo "$L"
mklist "$L/plain/FOCUS.local.md" 엉뚱한일 -
run_hook "$(winpath "$L")"
base_ok L
check L1 "주의 사항: 저장소 안 그냥 폴더의 파일은 알리지 않는다 -> 출력 없음" out_empty

L2="$TROOT/l2"
mkrepo "$L2/mainrepo"
mkdir -p "$L2/ws"
g -C "$L2/mainrepo" worktree add -q "$L2/ws/wt" -b wtb 2>/dev/null
mklist "$L2/ws/wt/FOCUS.local.md" 엉뚱한일 -
run_hook "$(winpath "$L2/ws")"
base_ok L2
check L2/1 "주의 사항: worktree 폴더에 놓인 파일은 그 폴더의 목록이 아니다 -> 출력 없음" out_empty
check L2/2 "SKILL 자리: worktree 의 --path 는 본 저장소 루트의 목록" eval '[ "$(list_of "$L2/ws/wt")" = "$(list_of "$L2/mainrepo")" ]'

# 관찰만: 본 저장소에 목록이 있을 때 worktree 폴더를 어떻게 알리나 (스펙에 없음)
mklist "$L2/mainrepo/FOCUS.local.md" 본일 -
run_hook "$(winpath "$L2/ws")"
base_ok L2b
note "L2b: 본 저장소(세션 밖)에 목록이 있을 때 worktree 폴더 wt 줄 수=$(folder_count wt), 출력=$(printf '%s' "$OUT" | grep '^- ' | sed 's/^/ /' | tr '\n' '|')"

L3="$TROOT/l3/ws"
mkrepo "$L3/main"
mklist "$L3/main/FOCUS.local.md" 본일 -
g -C "$L3/main" worktree add -q "$L3/main-wt" -b wtb 2>/dev/null
run_hook "$(winpath "$L3")"
base_ok L3
check L3/1 "계획 1: 본 저장소 main 은 알린다" eval '[ "$(printf "%s\n" "$OUT" | grep "^- " | grep -F "/main/FOCUS.local.md" | wc -l)" -ge 1 ]'
note "L3: 같은 세션 폴더 안의 main 과 그 worktree main-wt. 폴더 줄 수=$(folder_line_total), 줄=$(printf '%s' "$OUT" | grep '^- ' | cut -c1-40 | tr '\n' '|')"

# ---------------------------------------------------------------
# M. 세션 폴더 경로의 대소문자가 디스크와 다르다 (주의 사항)
M="$TROOT/m/ws"
mklist "$M/alpha/FOCUS.local.md" 알파일 -
mkrepo "$M/repoA"
mklist "$M/repoA/FOCUS.local.md" 저장소일 -
MW=$(winpath "$M")
MU="${MW%\\ws}\\WS"
run_hook "$MU"
base_ok M
check M1 "계획 1: 대소문자 다른 경로에서도 그냥 폴더 alpha 를 알린다" one_line_for alpha
check M2 "계획 1: 대소문자 다른 경로에서도 저장소 repoA 를 알린다" one_line_for repoA
ML=$(printf '%s' "$MW" | tr 'A-Z' 'a-z')
run_hook "$ML"
base_ok M-lower
check M-lower/1 "계획 1: 소문자 경로에서도 alpha" one_line_for alpha
check M-lower/2 "계획 1: 소문자 경로에서도 repoA" one_line_for repoA

M2="$TROOT/m2/ws"
mkrepo "$M2"
mklist "$M2/plain/FOCUS.local.md" 엉뚱한일 -
M2U="$(winpath "$M2" | sed 's/\\ws$/\\WS/')"
run_hook "$M2U"
base_ok M2
check M2/1 "주의 사항: 대소문자 다른 경로의 저장소 세션에서도 그냥 폴더 파일은 알리지 않는다" out_empty

M3="$TROOT/m3/repo"
mkrepo "$M3"
mklist "$M3/FOCUS.local.md" 루트일 -
mklist "$M3/kid/FOCUS.local.md" 엉뚱한일 -
run_hook "$(winpath "$M3" | sed 's/\\repo$/\\REPO/')"
base_ok M3
check M3/1 "계획 5: 대소문자 다른 경로에서도 세션 저장소의 목록을 알린다" present 루트일
check M3/2 "계획 5: 아래 kid 는 알리지 않는다" absent 엉뚱한일

# ---------------------------------------------------------------
# N. 홈 폴더에서 연 세션 (주의 사항: 홈은 프로젝트로 치지 않는다). 가짜 홈을 쓴다.
N="$TROOT/n/home"
mklist "$N/FOCUS.local.md" 홈일 -
mklist "$N/proj/FOCUS.local.md" 홈아래일 -
NW=$(winpath "$N")
printf '%s' "$DEFAULT_INPUT" | HOME="$N" USERPROFILE="$NW" CLAUDE_PROJECT_DIR="$NW" CLAUDE_PLUGIN_ROOT="$R_DIR" bash "$HOOK" >"$TROOT/.out" 2>"$TROOT/.err"
RC=$?; OUT=$(cat "$TROOT/.out"); ERR=$(cat "$TROOT/.err")
base_ok N
note "N: 가짜 홈에서 연 세션. 출력 줄 수=$(printf '%s' "$OUT" | grep -c .), 홈 목록 언급=$(present 홈일 && echo 있음 || echo 없음), 아래 proj 언급=$(present 홈아래일 && echo 있음 || echo 없음)"

summary
