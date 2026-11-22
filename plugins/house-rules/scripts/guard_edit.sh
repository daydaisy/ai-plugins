#!/usr/bin/env bash
# PreToolUse 훅(Edit|Write|MultiEdit|NotebookEdit): 비밀 파일과 프로파일이 보호하는 파일의 편집을 막는다.
# 비밀 파일은 고정. 보호 확장자는 .claude/guard.conf 의 PROTECTED_EXT 에서 온다.

# 입력은 cat 으로 읽는다. 이유는 guard_bash.sh 머리에 있다. 입력이 비면 확인할 수 없으니 막는다.
payload=$(cat)
if [ -z "$payload" ]; then
  printf 'STOP: 보안 훅이 입력을 받지 못해 어떤 파일을 고치는지 확인할 수 없습니다. 확인하지 못한 편집은 하지 않습니다. 계속되면 플러그인을 다시 설치하거나 claude plugin uninstall house-rules 로 끄세요.\n' >&2
  exit 2
fi
case $0 in */*) HOOK_DIR=${0%/*} ;; *) HOOK_DIR=. ;; esac
. "$HOOK_DIR/guard_lib.sh"

path=$(json_str file_path "$payload") || path=$(json_str notebook_path "$payload") || exit 0
[ -z "$path" ] && exit 0

cwd=$(json_str cwd "$payload") || cwd=${CLAUDE_PROJECT_DIR:-$PWD}
# 설정은 고치는 파일의 폴더에서 위로 올라가며 찾는다. 세션을 상위 폴더에서 열어도 그 프로젝트의 guard.conf 가 듣는다.
# 거기서 못 찾으면 세션 폴더의 설정을 쓴다. 상대 경로나 .. 이 든 경로는 세션 폴더에서 찾는다.
GUARD_CONF_FILE=""
if [[ $path =~ ^(/|[A-Za-z]:) ]] && [[ $path != *..* ]]; then load_guard_conf "${path%[/\\]*}"; fi
[ -n "$GUARD_CONF_FILE" ] || load_guard_conf "$cwd"

if is_secret "$path"; then
  block "'$path' 는 비밀 값이 들어가는 파일이라 고치지 않습니다. 어떤 변수가 필요한지 사용자에게 알리고 사용자가 직접 넣게 하세요. 예시 파일(.env.example)은 고쳐도 됩니다."
fi

if is_protected_ext "$path"; then
  block "'$path' 는 도구가 관리하는 파일이라 텍스트로 고치지 않습니다. 사용자에게 어디서 무엇을 해야 하는지 안내하세요."
fi

exit 0
