"""content/NN.md 파일을 읽어 쪽 자료로 만든다. build.py와 check.py가 같이 쓴다.
analysis.md 머리 키에서 지원자 정보와 쪽 크기(비율)도 읽는다. 쪽 크기는 export_pptx.py도 여기서 읽는다.

파일 꼴 (references/files.md):
  --- 머리 (키: 값) ---
  ## 칸 이름
  칸 내용

두 형식을 다 읽는다.
  사실 형식: '## 전할 사실' 칸에 쪽이 전할 사실 항목이 있다. 잠금은 사실 단위다. 보이는 글은 다른 칸에 있고 배치 단계에서 꼴이 바뀐다.
  옛 형식: '## 전할 사실' 칸이 없다. 옛 표지의 '## 사실'은 사실 줄이다. 칸의 글이 곧 쪽의 글이고 파일 전체가 잠금 단위다. 지난 프로젝트가 그대로 조립되게 남겨 둔다.
"""
from __future__ import annotations

import html
import re
from dataclasses import dataclass, field
from pathlib import Path

SECTION_RE = re.compile(r"^## +(.+?)\s*$", re.M)
ITEM_RE = re.compile(r"^\s*(?:[-*]|\d+[.)])\s+(.*)$")
SPLIT_SUB = re.compile(r"\s+(?:—|--|–)\s+")
MINE_MARK = "[내]"

TYPE_NAMES = ("표지", "소개", "구조", "기능", "역할", "사례", "결과", "마무리", "연락처")
# 배운점은 마무리의 이전 이름이다. 지난 프로젝트가 깨지지 않게 읽기만 한다
TYPES = set(TYPE_NAMES) | {"배운점", "배운 점"}
DEFAULT_LABEL = {"소개": "소개", "구조": "구조", "기능": "기능", "역할": "팀", "사례": "사례", "결과": "결과", "마무리": "마무리", "배운점": "배운 점", "배운 점": "배운 점"}
RESERVED = {"리드", "본문", "그림", "주석", "제작 메모", "메모"}
# 마무리 쪽. 칸 이름과 수가 자유이고 build_page 가 쓴 순서대로 parts 로 넘긴다
CLOSING_TYPES = {"마무리", "배운점", "배운 점"}

# 사실 형식의 칸. 이 칸들은 쪽에 보이지 않는다. 나머지 칸이 보이는 글이다
FACTS_SEC = "전할 사실"
EXPR_SEC = "표현"
MEMO_SECS = ("제작 메모", "메모")
HIDDEN_SECS = {FACTS_SEC, EXPR_SEC, *MEMO_SECS}
CORE_MARK, EXTRA_MARK = "●", "○"
FORM_SEP = " | "  # 사실 뒤에 그 사실을 맡는 꼴을 적는 자리. 사실 문장 안의 화살표와 헷갈리지 않게 세로줄을 쓴다
FACT_RE = re.compile(r"^(?:[-*]|\d+[.)])\s+(.*)$")
SUB_RE = re.compile(r"^\s{2,}(?:[-*]|\d+[.)])\s+(.*)$")

# 채용 문서의 지원자 정보. 값은 analysis.md 머리 키에만 있다(references/files.md). 앞이 build_page 와 측정이 쓰는 이름이다
APPLICANT_KEYS = {"name": "내이름", "role": "지원직무", "email": "이메일", "phone": "전화번호"}
YES = ("예", "yes", "true")


def is_yes(value) -> bool:
    """채용, 표지전화 키. 앞뒤 공백을 뺀 값이 정확히 YES 가운데 하나일 때만 예다('예정'은 예가 아니다).
    팀 키는 지난 프로젝트가 '예 (4인)'처럼 쓴 것이 있어 check.py 가 따로 '예'로 시작하는지 본다."""
    return str(value or "").strip().lower() in YES


def applicant_info(meta: dict) -> dict:
    """analysis.md 머리 키에서 지원자 정보를 읽는다. 채용 문서가 아니면 hiring 이 False 다."""
    info = {k: str(meta.get(key) or "").strip() for k, key in APPLICANT_KEYS.items()}
    info["hiring"] = is_yes(meta.get("채용"))
    info["cover_phone"] = is_yes(meta.get("표지전화"))
    return info


