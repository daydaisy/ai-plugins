#!/usr/bin/env bash
# PreToolUse 훅(Read|Glob): 플러그인이 자기 문서를 읽을 때 권한 창이 뜨지 않게 허용을 돌려준다.
# 스킬은 플러그인 폴더의 문서와 프로파일을 경로로 읽는데, 그 폴더는 작업 폴더 밖이라 Claude Code 가 매번 묻는다.
# 플러그인은 허용 규칙을 실을 수 없어서 훅이 허용을 돌려준다.
#
# 허용: 플러그인의 skills/ principles/ profiles/ templates/ 안의 읽기. 그 밖에는 아무것도 내지 않아 평소대로 묻는다.
# 의심스러우면 허용하지 않는다. 경로를 풀어서 따지지 않고, .. 이나 낯선 이스케이프가 있으면 그냥 넘긴다.
# 외부 프로세스를 띄우지 않는다. 읽기마다 돈다.

payload=$(cat)

# "key":"value" 의 값. \\ \" \/ 밖의 이스케이프가 있으면 실패한다(풀지 않은 이스케이프는 실제 경로와 다르게 보인다)
val() {
  local re v bs=$'\x0e'
  re="\"$1\"[[:space:]]*:[[:space:]]*\"(([^\"\\\\]|\\\\.)*)\""
  [[ $payload =~ $re ]] || return 1
  v=${BASH_REMATCH[1]}; v=${v//\\\\/$bs}; v=${v//\\\"/\"}; v=${v//\\\//\/}
  [[ $v == *\\* ]] && return 1
  printf '%s' "${v//$bs/\\}"
}

# 비교할 꼴: 구분자는 /, Git Bash 의 /c/… 는 c:/…, Windows 면 소문자. .. 으로 시작하는 마디나 제어 문자가 있으면 실패한다
# (".. " 처럼 끝에 빈칸이 붙어도 Windows 와 경로 정리가 빈칸을 잘라 .. 이 된다)
norm() {
  local p=${1//\\//}
  [[ $p == *[[:cntrl:]]* || /$p == */..* ]] && return 1
  [[ $p =~ ^/([A-Za-z])(/.*)$ ]] && p="${BASH_REMATCH[1]}:${BASH_REMATCH[2]}"
  [[ $OSTYPE == msys* || $OSTYPE == cygwin* ]] && p=${p,,}
  printf '%s' "$p"
}

root=$(norm "${CLAUDE_PLUGIN_ROOT:-}") || exit 0
[[ $root == /* || $root =~ ^[a-zA-Z]:/ ]] || exit 0

inside() {
  local p d
  p=$(norm "$1") || return 1
  for d in skills principles profiles templates; do
    [[ $p == "$root/$d" || $p == "$root/$d/"* ]] && return 0
  done
  return 1
}

allow() {
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"house-rules 플러그인의 문서입니다"}}'
  exit 0
}

case $(val tool_name) in
  Read) p=$(val file_path) && inside "$p" && allow ;;
  # 패턴은 영문, 숫자, . _ - * / 만. .. 과 맨 앞의 / 는 안 된다(path 밖을 가리킬 수 없게)
  Glob) p=$(val path) && g=$(val pattern) && [[ $g =~ ^[A-Za-z0-9._*/-]+$ && $g != *..* && $g != /* ]] && inside "$p" && allow ;;
esac
exit 0
