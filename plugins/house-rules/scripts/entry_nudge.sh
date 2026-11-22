#!/usr/bin/env bash
# PostToolUse 훅(Edit|Write|MultiEdit|NotebookEdit): 세팅 없는 저장소에서 진입 계기에 해당하는 쓰기가 있었으면 Claude 에게 한 줄을 알린다.
# 지시문(session_check.sh 의 안내, setup-project 의 entry.md)이 놓친 경우를 받는 그물이다. 막지 않는다. 사용자에게 보이지 않는다.
#
# 알리는 때 (종류마다 세션에 한 번)
#   src   소스 파일이나 매니페스트를 새로 썼다. 또는 기존 소스 파일을 서로 다른 둘째 파일까지 고쳤다
#   repo  저장소 운영 문서(CONTRIBUTING, CLAUDE.md, README, .github/ 아래)를 새로 썼다
# 알리지 않는 때
#   서브에이전트의 쓰기. 사용자와 말할 수 없는 쪽이다. 기록도 남기지 않아 본 세션의 다음 쓰기에서 다시 본다
#   저장소(.git) 밖의 파일, .claude/ 나 빌드 산출물 폴더 안의 파일
#   세팅이 있거나 "세팅 안 함" 줄이 있는 곳 (guard_lib.sh 의 harness_state)
#   세션 기록을 둘 곳이 없을 때. 되풀이해 알리느니 알리지 않는다
# 판정이 거칠어도 된다. 받는 쪽은 Claude 이고, 계기가 아니면 무시하라고 문구에 적는다.
# 어떤 경우에도 종료 코드는 0 이다. 이 훅 때문에 도구가 실패로 보이면 안 된다.

# 입력은 cat 으로 읽는다. 이유는 guard_bash.sh 머리에 있다. 이 훅은 알림용이라 입력이 비면 조용히 끝낸다.
payload=$(cat)
[ -z "$payload" ] && exit 0
head=${payload:0:6000}

[[ $head == *'"agent_id"'* ]] && exit 0