# 쪽 비율. 값은 analysis.md 머리 키 '비율'에 적는다(references/files.md)
RATIO_KEY = "비율"
# OOXML 의 길이 단위(EMU). 쪽 크기를 정수로 담아 PowerPoint 기본 크기와 반올림 없이 같게 한다
EMU_PER_MM = 36000
EMU_PER_INCH = 914400


def _mm(v: float) -> int:
    return round(v * EMU_PER_MM)


def _inch(v: float) -> int:
    return round(v * EMU_PER_INCH)


# 비율 이름 → 쪽의 (가로, 세로) EMU. build.py(쪽, PDF, PNG), check.py, export_pptx.py(슬라이드)가 이 표만 읽는다.
# 비율을 더하려면 한 줄을 더한다
PAGE_SIZES = {
    "A4": (_mm(297), _mm(210)),  # A4 가로
    "16:9": (_inch(40 / 3), _inch(7.5)),  # PowerPoint 와이드스크린 기본 크기 13⅓in × 7.5in
}
DEFAULT_RATIO = "A4"  # '비율' 키가 없거나 비었을 때. 이 키가 생기기 전의 프로젝트가 전과 같이 조립된다


@dataclass(frozen=True)
class PageSize:
    """쪽 하나의 크기. ratio 는 PAGE_SIZES 의 이름, 길이는 EMU."""
    ratio: str
    width_emu: int
    height_emu: int

    @property
    def width_mm(self) -> float:
        return self.width_emu / EMU_PER_MM

    @property
    def height_mm(self) -> float:
        return self.height_emu / EMU_PER_MM


def page_size(meta: dict) -> PageSize:
    """analysis.md 머리 키 '비율'로 정한 쪽 크기. 앞뒤 공백과 대소문자는 가리지 않는다.
    PAGE_SIZES 에 없는 값이면 ValueError 다. 문구는 그대로 오류 보고에 쓴다."""
    raw = str(meta.get(RATIO_KEY) or "").strip()
    name = next((k for k in PAGE_SIZES if k.casefold() == raw.casefold()), None) if raw else DEFAULT_RATIO
    if name is None:
        raise ValueError(f"analysis.md: 모르는 {RATIO_KEY} '{raw}'. {', '.join(PAGE_SIZES)} 가운데 하나를 적는다. 키를 빼면 {DEFAULT_RATIO}다")
    return PageSize(name, *PAGE_SIZES[name])


@dataclass
class Page:
    path: Path
    meta: dict
    sections: dict
    order: list = field(default_factory=list)

    @property
    def type(self) -> str:
        return self.meta.get("유형", "").strip()

    @property
    def num(self) -> int:
        try:
            return int(self.meta.get("쪽", 0))
        except ValueError:
            return 0

    def sec(self, *names: str) -> str:
        for n in names:
            if n in self.sections:
                return self.sections[n]
        return ""

    @property
    def fact_format(self) -> bool:
        """'## 전할 사실' 칸이 있으면 사실 형식이다. 옛 표지의 '## 사실'(사실 줄)과 이름이 다르다."""
        return FACTS_SEC in self.sections

    def shown(self) -> dict:
        """쪽에 보이는 글의 칸. 사실 형식이면 사실, 표현, 제작 메모를 뺀 칸 전부다. 옛 형식이면 제작 메모만 뺀다."""
        hidden = HIDDEN_SECS if self.fact_format else set(MEMO_SECS)
        return {k: v for k, v in self.sections.items() if k not in hidden}


def facts(raw: str) -> list[dict]:
    """'## 전할 사실' 칸을 항목 목록으로. 항목마다 n(순번), text(사실), core(핵심인가), mark(●, ○, 없으면 ''),
    form(' | ' 뒤에 적은 맡는 꼴. 표현 설계 전에는 ''), me('[내]'를 붙인 본인 담당), subs(들여 쓴 아래 줄)."""
    out: list[dict] = []
    for line in (raw or "").splitlines():
        if not line.strip():
            continue
        sub = SUB_RE.match(line)
        if sub and out:
            out[-1]["subs"].append(sub.group(1).strip())
            continue
        m = FACT_RE.match(line.strip())
        if not m:
            continue
        body = m.group(1).strip()
        mark = body[0] if body[:1] in (CORE_MARK, EXTRA_MARK) else ""
        body = body[1:].strip() if mark else body
        me = body.startswith(MINE_MARK)
        if me:
            body = body[len(MINE_MARK):].strip()
        text, _, form = body.rpartition(FORM_SEP) if FORM_SEP in body else (body, "", "")
        out.append({"n": len(out) + 1, "text": text.strip(), "core": mark == CORE_MARK, "mark": mark,
                    "form": form.strip(), "me": me, "subs": []})
    return out


