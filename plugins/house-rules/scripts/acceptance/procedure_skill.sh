#!/usr/bin/env bash
# 독립 시험: 기본 절차를 house-rules:procedure 스킬로 옮기기
#
# 근거는 동작 목록 "기본 절차를 스킬로 옮기기"의 열한 줄과 그 문서의 호출 방법이다(동작 3, 7과 호출 방법을 고친 판).
# 구현 쪽이 넘긴 주의 사항 표의 입력도 시험에 넣었다. 판정은 동작 목록으로만 한다.
# 구현 코드는 보지 않고 썼다. 시험마다 앞의 주석에 동작 목록의 줄 번호, 시험 설계 기법, 노리는 결함을 적었다.
#
# 돌리는 법: 플러그인 루트에서  bash scripts/acceptance/procedure_skill.sh
# 결과: 줄마다 통과, 실패, 보류. 끝에 "통과 N / 실패 N / 판정 보류 N". 실패가 있으면 종료 코드 1.
# 보류는 스펙이 답을 주지 않거나, 문서의 뜻을 낱말로만 찾아서 사람이 봐야 하는 것이다.
#
# 플러그인 폴더에는 아무것도 쓰지 않는다. 가짜 프로젝트는 mktemp 폴더에 만들고 끝나면 지운다.
# 세션 시작 점검을 부를 때 HOME을 시나리오마다 임시 폴더로 바꾼다. 가짜 프로젝트는 그 HOME 바로 아래에 둔다.
# 사용자의 실제 홈 설정이 결과에 섞이지 않게 하려는 것이다.
# HR_TEST_ROOT를 주면 그 폴더를 플러그인 루트로 본다. 이 시험 파일 자체를 점검할 때만 쓴다.

set -u
export LC_ALL=C.UTF-8

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=${HR_TEST_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}
SELF_REL=scripts/acceptance/procedure_skill.sh
SC="$ROOT/scripts/session_check.sh"
SKILL="$ROOT/skills/procedure/SKILL.md"

mpath() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }

TMPROOT=$(mktemp -d "${TMPDIR:-/tmp}/hr-procskill.XXXXXX") || { echo "임시 폴더를 만들지 못했다"; exit 2; }
trap 'rm -rf "$TMPROOT"' EXIT

PASS=0; FAIL=0; HOLD=0
indent() { sed 's/^/      /'; }
pass() { PASS=$((PASS+1)); printf '통과  %s\n' "$1"; }
fail() { FAIL=$((FAIL+1)); printf '실패  %s\n' "$1"; if [ -n "${2:-}" ]; then printf '%s\n' "$2" | indent; fi; }
hold() { HOLD=$((HOLD+1)); printf '보류  %s\n' "$1"; if [ -n "${2:-}" ]; then printf '%s\n' "$2" | indent; fi; }
section() { printf '\n== %s\n' "$1"; }
show() { awk 'NR<=25{print substr($0,1,300)} END{if(NR>25)print "... (모두 " NR "줄)"}' "$1"; }

# 글자 수. UTF-8로 셀 수 없는 환경이면 바이트로 센다(바이트가 글자보다 많으니 넘으면 보류).
if [ "$(printf '가' | wc -m | tr -d ' ')" = 1 ]; then COUNT_BY=chars; else COUNT_BY=bytes; fi
nchars() { if [ "$COUNT_BY" = chars ]; then wc -m <"$1" | tr -d ' '; else wc -c <"$1" | tr -d ' '; fi; }

# 훅 출력에서 세션에 들어가는 글을 꺼낸다. JSON이면 additionalContext, 아니면 stdout 그대로.
extract() {
  local first
  first=$(tr -d ' \t\r\n' <"$1" | head -c 1)
  if [ "$first" = "{" ] && command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("fs");
      const t = fs.readFileSync(process.argv[1], "utf8");
      let c = t;
      try { const j = JSON.parse(t); const h = j.hookSpecificOutput || {}; c = h.additionalContext || j.additionalContext || t; } catch (e) {}
      process.stdout.write(String(c));
    ' "$(mpath "$1")" 2>/dev/null || cat "$1"
  else
    cat "$1"
  fi | tr -d '\r'
}

# ---------------------------------------------------------------- 세션 시작 점검 부르기
RUN_N=0
RUNS="$TMPROOT/runs.tsv"; : >"$RUNS"
TO=(); if command -v timeout >/dev/null 2>&1; then TO=(timeout 60); fi
# run_sc <이름> <프로젝트 폴더> <HOME> <stdin 글>  → RAW, ERR, OUT(세션에 들어가는 글), RC
run_sc() {
  RUN_N=$((RUN_N+1))
  RAW="$TMPROOT/raw.$RUN_N"; ERR="$TMPROOT/err.$RUN_N"; OUT="$TMPROOT/out.$RUN_N"
  printf '%s' "$4" | HOME="$3" CLAUDE_PROJECT_DIR="$(mpath "$2")" CLAUDE_PLUGIN_ROOT="$(mpath "$ROOT")" \
    "${TO[@]}" bash "$(mpath "$SC")" >"$RAW" 2>"$ERR"
  RC=$?
  printf '%s\t%s\n' "$1" "$RC" >>"$RUNS"
  extract "$RAW" >"$OUT"
}

# 시나리오 폴더. H는 HOME으로 쓸 폴더, P는 그 아래의 프로젝트 폴더.
new_scn() { H="$TMPROOT/$1"; P="$H/${2:-proj}"; mkdir -p "$P"; }
mk_files() { mkdir -p "$1/src"; printf '# 샘플 프로젝트\n' >"$1/README.md"; printf 'print("hello")\n' >"$1/src/main.py"; }
mk_git() {
  if command -v git >/dev/null 2>&1; then HOME="$TMPROOT" GIT_CONFIG_NOSYSTEM=1 git -C "$1" init -q >/dev/null 2>&1; fi
  return 0
}
BLOCK_HEAD='## 공통 규칙 (house-rules)'
mk_setup() {  # 새 방식 세팅: 규칙 문서의 공통 규칙 절과 .claude/profile/checklist.md
  mkdir -p "$1/.claude/profile"
  printf '# 샘플 작업 규칙\n\n%s\n\n- 비밀 값을 출력하지 않는다.\n' "$BLOCK_HEAD" >"$1/CLAUDE.md"
  printf '# 리뷰 기준\n' >"$1/.claude/profile/checklist.md"
}
PROC_BODY='# 공용 작업 절차\n\n## 작업 크기\n\n팀이 고쳐 쓴 사본이다.\n'
DIALS_BODY='# 작업 다이얼과 모드\n\n## 모드\n\n팀이 고쳐 쓴 사본이다.\n'
KEEP='<!-- house-rules: 사본 유지 -->'   # setup-project SKILL.md "옛 절차 사본 옮기기"가 적으라는 꼴

