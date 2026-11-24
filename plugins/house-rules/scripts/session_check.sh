#!/usr/bin/env bash
# SessionStart 훅: 프로젝트에 house-rules 세팅이 없으면, 작업 절차 스킬을 언제 부르는지와 세팅을 언제 어떻게 같이 잡을지 Claude 에게 알린다. 사용자에게 묻지 않는다.
# 출력(stdout)은 세션 컨텍스트에 들어간다. 세팅이 있으면 프로파일 [미정]과 옛 절차 사본만 알린다. 사용자가 "세팅 안 함"을 남겼으면 아무것도 출력하지 않는다.
# 세팅 유무의 기준은 guard_lib.sh 의 harness_state 가 정본이다.
#
# stdin 의 source 에 따라 출력이 다르다.
#   startup, clear, 그 밖  전문
#   compact                전문 + "이미 실었으면 다시 싣지 않는다" 한 줄. 요약 뒤에는 앞의 안내가 사라졌을 수 있다
#   resume                 한 줄. 앞의 안내가 대화에 남아 있을 수 있지만, 다른 버전의 것일 수 있어 정본 파일을 가리킨다

here=$(cd "$(dirname "$0")" 2>/dev/null && pwd) || exit 0
[ -f "$here/guard_lib.sh" ] || exit 0
. "$here/guard_lib.sh"

payload=""
[ -t 0 ] || payload=$(cat)
src=$(json_str source "$payload") || src=startup

dir=${CLAUDE_PROJECT_DIR:-$PWD}
dir=$(cd "$dir" 2>/dev/null && pwd -P) || exit 0

# 보조 훅(entry_nudge.sh)이 플러그인 데이터 폴더에 남긴 세션 기록 중 일주일 넘은 것을 치운다
if [ -n "${CLAUDE_PLUGIN_DATA:-}" ] && [ -d "$CLAUDE_PLUGIN_DATA/nudge" ]; then
  find "$CLAUDE_PLUGIN_DATA/nudge" -maxdepth 1 -name 'ph-nudge-*' -mtime +7 -delete 2>/dev/null
fi

# 작업 절차 스킬을 부르는 때. 공통 규칙 블록이 없는 세션은 모두 이 줄을 받는다: 세팅 없음(아래 전문에 든다), HOME,
# 세팅 안 함, 블록 없이 세팅된 프로젝트. 블록이 있으면 블록이 같은 말을 한다
proc_line='[house-rules] 작업 절차: 결과물을 만들거나 고치는 요청을 받으면, 이 세션에서 처음 한 번 계획이나 답을 쓰기 전에 house-rules:procedure 스킬을 부르고 그 절차대로 한다. 대화에 바로 써 주는 원고나 문서도 결과물이다. 대화가 요약된 뒤에는 다시 부른다. 세팅이 없어도 리뷰, 시험, 감사는 세팅한 프로젝트와 같다.'

if [ "$dir" -ef "$HOME" ]; then printf '%s\n' "$proc_line"; exit 0; fi

harness_state "$dir"
if [ "$HARNESS_STATE" = setup ]; then
  file_has "$HARNESS_DIR/CLAUDE.md" "$HARNESS_MARK" || file_has "$HARNESS_DIR/CLAUDE.local.md" "$HARNESS_MARK" || printf '%s\n' "$proc_line"
  # 세팅은 있는데 프로파일이 [미정]이면 한 줄을 넣는다. 규칙 문서의 글자 하나에 맡기면 세션이 놓친다.
  # 표식은 세팅이 넣은 스텁 checklist.md 의 첫 줄이다. 프로파일을 정했거나 "없음"으로 적었으면 그 첫 줄이 다르므로 조용하다
  stub="$HARNESS_DIR/.claude/profile/checklist.md"
  if [ "$src" != resume ] && [ -f "$stub" ]; then
    IFS= read -r first < "$stub" 2>/dev/null
    if [[ $first == *'프로파일 [미정]'* ]]; then
      printf '%s\n' '[house-rules] 이 프로젝트의 프로파일이 [미정]이다. 이 세션에서 작업 하나를 끝낸 보고의 끝에 한 번 이렇게 묻는다: "이 종류 프로젝트의 작업 절차(작업 순서와 리뷰 기준)를 만들어 둘까요?" 만든다고 하면 make-profile 로 간다. 필요 없다고 하면 setup-project 의 "프로파일 정하기"로 "없음"을 적어 다시 묻지 않는다. 나중에라고 하면 이 세션에서는 더 묻지 않는다. 사용자가 먼저 작업 절차나 리뷰 기준 얘기를 꺼내면 그때 바로 제안한다. 이 세션에서 이미 물었으면 다시 묻지 않는다.'
    fi
  fi
  # 옛 절차 사본(예전 판의 세팅이 복사한 procedure.md, dials.md)이 있으면 옮길지 알린다. 절차는 house-rules:procedure 스킬로
  # 옮겼고, 사본은 플러그인이 바뀌어도 따라 바뀌지 않는다. 사용자가 사본을 계속 쓰기로 했으면(어느 사본이든 첫 줄의 "사본 유지") 조용하다
  if [ "$src" != resume ]; then
    old=""; keep=0
    for f in procedure.md dials.md; do
      copy="$HARNESS_DIR/.claude/profile/$f"
      [ -f "$copy" ] || continue
      first=""
      IFS= read -r first < "$copy" 2>/dev/null
      [[ $first == *'사본 유지'* ]] && keep=1
      old+="${old:+, }$f"
    done
    if [ -n "$old" ] && [ "$keep" = 0 ]; then
      printf '%s\n' "[house-rules] 이 프로젝트에는 옛 작업 절차 사본(.claude/profile/ 의 $old)이 있다. 절차는 이제 house-rules:procedure 스킬에 있고, 사본은 플러그인이 바뀌어도 따라 바뀌지 않는다. 옮기기 전까지는 규칙 문서가 가리키는 대로 한다. 이 세션에서 한 번, 보고 끝 질문의 차례에 맞춰 \"작업 절차를 새 방식으로 옮길까요? 옮기면 플러그인을 업데이트할 때 작업 절차도 함께 새것이 됩니다. 지금 사본은 지우지 않고 옆 폴더로 옮겨 둡니다.\"를 묻는다. 승낙하면 setup-project 의 \"옛 절차 사본 옮기기\"대로 한다. 이 세션에서 이미 물었으면 다시 묻지 않는다."
    fi
  fi
  exit 0
