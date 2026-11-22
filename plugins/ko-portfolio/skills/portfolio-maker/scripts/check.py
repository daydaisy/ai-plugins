"""내용·잠금·넘침·양 검사. 사람이 PNG를 넘겨 보기 전에 스크립트가 잡을 수 있는 것을 잡는다.

  uv run python scripts/check.py <프로젝트>                 내용 + 잠금 + (portfolio.html 있으면) 넘침과 양
  uv run python scripts/check.py <프로젝트> lock <파일>...   파일을 잠근다 (해시 기록). 사용자가 승인했거나 직접 고친 뒤
  uv run python scripts/check.py <프로젝트> lock content     content/ 전부 잠근다
  uv run python scripts/check.py <프로젝트> unlock <파일>...
  uv run python scripts/check.py <프로젝트> locks            잠긴 파일 목록

잠금은 locks.json 에 남는다. 사실 형식의 content 파일은 '## 전할 사실' 칸이 잠금 단위이고, 보이는 글은 바뀌었는지만 경고한다.
옛 형식의 content 파일과 tokens.css 는 파일 전체가 잠금 단위다. 잠긴 것이 바뀌면 build.py 가 만들지 않는다.
넘침과 양은 Edge 헤드리스 --dump-dom 으로 측정 스크립트(templates/base.html.j2)가 쪽마다 남긴 값을 읽는다. PDF 를 만들지 않는다.
채용 문서(analysis.md 머리 키 채용: 예)면 같은 DOM 에서 쪽마다 지원자 정보와 이메일 자리도 본다.
"""
from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path
from urllib.parse import unquote

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import pfcontent as pc  # noqa: E402
import edge  # noqa: E402

BANNED = HERE / "banned.txt"

# 쪽에 보이는 글자 수(측정 스크립트의 data-chars. 고정 요소 안은 뺀다). 독자는 한 쪽을 1초 훑고 마음에 들어야 읽는다.
# 경고 600: 여러 번 고쳐 완성한 문서의 본문 쪽이 270~570자였다.
# 오류 800: 예전 경계 800자는 본문 칸만 셌다. 같은 수를 리드, 캡션, 표, 도식의 이름까지 보이는 글 전부에 두면 예전보다 낮은 경계가 된다.
#   예전 경계보다 낮아지도록 같은 수를 둔다. 표지는 원페이퍼라 세지 않는다.
CHARS_WARN, CHARS_MAX = 600, 800
# 표를 쓴 쪽의 비율(표지, 연락처, 마무리를 뺀 본문 쪽 기준). 표가 맡는 관계는 대응과 상태 전후다.
# 한 문서의 본문 쪽이 대부분 그 두 관계일 일은 드물어서, 절반을 넘으면 표가 내용에서 고른 꼴이 아니라 기본 꼴로 쓰였다고 본다.
# 쪽이 적은 문서에서 한 쪽만으로 경고가 나지 않게 표를 쓴 쪽이 둘 이상일 때만 본다. 판단으로 정한 기준이다.
TABLE_SHARE_MAX = 0.5
TABLE_PAGES_MIN = 2


