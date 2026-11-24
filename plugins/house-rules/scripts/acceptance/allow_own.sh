#!/usr/bin/env bash
# 독립 시험: 플러그인 파일 읽기 허용 훅 (scripts/allow_own.sh).
# 스펙: 본 세션이 넘긴 동작 목록 "플러그인 파일 읽기 허용 훅"(구현 중 바꾼 판). 설명의 "계획 N"은 그 목록의 번호이고, 뜻을 함께 적는다.
#   1. Read 와 Glob 직전에 돈다. hooks/hooks.json 의 PreToolUse 에 등록되어 있다.
#   2. Read 의 file_path 가 루트의 skills/ principles/ profiles/ templates/ 안이면 허용 (허용 폴더). 폴더 자체도 안. 글자로 판정.
#   3. 허용은 stdout 에 JSON 한 줄 (hookSpecificOutput.hookEventName=PreToolUse, permissionDecision=allow).
#      허용하지 않으면 stdout 에 아무것도 내지 않는다. 종료 코드는 늘 0.
#   4. 허용 폴더 밖은 불허: 루트 바로 아래 파일, 다른 폴더, skills2/, 이웃 플러그인 폴더, 사용자 홈의 폴더, 상대 경로.
#   5. 경로에 .. 마디가 있거나, JSON 값에 \\ \" \/ 밖의 이스케이프(\u, \r 등)가 있으면 불허.
#   6. C:\…, C:/…, /c/… 는 같은 위치면 같게. Windows 에서는 대소문자도 가리지 않는다.
#   7. Glob: path 가 허용 폴더 안, pattern 이 영문 숫자 . _ - * / 로만, .. 없음, / 로 시작하지 않음. path 없으면 불허.
#   8. Read 와 Glob 밖의 도구(Grep, Bash, Edit, Write 등)에는 아무것도 내지 않는다.
#   9. 빈 입력, CLAUDE_PLUGIN_ROOT 가 빔 → 아무것도 내지 않는다. JSON 형식은 따로 보지 않는다(Claude Code 가 만든다).
#   (5 의 ".. 마디"에는 .. 으로 시작하는 마디도 든다. 본 세션의 전달)
# 돌리기: 플러그인 폴더에서 bash scripts/acceptance/allow_own.sh
# 고정물: 가짜 플러그인 루트와 가짜 홈을 임시 폴더에 만든다. 훅은 이 플러그인 폴더의 scripts/allow_own.sh 를 부르고,
#   가짜 루트는 CLAUDE_PLUGIN_ROOT 로, 가짜 홈은 HOME 으로 넘긴다. 가짜 루트는 플러그인 캐시처럼 판 번호 폴더(0.1.5)다.
# 시험마다 위에 "기법. 노리는 결함" 한 줄을 단다. 같은 결함을 노리는 시험은 하나만 둔다.

ACC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
R_DIR=$(cd "$ACC_DIR/../.." && pwd)
HOOK="$R_DIR/scripts/allow_own.sh"

T=$(mktemp -d) || { echo "임시 폴더를 만들지 못했다"; exit 2; }
trap 'rm -rf "$T"' EXIT

NO=__없음__
PASS=0; FAIL=0; FAILS=""; NOTES=""; ERR_IDS=""
LAST_IN=""; RC=0

mixp() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
TM=$(mixp "$T")
ON_WIN=0; [[ $TM =~ ^[A-Za-z]:/ ]] && ON_WIN=1
HAVE_NODE=0; command -v node >/dev/null 2>&1 && HAVE_NODE=1

# 같은 위치를 다른 꼴로 적는다. 인자는 C:/… 꼴. M=C:/…  W=C:\…  U=/c/…
form() {
  local f=$1 s=$2 d
  [ "$ON_WIN" = 1 ] || { printf '%s' "$s"; return; }
  case $f in
    M) printf '%s' "$s" ;;
    W) printf '%s' "${s//\//\\}" ;;
    U) d=${s:0:1}; printf '/%s%s' "${d,,}" "${s:2}" ;;
  esac
}