def facts_lint(raw: str) -> tuple[list[str], list[int]]:
    """facts() 가 조용히 넘기는 것. 돌려주는 값은 (글머리표가 없어 사실로 읽히지 않은 줄, ' | '가 둘 이상인 사실의 순번).
    ' | '가 둘 이상이면 마지막 것만 맡는 꼴로 갈라지고 앞의 것은 사실 문장에 남는다."""
    unread, multi, n = [], [], 0
    for line in (raw or "").splitlines():
        if not line.strip():
            continue
        if SUB_RE.match(line) and n:
            continue
        if FACT_RE.match(line.strip()):
            n += 1
            if line.count(FORM_SEP) > 1:
                multi.append(n)
            continue
        unread.append(line.strip())
    return unread, multi


def facts_digest(raw: str) -> str:
    """잠금이 보는 사실. 맡는 꼴(' | ' 뒤)은 빼고 표시와 사실과 아래 줄만 남긴다. 꼴은 표현 설계와 배치에서 바뀌어도 된다."""
    lines = []
    for f in facts(raw):
        lines.append(f"{f['mark']}{MINE_MARK if f['me'] else ''}{f['text']}")
        lines += [f"  {s}" for s in f["subs"]]
    return "\n".join(lines)


def shown_digest(page: "Page") -> str:
    """보이는 글. 머리 키와 보이는 칸. 내용 검토 뒤에 바뀌었는지 보려고 잠금에 같이 적는다."""
    head = "\n".join(f"{k}:{v}" for k, v in sorted(page.meta.items()))
    body = "\n".join(f"## {k}\n{v.strip()}" for k, v in page.shown().items())
    return head + "\n" + body


def parse_front(text: str) -> tuple[dict, str]:
    meta: dict = {}
    if not text.startswith("---"):
        return meta, text
    end = text.find("\n---", 3)
    if end < 0:
        return meta, text
    for line in text[3:end].splitlines():
        if ":" in line and not line.lstrip().startswith("#"):
            k, v = line.split(":", 1)
            meta[k.strip()] = v.strip()
    rest = text[end + 4:]
    return meta, rest.lstrip("\n")


def parse_page(path: Path) -> Page:
    text = path.read_text("utf-8-sig")
    meta, body = parse_front(text)
    parts = SECTION_RE.split(body)
    sections, order = {}, []
    for i in range(1, len(parts), 2):
        name = parts[i].strip()
        sections[name] = parts[i + 1].strip("\n")
        order.append(name)
    return Page(path, meta, sections, order)


def parse_doc(path: Path) -> Page:
    """analysis.md 같은 문서. 머리와 ## 절."""
    return parse_page(path)


def analysis_meta(project: Path) -> dict:
    """프로젝트 analysis.md 의 머리 키. 파일이 없으면 빈 dict."""
    path = project / "analysis.md"
    return dict(parse_doc(path).meta) if path.exists() else {}


def items(raw: str) -> list[dict]:
    """목록 줄을 (제목, 보조, 내 단계 여부)로. '제목 — 보조' 꼴."""
    out = []
    for line in raw.splitlines():
        m = ITEM_RE.match(line)
        if not m:
            continue
        body = m.group(1).strip()
        me = body.startswith(MINE_MARK)
        if me:
            body = body[len(MINE_MARK):].strip()
        parts = SPLIT_SUB.split(body, maxsplit=1)
        out.append({"title": parts[0].strip(), "sub": parts[1].strip() if len(parts) > 1 else "", "me": me})
    return out