# 플러그인의 옛 판 파일을 git 기록에서 꺼낸다. 못 꺼내면 1.
old_version() {
  command -v git >/dev/null 2>&1 || return 1
  local prefix c
  prefix=$(git -C "$ROOT" rev-parse --show-prefix 2>/dev/null) || return 1
  c=$(git -C "$ROOT" rev-list -n 1 HEAD -- "$1" 2>/dev/null)
  [ -n "$c" ] || return 1
  git -C "$ROOT" show "$c:$prefix$1" 2>/dev/null || git -C "$ROOT" show "$c^:$prefix$1" 2>/dev/null
}

OLD_PTR='principles/(procedure|dials)\.md|profile/(procedure|dials)\.md'

# 동작 3, 7의 부르는 때: 결과물을 만들거나 고치는 요청을 받아 이 세션에서 처음 한 번 계획이나 답을 쓰기 전.
# when_verdict <글 파일>: new(새 꼴의 낱말이 다 있다), old(파일 작업 기준의 옛 꼴), unknown
when_verdict() {
  if grep -q -E '결과물|요청' "$1" && grep -q -E '계획|답' "$1" && grep -q -E '처음|전에|먼저|앞서|직전' "$1"; then echo new; return; fi
  if grep -q '파일' "$1" && ! grep -q -E '결과물|계획|답' "$1"; then echo old; return; fi
  echo unknown
}
# 동작 3: 스킬 이름이 없으면 실패. 스킬 이름이 든 문단(빈 줄로 나뉜 덩어리)에서 부르는 때를 본다.
# 새 꼴이면 통과, 파일 작업 기준의 옛 꼴이면 실패, 낱말로 가리지 못하면 보류.
expect_proc_call() {
  if ! grep -q -F 'house-rules:procedure' "$OUT"; then
    fail "$1" "house-rules:procedure가 없다. 종료 코드 $RC. 출력:"$'\n'"$(show "$OUT")"; return
  fi
  local para="$TMPROOT/para.$RUN_N"
  awk 'BEGIN{RS=""} /house-rules:procedure/{print; print ""}' "$OUT" >"$para"
  case "$(when_verdict "$para")" in
    new) pass "$1" ;;
    old) fail "$1" "부르는 때가 파일 작업 기준의 옛 꼴이다. 스펙은 결과물을 만들거나 고치는 요청을 받아 처음 계획이나 답을 쓰기 전이다:"$'\n'"$(show "$para")" ;;
    *) hold "$1" "스킬 이름은 있다. 부르는 때(결과물 요청을 받아 처음 계획이나 답을 쓰기 전)를 낱말로 가리지 못했다. 손으로 볼 문단:"$'\n'"$(show "$para")" ;;
  esac
}
# 동작 3 "블록이 있는 프로젝트에서는 이 내용을 내지 않는다". 사본이 없는 프로젝트에서만 쓴다(사본 줄도 스킬 이름을 담으므로).
# 스킬 이름이 든 줄에 부르라는 말이 있으면 실패, 이름만 있으면 보류.
proc_call_lines() { grep -F 'house-rules:procedure' "$OUT"; }
# 세팅을 잡는 안내(진입 계기)를 알아보는 낱말. 세팅 없는 프로젝트의 출력으로 먼저 맞춰 본다.
ENTRY_RE='entry\.md|진입 계기|setup-project|착수'
ENTRY_KNOWN=0
no_entry_check() {  # <이름>
  if [ "$ENTRY_KNOWN" != 1 ]; then
    hold "$1" "세팅 없는 프로젝트의 출력에서 진입 계기 안내를 낱말($ENTRY_RE)로 알아보지 못해, 여기서 없는지 판정할 수 없다. 이 출력:"$'\n'"$(show "$OUT")"; return
  fi
  local lines; lines=$(grep -E "$ENTRY_RE" "$OUT")
  if [ -z "$lines" ]; then pass "$1"; else fail "$1" "진입 계기 안내로 보이는 줄이 있다:"$'\n'"$lines"; fi
}

# 동작 5: procedure.md나 dials.md를 담은 줄이 정확히 하나, [house-rules]로 시작, 있는 사본 이름과 스킬 이름을 담는다.
expect_copy_line() {
  local name=$1; shift
  local lines n miss="" f
  lines=$(grep -E '(procedure|dials)\.md' "$OUT")
  n=$(printf '%s' "$lines" | grep -c .)
  if [ "$n" -eq 0 ]; then
    fail "$name" "procedure.md나 dials.md를 담은 줄이 없다. 종료 코드 $RC. 출력:"$'\n'"$(show "$OUT")"; return
  fi
  if [ "$n" -gt 1 ]; then
    fail "$name" "그런 줄이 하나가 아니라 ${n}개다:"$'\n'"$lines"; return
  fi
  case "$lines" in '[house-rules]'*) ;; *) miss+="[house-rules]로 시작하지 않는다. " ;; esac
  printf '%s' "$lines" | grep -q -F 'house-rules:procedure' || miss+="house-rules:procedure가 없다. "
  for f in "$@"; do printf '%s' "$lines" | grep -q -F "$f" || miss+="$f 이름이 없다. "; done
  if [ -z "$miss" ]; then pass "$name"; else fail "$name" "$miss"$'\n'"줄: $lines"; fi
}
# 동작 6: 옛 사본 줄이 없다.
expect_no_copy_line() {
  local lines; lines=$(grep -E '(procedure|dials)\.md' "$OUT")
  if [ -z "$lines" ]; then pass "$1"; else fail "$1" "내지 않아야 할 줄이 있다:"$'\n'"$lines"; fi
}
# 동작 4
size_verdict() {  # <이름> <넘은 것> <잰 것>
  if [ -z "$2" ]; then pass "$1"
  elif [ "$COUNT_BY" = bytes ]; then hold "$1" "글자로 세지 못해 바이트로 셌다. 1만을 넘은 것: $2"
  else fail "$1" "1만 자를 넘었다: $2 (잰 것: $3)"; fi
}
rc_check() {
  if [ "$RC" -eq 0 ]; then pass "$1"; else fail "$1" "종료 코드 $RC. stderr:"$'\n'"$(show "$ERR")"; fi
}

[ -f "$SC" ] || printf '알림: %s가 없다. 세션 시작 점검 시험은 모두 실패로 나온다.\n' "$SC"

# ================================================================ 문서 동작
section "문서: 절차 스킬 (동작 1)"

# 동작 1 / 동등 분할(파일과 머리말이 있다, 없다) / 스킬 파일이 없거나 머리말이 깨져 house-rules:procedure로 불리지 않는 결함
if [ ! -f "$SKILL" ]; then
  fail "1 skills/procedure/SKILL.md가 있고 머리말에 name: procedure와 description이 있다" "파일이 없다"