fi
if [ "$HARNESS_STATE" = declined ]; then printf '%s\n' "$proc_line"; exit 0; fi

# 프로젝트별 세팅. 바로 아래 폴더 중 세팅이 있는 곳을 모은다. 더 깊은 곳은 보지 않는다.
# 그 폴더의 규칙 문서는 세션을 열 때 읽히지 않으므로, 그 폴더의 일을 하기 전에 읽으라고 알려 준다.
subs=""; nsub=0
for d in "$dir"/*/; do
  d=${d%/}
  [ -d "$d" ] || continue
  if [ -d "$d/.claude/profile" ] || file_has "$d/CLAUDE.md" "$HARNESS_MARK" || file_has "$d/CLAUDE.local.md" "$HARNESS_MARK"; then
    nsub=$((nsub + 1))
    [ "$nsub" -le 12 ] && subs+="${subs:+, }${d##*/}"
  fi
done
[ "$nsub" -gt 12 ] && subs+=" 외 $((nsub - 12))곳"
subnote=""
[ -n "$subs" ] && subnote="[house-rules] 이 폴더 아래에 세팅이 있는 프로젝트가 있다: $subs. 그 폴더의 파일을 다루기 전에 그 폴더의 규칙 문서(CLAUDE.md 또는 CLAUDE.local.md)를 읽고 그 규칙대로 한다. 그 폴더의 일에서는 세팅 계기가 서지 않는다."

entry="${CLAUDE_PLUGIN_ROOT:-${here%/scripts}}/skills/setup-project/entry.md"
# Windows 의 Git Bash 꼴(/c/Users/…)이면 Read 도구가 읽을 수 있는 꼴(C:/Users/…)로 바꾼다. 다른 OS 에서는 건드리지 않는다
if [[ $OSTYPE == msys* || $OSTYPE == cygwin* ]] && [[ $entry =~ ^/([A-Za-z])/(.*)$ ]]; then
  entry="${BASH_REMATCH[1]^^}:/${BASH_REMATCH[2]}"
fi
entry=${entry//\\//}

case $src in
  resume)
    printf '%s\n' "[house-rules] 이 프로젝트에는 여전히 작업 세팅이 없다. 세팅을 언제 어떻게 같이 잡는지의 정본은 $entry 다. 앞의 안내가 없거나 그 파일과 다르면 파일을 따른다. 이 세션에서 세팅 줄을 이미 실었거나 사용자가 뺐으면 다시 싣지 않는다."
    printf '%s\n' "$proc_line"
    [ -n "$subnote" ] && printf '%s\n' "$subnote"
    exit 0 ;;
  compact)
    printf '%s\n' "[house-rules] (요약 뒤 다시 알림) 이 세션에서 세팅 줄을 이미 실었거나 사용자가 뺐으면 다시 싣지 않는다." ;;
esac
[ -n "$subnote" ] && printf '%s\n' "$subnote"