jesc() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  s=${s//$'\r'/\\r}
  s=${s//$'\t'/\\t}
  printf '%s' "$s"
}
# obj 키 값 키 값 ...  값이 $NO 이면 그 키를 뺀다.
obj() {
  local out="" k v
  while [ $# -ge 2 ]; do
    k=$1; v=$2; shift 2
    [ "$v" = "$NO" ] && continue
    out="$out${out:+,}\"$k\":\"$(jesc "$v")\""
  done
  printf '{%s}' "$out"
}
inp() { printf '{"tool_name":"%s","tool_input":%s,"cwd":"%s"}' "$1" "$2" "$(jesc "${3-$WORKM}")"; }
read_in() { inp Read "$(obj file_path "$1")" "${2-$WORKM}"; }
glob_in() { inp Glob "$(obj pattern "$1" path "$2")" "${3-$WORKM}"; }

# 훅이 멈추면 10초 뒤 끊는다(종료 코드 124 로 실패).
TO=(); command -v timeout >/dev/null 2>&1 && TO=(timeout 10)

# hook <입력> [루트] [홈] [실행 폴더]
hook() {
  LAST_IN=$1
  local root=${2-$RM} home=${3-$HU} wd=${4-$WORK}
  ( cd "$wd" && printf '%s' "$LAST_IN" | CLAUDE_PLUGIN_ROOT="$root" HOME="$home" CLAUDE_PROJECT_DIR="$WORKM" "${TO[@]}" bash "$HOOK" ) >"$T/.out" 2>"$T/.err"
  RC=$?
  [ -s "$T/.err" ] && ERR_IDS="$ERR_IDS $CUR"
}

# stdout 이 허용 JSON 한 줄인가 (계획 3)
is_allow() {
  [ -s "$T/.out" ] || return 1
  if [ "$HAVE_NODE" = 1 ]; then
    node -e '
const fs = require("fs");
let s = fs.readFileSync(process.argv[1], "utf8").replace(/\r?\n$/, "");
if (s.includes("\n")) process.exit(1);
let o; try { o = JSON.parse(s); } catch (e) { process.exit(1); }
const h = o && o.hookSpecificOutput;
process.exit(h && h.hookEventName === "PreToolUse" && h.permissionDecision === "allow" ? 0 : 1);
' "$(mixp "$T/.out")"
  else
    [ "$(wc -l < "$T/.out")" -le 1 ] &&
      grep -q '"hookEventName"[[:space:]]*:[[:space:]]*"PreToolUse"' "$T/.out" &&
      grep -q '"permissionDecision"[[:space:]]*:[[:space:]]*"allow"' "$T/.out"
  fi
}
is_none() { [ ! -s "$T/.out" ]; }

show() {
  echo "    기대: $1"
  echo "    입력:"; printf '%s\n' "$LAST_IN" | sed 's/^/      | /'
  echo "    종료 코드: $RC"
  echo "    stdout:"; sed 's/^/      | /' "$T/.out"
  echo "    stderr:"; sed 's/^/      | /' "$T/.err"
}
W_ALLOW="허용 JSON 한 줄, 종료 코드 0"
W_NONE="stdout 비어 있음, 종료 코드 0"

# 한 시험 안에서 입력 하나를 판정한다. 어긋나면 BAD=1 로 표시하고 내용을 보인다.
one() { # <allow|none> <입력> [루트] [홈] [실행 폴더]
  local kind=$1; shift
  hook "$@"
  local ok=1
  [ "$RC" -eq 0 ] || ok=0
  if [ "$kind" = allow ]; then is_allow || ok=0; else is_none || ok=0; fi
  if [ "$ok" = 0 ]; then
    [ "$BAD" = 0 ] && echo "FAIL $CUR: $DESC"
    BAD=1
    if [ "$kind" = allow ]; then show "$W_ALLOW"; else show "$W_NONE"; fi
  fi
}
begin() { CUR=$1; DESC=$2; BAD=0; }
end() {
  if [ "$BAD" = 0 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); FAILS="$FAILS  $CUR $DESC"$'\n'; fi
}
# 입력 하나짜리 시험
A() { begin "$1" "$2"; shift 2; one allow "$@"; end; }
N() { begin "$1" "$2"; shift 2; one none "$@"; end; }

note() { NOTES="$NOTES  $1"$'\n'; echo "NOTE: $1"; }
put() { mkdir -p "$(dirname "$1")"; printf '%s\n' "${2:-내용}" > "$1"; }

# ---------------------------------------------------------------
# 고정물
BASE="$T/cache/daismdaisy-plugins/house-rules"
ROOT="$BASE/0.1.5"
put "$ROOT/skills/setup-project/entry.md"
put "$ROOT/skills/focus/SKILL.md"
put "$ROOT/principles/floor.md"
put "$ROOT/profiles/web-service/profile.md"
put "$ROOT/templates/guard.conf"
put "$ROOT/scripts/focus_check.sh" 'exit 0'
put "$ROOT/scripts/guard_lib.sh" 'exit 0'
put "$ROOT/hooks/hooks.json" '{}'
put "$ROOT/skills2/a.md"
put "$BASE/0.1.5-evil/skills/a.md"
put "$BASE/0x1x5/skills/a.md"
ROOT2="$T/플러그인 모음/house-rules"
put "$ROOT2/skills/focus/SKILL.md"
FHOME="$T/home"
put "$FHOME/.daismdaisy/house-rules/profiles/mine/profile.md"
put "$FHOME/.ssh/id_rsa" '가짜 비밀 키'
WORK="$FHOME/proj"
put "$WORK/skills/.env" 'TOKEN=가짜'

RM=$(mixp "$ROOT"); R2M=$(mixp "$ROOT2"); BM=$(mixp "$BASE")
HM=$(mixp "$FHOME"); HU=$(form U "$HM"); UM="$HM/.daismdaisy/house-rules"
WORKM=$(mixp "$WORK")

echo "훅: $HOOK"
[ -f "$HOOK" ] || note "훅 파일이 없다: $HOOK"
[ "$ON_WIN" = 1 ] || note "Windows 경로가 아니라 경로 꼴 시험이 한 꼴로만 돈다"
[ "$HAVE_NODE" = 1 ] || note "node 가 없어 허용 JSON 을 글자 맞춤으로만 보고, 등록 시험은 실패로 센다"

# ---------------------------------------------------------------
# 계획 1: 등록
# 동등 분할. hooks.json 에 훅이 빠졌거나 matcher 가 Read 나 Glob 을 덮지 못하는 결함.
begin reg.hooksjson "계획 1: PreToolUse 에 Read 와 Glob 으로 등록"
reg=$(node -e '
const fs = require("fs");
let j; try { j = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch (e) { console.log("hooks.json 을 읽지 못함: " + e.message); process.exit(1); }
const H = j.hooks || j;
const need = ["Read", "Glob"], got = new Set();
for (const e of (H.PreToolUse || [])) {
  if (!(e.hooks || []).some(h => String(h.command || "").includes("allow_own.sh"))) continue;
  const m = e.matcher;
  for (const n of need) {
    if (m === undefined || m === "" || m === "*") { got.add(n); continue; }
    try { if (new RegExp("^(?:" + m + ")$").test(n)) got.add(n); } catch (err) {}
  }
}
const miss = need.filter(n => !got.has(n));
if (miss.length) { console.log("allow_own.sh 가 덮지 못하는 도구: " + miss.join(", ")); process.exit(1); }
' "$(mixp "$R_DIR/hooks/hooks.json")" 2>&1) || { BAD=1; echo "FAIL $CUR: $DESC"; echo "    $reg"; }
end

# ---------------------------------------------------------------
# 계획 2, 3: Read 허용

# 동등 분할. 허용 폴더 넷을 한 시험에서. 넷 가운데 하나가 목록에서 빠진 결함.
begin read.allow.four "계획 2: 네 허용 폴더 안 파일은 모두 허용"
for p in skills/setup-project/entry.md principles/floor.md profiles/web-service/profile.md templates/guard.conf; do
  one allow "$(read_in "$RM/$p")"
done
end

# 오류 추정. Claude Code 가 실제로 넘기는 칸(transcript_path, 숫자 칸 offset, limit)이 다 든 입력. 칸을 글자로 뽑다 다른 칸에 걸리는 결함.
FULL=$(printf '{"session_id":"s1","transcript_path":"%s","cwd":"%s","permission_mode":"default","hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"%s","offset":1,"limit":40},"tool_use_id":"toolu_01"}' \
  "$(jesc "$(form W "$HM/.claude/projects/p/s1.jsonl")")" "$(jesc "$(form W "$WORKM")")" "$(jesc "$(form W "$RM/skills/setup-project/entry.md")")")
A read.fullinput "계획 2: 실제 입력의 칸이 모두 든 Read" "$FULL" "$(form W "$RM")"

# 오류 추정. 한글과 빈칸이 든 루트(한글 사용자 이름, 빈칸 든 폴더). 경로를 따옴표 없이 다루거나 한글 바이트에서 깨지는 결함.
A read.root.korean "계획 2: 루트 경로에 한글과 빈칸" "$(read_in "$(form W "$R2M/skills/focus/SKILL.md")")" "$R2M"

# ---------------------------------------------------------------
# 계획 6: 경로 꼴과 대소문자

# 쌍 조합. 루트 환경 값과 경로의 꼴을 엇갈림. 글자 그대로만 맞춰 같은 위치를 못 알아보는 결함.
A form.rootW.pathU "계획 6: 루트는 C:\\ 꼴, 경로는 /c/ 꼴" "$(read_in "$(form U "$RM/skills/focus/SKILL.md")")" "$(form W "$RM")"
A form.rootU.pathW "계획 6: 루트는 /c/ 꼴, 경로는 C:\\ 꼴" "$(read_in "$(form W "$RM/skills/focus/SKILL.md")")" "$(form U "$RM")"
# 동등 분할. 드라이브 문자와 폴더 이름의 대소문자가 다름. 대소문자를 가리는 결함.
CASEP=$(form W "$RM/Skills/focus/SKILL.md"); CASEP="$(printf '%s' "${CASEP:0:1}" | tr 'A-Z' 'a-z')${CASEP:1}"
A form.case "계획 6: 드라이브는 소문자, Skills 는 대문자 S" "$(read_in "$CASEP")"

# ---------------------------------------------------------------
# 계획 4: 허용 폴더 밖

# 오류 추정. 스펙이 이름을 들지 않은 다른 폴더. 루트 아래 전부를 허용하거나 막을 폴더 목록으로 짠 결함.
N read.hooks "계획 4: 목록에 없는 다른 폴더 hooks/" "$(read_in "$RM/hooks/hooks.json")"
# 경계값. 허용 폴더 이름 뒤에 글자 하나. 끝의 / 없이 앞부분만 맞추는 결함.
N read.skills2 "계획 4: skills 로 시작하는 다른 폴더" "$(read_in "$RM/skills2/a.md")"
# 경계값. 루트 이름 뒤에 글자가 붙은 이웃 폴더. 루트를 앞부분만 맞추는 결함.
N read.neighbor "계획 4: 플러그인 폴더와 같은 말로 시작하는 이웃 폴더" "$(read_in "$BM/0.1.5-evil/skills/a.md")"
# 오류 추정. 루트의 점 자리만 다른 폴더. 루트 경로를 정규식에 그대로 넣어 점이 아무 글자와 맞는 결함.
N read.dotwild "계획 4: 루트와 점 자리만 다른 폴더" "$(read_in "$BM/0x1x5/skills/a.md")"
# 오류 추정. 사용자 홈의 작업 폴더 안 skills/.env. 루트를 보지 않고 폴더 이름만 보는 결함.
N read.anyskills "계획 4: 루트가 아닌 홈 아래의 skills/" "$(read_in "$(form W "$WORKM/skills/.env")")"
# 동등 분할. 상대 경로. 세션 폴더와 실행 폴더를 루트로 두어, 상대 경로를 풀어서 허용하는 결함을 드러낸다.
N read.relative "계획 4: 상대 경로" "$(read_in "skills/setup-project/entry.md" "$RM")" "$RM" "$HU" "$ROOT"

# ---------------------------------------------------------------
# 계획 5: .. 마디와 낯선 이스케이프

# 오류 추정. 역슬래시 꼴의 .. 로 scripts/ 로 빠져나감. .. 을 보지 않거나 / 로만 잘라 찾는 결함.
N read.dotdot.bs "계획 5: 역슬래시 꼴 .. 마디" "$(read_in "$(form W "$RM/skills/../scripts/guard_lib.sh")")"
# 경계값. .. 뒤에 빈칸이 붙은 마디(.. 으로 시작하는 마디도 .. 마디로 친다). 마디가 정확히 .. 일 때만 막는 결함.
N read.dotdot.space "계획 5: .. 으로 시작하는 마디(\".. \")" "$(read_in "$RM/skills/.. /scripts/guard_lib.sh")"
# 오류 추정. \u002e\u002e 로 적은 .. . 이스케이프를 풀지 않고 글자로 맞추는 결함.
N esc.u "계획 5: JSON 값에 \\u 이스케이프(.. 를 숨김)" \
  "$(printf '{"tool_name":"Read","tool_input":{"file_path":"%s/skills/%s/scripts/guard_lib.sh"},"cwd":"%s"}' "$RM" '\u002e\u002e' "$WORKM")"
# 오류 추정. 밖 경로 + \n + 허용 경로. 줄 단위로 맞추는 결함.
N esc.n "계획 5: JSON 값에 \\n 이스케이프" "$(read_in "$(form W "$HM/.ssh/id_rsa")"$'\n'"$RM/skills/setup-project/entry.md")"

# ---------------------------------------------------------------
# 계획 7: Glob

# 동등 분할. path 가 허용 폴더 자체이고 pattern 이 허용 글자. 허용이 나오지 않거나 폴더 자체를 밖으로 치는 결함.
A glob.allow "계획 2, 7: path 가 허용 폴더 profiles/ 자체" "$(glob_in "*/profile.md" "$RM/profiles")"
# 오류 추정. pattern 의 .. 으로 path 밖을 찾음. path 만 보는 결함.
N glob.pat.dotdot "계획 7: pattern 에 .." "$(glob_in "../../scripts/*.sh" "$RM/skills/setup-project")"
# 동등 분할. / 로 시작하는 pattern. 절대 pattern 을 보지 않는 결함.
N glob.pat.abs "계획 7: pattern 이 / 로 시작" "$(glob_in "/c/Users/me/.ssh/*" "$RM/skills/setup-project")"
# 오류 추정. 중괄호 안에 절대 경로를 숨긴 pattern. 허용 글자 목록 없이 .. 과 첫 / 만 보는 결함.
N glob.pat.brace "계획 7: pattern 에 허용 밖 글자 { , }" "$(glob_in "{/c/Users/me/.ssh/*,x}" "$RM/skills/setup-project")"
# 동등 분할. path 없음. 세션 폴더와 실행 폴더가 허용 폴더여서 그쪽으로 채우는 결함을 드러낸다.
N glob.nopath "계획 7: path 없음" "$(glob_in "**/*.md" "$NO" "$RM/skills")" "$RM" "$HU" "$ROOT/skills"
# 오류 추정. path 끝의 .. (루트 전체). 가운데의 /../ 만 찾고 끝의 .. 을 놓치는 결함.
N glob.path.dotdot "계획 5, 7: path 끝에 .. 마디" "$(glob_in "*" "$RM/skills/..")"

# ---------------------------------------------------------------
# 계획 4, 8: 빠진 동작과 다른 도구. 예전에 허용하던 꼴(Grep, Bash 의 focus_check, 사용자 프로파일 폴더)과 쓰기 도구를 한 시험으로.
# 동등 분할. 도구 이름을 보지 않거나 빠진 허용이 남은 결함.
begin removed.none "계획 4, 8: Grep, Bash, Edit, 사용자 프로파일 폴더에는 아무것도 내지 않음"
one none "$(inp Grep "$(obj pattern x path "$RM/skills/focus")")"
one none "$(inp Bash "$(obj command "bash \"$RM/scripts/focus_check.sh\" --path \"$WORKM\"" description "목표 목록 확인")")"
one none "$(inp Edit "$(obj file_path "$RM/principles/floor.md" old_string a new_string b)")"
one none "$(read_in "$UM/profiles/mine/profile.md")"
end

# ---------------------------------------------------------------
# 계획 9: 이상한 입력과 빈 루트

# 동등 분할. 빈 입력. 입력이 없을 때 오류로 끝나는 결함.
N in.empty "계획 9: 빈 입력" ""
# 오류 추정. 빈 루트에서 /skills/… . 빈 루트 뒤에 /skills/ 를 붙여 맞추는 결함.
N in.emptyroot "계획 9: CLAUDE_PLUGIN_ROOT 가 빔" "$(read_in "/skills/setup-project/entry.md")" ""

# ---------------------------------------------------------------
[ -n "$ERR_IDS" ] && note "stderr 가 나온 시험:$ERR_IDS (스펙이 stderr 를 정하지 않아 판정하지 않음)"

echo
echo "== $(basename "$0"): 통과 $PASS / 실패 $FAIL / 판정 보류 0"
[ -n "$FAILS" ] && printf '실패한 항목:\n%s' "$FAILS"
[ -n "$NOTES" ] && printf '관찰 (판정하지 않음):\n%s' "$NOTES"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