def sha(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def locks_path(project: Path) -> Path:
    return project / "locks.json"


def load_locks(project: Path) -> dict:
    lp = locks_path(project)
    return json.loads(lp.read_text("utf-8")) if lp.exists() else {}


def save_locks(project: Path, locks: dict) -> None:
    locks_path(project).write_text(json.dumps(locks, ensure_ascii=False, indent=1), encoding="utf-8")


def rel(project: Path, p: Path) -> str:
    return p.resolve().relative_to(project.resolve()).as_posix()


def text_sha(s: str) -> str:
    return hashlib.sha256(s.encode("utf-8")).hexdigest()


def lock_value(f: Path) -> str | dict:
    """잠금에 적는 값. 사실 형식의 content 파일이면 사실과 보이는 글을 따로 적는다. 사실이 잠금 단위이고,
    보이는 글은 배치에서 꼴이 바뀌어도 되므로 바뀌었는지만 본다. 그 밖의 파일(옛 형식 content, tokens.css)은 파일 전체."""
    if f.suffix == ".md":
        page = pc.parse_page(f)
        if page.fact_format:
            return {"사실": text_sha(pc.facts_digest(page.sec(pc.FACTS_SEC))), "글": text_sha(pc.shown_digest(page))}
    return sha(f)


def lock(project: Path, targets: list[str]) -> list[str]:
    locks = load_locks(project)
    done = []
    for t in targets:
        p = project / t
        files = sorted(p.glob("*.md")) if p.is_dir() else [p]
        for f in files:
            if not f.exists():
                done.append(f"없음: {t}")
                continue
            v = lock_value(f)
            locks[rel(project, f)] = v
            done.append(f"잠금: {rel(project, f)}" + (" (사실)" if isinstance(v, dict) else ""))
    save_locks(project, locks)
    return done


def unlock(project: Path, targets: list[str]) -> list[str]:
    locks = load_locks(project)
    out = []
    for t in targets:
        k = rel(project, project / t)
        if locks.pop(k, None) is not None:
            out.append(f"해제: {k}")
        else:
            out.append(f"잠겨 있지 않음: {k}")
    save_locks(project, locks)
    return out


def verify_locks(project: Path) -> tuple[list[str], list[str]]:
    """잠긴 것이 바뀌었는지. 돌려주는 값은 (오류, 경고). 오류가 있으면 build.py 가 만들지 않는다."""
    errors, warns = [], []
    for k, h in load_locks(project).items():
        p = project / k
        if not p.exists():
            errors.append(f"오류 잠긴 파일이 없다: {k}")
            continue
        now = lock_value(p)
        if isinstance(h, dict):
            if not isinstance(now, dict):
                errors.append(f"오류 사실 단위로 잠긴 파일에서 '## {pc.FACTS_SEC}' 칸이 없어졌다: {k}")
            elif now["사실"] != h.get("사실"):
                errors.append(f"오류 잠긴 사실이 바뀌었다: {k}")
            elif now["글"] != h.get("글"):
                warns.append(f"{k}: 보이는 글이 내용 검토 뒤에 바뀌었다. 그 쪽을 내용 채점에 다시 보내 사실이 남았는지 본 뒤 lock 으로 다시 적는다")
        elif sha(p) != h:
            errors.append(f"오류 잠긴 파일이 바뀌었다: {k}")
    return errors, warns


def load_banned() -> list[tuple[re.Pattern, str]]:
    out = []
    if BANNED.exists():
        for line in BANNED.read_text("utf-8-sig").splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            pat, _, why = line.partition("|")
            out.append((re.compile(pat.strip()), why.strip()))
    return out


def check_content(project: Path, meta: dict, pages: list[pc.Page]) -> tuple[list[str], list[str]]:
    errors, warns = [], []
    banned = load_banned()
    nums = []
    for p in pages:
        tag = f"{p.path.name}"
        t = p.type
        if t not in pc.TYPES:
            errors.append(f"{tag}: 모르는 유형 '{t}'. {', '.join(pc.TYPE_NAMES)} 가운데 하나")
            continue
        nums.append(p.num)
        title = p.meta.get("이름" if t == "표지" else "제목", "")
        if not title:
            errors.append(f"{tag}: 제목이 없다")
        elif re.search(r"(다|요|까|\?|!)\s*$", title):
            warns.append(f"{tag}: 제목이 문장형이다 — '{title}'. 제목은 이름표")
        lead = p.sec("리드") or p.meta.get("리드", "")
        if lead and pc.sentences(lead) > 2:
            warns.append(f"{tag}: 리드가 {pc.sentences(lead)}문장. 둘까지")

        # 쪽의 글자 수는 렌더한 쪽에서 센다(check_amount). 여기서는 보이는 글의 칸에서 금지 표현과 표시를 찾는다
        texts = {k: v for k, v in p.shown().items() if k not in ("그림", "주인", "표")}
        if p.fact_format:
            e_f, w_f = check_facts(p, tag)
            errors += e_f
            warns += w_f
        all_text = "\n".join(list(texts.values()) + [title, lead, p.meta.get("정의", "")])
        for pat, why in banned:
            m = pat.search(all_text)
            if m:
                errors.append(f"{tag}: 금지 표현 '{m.group(0)}'" + (f" — {why}" if why else ""))
        marks = re.findall(r"\[(미정|확인필요|임시|제안)\]", re.sub(r"`[^`]*`", "", all_text))
        if marks:
            warns.append(f"{tag}: 표시가 남아 있다 — {', '.join(sorted(set(marks)))}. 전달 전에 채우거나 뺀다")
        # 줄글 덩어리. 사실 형식이면 보이는 칸 전부를, 옛 형식이면 본문을 본다. 핵심이 줄글로 길게 남으면 쪽을 쪼갤 자리다
        prose_secs = [v for k, v in texts.items() if k != "리드"] if p.fact_format else [p.sec("본문")]
        for sec_text in prose_secs:
            for para in re.split(r"\n\s*\n", sec_text):
                lines = [l for l in para.splitlines() if l.strip() and not pc.ITEM_RE.match(l)]
                if len(lines) > 5:
                    warns.append(f"{tag}: 빈 줄 없는 글 덩어리 {len(lines)}줄. 5줄까지. 핵심이면 쪽을 쪼개 자료로 한 번 더 보인다")

        for sec in ("그림", "주인"):
            fig = pc.figure(p.sec(sec), project)
            if fig and fig.get("missing"):
                errors.append(f"{tag}: 그림 파일이 없다 — {fig['missing']}")

        if t == "표지":
            if not (p.meta.get("정의") or p.sec("정의")):
                errors.append(f"{tag}: 정의 한 문장이 없다")
            if not pc.figure(p.sec("주인", "그림"), project) and not pc.items(p.sec("문제")):
                warns.append(f"{tag}: 표지에 주인(## 주인 그림이나 표)도 문제 항목(## 문제)도 없다")
            fl = pc.items(p.sec("흐름"))
            if fl and not 3 <= len(fl) <= 6:
                warns.append(f"{tag}: 흐름 {len(fl)}단계. 3~6단계")
            if meta.get("팀", "").startswith("예") and not meta.get("내이름"):
                errors.append("analysis.md: 팀 프로젝트인데 내이름이 없다")
            if len(pc.kv(p.sec("사실"))) > 5:
                warns.append(f"{tag}: 사실 줄 {len(pc.kv(p.sec('사실')))}항목. 4항목 안팎")
        elif t == "역할":
            tb = pc.md_table(p.sec("표"))
            if not tb:
                errors.append(f"{tag}: ## 표 에 마크다운 표가 없다")
            else:
                header, rows = tb
                if meta.get("내이름") not in header[1:]:
                    errors.append(f"{tag}: 표 머리에 내이름 '{meta.get('내이름')}' 열이 없다. 열: {header[1:]}")
                if len(rows) > 12:
                    warns.append(f"{tag}: 행 {len(rows)}개. 12행을 넘으면 넘치기 쉽다")
                if not lead:
                    errors.append(f"{tag}: 리드(팀 구성과 내 역할 한 줄)가 없다")
        elif t == "사례":
            ks = pc.items(p.sec("핵심"))
            if ks and len(ks) > 4:
                warns.append(f"{tag}: 핵심 항목 {len(ks)}개. 3개 안팎")
        elif t == "결과":
            for it in pc.items(p.sec("수치")):
                if not it["sub"]:
                    warns.append(f"{tag}: 수치 '{it['title']}'에 조건이 없다. '값 — 조건' 꼴")
        elif t == "기능":
            if not any(n in p.sections for n in ("입력", "처리", "결과")):
                warns.append(f"{tag}: 기능 쪽은 ## 입력 / ## 처리 / ## 결과 칸이 기본")

    if nums and nums != list(range(1, len(nums) + 1)):
        warns.append(f"쪽 번호가 1부터 이어지지 않는다: {nums}")
    e_ap, w_ap = check_applicant_keys(meta, pages)
    errors += e_ap
    warns += w_ap
    # 옛 형식에서는 그림이 '## 그림' 칸에 있다. 사실 형식은 자료가 쪽 배치 파일에서 그려지므로 렌더한 쪽의 면적으로 본다(check_amount)
    old = [p for p in pages[1:3] if not p.fact_format]
    if len(old) == 2 and all(not pc.figure(p.sec("그림", "주인"), project) for p in old):
        warns.append("2·3쪽에 연속으로 그림이 없다. 구성을 다시 본다")
    warns += check_expr_variety(pages)

    # analysis.md 쪽 목록과 대조
    ap = project / "analysis.md"
    if ap.exists():
        a = pc.parse_doc(ap)
        tb = pc.md_table(a.sec("쪽 목록"))
        if tb:
            header, rows = tb
            if len(rows) != len(pages):
                warns.append(f"analysis.md 쪽 목록 {len(rows)}쪽, content {len(pages)}쪽")
            try:
                ti = header.index("유형")
                for r, p in zip(rows, pages):
                    if r[ti].strip() and r[ti].strip() != p.type:
                        warns.append(f"{p.path.name}: 유형 '{p.type}'이 쪽 목록의 '{r[ti]}'과 다르다")
            except ValueError:
                pass
    return errors, warns


EXPR_KIND = "성격"  # '## 표현' 칸에서 쪽마다 답하는 키. 이 쪽 내용의 관계(references/structure.md '표현 설계')
EXPR_ORDER = "읽는 순서"
EXPR_VARIETY_MIN_PAGES = 3  # 성격의 답이 모두 같은지는 답한 본문 쪽이 셋 이상일 때만 본다. 둘은 우연히 같을 수 있다


def check_facts(p: pc.Page, tag: str) -> tuple[list[str], list[str]]:
    """사실 형식 쪽. 핵심 표시, 표현 설계의 답, 핵심 사실마다 맡는 꼴이 있는지."""
    errors, warns = [], []
    fs = pc.facts(p.sec(pc.FACTS_SEC))
    if not fs:
        errors.append(f"{tag}: '## {pc.FACTS_SEC}' 칸에 사실 항목이 없다")
        return errors, warns
    unread, multi = pc.facts_lint(p.sec(pc.FACTS_SEC))
    for line in unread:
        warns.append(f"{tag}: '## {pc.FACTS_SEC}'에서 글머리표가 없어 사실로 읽히지 않은 줄 — '{line[:40]}'. '- ●' 나 '- ○' 로 시작한다")
    if multi:
        warns.append(f"{tag}: ' | '가 둘 이상인 사실 — {multi}번째. 마지막 ' | ' 뒤만 맡는 꼴이 된다. 사실 문장 안에는 ' | '를 쓰지 않는다")
    unmarked = [f["n"] for f in fs if not f["mark"]]
    if unmarked:
        warns.append(f"{tag}: 핵심(●)과 부연(○) 표시가 없는 사실 — {unmarked}번째")
    if not any(f["core"] for f in fs) and p.type not in FRONT_BACK:
        warns.append(f"{tag}: 핵심(●) 사실이 없다. 이 쪽이 꼭 전할 것을 정한다")
    if pc.EXPR_SEC not in p.sections:
        warns.append(f"{tag}: '## 표현' 칸이 없다. 7단계 표현 설계에서 이 쪽 내용의 성격과 사실마다 맡는 꼴을 정한다")
        return errors, warns
    expr = dict(pc.kv(p.sec(pc.EXPR_SEC)))
    for key in (EXPR_KIND, EXPR_ORDER):
        if not expr.get(key):
            warns.append(f"{tag}: '## 표현'에 '{key}:' 답이 없다")
    no_form = [f["n"] for f in fs if f["core"] and not f["form"]]
    if no_form:
        warns.append(f"{tag}: 맡는 꼴이 없는 핵심 사실 — {no_form}번째. 사실 뒤에 ' | 맡는 꼴'을 적는다")
    return errors, warns


def check_expr_variety(pages: list[pc.Page]) -> list[str]:
    """본문 쪽의 '성격' 답이 모두 같으면 경고. 답이 쪽마다 같으면 쪽마다 묻지 않고 한 꼴을 되풀이한 것이다."""
    answers = []
    for p in pages:
        if p.fact_format and p.type not in FRONT_BACK and p.type not in pc.CLOSING_TYPES:
            v = dict(pc.kv(p.sec(pc.EXPR_SEC))).get(EXPR_KIND, "").strip()
            if v:
                answers.append(re.split(r"[.,(]", v, maxsplit=1)[0].strip())
    if len(answers) >= EXPR_VARIETY_MIN_PAGES and len(set(answers)) == 1:
        return [f"본문 쪽 {len(answers)}개의 '성격' 답이 모두 '{answers[0]}'이다. 쪽마다 내용의 관계를 다시 묻는다"]
    return []


# 채용 문서의 지원자 정보. 담당자가 어느 쪽을 먼저 펴도 지원자를 알아보고 연락할 수 있어야 한다.
# 표지에는 이름, 지원 직무, 이메일(표지전화가 예면 전화번호도). 본문 쪽에는 이메일이 고정 요소 안에. 마지막 쪽은 연락처 쪽.
# 채용 문서가 아니면(머리 키 채용이 예가 아니면) 아무것도 보지 않는다.
AP_LABEL = {"name": "내이름", "role": "지원직무", "email": "이메일", "phone": "전화번호"}
COVER_NEEDS = ("name", "role", "email")
CONTACT_NEEDS = ("name", "role", "email", "phone")
FRONT_BACK = ("표지", "연락처")  # 본문 쪽이 아닌 유형. 이메일 자리의 검사는 본문 쪽에만 한다
EMAIL_POS_TOL_MM = 1.0  # 같은 유형의 쪽끼리 이메일 자리가 이만큼 넘게 다르면 경고. 측정 반올림(0.1mm)과 쪽번호 숫자 폭 차이를 넘는 값


def check_applicant_keys(meta: dict, pages: list[pc.Page]) -> tuple[list[str], list[str]]:
    """머리 키와 쪽 순서만으로 보는 것. 쪽에 실제로 찍혔는지는 check_applicant_dom 이 본다."""
    errors, warns = [], []
    ap = pc.applicant_info(meta)
    if not ap["hiring"]:
        return errors, warns
    for k in COVER_NEEDS:
        if not ap[k]:
            errors.append(f"analysis.md: 채용 문서인데 머리 키 {AP_LABEL[k]}의 값이 없다. 사용자에게 확인한 값을 brief.md에서 옮긴다")
    if ap["cover_phone"] and not ap["phone"]:
        errors.append("analysis.md: 표지전화가 예인데 머리 키 전화번호의 값이 없다")
    unsure = [AP_LABEL[k] for k in AP_LABEL if "[확인필요]" in ap[k]]
    if unsure:
        warns.append(f"analysis.md: 지원자 정보가 확인 전이다 — {', '.join(unsure)}. 전달 전에 사용자에게 받는다")
    if len(pages) > 1 and pages[-1].type != "연락처":
        warns.append(f"채용 문서의 마지막 쪽이 연락처 쪽이 아니다 (마지막 쪽 유형: {pages[-1].type})")
    return errors, warns


def check_applicant_dom(meta: dict, pages: list[pc.Page], secs: list[str]) -> tuple[list[str], list[str]]:
    """측정 스크립트가 쪽마다 남긴 data-applicant-missing, data-email 을 읽는다(templates/base.html.j2)."""
    errors, warns = [], []
    ap = pc.applicant_info(meta)
    if not ap["hiring"]:
        return errors, warns
    first_at: dict[str, tuple[int, float, float]] = {}
    for i, (sec, p) in enumerate(zip(secs, pages), start=1):
        i = p.num or i  # 배치 파일이 없어 뺀 쪽이 있어도 쪽 번호로 알린다
        t = p.type
        m = re.search(r'data-applicant-missing="([^"]*)"', sec)
        if m is None:
            warns.append(f"{i:02d}쪽: 지원자 정보를 재지 못했다. 측정 스크립트가 돌지 않았다")
            continue
        missing = set(m.group(1).split())
        if t == "표지":
            needs = COVER_NEEDS + (("phone",) if ap["cover_phone"] else ())
        elif t == "연락처":
            needs = CONTACT_NEEDS
        else:
            needs = ("email",)
        lost = [AP_LABEL[k] for k in needs if ap[k] and k in missing]
        if lost:
            where = "표지에" if t == "표지" else "연락처 쪽에" if t == "연락처" else "쪽에"
            errors.append(f"{i:02d}쪽: {where} 지원자 정보가 보이지 않는다 — {', '.join(lost)}")
        if t in FRONT_BACK or not ap["email"] or "email" in missing:
            continue
        at = re.search(r'data-email="([^":]*):(-?[\d.]+),(-?[\d.]+)"', sec)
        if not at:
            continue
        frame, x, y = at.group(1), float(at.group(2)), float(at.group(3))
        if frame == "-":
            warns.append(f"{i:02d}쪽: 이메일이 고정 요소(data-frame) 밖에 있다. 본문 쪽의 이메일은 쪽번호처럼 모든 쪽에서 같은 자리에 둔다")
        if t not in first_at:
            first_at[t] = (i, x, y)
            continue
        j, x0, y0 = first_at[t]
        if abs(x - x0) > EMAIL_POS_TOL_MM or abs(y - y0) > EMAIL_POS_TOL_MM:
            warns.append(f"{i:02d}쪽: 이메일 자리가 같은 유형({t})의 {j:02d}쪽과 다르다 (가로 {x - x0:+.1f}mm, 세로 {y - y0:+.1f}mm)")
    return errors, warns


def check_files(project: Path, pages: list[pc.Page]) -> tuple[list[str], list[pc.Page]]:
    """마스터가 있는지와, 배치 파일(layout/NN.html.j2)이 없는 쪽. 돌려주는 값은 (오류, 배치 파일이 없는 쪽).
    마스터가 없으면 만들지 않는다. 배치 파일이 없는 쪽은 8단계 배치가 아직 쓰는 중이라 그 쪽만 빼고 조립한다.
    전달(build.py --pptx)할 때는 모든 쪽에 배치 파일이 있어야 한다."""
    errors = []
    if not (project / "master.css").exists():
        errors.append("오류 master.css 가 없다. 6단계 마스터가 만든다")
    if not (project / "master.md").exists():
        errors.append("오류 master.md 가 없다. 마스터의 값마다 출처를 적는 파일이다")
    missing = [p for p in pages if not (project / "layout" / f"{p.path.stem}.html.j2").exists()]
    return errors, missing


def missing_layout_line(missing: list[pc.Page]) -> str:
    names = ", ".join(f"layout/{p.path.stem}.html.j2" for p in missing)
    return f"배치 파일이 없는 쪽을 빼고 조립했다 — {names}. 8단계 배치가 만든다. 전달(--pptx) 전에는 모든 쪽에 있어야 한다"


def laid_out(project: Path, pages: list[pc.Page]) -> list[pc.Page]:
    """배치 파일이 있는 쪽. 조립과 렌더한 쪽의 검사는 이 쪽들만 대상이다."""
    return [p for p in pages if (project / "layout" / f"{p.path.stem}.html.j2").exists()]


def read_dom(html_path: Path) -> tuple[list[str] | None, list[str]]:
    """Edge 헤드리스 --dump-dom 으로 측정 스크립트가 돈 뒤의 DOM 을 읽어 쪽(section)마다 여는 태그를 낸다. 측정 값은 그 태그의 속성에 있다."""
    if not edge.found():
        return None, ["Edge를 찾지 못해 넘침 검사를 건너뛰었다 (환경변수 EDGE)"]
    try:
        dom = edge.dump_dom(html_path, budget_ms=5000, timeout=90, marker="data-chars=")
    except Exception as e:  # noqa: BLE001
        return None, [f"넘침 검사 실패: {e}"]
    if "<section" not in dom:
        return None, ["넘침 검사: DOM을 읽지 못했다"]
    return re.findall(r"<section\b[^>]*>", dom), []


def check_overflow(html_path: Path, secs: list[str] | None = None, nums: list[int] | None = None) -> tuple[list[str], list[str]]:
    errors, warns = [], []
    if secs is None:
        secs, warns = read_dom(html_path)
        if secs is None:
            return errors, warns
    for i, sec in enumerate(secs, start=1):
        i = nums[i - 1] if nums and i <= len(nums) else i  # 조립된 쪽의 실제 번호
        m = re.search(r'data-overflow="(\d+)"', sec)
        if m:
            errors.append(f"{i:02d}쪽: 내용이 {m.group(1)}px 넘친다. 글을 줄이거나 쪽을 쪼갠다")
        m2 = re.search(r'data-overflow-inner="(\d+)"', sec)
        if m2:
            errors.append(f"{i:02d}쪽: 안쪽 영역이 {m2.group(1)}px 넘친다. 그림이 잘리거나 주석과 겹친다. 그림을 줄이거나 글을 줄인다")
        # 덩어리 안 빈 터와 상하 치우침. 경고 기준이지 불합격 기준이 아니다. 렌더와 같이 본다.
        px_mm = 96 / 25.4
        m3 = re.search(r'data-innergap="(\d+):([^"]*)"', sec)
        if m3 and int(m3.group(1)) > 15 * px_mm:
            warns.append(f"{i:02d}쪽: 덩어리 안 이웃 그룹 사이가 {int(m3.group(1)) / px_mm:.0f}mm 비어 있다 ({m3.group(2)}). 간격이 아니라 그룹의 자리와 크기를 다시 본다")
        mw = re.search(r'data-wordbreak="(\d+):([^"]*)"', sec)
        if mw:
            warns.append(f"{i:02d}쪽: 공백 없는 낱말이 줄 중간에서 접힌 자리가 {mw.group(1)}곳 ({unquote(mw.group(2))}). "
                         "그 칸의 폭과 word-break 설정을 본다. 한국어 낱말은 base.css 의 keep-all 로 지켜진다")
        mb = re.search(r'data-bold="(\d+)"', sec)
        if mb and int(mb.group(1)) > 6:
            warns.append(f"{i:02d}쪽: 제목과 행 이름 말고도 굵은 글자가 {mb.group(1)}군데. 굵기는 제목과 행 이름에만")
        # 울타리는 넘어도 되지만 고정 요소(data-frame)의 영역은 넘지 않는다. 값은 "수:고정요소/겹친요소 …"
        mf = re.search(r'data-frameclash="(\d+):([^"]*)"', sec)
        if mf:
            errors.append(f"{i:02d}쪽: 고정 요소의 영역을 침범한 요소가 {mf.group(1)}개 있다 ({mf.group(2)}). 고정 요소 영역 밖으로 옮긴다")
        m4 = re.search(r'data-gaptop="(-?\d+)"', sec)
        m5 = re.search(r'data-gapbottom="(-?\d+)"', sec)
        if m4 and m5:
            gt, gb = int(m4.group(1)), int(m5.group(1))
            if gb > 2 * gt + 15 * px_mm:
                warns.append(f"{i:02d}쪽: 덩어리가 위로 치우쳤다 (위 {gt / px_mm:.0f}mm, 아래 {gb / px_mm:.0f}mm)")
            elif gt > 2 * gb + 15 * px_mm:
                warns.append(f"{i:02d}쪽: 덩어리가 아래로 치우쳤다 (위 {gt / px_mm:.0f}mm, 아래 {gb / px_mm:.0f}mm)")
    return errors, warns


def check_amount(pages: list[pc.Page], secs: list[str]) -> tuple[list[str], list[str]]:
    """렌더한 쪽의 글자 수, 글과 자료의 면적, 표를 쓴 쪽의 비율. 측정 스크립트가 남긴 data-chars, data-area, data-tables 를 읽는다.
    면적과 표의 비율은 경고다. 쪽의 꼴이 내용에서 나왔는지는 디자인 채점자가 본다."""
    errors, warns = [], []
    body_pages, table_pages = 0, []
    for i, (sec, p) in enumerate(zip(secs, pages), start=1):
        i = p.num or i  # 배치 파일이 없어 뺀 쪽이 있어도 쪽 번호로 알린다
        t = p.type
        mc = re.search(r'data-chars="(\d+)"', sec)
        if mc and t != "표지":
            n = int(mc.group(1))
            if n > CHARS_MAX:
                errors.append(f"{i:02d}쪽: 보이는 글이 {n}자. {CHARS_MAX}자를 넘으면 쪽을 쪼갠다")
            elif n > CHARS_WARN:
                warns.append(f"{i:02d}쪽: 보이는 글이 {n}자. 제목, 리드, 자료, 캡션이 못 담는 것만 본문에 남는지 본다")
        if t in FRONT_BACK or t in pc.CLOSING_TYPES:
            continue
        body_pages += 1
        ma = re.search(r'data-area="(\d+):(\d+)"', sec)
        if ma:
            text, fig = int(ma.group(1)), int(ma.group(2))
            if text > fig:
                warns.append(f"{i:02d}쪽: 글 면적({text}mm²)이 자료 면적({fig}mm²)보다 크다. 사실 가운데 그림, 도형, 캡처 위 표시가 맡을 것이 있는지 본다."
                             " HTML 요소로 그린 도식이면 그 묶음에 data-fig 를 붙인다")
        mt = re.search(r'data-tables="(\d+)"', sec)
        if mt and int(mt.group(1)) > 0:
            table_pages.append(i)
    if len(table_pages) >= TABLE_PAGES_MIN and len(table_pages) > body_pages * TABLE_SHARE_MAX:
        warns.append(f"본문 쪽 {body_pages}개 가운데 {len(table_pages)}개에 표가 있다({', '.join(f'{n:02d}' for n in table_pages)}쪽)."
                     " 표가 맡는 것은 대응과 상태 전후다. 쪽마다 내용의 관계를 다시 보고 표가 아닌 꼴을 찾는다")
    return errors, warns


def shown_texts(secs: list[str]) -> list[str] | None:
    """측정 스크립트가 쪽마다 남긴 보이는 글(data-text). 하나라도 없으면 None."""
    out = []
    for sec in secs:
        m = re.search(r'data-text="([^"]*)"', sec)
        if not m:
            return None
        out.append(unquote(m.group(1)))
    return out


def run_all(project: Path, meta: dict, pages: list[pc.Page], html_path: Path | None = None) -> dict:
    """돌려주는 값: errors, warns, texts(조립된 쪽에 보이는 글 목록. DOM 을 읽지 못하면 None).
    글의 검사는 모든 쪽에, 렌더한 쪽의 검사는 배치 파일이 있어 조립된 쪽에만 한다."""
    e1, w1 = check_content(project, meta, pages)
    e_lock, w_lock = verify_locks(project)
    built = laid_out(project, pages)
    if len(built) < len(pages):
        w1.append(missing_layout_line([p for p in pages if p not in built]))
    e2, w2, texts = [], [], None
    if html_path and html_path.exists():
        secs, w2 = read_dom(html_path)
        if secs is not None:
            e2, w2 = check_overflow(html_path, secs, [p.num or k for k, p in enumerate(built, start=1)])
            e3, w3 = check_applicant_dom(meta, built, secs)
            e4, w4 = check_amount(built, secs)
            e2, w2 = e2 + e3 + e4, w2 + w3 + w4
            texts = shown_texts(secs)
    return {"errors": e1 + e_lock + e2, "warns": w1 + w_lock + w2, "texts": texts}


def format_report(r: dict) -> str:
    lines = []
    for e in r["errors"]:
        lines.append("오류 " + e.removeprefix("오류 "))
    for w in r["warns"]:
        lines.append("경고 " + w)
    lines.append(f"검사 끝: 오류 {len(r['errors'])}, 경고 {len(r['warns'])}")
    return "\n".join(lines)


def main(argv: list[str]) -> int:
    if not argv:
        print(__doc__)
        return 2
    project = Path(argv[0]).resolve()
    cmd = argv[1] if len(argv) > 1 else ""
    if cmd == "lock":
        print("\n".join(lock(project, argv[2:] or ["content"])))
        return 0
    if cmd == "unlock":
        print("\n".join(unlock(project, argv[2:])))
        return 0
    if cmd == "locks":
        print("\n".join(load_locks(project)) or "잠긴 파일 없음")
        return 0
    sys.path.insert(0, str(HERE))
    import build
    meta, pages = build.load_project(project)
    r = run_all(project, meta, pages, html_path=project / "portfolio.html")
    print(format_report(r))
    return 1 if r["errors"] else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
