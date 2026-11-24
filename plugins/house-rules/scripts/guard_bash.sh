#!/usr/bin/env bash
# PreToolUse 훅(Bash|PowerShell): 되돌릴 수 없는 명령과 비밀 파일 유출을 막는다.
#
# 항상 막는 것 (고정 규칙. 설정으로 끌 수 없다)
#   force push (--force, -f, +refspec, --mirror, 와일드카드 refspec). --force-with-lease 는 ALLOW_FORCE_WITH_LEASE=1 일 때만
#   작업 소실: reset --hard, clean -f, checkout -- / . / -f / <기존 파일>, restore(워킹트리), switch -f, stash drop|clear, branch -D
#   원격 코드 실행: curl|wget … | sh|bash|python…,  sh <(curl …),  bash -c "$(curl …)",  eval "$(curl …)",  irm … | iex
#   파일 시스템 파괴: rm -r / Remove-Item -Recurse 로 루트·홈·드라이브,  find <루트> -delete,  mkfs,  dd of=/dev/
#   비밀 파일: 읽기(cat grep …), 쓰기(> tee sed -i Set-Content), 복사(cp mv tar), 커밋(git add), git show HEAD:.env, $(cat .env)
#   gh repo delete, gh api DELETE, gh secret set|delete, gh auth login|logout|refresh|setup-git|token, auth status --show-token, git credential fill
#   래퍼 안의 위험 명령: bash -c "…", eval, powershell -c, python -c, node -e, $(…), `…`
# 설정으로 정하는 것 (.claude/guard.conf)
#   PROTECTED_BRANCHES  그 브랜치에서 commit, 그 브랜치로 push.  git merge 는 막지 않는다 (확정은 합치기다)
#   BLOCK_PR_MERGE      gh pr merge
#   BLOCK_NO_VERIFY     commit/push --no-verify,  git -c core.hooksPath
#   PROTECTED_EXT       그 확장자 파일에 쓰기
#
# 명령은 &&, ||, ;, |, &, 줄바꿈으로 나눠 조각마다 선두 명령을 본다. 따옴표 안은 나누지 않는다.
# 조각 앞의 ( { ! if then do else 는 벗긴다. 토큰은 따옴표·백슬래시를 벗긴 뒤 비교한다.
# 파이프 사슬에 curl/wget 이 있으면 뒤에 오는 셸·인터프리터를 막는다. 래퍼와 $(…) 안은 같은 검사기로 다시 본다.
# 변수 우회(X=.env; cat $X)와 인코딩은 못 잡는다. 이 훅은 안전띠이지 울타리가 아니다.
# 열어 둔 것: cp .env.example .env (값이 없는 예시를 복사해 비밀 파일을 만드는 것). echo "KEY=값" > .env 는 막는다. AI 가 값을 다루는 것이라서.

# 입력은 cat 으로 읽는다. $(</dev/stdin) 은 쓰지 않는다. Claude Code 가 주는 파이프는 Windows 에서 /dev/stdin 으로 다시 열리지 않는다.
# 그러면 입력이 빈 채로 모든 검사를 건너뛴다. 0.1.3 까지 실제 세션에서 그랬다. 셸 파이프로 넣는 테스트는 이 차이를 못 본다.
# 입력이 비면 무엇을 실행하려는지 알 수 없다. 확인하지 못한 명령은 막는다.
payload=$(cat)
if [ -z "$payload" ]; then
  printf 'STOP: 보안 훅이 입력을 받지 못해 명령을 확인할 수 없습니다. 확인하지 못한 명령은 실행하지 않습니다. 계속되면 플러그인을 다시 설치하거나 claude plugin uninstall house-rules 로 끄세요.\n' >&2
  exit 2
fi