def kv(raw: str) -> list[tuple[str, str]]:
    out = []
    for line in raw.splitlines():
        line = line.strip().lstrip("-").strip()
        if ":" in line:
            k, v = line.split(":", 1)
            out.append((k.strip(), v.strip()))
    return out


def md_table(raw: str) -> tuple[list[str], list[list[str]]] | None:
    rows = [l.strip() for l in raw.splitlines() if l.strip().startswith("|")]
    if len(rows) < 2:
        return None
    def cells(r: str) -> list[str]:
        return [c.strip() for c in r.strip("|").split("|")]
    header = cells(rows[0])
    body = [cells(r) for r in rows[1:] if not re.match(r"^\|?\s*:?-{2,}", r)]
    return header, body


NUM_RE = re.compile(r"^[\s\d.,%+\-~×x/±→]*\d[\s\d.,%+\-~×x/±→]*(\s*[a-zA-Z가-힣]{0,4})?$")


def figure(raw: str, base: Path) -> dict | None:
    """## 그림 칸. 파일(이미지) / 표 / 코드 가운데 하나."""
    if not raw.strip():
        return None
    fig: dict = {"kind": None, "caption": "", "plain": False, "missing": None}
    for k, v in kv("\n".join(l for l in raw.splitlines() if not l.strip().startswith("|") and not l.strip().startswith("```"))):
        if k == "파일":
            fig["kind"] = "image"
            fig["src"] = v.replace("\\", "/")
            if not (base / v).exists():
                fig["missing"] = v
        elif k == "캡션":
            fig["caption"] = v
        elif k == "받침" and v in ("없음", "아니오"):
            fig["plain"] = True
    if "```" in raw:
        code = raw.split("```", 2)
        if len(code) >= 3:
            fig["kind"] = "code"
            fig["code"] = html.escape(code[1].split("\n", 1)[1] if "\n" in code[1] else code[1]).rstrip()
    t = md_table(raw)
    if t and fig["kind"] is None:
        header, rows = t
        numcols = [i for i in range(len(header)) if rows and all(i < len(r) and NUM_RE.match(r[i] or "0") for r in rows)]
        fig["kind"] = "table"
        fig["header"] = header
        fig["numcols"] = set(numcols)
        fig["rows"] = [{"cells": r, "cls": "final" if r and r[0].startswith("**") else ""} for r in rows]
    return fig if fig["kind"] else None


def split_caption(caption: str) -> dict:
    """'**머리.** 설명 문장. 다음 문장.' 을 머리와 설명 줄들로 나눈다. 표지의 캡션 그룹이 쓴다."""
    m = re.match(r"^\s*\*\*(.+?)\*\*\s*(.*)$", caption or "", re.S)
    head, rest = (m.group(1).strip().rstrip("."), m.group(2).strip()) if m else ("", (caption or "").strip())
    # 설명은 한 문단으로 둔다. 줄은 단 폭에 따라 접힌다. 글쓴이가 줄을 나누고 싶으면 캡션 안에 ' / ' 를 넣는다.
    lines = [s.strip() for s in rest.split(" / ") if s.strip()]
    return {"head": head, "lines": lines}


def inline(text: str) -> str:
    """한 줄 안의 **굵게**와 `코드`만 HTML로. 나머지는 이스케이프."""
    if text is None:
        return ""
    s = html.escape(str(text), quote=False)
    s = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", s)
    s = re.sub(r"`(.+?)`", r"<code>\1</code>", s)
    return s


def strip_md(text: str) -> str:
    s = re.sub(r"```.*?```", "", text or "", flags=re.S)
    s = re.sub(r"[*`#>|\-]+", "", s)
    s = re.sub(r"^\s*\d+[.)]\s*", "", s, flags=re.M)
    return s


def count_chars(text: str) -> int:
    return len(re.sub(r"\s+", "", strip_md(text)))


def sentences(text: str) -> int:
    s = strip_md(text).strip()
    if not s:
        return 0
    return len([p for p in re.split(r"[.!?。]\s*", s) if p.strip()])


def split_metric(text: str) -> tuple[str, str]:
    m = re.match(r"^([\d.,+\-~×x/±]+)\s*(.*)$", text.strip())
    if not m:
        return text.strip(), ""
    return m.group(1), m.group(2)