else
  fm=$(sed '1s/^\xEF\xBB\xBF//' "$SKILL" | tr -d '\r' | awk 'NR==1{if($0!="---")exit; f=1; next} f&&$0=="---"{exit} f{print}')
  nm=$(printf '%s\n' "$fm" | sed -n 's/^name:[[:space:]]*//p' | head -n 1 | sed -e 's/[[:space:]]*$//' -e "s/^[\"']//" -e "s/[\"']\$//")
  ds=$(printf '%s\n' "$fm" | sed -n 's/^description:[[:space:]]*//p' | head -n 1 | sed 's/[[:space:]]*$//')
  pn=$(sed -n 's/^[[:space:]]*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$ROOT/.claude-plugin/plugin.json" 2>/dev/null | head -n 1)
  miss=""
  [ -n "$fm" ] || miss+="첫 줄의 --- 머리말이 없다. "
  [ "$nm" = procedure ] || miss+="name이 procedure가 아니다(읽은 값: '${nm}'). "
  [ -n "$ds" ] || miss+="description이 비었거나 없다. "
  [ "$pn" = house-rules ] || miss+="plugin.json의 name이 house-rules가 아니다(읽은 값: '${pn}'). "
  if [ -z "$miss" ]; then pass "1 skills/procedure/SKILL.md가 있고 머리말에 name: procedure와 description이 있다"
  else fail "1 skills/procedure/SKILL.md가 있고 머리말에 name: procedure와 description이 있다" "$miss"; fi
fi

BODY="$TMPROOT/skill_body.md"; HEADS="$TMPROOT/skill_heads.txt"
if [ -f "$SKILL" ]; then
  sed '1s/^\xEF\xBB\xBF//' "$SKILL" | tr -d '\r' | awk 'NR==1&&$0=="---"{f=1;next} f==1&&$0=="---"{f=2;next} f!=1{print}' >"$BODY"
else
  : >"$BODY"
fi
awk '/^```/{fence=!fence; next} !fence && /^#+[ \t]/' "$BODY" >"$HEADS"   # 코드 울타리 안의 # 줄은 절 제목이 아니다

# 동작 1 / 동등 분할(내용 갈래 여섯) / 옛 절차나 다이얼 문서의 갈래 하나를 옮기다 빠뜨린 결함
content_check() {  # <이름> <절 제목 정규식> <본문 정규식>
  if grep -q -E "$2" "$HEADS"; then pass "$1"
  elif grep -q -E "$3" "$BODY"; then hold "$1" "본문에 낱말은 있으나 그 이름의 절 제목이 없다. 내용이 들어 있는지 손으로 본다"
  else fail "$1" "절 제목에도 본문에도 없다"; fi
}
content_check "1 스킬 본문: 작업 크기" '크기' '작업 크기'
content_check "1 스킬 본문: 흐름" '흐름' '흐름'
content_check "1 스킬 본문: 테스트" '테스트|시험' '테스트|시험'
content_check "1 스킬 본문: 감사" '감사' '감사'
content_check "1 스킬 본문: 완료 보고 형식" '보고' '완료 보고|보고 형식'
if grep -q '모드' "$HEADS" && grep -q '다이얼' "$HEADS"; then
  miss=""; for m in 자동 표준 엄격; do grep -q "$m" "$BODY" || miss+="$m "; done
  if [ -z "$miss" ]; then pass "1 스킬 본문: 모드와 다이얼"
  else hold "1 스킬 본문: 모드와 다이얼" "절은 있으나 모드 이름이 본문에 없다: $miss"; fi
elif grep -q '모드' "$BODY" && grep -q '다이얼' "$BODY"; then
  hold "1 스킬 본문: 모드와 다이얼" "본문에 낱말은 있으나 모드나 다이얼의 절 제목이 없다"
else
  fail "1 스킬 본문: 모드와 다이얼" "절 제목에도 본문에도 없다"
fi

# 동작 1, 2 / 오류 추정 / 다른 문서가 스킬의 "어느 절"을 가리키는데 그 절이 스킬에 없는 결함(옮기며 절 이름이 바뀜)
# 스펙이 절 이름까지 정하지는 않으므로 없으면 실패가 아니라 보류다.
REFS="$TMPROOT/refs.txt"
find "$ROOT" -path "$ROOT/dev-notes" -prune -o -type f -name '*.md' -print0 \
  | xargs -0 grep -h -o -E '(`house-rules:procedure` 스킬의?|절차 스킬의?) "[^"]+"' 2>/dev/null \
  | sed -E 's/.*"([^"]+)"$/\1/' | sort -u >"$REFS"
missref=""
while IFS= read -r r; do
  [ -n "$r" ] || continue
  grep -q -F "$r" "$HEADS" || missref+="\"$r\" "
done <"$REFS"
if [ -z "$missref" ]; then pass "1, 2 다른 문서가 가리키는 절차 스킬의 절 이름이 스킬에 절 제목으로 있다"
else hold "1, 2 다른 문서가 가리키는 절차 스킬의 절 이름이 스킬에 절 제목으로 있다" "스킬에 그 이름의 절 제목이 없다: $missref"; fi

section "문서: 옛 절차 파일을 가리키지 않기 (동작 2)"

# 동작 2 / 동등 분할(파일이 있다, 없다) / 옮긴 뒤에도 옛 원본을 지우지 않아 두 정본이 생기는 결함
left=""
for f in principles/procedure.md principles/dials.md; do [ -e "$ROOT/$f" ] && left+="$f "; done
if [ -z "$left" ]; then pass "2 principles/procedure.md와 principles/dials.md가 없다"
else fail "2 principles/procedure.md와 principles/dials.md가 없다" "남아 있다: $left"; fi

# 동작 2 / 오류 추정(옮기고 남은 참조) / 다른 파일이 지운 원본이나 프로젝트의 옛 사본을 계속 읽으라고 가리키는 결함
# 예외: 세션 시작 점검(scripts/session_check.sh), setup-project의 옛 사본 옮기기(그 줄이나 그 절 제목에 옛, 사본, 옮기, 않),
#       시험 파일(scripts/test_*, scripts/acceptance/*). 시험 파일이 principles/ 쪽 원본을 가리키면 보류로 보인다.
#       예외가 아닌 파일에서 옛 사본을 설명하는 줄(옛, 사본)은 가리키는 것인지 사람이 볼 일이라 보류다.
SCAN="$TMPROOT/scan.tsv"; : >"$SCAN"
while IFS= read -r -d '' f; do
  rel=${f#"$ROOT"/}
  case "$rel" in "$SELF_REL"|scripts/session_check.sh) continue ;; esac
  grep -I -q -E '(procedure|dials)\.md' "$f" 2>/dev/null || continue
  awk -v rel="$rel" '{sub(/\r$/,"")} /^#+[ \t]/{h=$0} /(procedure|dials)\.md/{print rel "\t" FNR "\t" (h==""?"-":h) "\t" $0}' "$f" >>"$SCAN"
done < <(find "$ROOT" -path "$ROOT/dev-notes" -prune -o -type f -print0)
bad=""; soft=""
while IFS=$'\t' read -r rel ln h line; do
  item="$rel:$ln: ${line:0:220}"
  case "$rel" in
    scripts/test_*|scripts/acceptance/*)
      if printf '%s' "$line" | grep -q -E 'principles/(procedure|dials)\.md'; then soft+="$item"$'\n'; fi
      continue ;;
    skills/setup-project/*)
      if printf '%s\n%s\n' "$h" "$line" | grep -q -E '옛|사본|옮기|않'; then continue; fi
      bad+="$item"$'\n'; continue ;;
  esac
  if printf '%s' "$line" | grep -q -E '옛|사본'; then soft+="$item"$'\n'; else bad+="$item"$'\n'; fi
done <"$SCAN"
if [ -n "$bad" ]; then fail "2 플러그인의 다른 파일이 procedure.md나 dials.md를 가리키지 않는다" "$bad"
elif [ -n "$soft" ]; then hold "2 플러그인의 다른 파일이 procedure.md나 dials.md를 가리키지 않는다" "옛 사본을 말하는 줄이 예외 밖에 있다. 읽으라고 가리키는지 손으로 본다:"$'\n'"$soft"
else pass "2 플러그인의 다른 파일이 procedure.md나 dials.md를 가리키지 않는다"; fi

section "문서: 공통 규칙 블록과 템플릿 (동작 7)"

# 동작 7 / 동등 분할(블록 안, 블록 밖) / 블록 설명 글만 고치고 프로젝트에 실제로 들어가는 블록 본문은 옛 참조로 남는 결함
BASICS="$ROOT/principles/basics.md"
blk=""
if [ -f "$BASICS" ]; then
  blk=$(tr -d '\r' <"$BASICS" | awk '/^```/{ if(inb){ if(acc ~ /## 공통 규칙 \(house-rules\)/){printf "%s", acc; exit} inb=0; acc=""; next } else { inb=1; acc=""; next } } inb{acc=acc $0 "\n"}')
fi
# 동작 7(고친 판) / 오류 추정(옛 문구가 남음) / 부르는 때가 "파일을 만들거나 고치기 전"으로 남아 파일 없이 대화에 바로 쓰는 결과물에서 스킬이 불리지 않는 결함
# 블록 안에서 스킬 이름과 "부르"가 같이 든 줄을 부르라는 줄로 보고, 그 줄의 부르는 때를 본다.
T7="7 공통 규칙 블록이 house-rules:procedure를 가리키고, 결과물 요청을 받아 처음 계획이나 답을 쓰기 전에 부르라고 적는다"
if [ -z "$blk" ]; then
  fail "$T7" "principles/basics.md에서 '## 공통 규칙 (house-rules)'가 든 블록을 찾지 못했다"
elif ! printf '%s' "$blk" | grep -q -F 'house-rules:procedure'; then
  fail "$T7" "블록 안에 house-rules:procedure가 없다"
else
  callf="$TMPROOT/block_call.txt"
  printf '%s' "$blk" | grep -F 'house-rules:procedure' | grep -E '부르|부른|불러|호출' >"$callf"
  if [ ! -s "$callf" ]; then
    hold "$T7" "스킬 이름은 있으나 부르라는 줄을 낱말로 찾지 못했다. 손으로 볼 줄:"$'\n'"$(printf '%s' "$blk" | grep -F 'house-rules:procedure')"
  else
    case "$(when_verdict "$callf")" in
      new) pass "$T7" ;;
      old) fail "$T7" "부르는 때가 파일 작업 기준의 옛 꼴이다:"$'\n'"$(cat "$callf")" ;;
      *) hold "$T7" "부르는 때를 낱말로 가리지 못했다. 손으로 볼 줄:"$'\n'"$(cat "$callf")" ;;
    esac
  fi
fi

# 동작 7 / 동등 분할(머리 주석, 본문) / 생성 때 지워지는 머리 주석에만 스킬을 적어 만든 규칙 문서에는 남지 않는 결함
TPL="$ROOT/templates/project-claude.md"
if [ ! -f "$TPL" ]; then
  fail "7 프로젝트 규칙 문서 템플릿 본문이 house-rules:procedure를 가리킨다" "templates/project-claude.md가 없다"
else
  if grep -q -e '-->' "$TPL"; then tbody=$(tr -d '\r' <"$TPL" | awk 'f{print} /-->/{f=1}'); else tbody=$(tr -d '\r' <"$TPL"); fi
  if printf '%s' "$tbody" | grep -q -F 'house-rules:procedure'; then pass "7 프로젝트 규칙 문서 템플릿 본문이 house-rules:procedure를 가리킨다"
  else fail "7 프로젝트 규칙 문서 템플릿 본문이 house-rules:procedure를 가리킨다" "머리 주석 뒤의 본문에 house-rules:procedure가 없다"; fi
fi

section "문서: 세팅 스킬이 절차를 복사하지 않기 (동작 8)"

# 동작 8 / 오류 추정(옛 단계가 남음) / 새 세팅의 복사 목록에 procedure.md, dials.md가 남는 결함
hard=""; softc=""
for f in skills/setup-project/SKILL.md skills/setup-project/entry.md; do
  [ -f "$ROOT/$f" ] || { hard+="$f가 없다"$'\n'; continue; }
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    if printf '%s' "$row" | grep -q -E '않|옛'; then continue; fi
    if printf '%s' "$row" | grep -q -E '(procedure|dials)\.md'; then hard+="$f:${row:0:220}"$'\n'
    elif printf '%s' "$row" | grep -q -E '절차|다이얼'; then softc+="$f:${row:0:220}"$'\n'; fi
  done < <(tr -d '\r' <"$ROOT/$f" | grep -n -E '복사')
done
if [ -n "$hard" ]; then fail "8 setup-project가 새 세팅에서 procedure.md와 dials.md를 복사하지 않는다" "$hard"
elif [ -n "$softc" ]; then hold "8 setup-project가 새 세팅에서 procedure.md와 dials.md를 복사하지 않는다" "절차나 다이얼을 복사한다고 읽힐 수 있는 줄. 손으로 본다:"$'\n'"$softc"
else pass "8 setup-project가 새 세팅에서 procedure.md와 dials.md를 복사하지 않는다"; fi

section "문서: 세팅 없는 프로젝트의 안내 한 줄 (동작 9)"

# 동작 9 / 결정 표(세팅 유무 x 작업 크기 x 답을 기다리나) / 세팅 없는 경우를 스킬이 다루지 않거나 조건 하나를 빠뜨린 결함
# 세팅이 없는 경우를 말하는 절을 모아 그 안에서 낱말을 찾는다. 낱말이 없으면 보류(사람이 본다), 그런 절이 아예 없으면 실패.
NOSET="$TMPROOT/nosetup.md"
awk 'function flush(){ if (sec ~ /세팅이 없|세팅 없|세팅하지 않|세팅을 하지 않|세팅을 안 한|세팅 안 한/) printf "%s", sec; sec="" }
     /^#+[ \t]/{flush()} {sec = sec $0 "\n"} END{flush()}' "$BODY" >"$NOSET"
T9X="9 세팅이 없으면 승낙하지 않은 파일(감사 기록 같은 작업 밖의 파일)을 만들지 않는다"
if [ ! -s "$NOSET" ]; then
  for t in "9 리뷰, 시험, 감사는 세팅이 없어도 같다" "9 세팅이 없고 M 이상이면 크기와 끝난 뒤에 도는 것을 한 줄로 알린다" "9 그 안내는 답을 기다리지 않는다" "9 S 작업에는 알리지 않는다" "$T9X"; do
    fail "$t" "스킬 본문에 세팅이 없는 경우를 말하는 절이 없다"
  done
else
  if grep -E '같' "$NOSET" | grep -q -E '리뷰|시험|테스트|감사'; then pass "9 리뷰, 시험, 감사는 세팅이 없어도 같다"
  else hold "9 리뷰, 시험, 감사는 세팅이 없어도 같다" "세팅 없는 경우의 절에서 그 문장을 낱말로 찾지 못했다"; fi
  if grep -E '(^|[^A-Za-z])M([^A-Za-z]|$)' "$NOSET" | grep -q -E '알리|알린|알려|안내|한 줄' && grep -q '크기' "$NOSET" && grep -q -E '뒤|끝나|끝난' "$NOSET"; then
    pass "9 세팅이 없고 M 이상이면 크기와 끝난 뒤에 도는 것을 한 줄로 알린다"
  else hold "9 세팅이 없고 M 이상이면 크기와 끝난 뒤에 도는 것을 한 줄로 알린다" "M, 알림, 크기, 끝난 뒤를 낱말로 다 찾지 못했다"; fi
  if grep -q -E '기다리지 않|기다리지 말|답을 받지 않|묻지 않|질문이 아니|묻는 것이 아니|승인을 구하지 않' "$NOSET"; then pass "9 그 안내는 답을 기다리지 않는다"
  else hold "9 그 안내는 답을 기다리지 않는다" "답을 기다리지 않는다는 말을 낱말로 찾지 못했다"; fi
  if grep -E '(^|[^A-Za-z])S([^A-Za-z]|$)' "$NOSET" | grep -q -E '알리지 않|내지 않|안내하지 않|하지 않|없이|생략'; then pass "9 S 작업에는 알리지 않는다"
  else hold "9 S 작업에는 알리지 않는다" "S 작업에 알리지 않는다는 말을 낱말로 찾지 못했다"; fi
  # 동작 9(고친 판) / 오류 추정 / 세팅 없는 프로젝트에서 감사 기록 같은 작업 밖의 파일을 승낙 없이 만드는 결함 (주의 사항 표)
  if grep -E '승낙|동의|허락' "$NOSET" | grep -q -E '만들지 않|두지 않|쓰지 않|남기지 않|만들기 전|두기 전|묻고|물어'; then pass "$T9X"
  else hold "$T9X" "세팅 없는 경우의 절에서 그 말을 낱말로 찾지 못했다"; fi
fi

# ================================================================ 세션 시작 점검
section "세션 시작 점검: 세팅 없는 프로젝트 (동작 3, 4, 2)"

# 동작 3 / 동등 분할(source 넷) / source 하나를 빠뜨리거나 resume, compact에서 안내를 건너뛰는 결함
# 동작 4 / 경계값(1만 자) / 절차 전문을 안내에 실어 1만 자를 넘기는 결함
# 동작 2 / 오류 추정 / 안내가 지운 원본이나 옛 사본 경로를 읽으라고 하는 결함
new_scn s1; mk_files "$P"; mk_git "$P"
sizes=""; over=""; ptr=""
for src in startup clear compact resume; do
  run_sc "s1/$src" "$P" "$H" "{\"source\":\"$src\"}"
  expect_proc_call "3 세팅 없음, source=$src: house-rules:procedure를 결과물 요청의 첫 계획이나 답 전에 부르라는 안내"
  # 진입 계기 안내를 알아보는 낱말을 이 출력으로 맞춰 본다. 거절과 HOME 시험이 쓴다.
  if [ "$src" = startup ] && grep -q -E "$ENTRY_RE" "$OUT"; then ENTRY_KNOWN=1; fi
  n=$(nchars "$OUT"); sizes+="$src=$n "
  [ "$n" -gt 10000 ] && over+="$src=$n "
  if grep -q -E "$OLD_PTR" "$OUT"; then ptr+="[$src] $(grep -E "$OLD_PTR" "$OUT")"$'\n'; fi
done
size_verdict "4 세팅 없음 안내가 네 source 모두 1만 자 이하" "$over" "$sizes"
if [ -z "$ptr" ]; then pass "2 세팅 없음 안내가 옛 절차 파일 경로를 가리키지 않는다"
else fail "2 세팅 없음 안내가 옛 절차 파일 경로를 가리키지 않는다" "$ptr"; fi

# 호출 방법의 세팅 판정, 동작 3 / 동등 분할(공통 규칙 절이 없는 CLAUDE.md) / CLAUDE.md가 있기만 하면 세팅으로 보고 안내를 빼는 결함
new_scn s2; mk_files "$P"; mk_git "$P"
printf '# 팀 규칙\n\n- 테스트는 npm test로 돌린다.\n' >"$P/CLAUDE.md"
run_sc s2/startup "$P" "$H" '{"source":"startup"}'
expect_proc_call "3 공통 규칙 절이 없는 CLAUDE.md만 있어도 세팅 없음으로 보고 안내한다"

# 동작 3, 11 / 오류 추정 / 한글과 띄어쓰기가 든 경로에서 따옴표가 빠져 안내가 안 나가거나 실패하는 결함 (git 없는 폴더)
new_scn s3 "내 프로젝트 폴더"; mk_files "$P"
run_sc s3/startup "$P" "$H" '{"source":"startup"}'
expect_proc_call "3 한글과 띄어쓰기가 든 경로, git 없는 폴더에서도 안내한다"

# ---------------------------------------------------------------- 블록 판정
section "세션 시작 점검: 공통 규칙 블록이 있나 없나 (동작 3, 4)"

# 블록이 있는 프로젝트의 출력에서 스킬 이름이 든 줄을 모은다. 사본이 없는 프로젝트에서만 쓴다(사본 줄도 스킬 이름을 담으므로).
NC_HARD=""; NC_SOFT=""
no_call_collect() {  # <source>
  local lines; lines=$(proc_call_lines)
  [ -n "$lines" ] || return 0
  if printf '%s\n' "$lines" | grep -q -E '부르|부른|불러|호출'; then NC_HARD+="[$1] $lines"$'\n'; else NC_SOFT+="[$1] $lines"$'\n'; fi
}
no_call_verdict() {  # <이름>
  if [ -n "$NC_HARD" ]; then fail "$1" "블록이 있는데 절차 스킬을 부르라는 줄이 나왔다:"$'\n'"$NC_HARD"
  elif [ -n "$NC_SOFT" ]; then hold "$1" "부르라는 말은 없으나 스킬 이름이 든 줄이 있다:"$'\n'"$NC_SOFT"
  else pass "$1"; fi
  NC_HARD=""; NC_SOFT=""
}
# 동작 4에서 세팅 없음 밖의 시나리오(블록 없는 세팅, 거절, HOME)를 모아 잰다.
X_SIZES=""; X_OVER=""
size_collect() {  # <이름>
  local n; n=$(nchars "$OUT"); X_SIZES+="$1=$n "
  [ "$n" -gt 10000 ] && X_OVER+="$1=$n "
  return 0
}

# 동작 3 / 결정 표(세팅 있음, 블록 없음) / "세팅이 있다"와 "블록이 있다"를 한 판정으로 묶어 .claude/profile/만 있는 프로젝트에 안내를 빼는 결함 (주의 사항 표)
new_scn s19; mk_files "$P"; mk_git "$P"
mkdir -p "$P/.claude/profile"; printf '# 리뷰 기준\n' >"$P/.claude/profile/checklist.md"
printf '# 샘플 작업 규칙\n\n## 개요\n\n| 항목 | 내용 |\n| --- | --- |\n| 무엇을 | 샘플 |\n' >"$P/CLAUDE.md"
for src in startup clear compact resume; do
  run_sc "s19/$src" "$P" "$H" "{\"source\":\"$src\"}"
  expect_proc_call "3 블록 없이 .claude/profile/만 있는 프로젝트, source=$src: 절차 스킬을 부르라는 안내"
  size_collect "s19/$src"
done

# 동작 3 "블록이 있으면 내지 않는다" / 결정 표(세팅 있음, 블록이 CLAUDE.md에) / 블록이 있어도 절차 줄을 늘 내는 결함
new_scn s20; mk_files "$P"; mk_git "$P"; mk_setup "$P"
for src in startup clear compact resume; do
  run_sc "s20/$src" "$P" "$H" "{\"source\":\"$src\"}"
  no_call_collect "$src"
done
no_call_verdict "3 블록이 CLAUDE.md에 있는 프로젝트는 네 source 모두 절차 스킬을 부르라는 안내를 내지 않는다"

# 동작 3, 호출 방법의 블록 판정 / 결정 표(블록이 CLAUDE.local.md에만, .claude/profile/ 없음) / CLAUDE.md만 보고 블록을 찾는 결함 (주의 사항 표)
new_scn s21; mk_files "$P"; mk_git "$P"
printf '# 개인 작업 규칙\n\n%s\n\n- 비밀 값을 출력하지 않는다.\n' "$BLOCK_HEAD" >"$P/CLAUDE.local.md"
for src in startup clear compact resume; do
  run_sc "s21/$src" "$P" "$H" "{\"source\":\"$src\"}"
  no_call_collect "$src"
done
no_call_verdict "3 블록이 CLAUDE.local.md에만 있는 프로젝트도 네 source 모두 절차 스킬을 부르라는 안내를 내지 않는다"

# 호출 방법의 블록 판정(고친 판: 위로 올라가며 처음 찾은 세팅의 폴더를 본다) / 경계값(세팅이 한 단계 위) / 세션 폴더의 CLAUDE.md만 보고 블록이 없다고 하는 결함
new_scn s22; mk_files "$P"; mk_git "$P"; mk_setup "$P"
mkdir -p "$P/sub"; printf 'print("sub")\n' >"$P/sub/tool.py"
for src in startup compact; do
  run_sc "s22/$src" "$P/sub" "$H" "{\"source\":\"$src\"}"
  no_call_collect "$src"
done
no_call_verdict "3 세션을 하위 폴더에서 열고 블록 있는 세팅이 바로 위에 있으면 절차 스킬을 부르라는 안내를 내지 않는다"

# 같은 판정 / 경계값(처음 찾은 세팅은 블록 없는 .claude/profile/, 블록은 그보다 더 위) / 처음 찾은 세팅에서 멈추지 않고 더 위의 블록을 보고 안내를 빼는 결함
new_scn s23 outer; O=$P
printf '# 바깥 작업 규칙\n\n%s\n\n- 비밀 값을 출력하지 않는다.\n' "$BLOCK_HEAD" >"$O/CLAUDE.md"
P="$O/proj"; mkdir -p "$P"; mk_files "$P"; mk_git "$P"
mkdir -p "$P/.claude/profile"; printf '# 리뷰 기준\n' >"$P/.claude/profile/checklist.md"
for src in startup compact; do
  run_sc "s23/$src" "$P" "$H" "{\"source\":\"$src\"}"
  expect_proc_call "3 처음 찾은 세팅(블록 없는 .claude/profile/)이 프로젝트에 있고 블록은 더 위에만 있으면, source=$src: 절차 스킬을 부르라는 안내"
  size_collect "s23/$src"
done

# ---------------------------------------------------------------- 옛 사본
section "세션 시작 점검: 옛 절차 사본 (동작 5, 6)"

# 동작 5 / 동등 분할(source 셋) + 상태 전이(같은 세션에서 잇달아 부름) / 어느 source에서 줄을 빼먹거나 한 번 낸 뒤 다시 내지 않는 결함
new_scn s4; mk_files "$P"; mk_setup "$P"
printf '%b' "$PROC_BODY" >"$P/.claude/profile/procedure.md"
printf '%b' "$DIALS_BODY" >"$P/.claude/profile/dials.md"
for src in startup clear compact; do
  run_sc "s4/$src" "$P" "$H" "{\"source\":\"$src\"}"
  expect_copy_line "5 사본 둘, source=$src: [house-rules] 줄 하나에 두 이름과 house-rules:procedure" procedure.md dials.md
done
# 동작 6 / 동등 분할(resume) / resume에서도 줄을 내는 결함
run_sc s4/resume "$P" "$H" '{"source":"resume"}'
expect_no_copy_line "6 사본 둘, source=resume: 줄을 내지 않는다"

# 동작 5 "같든 다르든" / 동등 분할(내용이 플러그인의 옛 판과 같음) / 플러그인 판과 같으면 손대지 않은 사본으로 보고 넘어가는 결함
new_scn s5; mk_files "$P"; mk_setup "$P"
if old_version principles/procedure.md >"$P/.claude/profile/procedure.md" && [ -s "$P/.claude/profile/procedure.md" ]; then
  names=(procedure.md)
  if old_version principles/dials.md >"$P/.claude/profile/dials.md" && [ -s "$P/.claude/profile/dials.md" ]; then names+=(dials.md)
  else rm -f "$P/.claude/profile/dials.md"; fi
  run_sc s5/startup "$P" "$H" '{"source":"startup"}'
  expect_copy_line "5 사본이 플러그인의 옛 판과 같은 내용일 때도 줄을 낸다" "${names[@]}"
else
  hold "5 사본이 플러그인의 옛 판과 같은 내용일 때도 줄을 낸다" "플러그인의 옛 판을 git 기록에서 꺼내지 못해 돌리지 않았다"
fi

# 동작 5 / 동등 분할(사본이 procedure.md 하나) / dials.md나 둘 다 있어야 옛 사본으로 보는 결함
new_scn s6; mk_files "$P"; mk_setup "$P"
printf '%b' "$PROC_BODY" >"$P/.claude/profile/procedure.md"
run_sc s6/startup "$P" "$H" '{"source":"startup"}'
expect_copy_line "5 사본이 procedure.md 하나일 때 그 이름을 담은 줄을 낸다" procedure.md

# 동작 5 / 동등 분할(사본이 dials.md 하나) / procedure.md만 보고 옛 사본을 가리는 결함
new_scn s7; mk_files "$P"; mk_setup "$P"
printf '%b' "$DIALS_BODY" >"$P/.claude/profile/dials.md"
run_sc s7/startup "$P" "$H" '{"source":"startup"}'
expect_copy_line "5 사본이 dials.md 하나일 때 그 이름을 담은 줄을 낸다" dials.md

# 동작 6 "하나라도" / 결정 표(표시가 dials.md에만) / procedure.md의 첫 줄만 보는 결함
new_scn s8; mk_files "$P"; mk_setup "$P"
printf '%b' "$PROC_BODY" >"$P/.claude/profile/procedure.md"
{ printf '%s\n' "$KEEP"; printf '%b' "$DIALS_BODY"; } >"$P/.claude/profile/dials.md"
run_sc s8/startup "$P" "$H" '{"source":"startup"}'
expect_no_copy_line "6 사본 둘 중 dials.md 첫 줄에만 사본 유지가 있어도 줄을 내지 않는다"

# 동작 6 "하나라도" / 결정 표(표시가 procedure.md에만) / dials.md의 첫 줄만 보거나, 표시가 없는 쪽 사본만 따로 알리는 결함 (주의 사항 표: 프로젝트 단위)
new_scn s8b; mk_files "$P"; mk_setup "$P"
{ printf '%s\n' "$KEEP"; printf '%b' "$PROC_BODY"; } >"$P/.claude/profile/procedure.md"
printf '%b' "$DIALS_BODY" >"$P/.claude/profile/dials.md"
run_sc s8b/startup "$P" "$H" '{"source":"startup"}'
expect_no_copy_line "6 사본 둘 중 procedure.md 첫 줄에만 사본 유지가 있어도 줄을 내지 않는다"

# 동작 6 / 오류 추정(Windows 메모장의 CRLF 줄 끝) / 첫 줄을 글자 그대로 비교해 줄 끝의 \r 때문에 표시를 못 알아보는 결함
new_scn s9; mk_files "$P"; mk_setup "$P"
printf '%s\r\n# 공용 작업 절차\r\n\r\n## 작업 크기\r\n' "$KEEP" >"$P/.claude/profile/procedure.md"
run_sc s9/startup "$P" "$H" '{"source":"startup"}'
expect_no_copy_line "6 사본 유지 표시가 있는 첫 줄이 CRLF로 끝나도 줄을 내지 않는다"

# 동작 6 / 오류 추정(UTF-8 BOM으로 시작하는 파일) / 첫 줄이 표시로 시작해야 한다고 보는 결함
new_scn s10; mk_files "$P"; mk_setup "$P"
printf '\xEF\xBB\xBF%s\n# 공용 작업 절차\n' "$KEEP" >"$P/.claude/profile/procedure.md"
run_sc s10/startup "$P" "$H" '{"source":"startup"}'
expect_no_copy_line "6 BOM으로 시작하는 사본의 첫 줄에 사본 유지가 있어도 줄을 내지 않는다"

# 동작 5, 6 / 경계값(표시가 첫 줄이 아니라 둘째 줄) / 파일 어디에든 표시가 있으면 조용해지는 결함
new_scn s11; mk_files "$P"; mk_setup "$P"
printf '# 공용 작업 절차\n%s\n' "$KEEP" >"$P/.claude/profile/procedure.md"
printf '%b' "$DIALS_BODY" >"$P/.claude/profile/dials.md"
run_sc s11/startup "$P" "$H" '{"source":"startup"}'
expect_copy_line "5, 6 사본 유지 표시가 둘째 줄에 있으면 첫 줄이 아니므로 줄을 낸다" procedure.md dials.md

# 동작 6 / 상태 전이(옛 사본을 profile.old-*로 옮긴 뒤) / .claude/profile* 아래를 넓게 뒤져 옮긴 뒤에도 줄을 계속 내는 결함
new_scn s12; mk_files "$P"; mk_setup "$P"
mkdir -p "$P/.claude/profile.old-2026-11-20"
printf '%b' "$PROC_BODY" >"$P/.claude/profile.old-2026-11-20/procedure.md"
printf '%b' "$DIALS_BODY" >"$P/.claude/profile.old-2026-11-20/dials.md"
run_sc s12/startup "$P" "$H" '{"source":"startup"}'
expect_no_copy_line "6 .claude/profile/에 사본이 없으면(옮겨 둔 profile.old-*만 있어도) 줄을 내지 않는다"

# ---------------------------------------------------------------- 아래 폴더의 세팅
section "세션 시작 점검: 바로 아래 폴더의 세팅 (동작 10, 3)"

# 동작 10 / 동등 분할(세팅 표식 둘: .claude/profile/, CLAUDE.local.md의 공통 규칙 절) / 한 표식만 보거나 옛 사본 경로를 가리키는 결함
# 동작 3 / 동등 분할(세션 폴더에 세팅 없음, 아래 폴더에만 있음) / 아래 폴더 안내만 내고 절차 스킬 안내를 빼는 결함
new_scn s14 ws; W=$P
mkdir -p "$W/alpha-app" "$W/beta-svc" "$W/gamma-plain"
mk_files "$W/alpha-app"; mk_git "$W/alpha-app"; mk_setup "$W/alpha-app"
mk_files "$W/beta-svc"; printf '# 개인 작업 규칙\n\n%s\n\n- 비밀 값을 출력하지 않는다.\n' "$BLOCK_HEAD" >"$W/beta-svc/CLAUDE.local.md"
mk_files "$W/gamma-plain"
nested_line_check() {  # <이름> <폴더 이름>
  local lines; lines=$(grep -F "$2" "$OUT")
  if [ -z "$lines" ]; then fail "$1" "그 폴더 이름이 든 줄이 없다. 종료 코드 $RC. 출력:"$'\n'"$(show "$OUT")"; return; fi
  if printf '%s\n' "$lines" | grep -q -E 'profile/(procedure|dials)\.md'; then fail "$1" "줄이 옛 절차 사본 경로를 가리킨다:"$'\n'"$lines"; return; fi
  if printf '%s\n' "$lines" | grep -E 'CLAUDE|규칙' | grep -q '읽'; then pass "$1"
  else hold "$1" "줄은 있으나 그 폴더의 규칙 문서를 읽으라는 말을 낱말로 찾지 못했다:"$'\n'"$lines"; fi
}
run_sc s14/startup "$W" "$H" '{"source":"startup"}'
nested_line_check "10 source=startup: .claude/profile/로 세팅한 아래 폴더 alpha-app을 알리고 그 규칙 문서를 읽으라고 한다" alpha-app
nested_line_check "10 source=startup: CLAUDE.local.md의 공통 규칙 절로 세팅한 아래 폴더 beta-svc를 알린다" beta-svc
expect_proc_call "3 세션 폴더에는 세팅이 없고 아래 폴더에만 있을 때, source=startup"
run_sc s14/resume "$W" "$H" '{"source":"resume"}'
nested_line_check "10 source=resume: 아래 폴더 alpha-app을 알린다" alpha-app
expect_proc_call "3 세션 폴더에는 세팅이 없고 아래 폴더에만 있을 때, source=resume"

# 동작 4, 11 / 경계값(세팅된 아래 폴더 300개, 긴 한글 이름) / 폴더 목록을 끝없이 늘어놓아 1만 자를 넘기거나 오래 걸리는 결함
new_scn s15 ws; W=$P
batch=()
for i in $(seq -w 1 300); do
  batch+=("$W/proj-$i-가나다라마바사아자차카타파하-boundary-long-folder-name/.claude/profile")
  if [ "${#batch[@]}" -ge 50 ]; then mkdir -p "${batch[@]}"; batch=(); fi
done
[ "${#batch[@]}" -gt 0 ] && mkdir -p "${batch[@]}"
sizes=""; over=""
for src in startup clear compact resume; do
  run_sc "s15/$src" "$W" "$H" "{\"source\":\"$src\"}"
  n=$(nchars "$OUT"); sizes+="$src=$n "
  [ "$n" -gt 10000 ] && over+="$src=$n "
done
size_verdict "4 세팅된 아래 폴더가 300개여도 안내가 네 source 모두 1만 자 이하" "$over" "$sizes"

# ---------------------------------------------------------------- 거절과 HOME
section "세션 시작 점검: 세팅을 거절한 프로젝트와 HOME (동작 3, 4, 호출 방법의 거절 판정)"

# 동작 3, 호출 방법 / 결정 표(거절 줄 있음: 절차 줄은 내고 진입 계기는 내지 않음) / 두 안내를 한 갈래로 묶어 둘 다 빼거나 둘 다 내는 결함 (주의 사항 표)
# 진입 계기 안내는 문구가 정해지지 않아, 세팅 없는 프로젝트(s1)의 출력에 나온 낱말($ENTRY_RE)로 알아본다. 거기서 못 알아보면 보류다.
# compact는 주의 사항 표가 가장 길다고 한 source라 같이 돌린다.
new_scn s16; mk_files "$P"; mk_git "$P"
printf '# 개인 메모\n\nhouse-rules: 세팅 안 함 (2026-11-20)\n' >"$P/CLAUDE.local.md"
for src in startup compact; do
  run_sc "s16/$src" "$P" "$H" "{\"source\":\"$src\"}"
  expect_proc_call "3 세팅을 거절한 프로젝트(CLAUDE.local.md에 거절 줄), source=$src: 절차 스킬을 부르라는 안내"
  no_entry_check "호출 방법 세팅을 거절한 프로젝트(CLAUDE.local.md에 거절 줄), source=$src: 진입 계기 안내를 내지 않는다"
  size_collect "s16/$src"
done

# 호출 방법의 거절 판정 / 동등 분할(거절 줄이 CLAUDE.md에) / CLAUDE.local.md만 보고 거절을 찾는 결함
new_scn s16b; mk_files "$P"; mk_git "$P"
printf '# 작업 규칙\n\nhouse-rules: 세팅 안 함 (2026-11-20)\n' >"$P/CLAUDE.md"
run_sc s16b/startup "$P" "$H" '{"source":"startup"}'
expect_proc_call "3 세팅을 거절한 프로젝트(CLAUDE.md에 거절 줄), source=startup: 절차 스킬을 부르라는 안내"
no_entry_check "호출 방법 세팅을 거절한 프로젝트(CLAUDE.md에 거절 줄), source=startup: 진입 계기 안내를 내지 않는다"
size_collect "s16b/startup"

# 동작 3, 호출 방법 / 결정 표(프로젝트 폴더가 HOME) / HOME이면 아무것도 내지 않거나 진입 계기를 내는 결함 (주의 사항 표)
# HOME은 Git Bash가 주는 꼴(posix)로, CLAUDE_PROJECT_DIR은 cygpath -m 꼴로 넘긴다. 실제 세션도 두 꼴이 다르다.
new_scn s17; mk_files "$P"
for src in startup compact; do
  run_sc "s17/$src" "$P" "$P" "{\"source\":\"$src\"}"
  expect_proc_call "3 프로젝트 폴더가 HOME, source=$src: 절차 스킬을 부르라는 안내 (HOME=$P)"
  no_entry_check "호출 방법 프로젝트 폴더가 HOME, source=$src: 진입 계기 안내를 내지 않는다"
  size_collect "s17/$src"
done

# 동작 4 / 경계값(1만 자, compact 포함) / 세팅 없음 밖의 갈래(블록 없는 세팅, 거절, HOME)에서 다른 문구를 실어 1만 자를 넘기는 결함
size_verdict "4 블록 없는 세팅, 거절, HOME의 안내도 1만 자 이하" "$X_OVER" "$X_SIZES"

# ---------------------------------------------------------------- 종료 코드
section "세션 시작 점검: 엉뚱한 입력과 종료 코드 (동작 11)"

# 동작 11 / 오류 추정 / 입력 JSON을 읽다 실패하면 0이 아닌 코드로 끝나는 결함
new_scn s18; mk_files "$P"
run_sc s18/badjson "$P" "$H" 'not json'
rc_check "11 stdin이 JSON이 아니어도 종료 코드 0"
# 동작 11 / 오류 추정 / source 분기에 기본 갈래가 없어 모르는 source에서 실패하는 결함
run_sc s18/unknown "$P" "$H" '{"source":"weird"}'
rc_check "11 모르는 source여도 종료 코드 0"
# 동작 11 / 오류 추정 / 프로젝트 폴더로 들어가지 못하면 실패하는 결함
run_sc s18/nodir "$TMPROOT/없는 폴더" "$H" '{"source":"startup"}'
rc_check "11 프로젝트 폴더가 없어도 종료 코드 0"

# 동작 11 / 위의 모든 실행을 모아 봄 / 어느 시나리오에서 0이 아닌 코드로 끝나거나 60초 안에 끝나지 않아 세션을 막는 결함
badrc=$(awk -F'\t' '$1 !~ /^s18\// && $2 != 0 {print $1 " 종료 코드 " $2 ($2==124 ? " (60초 안에 끝나지 않음)" : "")}' "$RUNS")
if [ -z "$badrc" ]; then pass "11 앞의 모든 시나리오에서 종료 코드 0 ($(grep -c . "$RUNS")번 실행)"
else fail "11 앞의 모든 시나리오에서 종료 코드 0" "$badrc"; fi

printf '\n통과 %d / 실패 %d / 판정 보류 %d\n' "$PASS" "$FAIL" "$HOLD"
[ "$FAIL" -eq 0 ] && exit 0
exit 1
