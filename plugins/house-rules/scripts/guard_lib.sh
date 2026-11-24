#!/usr/bin/env bash
# guard_bash.sh, guard_edit.sh, session_check.sh 가 함께 쓰는 것. 비밀 파일 판별, 세팅 표식, 설정 읽기, 차단 출력.
# 외부 프로세스를 띄우지 않는다. Windows 에서 프로세스 생성 비용이 커서 명령 한 번에 수백 ms 가 붙는다.

# ── 비밀 파일 (고정. 설정으로 끌 수 없다) ──
# 파일 이름으로 판별. 경로 구분자는 / 와 \ 둘 다.
SECRET_FILE='(^|[/\\])(\.env|\.env\.[^/\\]+|[^/\\]*\.(pem|key|keystore|jks|p12|ppk)|credentials\.json|[^/\\]*credentials[^/\\]*\.json|\.credentials|\.git-credentials|\.netrc|\.npmrc|\.pypirc|id_(rsa|dsa|ecdsa|ed25519)(\.pub)?)$'
# 이 디렉터리 안의 모든 파일
SECRET_DIR='(^|[/\\])(\.ssh|\.aws|\.azure|secrets|\.config[/\\]gcloud|\.gnupg)([/\\]|$)'
# 특정 경로
SECRET_PATH='(^|[/\\])(\.git[/\\]config|\.kube[/\\]config|\.docker[/\\]config\.json)$'
# 비밀이 아닌 예시 파일
ENV_EXAMPLE='(^|[/\\])\.env(\.[^/\\]*)?\.(example|sample|template|dist|defaults)$'