case $0 in
  */*) HOOK_DIR=${0%/*} ;;
  *\\*) HOOK_DIR=${0%\\*} ;;
  *) HOOK_DIR=. ;;
esac
. "$HOOK_DIR/guard_lib.sh" 2>/dev/null || exit 0

path=$(json_str file_path "$head") || path=$(json_str notebook_path "$head") || exit 0
[ -z "$path" ] && exit 0
path=${path//\\//}
name=${path##*/}
dir=${path%/*}
[ "$dir" = "$path" ] && exit 0

created=0
[[ $payload == *'"tool_response":{"type":"create"'* ]] && created=1

SRC_EXT='kt|kts|java|gradle|py|ipynb|ts|tsx|js|jsx|mjs|cjs|vue|svelte|go|rs|c|h|cc|cpp|hpp|cs|swift|m|mm|dart|rb|php|scala|sql|sh|ps1|html|css|scss|lua|r|jl|ex|exs|hs|clj|zig'
MANIFEST='package\.json|pyproject\.toml|requirements\.txt|Cargo\.toml|go\.mod|pom\.xml|Gemfile|composer\.json|pubspec\.yaml|CMakeLists\.txt|Makefile|Dockerfile'
REPO_DOC='CONTRIBUTING(\.md)?|CLAUDE\.md|README(\.md)?|CODEOWNERS'
RE_SRC="\.(${SRC_EXT})$"; RE_MANIFEST="^(${MANIFEST})$"; RE_REPO="^(${REPO_DOC})$"

kind=""; is_src=0
shopt -s nocasematch
if [[ $name =~ $RE_SRC || $name =~ $RE_MANIFEST ]]; then is_src=1; fi
if [ "$created" = 1 ] && { [[ $name =~ $RE_REPO ]] || [[ "/$dir/" == */.github/* ]]; }; then kind=repo; fi
shopt -u nocasematch
[ "$is_src" = 1 ] && [ "$created" = 1 ] && kind=src
[ -z "$kind" ] && [ "$is_src" = 0 ] && exit 0

# 저장소 안인가. 파일의 폴더에서 위로 올라가며 .git 을 찾는다
d=$dir; in_repo=0
while :; do
  [ -e "$d/.git" ] && { in_repo=1; break; }
  parent=${d%/*}
  { [ -z "$parent" ] || [ "$parent" = "$d" ] || [ "${d%:}" != "$d" ]; } && break
  d=$parent
done
[ "$in_repo" = 1 ] || exit 0

# 세팅 폴더, git 내부, 받아 온 의존성, 빌드 산출물은 보지 않는다. 저장소 최상위에서 본 경로만 본다
case "${dir#"$d"}/" in
  */.claude/*|*/.git/*|*/node_modules/*|*/build/*|*/dist/*|*/target/*|*/.venv/*|*/venv/*|*/__pycache__/*) exit 0 ;;
esac

# 세션 기록을 둘 곳. 세션의 임시 폴더가 먼저, 없으면 플러그인 데이터 폴더
sid=$(json_str session_id "$head") || exit 0
[[ $sid =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
st=$(json_str scratchpad_dir "$head") || st=""
st=${st//\\//}
# 세션의 임시 폴더 안에 쓴 파일은 프로젝트의 것이 아니다
[ -n "$st" ] && [[ "$path" == "$st"/* ]] && exit 0
[ -n "$st" ] || st=${CLAUDE_PLUGIN_DATA:+$CLAUDE_PLUGIN_DATA/nudge}
[ -n "$st" ] || exit 0
st=${st//\\//}

# 이 세션에서 이미 알린 종류면 끝. 파일을 읽기 전에 거른다. 기존 소스 수정은 착수(src)로 이어지므로 src 기록을 본다
[ -e "$st/ph-nudge-$sid-${kind:-src}" ] && exit 0

harness_state "$dir"
[ "$HARNESS_STATE" = none ] || exit 0

[ -d "$st" ] || mkdir -p "$st" 2>/dev/null || exit 0

# 기존 소스를 고친 경우: 서로 다른 둘째 파일부터 착수로 본다. 한 파일만 고치는 작은 수정은 계기가 아니다
if [ -z "$kind" ]; then
  first_file="$st/ph-nudge-$sid-first"
  if [ -f "$first_file" ]; then
    IFS= read -r first < "$first_file"
    [ "$first" = "$path" ] && exit 0
    kind=src
  else
    printf '%s\n' "$path" > "$first_file" 2>/dev/null
    exit 0
  fi
fi

mark="$st/ph-nudge-$sid-$kind"
: > "$mark" 2>/dev/null || exit 0

entry="${CLAUDE_PLUGIN_ROOT:-${HOOK_DIR%/scripts}}/skills/setup-project/entry.md"
entry=${entry//\\//}
SAFE_NAME='^[A-Za-z0-9._ -]+$'
[[ $name =~ $SAFE_NAME ]] && shown="$name" || shown="파일"

case $kind in
  src)  what="[house-rules 착수] 이 저장소에는 작업 세팅이 없고, 방금 쓴 $shown 로 이 세션의 소스 작업이 시작됐다." ;;
  repo) what="[house-rules 프로젝트 세팅] 이 저장소에는 작업 세팅이 없고, 방금 저장소 운영 문서 $shown 을 새로 썼다." ;;
esac
rest="이 작업의 계획 메시지에 세팅 줄을 이미 실었으면 무시한다. 아직이면 하던 일을 끝낸 뒤 보고 끝에 세팅 줄을 싣고 다음 답을 기다린다. 이때 침묵은 승낙이 아니다. 방법은 $entry 에 있다. 그 파일의 계기 표로 보아 계기가 아니거나, 사용자가 세팅을 뺐거나, 저장소 밖 실험이나 일회성 스크립트이거나, 사용자 없이 도는 세션이면 무시한다."
printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"%s %s"}}' "$what" "$rest"
exit 0