cat <<EOF2
[house-rules] 이 프로젝트에는 작업 세팅이 없다. 일은 바로 시작한다. 세팅은 따로 묻지 않고, 아래 5번의 계기에서 그 작업의 계획 메시지에 실어 같이 잡는다. 짐작으로 채우지 않는다.
$proc_line
해야 할 것:
1. 첫 일거리: 폴더와 요청으로 프로젝트 성격을 짐작해 그 성격에 맞게 일한다. "기획안이시군요" 되짚기만. 파일은 만들지 않는다.
2. 첫 답변이 설명 두 줄을 넘으면 그 답변 본문 안에 "이런 거 해 보셨어요?" 한마디를 넣는다. 세션에 한 번만. 답에 따라 설명 길이와 "알아서" 보기를 정한다. 말투로 짐작하지 않는다.
3. git(init·add·commit·push), 배포, .env 나 키·토큰이 처음 나올 때: 그 작업 전에
   "먼저 보안 세팅을 할게요. .env 와 키 파일이 저장소에 안 들어가게 막는 겁니다. 괜찮으신가요?" 한 줄을 알리고 반대가 없으면 secure-setup 을 바로 한다.
   보안 세팅은 .gitignore 와 금지 목록만 만든다. CLAUDE.md 나 CLAUDE.local.md 에는 아무것도 적지 않는다.
4. 모드는 표준으로 시작한다. 사용자가 "그냥 해", "묻지 마"를 두 번 하면 "앞으로 묻지 않고 할까요?" 한 줄. 자꾸 되돌리면 "확인받고 할까요?". 5번의 세팅 줄에 대한 "그냥 해"는 세지 않는다. 승낙받았는데 세팅 파일이 없으면 $entry 의 "세팅 없이 모드만 바뀔 때"대로 CLAUDE.local.md 에 메모 두 줄만 남긴다. CLAUDE.local.md 에 "작업 메모 (house-rules, 세팅 전)" 절이 이미 있으면 거기 적힌 모드로 시작한다.
5. 세팅 파일을 만드는 계기는 둘뿐이다. 계획 메시지를 쓰기 전과 파일을 쓰기 직전에 스스로 점검한다. 세팅이 있는지는 쓰려는 파일의 폴더에서 위로 올라가며 본다. 거기에 세팅이나 "세팅 안 함" 줄이 있으면 계기가 아니다.
   (ㄱ) 착수: 이 프로젝트 안에 소스 파일을 이 세션에서 처음 새로 쓰기 직전(기존 소스를 둘 이상 고칠 때, 새 브랜치를 딴 뒤 첫 수정 포함). 또는 사용자가 기획서·스펙·명세·설계라고 부른 문서를 새로 쓰기 직전.
   (ㄴ) 프로젝트 세팅: README·CONTRIBUTING·팀 CLAUDE.md·.github 템플릿을 새로 쓰거나 git init·gh repo create 를 하기 직전.
   계기가 아닌 것: 질문과 토론, "다음 주부터 코드 들어갈 거야" 같은 예고, 메모와 조사 노트, 기존 문서 수정, 이슈·라벨만 만들기, 저장소 밖 파일, 첫 커밋, 보안 세팅.
   계기면 $entry 를 읽고 그대로 한다. 요약: 그 작업의 계획(뼈대) 메시지 끝에 "같이 정할 것" 서너 줄을 싣는다(만들 파일과 자리, 성격, 모드, 되돌리기, 개발 스펙, 빈 칸 질문 하나). 자리는 세션을 연 폴더가 기본이고, 사용자가 원하면 그 프로젝트의 폴더다. 계획이 승인되고 세팅 줄에 반대가 없으면 같이 승낙된 것으로 보고, 본 작업의 첫 파일을 쓰기 직전에 세팅 파일을 만든다. "세팅은 빼고"나 "나중에"면 이 세션에서 다시 싣지 않는다. "세팅 안 해"면 CLAUDE.local.md 에 "house-rules: 세팅 안 함 (날짜)" 한 줄만 알리고 남긴다.
6. CLAUDE.md 나 CLAUDE.local.md 에 블록 없는 메모를 남기지 않는다. 하네스가 쓰는 것은 공통 규칙 블록이 든 규칙 문서, 그리고 CLAUDE.local.md 의 거절 한 줄과 4번의 모드 메모뿐이다. 팀 CLAUDE.md 에는 아무것도 적지 않는다. 사용자가 이 세팅을 팀 공용으로 쓰기로 했다고 말한 저장소만 예외다.
세팅 전에도 지킬 것 (절차 스킬을 부르기 전의 대화에도):
- 요청한 범위 안에서 한다. 대신 끝까지 한다. 요청하지 않은 산출물(PDF, 사본, 보고서, 페이지)은 만들지 않는다. 필요해 보이면 한 줄로 제안만 한다.
- 사용자의 말이 질문이면(되나?, 맞나?) 답만 한다. 문서에 반영할지는 따로 한 줄로 묻는다. 질문을 지시로 바꾸지 않는다.
- 산출물이 둘 이상(파일과 페이지, 사본)이면 정본 하나를 정하고 나머지는 정본에서 만든다.
하지 말 것: 세팅 전체를 한 번에 묻지 않는다. 사용자가 "세팅 잡자"라고 하면 setup-project 로 한 번에 잡는다. "세팅 보여 줘", "세팅 지워 줘"도 setup-project.
EOF2
exit 0