# 따옴표를 벗긴 경로가 비밀 파일인가
is_secret() {
  local p=$1
  p=${p#\"}; p=${p%\"}; p=${p#\'}; p=${p%\'}
  [ -z "$p" ] && return 1
  shopt -s nocasematch
  local r=1
  if [[ $p =~ $ENV_EXAMPLE ]]; then r=1
  elif [[ $p =~ $SECRET_FILE || $p =~ $SECRET_DIR || $p =~ $SECRET_PATH ]]; then r=0
  fi
  shopt -u nocasematch
  return $r
}

# 프로파일이 보호하는 확장자(PROTECTED_EXT)인가. 쓰기만 막는다.
is_protected_ext() {
  [ -z "$PROTECTED_EXT" ] && return 1
  local p=$1
  p=${p#\"}; p=${p%\"}; p=${p#\'}; p=${p%\'}
  shopt -s nocasematch
  local r=1
  [[ $p =~ \.(${PROTECTED_EXT})$ ]] && r=0
  shopt -u nocasematch
  return $r
}

# ── 세팅 표식 ──
# 세팅이 있다: .claude/profile/ 폴더, 또는 CLAUDE.md·CLAUDE.local.md 의 HARNESS_MARK 절.
# 세팅을 거절했다: CLAUDE.md·CLAUDE.local.md 의 HARNESS_DECLINE 줄. 세션 점검이 조용해진다.
HARNESS_MARK='공통 규칙 (house-rules)'
HARNESS_DECLINE='house-rules: 세팅 안 함'

# 파일 안에 글자가 있는가. grep 을 띄운다. 큰 파일에서는 bash 로 읽는 것보다 빠르다.
# 자주 도는 길(명령마다 도는 검사)에서는 부르지 않는다. 세션 점검과, 개인 세팅 파일로 보이는 경로를 만났을 때만 쓴다.
file_has() {
  [ -f "$1" ] || return 1
  grep -qF -- "$2" "$1" 2>/dev/null
}

# 폴더에서 위로 올라가며 세팅 상태를 찾아 HARNESS_STATE 에 넣는다: setup / declined / none
# 찾은 폴더는 HARNESS_DIR 에 남는다(none 이면 빈 값)
# 상위까지 보는 이유: 하위 폴더에서 세션을 열어도 Claude Code 는 상위의 CLAUDE.md 를 읽는다.
# CLAUDE.md 가 있다는 것만으로는 판단하지 않는다. 사용자가 직접 쓴 CLAUDE.md 일 수 있다. 홈 폴더는 프로젝트로 치지 않는다.
harness_state() {
  local d=$1 parent f
  HARNESS_STATE=none; HARNESS_DIR=""
  while :; do
    [ "$d" -ef "$HOME" ] 2>/dev/null && break
    [ -d "$d/.claude/profile" ] && { HARNESS_STATE=setup; HARNESS_DIR=$d; return 0; }
    for f in CLAUDE.md CLAUDE.local.md; do
      file_has "$d/$f" "$HARNESS_MARK" && { HARNESS_STATE=setup; HARNESS_DIR=$d; return 0; }
    done
    for f in CLAUDE.md CLAUDE.local.md; do
      file_has "$d/$f" "$HARNESS_DECLINE" && { HARNESS_STATE=declined; HARNESS_DIR=$d; return 0; }
    done
    parent=${d%[/\\]*}
    # 드라이브 루트 등 더 올라갈 수 없으면 멈춘다
    { [ -z "$parent" ] || [ "$parent" = "$d" ] || [ "${d%:}" != "$d" ]; } && break
    d=$parent
  done
  return 0
}

# 어느 저장소에서나 개인 파일인 것. 커밋에 들어가면 안 된다. 목표 목록(focus 스킬)도 여기다. 커밋하면 브랜치마다 목록이 갈라지고, 남이 클론하면 그 사람 세션에 내 목표가 들어간다.
HARNESS_LOCAL_ALWAYS='(^|[/\\])(CLAUDE\.local\.md|\.claude[/\\]settings\.local\.json|(FOCUS(\.done)?|AUDIT)\.local\.md)$'
# 세팅을 CLAUDE.local.md 에 둔 저장소(팀 저장소)에서만 개인 파일인 것.
HARNESS_LOCAL_TEAM='(^|[/\\])\.claude[/\\](profile(\.old-[^/\\]*)?[/\\].*|guard\.conf)$'

# 경로가 커밋에 들어가면 안 되는 개인 세팅 파일인가. base 는 그 경로의 기준 폴더다. 절대 경로면 base 를 비워 넘긴다.
is_harness_local() {
  local p=$1 base=$2 root r=1
  shopt -s nocasematch
  if [[ $p =~ $HARNESS_LOCAL_ALWAYS ]]; then
    r=0
  elif [[ $p =~ $HARNESS_LOCAL_TEAM ]]; then
    # .claude 가 놓인 폴더의 CLAUDE.local.md 에 세팅 표식이 있으면 팀 저장소 배치다. 혼자 쓰는 저장소의 .claude/profile 은 커밋해도 된다.
    root=${p%%.claude[/\\]*}
    file_has "${base:+$base/}${root}CLAUDE.local.md" "$HARNESS_MARK" && r=0
  fi
  shopt -u nocasematch
  return $r
}

# ── 설정 ──
# 기본값. 파일이 없으면 이대로 동작한다.
PROTECTED_BRANCHES=""
PROTECTED_EXT=""
BLOCK_PR_MERGE=1
BLOCK_NO_VERIFY=1
ALLOW_FORCE_WITH_LEASE=0

# 주어진 폴더에서 위로 올라가며 .claude/guard.conf 를 찾아 가장 가까운 것 하나를 읽는다.
# 부를 때마다 기본값에서 다시 시작한다. 읽은 파일의 경로는 GUARD_CONF_FILE 에 남는다(못 찾으면 빈 값).
# source 하지 않는다. 클론한 저장소의 파일이 셸 코드로 실행되면 안 된다.
# KEY=값 줄만 받고, 값은 허용 문자만. 그 밖의 줄은 무시하고 한 번 경고한다.
load_guard_conf() {
  local d=$1 conf="" parent
  PROTECTED_BRANCHES=""; PROTECTED_EXT=""; BLOCK_PR_MERGE=1; BLOCK_NO_VERIFY=1; ALLOW_FORCE_WITH_LEASE=0
  GUARD_CONF_FILE=""
  while :; do
    [ -f "$d/.claude/guard.conf" ] && { conf="$d/.claude/guard.conf"; break; }
    [ "$d" -ef "$HOME" ] 2>/dev/null && break
    parent=${d%[/\\]*}
    { [ -z "$parent" ] || [ "$parent" = "$d" ] || [ "${d%:}" != "$d" ]; } && break
    d=$parent
  done
  [ -z "$conf" ] && return 0
  GUARD_CONF_FILE=$conf
  local line k v bad=0
  local re='^(PROTECTED_BRANCHES|PROTECTED_EXT|BLOCK_PR_MERGE|BLOCK_NO_VERIFY|ALLOW_FORCE_WITH_LEASE)=([A-Za-z0-9_./| -]*)$'
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    [[ $line =~ ^[[:space:]]*(#|$) ]] && continue
    if [[ $line =~ $re ]]; then
      k=${BASH_REMATCH[1]}; v=${BASH_REMATCH[2]}
      v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
      case $k in
        BLOCK_*|ALLOW_*) [[ $v =~ ^[01]$ ]] || { bad=1; continue; } ;;
      esac
      printf -v "$k" '%s' "$v"
    else
      bad=1
    fi
  done < "$conf"
  [ "$bad" = 1 ] && printf '경고: %s 에 읽을 수 없는 줄이 있어 무시했습니다. KEY=값 꼴, 값은 영문·숫자·공백·. _ / | - 만 됩니다.\n' "$conf" >&2
  return 0
}

# 페이로드에서 "key":"value" 를 뽑고 JSON 이스케이프를 푼다
json_str() {
  local key=$1 payload=$2 re
  re="\"$key\"[[:space:]]*:[[:space:]]*\"(([^\"\\\\]|\\\\.)*)\""
  [[ $payload =~ $re ]] || return 1
  local s=${BASH_REMATCH[1]} bs=$'\x0e'
  s=${s//\\\\/$bs}          # 이스케이프된 백슬래시를 먼저 치워야 \\n 이 개행으로 풀리지 않는다
  s=${s//\\n/$'\n'}
  s=${s//\\t/$'\t'}
  s=${s//\\\"/\"}
  s=${s//\\\//\/}
  s=${s//$bs/\\}
  printf '%s' "$s"
}

# 차단. 종료 코드 2 와 stderr 가 Claude 에게 사유로 간다.
block() {
  printf 'STOP: %s\n' "$1" >&2
  exit 2
}