case $0 in
  */*) HOOK_DIR=${0%/*} ;;
  *\\*) HOOK_DIR=${0%\\*} ;;
  *) HOOK_DIR=. ;;
esac
if ! . "$HOOK_DIR/guard_lib.sh" 2>/dev/null; then
  printf 'STOP: 가드 라이브러리(%s/guard_lib.sh)를 읽지 못해 명령을 막습니다. 플러그인 설치를 확인하세요.\n' "$HOOK_DIR" >&2
  exit 2
fi

cmd=$(json_str command "$payload") || exit 0

# 대부분의 호출은 여기서 끝난다. 명령에 아래 낱말이 하나도 없으면 볼 것이 없다.
case "$cmd" in
  *git*|*gh*|*rm*|*rd*|*del*|*erase*|*curl*|*wget*|*mkfs*|*dd*|*cat*|*type*|*head*|*tail*|*less*|*more*|*Content*|*Item*|*Out-File*|*grep*|*rg*|*awk*|*sed*|*cut*|*tee*|*cp*|*mv*|*tar*|*zip*|*bash*|*sh*|*eval*|*iex*|*irm*|*Invoke-*|*python*|*node*|*deno*|*ruby*|*perl*|*php*|*\>*|*\<*|*\$\(*|*\`*|*env*|*xxd*|*strings*|*base64*|*od*|*nl*|*tac*|*bat*|*Select-String*|*findstr*|*find*|*secret*|*credential*|*\.pem*|*\.key*|*\.ssh*|*\.aws*|*\.netrc*|*\.npmrc*) ;;
  *) exit 0 ;;
esac

cwd=$(json_str cwd "$payload") || cwd=${CLAUDE_PROJECT_DIR:-$PWD}
load_guard_conf "$cwd"
cwd0=$cwd; cd_frozen=0; inited=0

# 설정은 명령이 도는 폴더에서 위로 올라가며 찾는다. 세션을 상위 폴더에서 열고 'cd 프로젝트 && git commit' 이나
# 'git -C 프로젝트 …' 를 하면 그 프로젝트의 guard.conf 가 듣는다. 거기서 못 찾으면 세션 폴더의 설정을 쓴다.
conf_dir=$cwd
use_conf() {
  local d=$1
  [ "$d" = "$conf_dir" ] && return 0
  conf_dir=$d
  # a/../b 를 글자로만 올라가면 a 의 설정이 읽힌다. .. 이 들어 있으면 실제 경로로 바꾼다. 없는 폴더면 세션 폴더로 본다
  if [[ $d == *..* ]]; then d=$(cd "$d" 2>/dev/null && pwd) || d=$cwd0; fi
  load_guard_conf "$d"
  [ -n "$GUARD_CONF_FILE" ] || [ "$d" = "$cwd0" ] || load_guard_conf "$cwd0"
  return 0
}

# ── 자리 표시 문자. 따옴표 안의 구분자를 이걸로 바꿔 두었다가 필요할 때 되돌린다 ──
# 공백류(\x09~\x0d)는 피한다. read 와 [:space:] 가 잘라 버린다.
P_SEMI=$'\x01' P_PIPE=$'\x02' P_AMP=$'\x03' P_NL=$'\x04' P_MARK=$'\x05' P_RA=$'\x06' P_AR=$'\x07' P_LA=$'\x08' P_LP=$'\x10' P_RP=$'\x11' P_QLP=$'\x12' P_QRP=$'\x13'

# 결과는 RES 에. 서브셸을 안 쓰려고 변수로 돌려준다 (토큰마다 프로세스를 띄우면 느리다).
restore() {
  local s=$1
  s=${s//$P_SEMI/;}; s=${s//$P_PIPE/|}; s=${s//$P_AMP/&}; s=${s//$P_NL/$'\n'}
  s=${s//$P_RA/>&}; s=${s//$P_AR/&>}; s=${s//$P_LA/<&}; s=${s//$P_LP/(}; s=${s//$P_RP/)}; s=${s//$P_QLP/(}; s=${s//$P_QRP/)}
  RES=$s
}

# 괄호 안의 & | ; 줄바꿈을 자리 표시로. 안쪽 괄호부터. $(…) <(…) (…) 모두. 괄호 자체도 자리 표시로 바꾼다.
paren_neutralize() {
  local s=$1 pre inner post
  while [[ $s =~ ^(.*)\(([^()]*)\)(.*)$ ]]; do
    pre=${BASH_REMATCH[1]}; inner=${BASH_REMATCH[2]}; post=${BASH_REMATCH[3]}
    inner=${inner//;/$P_SEMI}; inner=${inner//|/$P_PIPE}; inner=${inner//&/$P_AMP}; inner=${inner//$'\n'/$P_NL}
    s="$pre$P_LP$inner$P_RP$post"
  done
  RES=$s
}

# 따옴표 안의 & | ; ( ) 줄바꿈을 자리 표시로. 따옴표 밖의 \" 는 리터럴이라 여는 따옴표로 보지 않는다.
neutralize() {
  local rest=$1 out="" qc inner pre
  local re_open="^([^\"']*)([\"'])(.*)$"
  local re_dq='^(([^"\\]|\\.)*)"(.*)$'
  local re_sq="^([^']*)'(.*)$"
  while [[ $rest =~ $re_open ]]; do
    pre=${BASH_REMATCH[1]}; qc=${BASH_REMATCH[2]}; rest=${BASH_REMATCH[3]}
    if [[ $pre =~ (^|[^\\])(\\\\)*\\$ ]]; then   # 홀수 개 백슬래시 뒤의 따옴표 = 리터럴
      out+=$pre$qc; continue
    fi
    out+=$pre$qc
    if [ "$qc" = '"' ] && [[ $rest =~ $re_dq ]]; then
      inner=${BASH_REMATCH[1]}; rest=${BASH_REMATCH[3]}
    elif [ "$qc" = "'" ] && [[ $rest =~ $re_sq ]]; then
      inner=${BASH_REMATCH[1]}; rest=${BASH_REMATCH[2]}
    else
      break
    fi
    inner=${inner//;/$P_SEMI}; inner=${inner//|/$P_PIPE}; inner=${inner//&/$P_AMP}; inner=${inner//$'\n'/$P_NL}
    inner=${inner//(/$P_QLP}; inner=${inner//)/$P_QRP}   # 따옴표 안의 괄호는 명령 묶음이 아니다
    if [ "$qc" = '"' ]; then                              # 단, 큰따옴표 안의 $(…) 는 실제 치환이다
      local re_sub="^(.*)\\\$$P_QLP([^$P_QLP$P_QRP]*)$P_QRP(.*)\$"
      while [[ $inner =~ $re_sub ]]; do inner="${BASH_REMATCH[1]}\$$P_LP${BASH_REMATCH[2]}$P_RP${BASH_REMATCH[3]}"; done
    fi
    out+=$inner$qc
  done
  paren_neutralize "$out$rest"
}

# 토큰에서 따옴표와 선두 백슬래시(\git)를 벗기고 자리 표시를 되돌린다. 결과는 TOK.
tok() {
  local t=$1
  t=${t#\\}
  while [[ $t == \"*\" || $t == \'*\' ]]; do t=${t:1:${#t}-2}; done
  t=${t#\"}; t=${t%\"}; t=${t#\'}; t=${t%\'}
  t=${t//\\\"/\"}; t=${t//\\\'/\'}
  restore "$t"; TOK=$RES
}

# raw[i] 가 따옴표로 시작하는데 닫히지 않았으면("a b/x") 닫힐 때까지 이어 붙인다. 결과는 QJ, 마지막 인덱스는 QJ_END.
qjoin() {
  local i=$1 t=${raw[$1]} q
  QJ=$t; QJ_END=$i
  case $t in \"*) q='"' ;; \'*) q="'" ;; *) return ;; esac
  [[ ${t:1} == *"$q"* ]] && return          # 같은 토큰 안에서 닫혔다 ("x"y 포함)
  while [ $((i + 1)) -lt ${#raw[@]} ]; do
    i=$((i + 1)); QJ+=" ${raw[i]}"; QJ_END=$i
    [[ ${raw[i]} == *"$q"* ]] && break
  done
}

# 조각이 선두 P_LP 와 짝인 P_RP 로 끝나는가 (안에 다른 괄호가 있어도). 결과는 WRAPPED_INNER.
wrapped_whole() {
  local s=$1 i depth=0 c n=${#1}
  [[ $s == "$P_LP"* ]] || return 1
  for ((i = 0; i < n; i++)); do
    c=${s:i:1}
    if [ "$c" = "$P_LP" ]; then depth=$((depth + 1))
    elif [ "$c" = "$P_RP" ]; then depth=$((depth - 1)); [ $depth -eq 0 ] && { [ $i -eq $((n - 1)) ] || return 1; WRAPPED_INNER=${s:1:n-2}; return 0; }
    fi
  done
  return 1
}

# raw[] → toks[]. 따옴표로 묶인 토큰은 하나로 합치고, 따옴표·자리 표시를 벗긴다.
tokenize() {
  toks=(); local i=0 n=${#raw[@]}
  while [ $i -lt $n ]; do
    qjoin $i; tok "$QJ"; toks+=("$TOK"); i=$((QJ_END + 1))
  done
}

# 긴 옵션의 접두어 일치 (git 은 유일 접두어를 받는다). opt_is "--ha" --hard
opt_is() { [ ${#1} -ge 4 ] && [[ $2 == "$1"* ]]; }
# 짧은 옵션 묶음에 글자가 있는가. flag "-fd" d
flag() { [[ $1 =~ ^-[a-zA-Z]*$2 ]]; }

DISCARD="는 커밋하지 않은 작업을 되돌릴 수 없게 날립니다. 무엇이 사라지는지 사용자에게 보여 주고, 사용자가 직접 실행하게 하세요."
SECRET_MSG="비밀 값이 들어가는 파일은 읽거나 복사하거나 밖으로 내지 않습니다. 어떤 변수가 필요한지만 사용자에게 알리세요."
REMOTE_MSG="내려받은 내용을 바로 실행하지 않습니다. 파일로 받아 내용을 보여 주고, 사용자가 확인한 뒤 실행하게 하세요."
DANGEROUS_CODE='shutil\.rmtree|os\.remove|os\.unlink|os\.system|os\.popen|subprocess|Path\([^)]*\)\.unlink|rmSync|rmdirSync|unlinkSync|fs\.rm|child_process|execSync|spawnSync|FileUtils\.rm|Dir\.rmdir|File\.delete|unlink\('
ROOT_RE='^(/|/\*|~|~/|~/\*|\$HOME|\$HOME/|\$HOME/\*|\$env:USERPROFILE[/\\]?|[A-Za-z]:|[A-Za-z]:[/\\]|[A-Za-z]:[/\\]\*|(/mnt|/cygdrive)?/[A-Za-z]|(/mnt|/cygdrive)?/[A-Za-z]/\*?|/home/[^/]+/?|/Users/[^/]+/?|[A-Za-z]:[/\\]Users[/\\][^/\\]+[/\\]?)$'
SHELLS='^(sh|bash|zsh|dash|ksh|fish|pwsh|powershell|python[0-9.]*|py|node|deno|ruby|perl|php|iex|Invoke-Expression)(\.exe)?$'
DOWNLOADERS='^(curl|wget|fetch|iwr|irm|Invoke-WebRequest|Invoke-RestMethod)(\.exe)?$'

switched=""   # 같은 명령 안에서 checkout/switch 로 옮겨 간 브랜치

is_protected_branch() { local b; for b in $PROTECTED_BRANCHES; do [ "$1" = "$b" ] && return 0; done; return 1; }
cur_branch() {
  [ -n "$switched" ] && { printf '%s' "$switched"; return; }
  git -C "${1:-$cwd}" branch --show-current 2>/dev/null
}
# 글롭·@ 를 벗긴 뒤 비밀 파일인가
secret_arg() { local p=$1; p=${p#@}; p=${p//\*/}; p=${p//\?/}; is_secret "$p"; }

# 조각 하나를 검사한다. $1 조각, $2 파이프 대상이면 1, $3 사슬에 다운로더가 있으면 1, $4 재귀 깊이
check_segment() {
  local seg=$1 pipe_target=$2 chain=$3 depth=$4
  local re_q='(\"(([^\"\\]|\\.)*)\"|'"'"'([^'"'"']*)'"'"')'

  seg="${seg#"${seg%%[![:space:]]*}"}"; seg="${seg%"${seg##*[![:space:]]}"}"
  [ -z "$seg" ] && return 0

  # ── 괄호 안: $(…) 백틱 <(…) (…) 전부 같은 검사기로 본다. 안쪽부터, 본 그룹은 X 로 바꿔 바깥 그룹도 본다 ──
  # strip 보다 먼저 한다. TOKEN=$(cat .env) 처럼 변수 대입 안의 치환도 봐야 한다.
  local pre_first=${seg%%[[:space:]]*}
  pre_first=${pre_first#\$}; pre_first=${pre_first#"$P_LP"}; pre_first=${pre_first##*/}
  if [ "$depth" -lt 3 ]; then
    local work=$seg sub subfirst pre post
    local re_grp="^(.*)[\$<]?$P_LP([^$P_LP$P_RP]*)$P_RP(.*)\$"
    while [[ $work =~ $re_grp ]]; do
      pre=${BASH_REMATCH[1]}; sub=${BASH_REMATCH[2]}; post=${BASH_REMATCH[3]}
      restore "$sub"; sub=$RES
      if [[ $pre_first =~ $SHELLS || $pre_first =~ ^(eval|source|\.)$ ]]; then
        subfirst=${sub%%[[:space:]]*}; subfirst=${subfirst##*/}
        [[ $subfirst =~ $DOWNLOADERS ]] && block "$REMOTE_MSG"
      fi
      check_command "$sub" $((depth + 1))
      work="${pre}X${post}"
    done
    local rest=$seg
    while [[ $rest =~ \`([^\`]*)\`(.*)$ ]]; do
      restore "${BASH_REMATCH[1]}"; sub=$RES; rest=${BASH_REMATCH[2]}
      check_command "$sub" $((depth + 1))
    done
    if [[ $pre_first =~ ^(iex|Invoke-Expression)$ ]]; then
      # 리터럴로 적힌 다운로드만 본다. iex $down 처럼 변수에 받아 둔 것은 못 본다 (변수 우회는 범위 밖)
      restore "$seg"
      local re_dl='DownloadString|DownloadFile|WebClient|Invoke-WebRequest|Invoke-RestMethod|(^|[[:space:]\(])(irm|iwr|curl|wget)[[:space:]]'
      [[ $RES =~ $re_dl ]] && block "$REMOTE_MSG"
    fi
  fi
  # (명령; 명령) 으로 통째로 감싸였으면 위 재귀가 다 봤다. 파이프 사슬을 위해 선두 명령은 남긴다
  if wrapped_whole "$seg"; then
    local wf=${WRAPPED_INNER#"${WRAPPED_INNER%%[![:space:]]*}"}; wf=${wf%%[[:space:]]*}; tok "$wf"; wf=${TOK##*/}
    printf -v "SEGFIRST_$depth" '%s' "$wf"
    [ "$depth" -lt 3 ] && return 0
    seg=$WRAPPED_INNER          # 깊이 한도에 걸려 재귀를 못 했으면 안을 그대로 본다
  fi

  # 묶음·제어문 접두와 꼬리 벗기기. 괄호는 짝이 없는 것만 벗긴다 ( bash <(curl …) 의 괄호는 남긴다 )
  local opens closes
  # 대괄호 안에서 \) 는 백슬래시와 ) 두 글자다. 백슬래시가 들어가면 Windows 경로가 걸리므로 ) 만 쓴다.
  local re_case="^(case[[:space:]].*[[:space:]]in[[:space:]]+)?$P_LP?[^[:space:])$P_RP]*[)$P_RP][[:space:]]*(.*)\$"
  local re_assign="^[A-Za-z_][A-Za-z0-9_]*=(\"[^\"]*\"|'[^']*'|[^[:space:]]*)[[:space:]]+(.*)\$"
  while :; do
    seg="${seg#"${seg%%[![:space:]]*}"}"; seg="${seg%"${seg##*[![:space:]]}"}"
    opens=${seg//[^$P_LP]/}; closes=${seg//[^$P_RP]/}
    if [[ $seg =~ ^[\{!][[:space:]]*(.*)$ ]]; then seg=${BASH_REMATCH[1]}
    elif [[ $seg == "$P_LP"* ]] && [ ${#opens} -gt ${#closes} ]; then seg=${seg#"$P_LP"}
    elif [[ $seg =~ ^(then|do|else|elif|if|while|until|fi|done|esac)([[:space:]]+(.*))?$ ]]; then seg=${BASH_REMATCH[3]}
    elif [[ $seg =~ ^(function[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*[[:space:]]*$P_LP[[:space:]]*$P_RP[[:space:]]*\{?[[:space:]]*(.*)$ ]]; then seg=${BASH_REMATCH[2]}   # f() { …
    elif [[ $seg =~ ^function[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]*\{?[[:space:]]*(.*)$ ]]; then seg=${BASH_REMATCH[1]}
    elif [[ $seg =~ $re_case ]]; then seg=${BASH_REMATCH[2]}   # case 가지 label) 또는 (label)
    elif [[ $seg =~ ^alias[[:space:]]+[^=]+=(.*)$ ]]; then tok "${BASH_REMATCH[1]}"; check_command "$TOK" $((depth + 1)); return 0   # alias 값은 명령이다
    elif [[ $seg =~ ^(.*)\}$ ]]; then seg=${BASH_REMATCH[1]}
    elif [[ $seg == *"$P_RP" ]] && [ ${#closes} -gt ${#opens} ]; then seg=${seg%"$P_RP"}
    elif [[ $seg =~ $re_assign ]]; then
      # VAR=값 접두. 값이 명령으로 실행되는 변수는 값을 검사하고, 코드 주입 변수는 막는다
      local vname=${seg%%=*} vval=${BASH_REMATCH[1]} vrest=${BASH_REMATCH[2]}   # 아래 =~ 가 BASH_REMATCH 를 덮으므로 먼저 챙긴다
      [[ $vname =~ ^(LD_PRELOAD|DYLD_INSERT_LIBRARIES|BASH_ENV|ENV|PROMPT_COMMAND)$ ]] && block "'$vname' 로 코드를 끼워 넣지 않습니다."
      if [[ $vname =~ ^(GIT_PAGER|GIT_EDITOR|GIT_SEQUENCE_EDITOR|GIT_SSH|GIT_SSH_COMMAND|GIT_EXTERNAL_DIFF|GIT_ASKPASS|SSH_ASKPASS|PAGER|EDITOR|VISUAL|LESSOPEN|BROWSER|GIT_PROXY_COMMAND)$ ]] && [ "$depth" -lt 3 ]; then
        tok "$vval"; check_command "$TOK" $((depth + 1))
      fi
      seg=$vrest
    elif [[ $seg =~ ^(sudo|env|exec|command|time|nice|nohup|doas|xargs)[[:space:]]+(.*)$ ]]; then seg=${BASH_REMATCH[2]}
    else break; fi
  done
  [ -z "$seg" ] && return 0

  local -a raw toks
  read -ra raw <<< "$seg"
  local i t
  tokenize
  local first=${toks[0]}
  first=${first#\$}; first=${first#"$P_LP"}; first=${first#\(}
  first=${first##*/}; first=${first##*\\}; first=${first%.exe}; first=${first%.EXE}
  printf -v "SEGFIRST_$depth" '%s' "$first"
  # 같은 명령 안의 cd 를 따라간다. 'cd app && git add .' 에서 뒤 조각의 기준 폴더는 app 이다.
  # 바깥 조각만 본다. 서브셸 안의 cd 는 따라가지 않는다. 변수나 ~ 가 든 경로는 알 수 없어 그대로 둔다.
  # 어디로 가는지 확실할 때만 따라간다. 변수, ~, cd -, popd, 없는 폴더를 만나면 페이로드의 cwd 로 돌아가고 그 뒤로는 따라가지 않는다.
  # heredoc 을 연 뒤의 바깥 조각은 본문일 수 있어 따라가지 않는다. $(…) 안의 heredoc(커밋 메시지)은 바깥 조각을 만들지 않는다.
  if [ "$depth" = 0 ] && [ "$pipe_target" = 0 ] && [ "$cd_frozen" = 0 ]; then
    if [[ $first =~ ^(cd|pushd|chdir|Set-Location|sl|Push-Location)$ ]]; then
      local to=${toks[1]:-} new=""
      [ "$to" = -- ] && to=${toks[2]:-}
      to=${to//\\//}
      if [ -n "$to" ] && [[ $to != -* && $to != \~* && $to != *\$* ]]; then
        if [[ $to =~ ^(/|[A-Za-z]:) ]]; then new=$to; else new="$cwd/$to"; fi
      fi
      if [ -n "$new" ] && [ -d "$new" ]; then cwd=$new
      elif [ "$to" = - ]; then cwd=$cwd0; cd_frozen=1
      else cwd=$cwd0; cd_frozen=2; fi          # 2 = 어디로 갔는지 모른다
    elif [[ $first =~ ^(popd|Pop-Location)$ ]]; then
      cwd=$cwd0; cd_frozen=1
    fi
  fi
  [ "$depth" = 0 ] && [[ ${work:-} == *'<<'* ]] && cd_frozen=1
  [[ $first =~ $DOWNLOADERS ]] && SAW_DL=1   # 어느 깊이에서든 다운로더를 봤다. (cd x && curl …) | sh 의 사슬용

  # ── 파이프 사슬에 다운로더가 있고 이 조각이 실행자면 ──
  if [ "$pipe_target" = 1 ] && [ "$chain" = 1 ] && [[ $first =~ $SHELLS ]]; then
    block "$REMOTE_MSG"
  fi

  # ── 래퍼: 인자 문자열을 같은 검사기로 다시 본다 ──
  if [ "$depth" -lt 3 ]; then
    local inner="" code
    case $first in
      sh|bash|zsh|dash|ksh|sh.exe|bash.exe|pwsh|powershell|pwsh.exe|powershell.exe)
        if [[ $seg =~ [[:space:]](-[a-zA-Z]*c|-[cC]ommand|--command)[[:space:]]+$re_q ]]; then
          inner=${BASH_REMATCH[3]:-${BASH_REMATCH[5]}}
        fi ;;
      eval)
        inner=${seg#eval}; inner="${inner#"${inner%%[![:space:]]*}"}"; tok "$inner"; inner=$TOK ;;
      python|python2|python3|py|node|deno|ruby|perl|php)
        if [[ $seg =~ [[:space:]](-[a-zA-Z]*[ceE]|--eval|--command)[[:space:]]+$re_q ]]; then
          inner=${BASH_REMATCH[3]:-${BASH_REMATCH[5]}}
          restore "$inner"; code=$RES
          [[ $code =~ $DANGEROUS_CODE ]] && block "한 줄 스크립트 안에서 파일을 지우거나 다른 명령을 실행하지 않습니다. 셸 명령으로 직접 하세요. 그래야 가드가 봅니다."
        fi ;;
    esac
    if [ -n "$inner" ]; then restore "$inner"; check_command "$RES" $((depth + 1)); fi
  fi

  # ── 파일 시스템 파괴 ──
  case $first in
    rm|Remove-Item|ri|del|erase|rd|rmdir)
      local recursive=0
      [[ $first =~ ^(rd|rmdir)$ ]] && recursive=1
      for t in "${toks[@]:1}"; do
        { flag "$t" "[rR]" || [[ $t == --recursive || $t == -Recurse || $t == -r* ]]; } && recursive=1
      done
      if [ "$recursive" = 1 ]; then
        for t in "${toks[@]:1}"; do
          [[ $t == -* ]] && continue
          [[ $t =~ $ROOT_RE ]] && block "루트, 홈, 드라이브 전체를 지우지 않습니다. 사용자가 직접 실행하게 하세요."
        done
      fi ;;
    find)
      local del=0 start=${toks[1]:-}
      for t in "${toks[@]:1}"; do [ "$t" = -delete ] && del=1; done
      [ "$del" = 1 ] && [[ $start =~ $ROOT_RE ]] && block "'find … -delete' 로 루트나 홈을 훑어 지우지 않습니다." ;;
  esac
  [[ $first =~ ^mkfs ]] && block "'mkfs' 는 디스크를 포맷합니다. 실행하지 않습니다."
  if [ "$first" = dd ]; then
    for t in "${toks[@]:1}"; do [[ $t =~ ^of=/dev/ ]] && block "'dd' 로 장치에 직접 쓰지 않습니다."; done
  fi

  # ── 비밀 파일 읽기·복사 ──
  case $first in
    grep|egrep|fgrep|rg|findstr|Select-String)
      # 첫 비옵션 토큰은 검색 패턴이다. -e/-f 다음도 패턴이다.
      local seen=0 skipnext=0
      for t in "${toks[@]:1}"; do
        if [ "$skipnext" = 1 ]; then skipnext=0; continue; fi
        if [[ $t == -* ]]; then
          [[ $t =~ ^-(e|f|-regexp|-file|-pattern)$ ]] && { skipnext=1; seen=1; }
          [[ $t =~ ^(-e.|--regexp=|--file=|--pattern=|-f.) ]] && seen=1
          continue
        fi
        if [ "$seen" = 0 ]; then seen=1; continue; fi
        secret_arg "$t" && block "'$first' 로 비밀 파일을 읽지 않습니다. $SECRET_MSG"
      done ;;
    cat|type|head|tail|less|more|Get-Content|gc|awk|gawk|cut|strings|xxd|hexdump|base64|od|nl|tac|bat|sed|sort|uniq|wc|tr|paste|column|jq|yq)
      for t in "${toks[@]:1}"; do
        [[ $t == -* ]] && continue
        secret_arg "$t" && block "'$first' 로 비밀 파일을 읽지 않습니다. $SECRET_MSG"
      done ;;
    cp|mv|scp|rsync|install|Copy-Item|cpi|copy|Move-Item|mi|move|tar|zip|7z|gzip|bzip2|xz|curl)
      local n=${#toks[@]} j=1 last
      last=$((n - 1))                       # 마지막 인자는 복사 대상이라 뺀다 (cp .env.example .env 허용)
      [[ $first =~ ^(tar|zip|7z|gzip|bzip2|xz|curl)$ ]] && last=$n
      while [ $j -lt $last ]; do
        t=${toks[j]}; j=$((j + 1))
        [[ $t == -* ]] && continue
        secret_arg "$t" && block "비밀 파일을 복사하거나 묶거나 보내지 않습니다. $SECRET_MSG"
      done ;;
  esac
  # < 리다이렉트로 읽기 (done < .env 처럼 선두에 올 수도 있다)
  local re_lt='^<([^<(].*)$'
  for ((i = 0; i < ${#toks[@]}; i++)); do
    t=${toks[i]}
    if [ "$t" = "<" ] && [ $((i + 1)) -lt ${#toks[@]} ]; then
      secret_arg "${toks[i+1]}" && block "비밀 파일을 입력으로 읽지 않습니다. $SECRET_MSG"
    elif [[ $t =~ $re_lt ]]; then
      secret_arg "${BASH_REMATCH[1]}" && block "비밀 파일을 입력으로 읽지 않습니다. $SECRET_MSG"
    fi
  done

  # 이 조각이 도는 폴더의 설정으로 맞춘다. 앞에서 cd 를 따라갔거나 안쪽 명령이 다른 폴더의 설정을 읽었을 수 있다
  use_conf "$cwd"

  # ── 비밀 파일·보호 파일 쓰기 ──
  local target
  for ((i = 0; i < ${#toks[@]}; i++)); do
    t=${toks[i]}; target=""
    if [[ $t =~ ^([0-9]*\>\>?|\&\>|\>\|)$ ]]; then
      [ $((i + 1)) -lt ${#toks[@]} ] && target=${toks[i+1]}
    elif [[ $t =~ ^([0-9]*\>\>?|\&\>|\>\|)([^\>\&\|].*)$ ]]; then
      target=${BASH_REMATCH[2]}
    fi
    [ -z "$target" ] && continue
    is_secret "$target" && block "비밀 파일에 쓰지 않습니다. 사용자가 직접 넣게 하세요."
    is_protected_ext "$target" && block "'$target' 는 도구가 관리하는 파일이라 리다이렉트로 쓰지 않습니다."
  done
  case $first in
    tee|Set-Content|sc|Add-Content|ac|Out-File)
      for t in "${toks[@]:1}"; do
        [[ $t == -* ]] && continue
        is_secret "$t" && block "비밀 파일에 쓰지 않습니다. 사용자가 직접 넣게 하세요."
        is_protected_ext "$t" && block "'$t' 는 도구가 관리하는 파일이라 '$first' 로 쓰지 않습니다."
      done ;;
    sed|perl)
      if [[ $seg =~ [[:space:]](-[a-zA-Z]*i|--in-place) ]]; then
        for t in "${toks[@]:1}"; do
          [[ $t == -* ]] && continue
          is_protected_ext "$t" && block "'$t' 는 도구가 관리하는 파일이라 sed/perl 로 고치지 않습니다."
        done
      fi ;;
  esac

  # ── gh ──
  if [ "$first" = gh ]; then
    local sub=${toks[1]:-} act=${toks[2]:-}
    [ "$BLOCK_PR_MERGE" = 1 ] && [ "$sub" = pr ] && [ "$act" = merge ] && block "'gh pr merge' 는 실행하지 않습니다. 합치는 것은 사람이 합니다."
    [ "$sub" = repo ] && [ "$act" = delete ] && block "'gh repo delete' 는 되돌릴 수 없습니다. 사용자가 직접 하게 하세요."
    [ "$sub" = secret ] && [[ $act =~ ^(set|delete|remove)$ ]] && block "'gh secret' 로 비밀 값을 넣거나 지우지 않습니다. 사용자가 직접 하게 하세요."
    [ "$sub" = auth ] && [[ $act =~ ^(login|logout|refresh|setup-git|token)$ ]] && block "'gh auth $act' 는 계정 자격 증명을 다룹니다. 사용자가 직접 하게 하세요."
    [ "$sub" = auth ] && [ "$act" = status ] && [[ " ${toks[*]} " == *" --show-token "* || " ${toks[*]} " == *" -t "* ]] && block "토큰을 출력하지 않습니다."
    if [ "$sub" = api ]; then
      for ((i = 2; i < ${#toks[@]}; i++)); do
        [[ ${toks[i]} =~ ^(-X|--method)$ ]] && [[ ${toks[i+1]:-} =~ ^(DELETE|delete)$ ]] && block "'gh api' 로 삭제 요청을 보내지 않습니다. 사용자가 직접 하게 하세요."
        [[ ${toks[i]} =~ ^(-X|--method)=?(DELETE|delete)$ ]] && block "'gh api' 로 삭제 요청을 보내지 않습니다. 사용자가 직접 하게 하세요."
      done
    fi
  fi

  # ── git ──
  [ "$first" != git ] && return 0
  local gi=1 gdir="" sub=""
  while [ $gi -lt ${#toks[@]} ] && [[ ${toks[gi]} == -* ]]; do
    case ${toks[gi]} in
      -C) gdir=${toks[gi+1]:-}; gi=$((gi + 2)) ;;
      -c|-c*)
        if [ "${toks[gi]}" = -c ]; then t=${toks[gi+1]:-}; gi=$((gi + 2)); else t=${toks[gi]#-c}; gi=$((gi + 1)); fi
        [[ $t =~ ^(clean\.requireForce|core\.hooksPath|remote\.[^=]*\.(push|mirror)|alias\.|receive\.|credential\.helper|core\.sshCommand|push\.default=matching) ]] && block "'git -c ${t%%=*}' 로 가드를 우회하지 않습니다."
        [[ $t == *=* ]] && [ "$depth" -lt 3 ] && check_command "${t#*=}" $((depth + 1)) ;;   # core.pager='git push -f' 같은 값은 명령이다
      --git-dir|--work-tree|--exec-path|--namespace) gi=$((gi + 2)) ;;
      *) gi=$((gi + 1)) ;;
    esac
  done
  sub=${toks[gi]:-}
  local -a args=("${toks[@]:gi+1}")
  [ -n "$gdir" ] && [[ ! $gdir =~ ^(/|[A-Za-z]:) ]] && gdir="$cwd/$gdir"
  use_conf "${gdir:-$cwd}"   # git -C 폴더 … 는 그 폴더의 설정을 따른다

  case $sub in
    commit)
      if [ "$BLOCK_NO_VERIFY" = 1 ]; then
        local skipv=0
        for t in "${args[@]}"; do
          if [ "$skipv" = 1 ]; then skipv=0; continue; fi
          [[ $t =~ ^-(m|F|C|c|t|-message|-file|-author|-date)$ ]] && { skipv=1; continue; }   # 값을 받는 옵션
          [[ $t =~ ^-[mFCct]. ]] && continue                                                   # -m"메시지" 붙여 쓴 꼴
          { opt_is "$t" --no-verify || [ "$t" = -n ] || flag "$t" n; } && block "'--no-verify' 로 훅을 건너뛰는 커밋은 하지 않습니다."
        done
      fi
      if [ -n "$PROTECTED_BRANCHES" ]; then
        local cur; cur=$(cur_branch "$gdir")
        [ -n "$cur" ] && is_protected_branch "$cur" && block "'$cur' 는 보호 브랜치라 직접 커밋하지 않습니다. 작업 브랜치에서 하세요."
      fi ;;
    push)
      # 비밀 파일이 이미 추적 중이면 푸시하는 순간 밖으로 나간다
      local tracked p
      tracked=$(git -C "${gdir:-$cwd}" ls-files 2>/dev/null)
      while IFS= read -r p; do
        [ -n "$p" ] && is_secret "$p" && block "'$p' 가 저장소에 추적되고 있습니다. 푸시하면 밖으로 나갑니다. 'git rm --cached $p' 로 빼고 .gitignore 에 올리세요. 이미 커밋에 들어 있으면 그 키는 새로 발급해야 합니다."
      done <<< "$tracked"
      local -a pargs=() ; local skip=0 tk rop
      for t in "${args[@]}"; do
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        tk=$t
        [ "$BLOCK_NO_VERIFY" = 1 ] && opt_is "$tk" --no-verify && block "'--no-verify' 로 훅을 건너뛰는 푸시는 하지 않습니다."
        if [[ $tk == --force-with-lease=* ]] || { [ ${#tk} -gt 7 ] && { opt_is "$tk" --force-with-lease || opt_is "$tk" --force-if-includes; }; }; then
          [ "$ALLOW_FORCE_WITH_LEASE" = 1 ] || block "'--force-with-lease' 도 이력을 다시 씁니다. 혼자 쓰는 브랜치라면 guard.conf 의 ALLOW_FORCE_WITH_LEASE=1 로 허용할 수 있습니다. 지금은 사용자가 직접 실행하게 하세요."
        elif opt_is "$tk" --force || [ "$tk" = -f ] || flag "$tk" f || opt_is "$tk" --mirror; then
          block "이력을 다시 쓰는 푸시는 하지 않습니다. 남이 이미 받아 간 커밋이 꼬입니다. 필요하면 사용자가 직접 실행하게 하세요."
        fi
        { opt_is "$tk" --all || opt_is "$tk" --branches; } && [ -n "$PROTECTED_BRANCHES" ] && block "'git push --all' 은 보호 브랜치까지 함께 보냅니다. 브랜치를 지정하세요."
        if [[ $tk =~ ^[0-9]*[\<\>] || $tk =~ ^\&\> || $tk == *">&"* ]]; then
          [[ $tk =~ ^[0-9]*[\<\>]+$ || $tk =~ ^\&\>+$ ]] && skip=1
          continue
        fi
        if [[ $tk == *[\<\>]* ]]; then
          rop=${tk#*[<>]}; [ -z "$rop" ] && skip=1
          tk=${tk%%[<>]*}
        fi
        case $tk in
          -o|--push-option|--repo|--receive-pack|--exec) skip=1 ;;
          -*|'') ;;
          *) pargs+=("$tk") ;;
        esac
      done
      for t in "${pargs[@]:1}"; do
        [[ $t == +* ]] && block "'+' 가 붙은 refspec 은 강제 푸시입니다. 하지 않습니다."
        [[ $t == *\** ]] && [ -n "$PROTECTED_BRANCHES" ] && block "와일드카드 refspec 은 보호 브랜치까지 함께 보냅니다. 브랜치를 지정하세요."
      done
      if [ -n "$PROTECTED_BRANCHES" ]; then
        local -a dests=() ; local d
        if [ "${#pargs[@]}" -le 1 ]; then dests=(HEAD)
        else for t in "${pargs[@]:1}"; do d=${t##*:}; d=${d#refs/heads/}; dests+=("$d"); done; fi
        for d in "${dests[@]}"; do
          if [ "$d" = HEAD ] || [ "$d" = @ ]; then d=$(cur_branch "$gdir"); [ -z "$d" ] && continue; fi
          is_protected_branch "$d" && block "'$d' 는 보호 브랜치라 직접 푸시하지 않습니다. 작업 브랜치를 올리고 합치는 것은 사용자가 정합니다."
        done
      fi ;;
    reset)
      for t in "${args[@]}"; do opt_is "$t" --hard && block "'git reset --hard' $DISCARD"; done ;;
    clean)
      local force=0 dry=0
      for t in "${args[@]}"; do
        { flag "$t" f || opt_is "$t" --force; } && force=1
        { flag "$t" n || opt_is "$t" --dry-run; } && dry=1
      done
      [ "$force" = 1 ] && [ "$dry" = 0 ] && block "'git clean -f' $DISCARD 확인만 하려면 'git clean -n'." ;;
    checkout)
      local newb=""
      for ((i = 0; i < ${#args[@]}; i++)); do
        t=${args[i]}
        { [ "$t" = -- ] || [ "$t" = . ] || [ "$t" = -f ] || opt_is "$t" --force; } && block "'git checkout -- / . / -f' $DISCARD"
        [[ $t =~ ^(-b|-B|--orphan)$ ]] && newb=${args[i+1]:-}
      done
      if [ -n "$newb" ]; then switched=$newb
      elif [ -n "${args[0]:-}" ] && [[ ${args[0]} != -* ]]; then
        # 기존 파일을 주면 워킹트리를 덮어쓴다
        for t in "${args[@]}"; do [[ $t != -* ]] && [ -f "$cwd/$t" ] && block "'git checkout <파일>' $DISCARD"; done
        switched=${args[0]}
      fi ;;
    restore)
      local staged=0 wt=0
      for t in "${args[@]}"; do
        { opt_is "$t" --staged || [ "$t" = -S ]; } && staged=1
        { opt_is "$t" --worktree || [ "$t" = -W ]; } && wt=1
      done
      { [ "$staged" = 0 ] || [ "$wt" = 1 ]; } && block "'git restore <경로>' $DISCARD 스테이징만 풀려면 'git restore --staged'." ;;
    switch)
      local newb=""
      for ((i = 0; i < ${#args[@]}; i++)); do
        t=${args[i]}
        { [ "$t" = -f ] || opt_is "$t" --force || opt_is "$t" --discard-changes; } && block "'git switch -f' $DISCARD"
        [[ $t =~ ^(-c|-C|--create|--orphan)$ ]] && newb=${args[i+1]:-}
      done
      if [ -n "$newb" ]; then switched=$newb
      else for t in "${args[@]}"; do [[ $t != -* ]] && { switched=$t; break; }; done; fi ;;
    stash)
      [[ ${args[0]:-} =~ ^(drop|clear)$ ]] && block "'git stash ${args[0]}' 는 보관해 둔 작업을 되돌릴 수 없게 지웁니다. 사용자가 직접 하게 하세요." ;;
    branch)
      local del=0 frc=0
      for t in "${args[@]}"; do
        flag "$t" D && block "'git branch -D' 는 합치지 않은 브랜치도 지웁니다. 사용자가 직접 하게 하세요."
        { flag "$t" d || opt_is "$t" --delete; } && del=1
        { flag "$t" f || opt_is "$t" --force; } && frc=1
      done
      [ "$del" = 1 ] && [ "$frc" = 1 ] && block "'git branch -d -f' 는 합치지 않은 브랜치도 지웁니다. 사용자가 직접 하게 하세요." ;;
    init) inited=1 ;;   # 같은 명령에서 저장소를 만든다. 뒤의 add 가 본다
    add|stage)
      # 비밀 파일을 직접 지정하거나, . / -A / 폴더 / 글롭으로 쓸어 담을 때 무시되지 않은 비밀 파일이 딸려 가는 것을 막는다.
      # 개인 세팅 파일(CLAUDE.local.md 등)도 같은 꼴로 막는다. 팀 커밋에 개인 세팅이 섞이면 안 된다.
      # 이미 추적 중인 파일의 수정은 막지 않는다. 커밋돼 있다는 것은 올리기로 정했다는 뜻이다. 이름을 직접 적어 올려도 같다.
      local -a addargs=() spec=() ; local listed p why all=0 npath=0 wide=0 force=0 skipr=0 norepo=0 abase b=${gdir:-$cwd}
      for t in "${args[@]}"; do
        if [ "$skipr" = 1 ]; then skipr=0; continue; fi
        [[ $t == \#* ]] && break
        if [[ $t =~ ^([0-9]*|\&|\*)[\<\>] ]]; then [[ $t =~ [\<\>]$ ]] && skipr=1; continue; fi
        if [[ $t == -* ]]; then
          [[ $t =~ ^(-[a-zA-Z]*A[a-zA-Z]*|--all|--no-ignore-removal)$ ]] && all=1
          { flag "$t" f || opt_is "$t" --force; } && force=1
          continue
        fi
        t=${t//\\//}
        secret_arg "$t" && block "비밀 파일을 저장소에 넣지 않습니다. .gitignore 에 올리고 사용자에게 알리세요."
        abase=$b; [[ $t =~ ^(/|[A-Za-z]:) ]] && abase=""
        if is_harness_local "${t//[*?]/}" "$abase"; then
          git -C "$b" ls-files --error-unmatch -- "$t" >/dev/null 2>&1 || block "'$t' 는 개인 파일(세팅이나 개인 기록)입니다. 개인 파일은 저장소에 올리지 않습니다. 일부러 올리려면 사용자가 직접 하게 하세요."
        fi
        [[ $t == ..* || $t == :* ]] && wide=1
        addargs+=("$t"); npath=$((npath + 1))
      done
      # 경로 없는 -A 는 어느 폴더에서 치든 저장소 전체다. 경로가 있으면 그 경로만이다.
      [ "$all" = 1 ] && [ "$npath" = 0 ] && { addargs+=(":/"); wide=1; }
      if [ ${#addargs[@]} -gt 0 ]; then
        # 저장소 전체나 상위 폴더를 가리키면 최상위부터 훑는다. 출력은 기준 폴더에서 본 상대 경로다(../CLAUDE.local.md).
        [ "$wide" = 1 ] && spec=(-- ':/')
        listed=$(git -c core.quotePath=false -C "$b" ls-files --others --exclude-standard "${spec[@]}" 2>/dev/null)
        # -f 는 무시 목록을 건너뛴다. 무시된 것도 본다. 올리려는 범위 안의 파일만 파일 단위로 받는다.
        [ "$force" = 1 ] && listed+=$'\n'$(git -c core.quotePath=false -C "$b" ls-files --others --ignored --exclude-standard -- "${addargs[@]}" 2>/dev/null)
        # 같은 명령에서 git init 을 하고 기준 폴더가 아직 저장소가 아니면 git 에 물을 수 없다. 디스크에 있는 고정 이름을 목록에 넣는다.
        if [ "$inited" = 1 ] && [ "$cd_frozen" != 2 ] && ! git -C "$b" rev-parse --git-dir >/dev/null 2>&1; then
          norepo=1
          for p in CLAUDE.local.md .claude/settings.local.json .claude/guard.conf .claude/profile/ FOCUS.local.md FOCUS.done.local.md AUDIT.local.md; do
            [ -e "$b/$p" ] && listed+=$'\n'$p
          done
        fi
        while IFS= read -r p; do
          [ -z "$p" ] && continue
          if is_secret "$p"; then why=secret
          elif [[ $p != *[Cc][Ll][Aa][Uu][Dd][Ee]* && $b != *.[Cc][Ll][Aa][Uu][Dd][Ee]* && $p != *[Ff][Oo][Cc][Uu][Ss]* && $p != *[Aa][Uu][Dd][Ii][Tt]* ]]; then continue   # 개인 파일의 정규식은 경로나 기준 폴더에 claude 가 있거나, 경로에 focus 나 audit 가 있어야 맞는다
          elif is_harness_local "$p" "$b" || is_harness_local "$b/$p" ""; then why=local
          else continue; fi
          for t in "${addargs[@]}"; do
            t=${t#./}; t=${t%/}
            if [[ $t == :* ]] || { { [ "$t" = . ] || [ "$t" = "*" ] || [ -z "$t" ]; } && [[ $p != ../* ]]; } || [ "$p" = "$t" ] || [[ $p == "$t"/* ]] || { [[ $t == *[\*\?\[]* ]] && { [[ $p == $t ]] || [[ $p == $t/* ]]; }; }; then
              if [ "$force" = 1 ]; then
                [ "$why" = secret ] && block "'$p' 는 비밀 파일입니다. '-f' 로 무시 목록을 건너뛰어 올리지 않습니다."
                block "'$p' 는 개인 파일(세팅이나 개인 기록)입니다. '-f' 로 무시 목록을 건너뛰어 올리지 않습니다. 일부러 올리려면 사용자가 직접 하게 하세요."
              fi
              [ "$why" = secret ] && block "'$p' 가 .gitignore 에 없어 'git add' 에 딸려 들어갑니다. 먼저 .gitignore 에 올리세요. secure-setup 스킬이 합니다."
              [ "$norepo" = 1 ] && block "'$p' 는 개인 파일(세팅이나 개인 기록)인데 저장소가 아직 없어 git 이 무시하는지 확인할 수 없습니다. 'git init' 만 먼저 실행하고, .git/info/exclude 에 적은 뒤 'git add' 를 따로 하세요."
              local fp; fp=$(git -c core.quotePath=false -C "$b" ls-files --full-name --others --exclude-standard -- "$p" 2>/dev/null)   # exclude 의 패턴은 저장소 최상위 기준이다
              block "'$p' 는 개인 파일(세팅이나 개인 기록)인데 git 이 무시하지 않아 'git add' 에 딸려 들어갑니다. exclude 파일('git rev-parse --git-path info/exclude' 가 알려 주는 곳. 보통 .git/info/exclude)에 '${fp:+/}${fp:-$p}' 를 적고 다시 하세요. 개인 파일은 저장소에 올리지 않습니다. 일부러 올리려면 사용자가 직접 하게 하세요."
            fi
          done
        done <<< "$listed"
      fi ;;
    show|cat-file|grep)
      for t in "${args[@]}"; do [[ $t == -* ]] && continue; secret_arg "${t##*:}" && block "저장소 안의 비밀 파일 내용을 꺼내 보지 않습니다. $SECRET_MSG"; done ;;
    credential|credential-store|credential-cache)
      [[ ${args[0]:-} =~ ^(fill|get)$ ]] && block "저장된 자격 증명을 꺼내지 않습니다." ;;
    config)
      local reading=0 seenkey=0
      for t in "${args[@]}"; do [[ $t =~ ^(--get|--get-all|--get-regexp|--list|-l|--show-origin)$ ]] && reading=1; done
      [ "$reading" = 1 ] && return 0
      for t in "${args[@]}"; do
        [[ $t == -* ]] && continue
        if [ "$seenkey" = 0 ]; then
          seenkey=1
          [[ $t =~ ^(clean\.requireForce|core\.hooksPath|remote\.[^=]*\.(push|mirror)|alias\.|receive\.|credential\.helper|core\.sshCommand) ]] && block "'git config $t' 는 가드를 우회하는 설정입니다. 사용자가 직접 하게 하세요."
        else
          [ "$depth" -lt 3 ] && check_command "$t" $((depth + 1))   # 값이 명령인 키(core.editor 등)
        fi
      done ;;
  esac
  return 0
}

# 명령 문자열 전체를 조각으로 나눠 검사한다. 래퍼 인자와 $(…) 에 대해 재귀 호출된다.
check_command() {
  local raw_cmd=$1 depth=$2
  local s; neutralize "$raw_cmd"; s=$RES
  s=${s//\>&/$P_RA}; s=${s//&\>/$P_AR}; s=${s//\<&/$P_LA}
  s=${s//\>\|/\>}            # >| 는 리다이렉트
  s=${s//\|&/\|}             # |& 는 파이프
  while [[ $s == *$' \n'* || $s == *$'\t\n'* ]]; do s=${s//$' \n'/$'\n'}; s=${s//$'\t\n'/$'\n'}; done
  while [[ $s == *$'|\n'* ]]; do s=${s//$'|\n'/|}; done   # 줄 끝 | 뒤 개행은 같은 파이프
  s=${s//&&/$'\n'}; s=${s//\|\|/$'\n'}
  s=${s//\|/$'\n'$P_MARK}; s=${s//&/$'\n'}; s=${s//;/$'\n'}
  local seg pt chain=0
  while IFS= read -r seg; do
    pt=0
    [[ $seg == "$P_MARK"* ]] && { pt=1; seg=${seg#"$P_MARK"}; }
    # 묶음 닫기(} ) done fi)만 있는 조각은 사슬을 끊지 않는다. { curl …; } | sh
    local re_close="^[[:space:]]*([})]|done|fi|esac|$P_RP)*[[:space:]]*\$"
    [[ $seg =~ $re_close ]] && continue
    [ "$pt" = 0 ] && chain=0
    [ "$depth" = 0 ] && [ "$pt" = 0 ] && SAW_DL=0   # 바깥 조각이 바뀔 때만 초기화. 안쪽 재귀가 세운 표시는 남긴다
    printf -v "SEGFIRST_$depth" ''
    check_segment "$seg" "$pt" "$chain" "$depth"
    local v="SEGFIRST_$depth"
    { [[ ${!v} =~ $DOWNLOADERS ]] || [ "${SAW_DL:-0}" = 1 ]; } && chain=1
  done <<< "$s"
}

check_command "$cmd" 0
exit 0
