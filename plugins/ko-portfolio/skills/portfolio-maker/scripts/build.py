"""content/, tokens.css, master.css, layout/NN.html.j2, analysis.md 를 합쳐 portfolio.html 을 만든다. 만든 뒤 check.py 검사를 돌린다.
쪽에 보이는 글을 쪽마다 모은 portfolio_text.md 도 같이 쓴다. 역행 독자와 내용 채점자가 읽는다.

  uv run --with jinja2 --with markdown python scripts/build.py <프로젝트 폴더> [--pdf] [--png] [--pptx] [--sheet] [--compare=NN] [--force]

  --pdf   Edge 헤드리스로 portfolio.pdf 를 만든다 (전달 직전에만). 새 PDF가 다 써질 때까지 기다리고, 안 되면 멈춘다
  --png   portfolio.pdf 를 쪽별 PNG(render/pf_NN.png)로 (pymupdf 필요: --with pymupdf)
  --pptx  portfolio.html 을 글 상자 단위로 옮긴 portfolio.pptx 를 만든다 (python-pptx 필요: --with python-pptx). export_pptx.py 가 한다
  --sheet master.css 의 글자 단계·간격·색을 한 장에 펼친 master_sheet.html 을 만든다 (--pdf --png 와 같이 쓰면 render/sheet_01.png)
  --compare=NN  NN쪽의 지금 배치와 시안(layout/NN.b.html.j2)을 나란히 놓은 render/compare_NN.png 를 만든다 (pymupdf 필요)
  --force 잠긴 파일이 바뀌어도 만든다 (검사 보고에는 남는다)

쪽 크기는 analysis.md 의 '비율:'(pfcontent.py 의 PAGE_SIZES)을 따른다. 위의 결과물이 모두 같은 크기다. 모르는 값이면 아무것도 만들지 않는다.
스킬에는 쪽 템플릿이 없다. 모양은 프로젝트의 master.css, 쪽 배치는 프로젝트의 layout/NN.html.j2 에 있다.
세션은 이 스크립트를 고치지 않는다.
"""
from __future__ import annotations

import re
import sys
from html.parser import HTMLParser
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import pfcontent as pc  # noqa: E402
import check  # noqa: E402
import edge  # noqa: E402

SKILL = HERE.parent
TEMPLATES = SKILL / "templates"
# 쪽 PNG 해상도. 한 장에 1,500토큰 안팎이고 본문 글자가 읽힌다(references/build.md)
PNG_DPI = 110


def md_filter(text: str) -> str:
    import markdown
    return markdown.markdown(text or "", extensions=["sane_lists"])


def cells_filter(text: str) -> str:
    parts = [p.strip() for p in str(text or "").replace(";", "\n").splitlines() if p.strip()]
    return "".join(f"<p>{pc.inline(p)}</p>" for p in parts)


def build_page(p: pc.Page, meta: dict, base: Path) -> dict:
    """레이아웃이 쓰는 쪽 자료. 글은 content 에서 왔고 레이아웃은 자리만 정한다.
    지원자 정보(표지와 연락처의 applicant)는 content 가 아니라 analysis.md 머리 키에서 온다. 지원처마다 직무가 바뀌어도 잠긴 글을 풀지 않게 하려는 것이다."""
    t = p.type
    info = pc.applicant_info(meta)
    d: dict = {
        "num": p.num,
        "type": t,
        "template": f"{p.path.stem}.html.j2",
        "label": p.meta.get("라벨") or pc.DEFAULT_LABEL.get(t, t),
        "title": p.meta.get("제목", ""),
        "lead": p.sec("리드") or p.meta.get("리드", ""),
        "note": p.sec("주석"),
        "memo": p.sec("제작 메모", "메모"),
        "mine": p.meta.get("내담당", "").strip() in ("예", "yes", "true") or t == "사례",
        "fig": pc.figure(p.sec("그림"), base),
        "body": p.sec("본문"),
        "meta": p.meta,
        "s": p.sections,  # 칸 이름 → 원문. 레이아웃이 어떤 칸이든 꺼내 쓴다
        "terms": pc.kv(p.sec("용어")),
        "applicant": None,
        # 사실 형식(references/files.md). 옛 형식이면 fact_format 이 거짓이고 아래 목록은 비어 있다.
        # fact_items: 항목마다 n, text, core, mark, form, me, subs. core 는 핵심(●)만, extra 는 부연(○)만. expr 는 '## 표현' 칸의 키와 값.
        # 옛 표지의 facts(사실 줄의 이름과 값 쌍)와 이름이 다르다
        "fact_format": p.fact_format,
        "fact_items": [],
        "core": [],
        "extra": [],
        "expr": {},
    }
    if p.fact_format:
        fs = pc.facts(p.sec(pc.FACTS_SEC))
        d["fact_items"] = fs
        d["core"] = [f for f in fs if f["core"]]
        d["extra"] = [f for f in fs if not f["core"]]
        d["expr"] = dict(pc.kv(p.sec(pc.EXPR_SEC)))
    if t == "표지":
        if info["hiring"]:
            # 전화번호는 표지전화가 예일 때만 표지에 든다
            d["applicant"] = {k: info[k] for k in pc.APPLICANT_KEYS} | ({} if info["cover_phone"] else {"phone": ""})
        d["title"] = p.meta.get("이름") or d["title"] or meta.get("프로젝트", "")
        d["definition"] = p.meta.get("정의") or p.sec("정의")
        d["facts"] = pc.kv(p.sec("사실"))
        d["hero"] = pc.figure(p.sec("주인", "그림"), base)
        d["hero_cap"] = pc.split_caption(d["hero"].get("caption", "")) if d["hero"] else None
        d["problems"] = pc.items(p.sec("문제"))
        d["flow"] = pc.items(p.sec("흐름"))
        d["flow_title"] = p.meta.get("흐름제목", "작동 흐름")
        d["mine_items"] = pc.items(p.sec("내 담당"))
        d["jobs"] = pc.items(p.sec("맡은 일"))
        d["team_line"] = p.meta.get("팀구성", "")
    elif t == "기능":
        names = [n for n in ("입력", "처리", "결과") if n in p.sections] or [n for n in p.order if n not in pc.RESERVED]
        d["steps"] = [{"title": n, "body": p.sections[n]} for n in names]
    elif t == "역할":
        tb = pc.md_table(p.sec("표"))
        header, rows = tb if tb else ([], [])
        d["area_label"] = header[0] if header else "영역"
        d["people"] = header[1:]
        d["rows"] = [{"area": r[0], "cells": (r[1:] + [""] * len(header))[: len(header) - 1]} for r in rows]
    elif t == "사례":
        d["key_items"] = pc.items(p.sec("핵심"))
    elif t == "결과":
        ms = []
        for it in pc.items(p.sec("수치")):
            v, u = pc.split_metric(it["title"])
            ms.append({"value": v, "unit": u, "cond": it["sub"]})
        d["metrics"] = ms
    elif t in pc.CLOSING_TYPES:
        # 마무리의 칸은 이름도 수도 자유다. 정해 둔 칸 이름을 채워 넣지 않는다
        names = [n for n in p.order if n not in pc.RESERVED and n != "그 밖의 담당"]
        d["parts"] = [{"title": n, "body": p.sections[n]} for n in names]
        d["others"] = p.sec("그 밖의 담당")
        if t != "마무리":  # 배운점 유형으로 짠 지난 레이아웃이 읽는 이름
            d["left_title"], d["left"] = (names[0], p.sections[names[0]]) if names else ("", "")
            d["right_title"], d["right"] = (names[1], p.sections[names[1]]) if len(names) > 1 else ("", "")
    elif t == "연락처":
        d["applicant"] = {k: info[k] for k in pc.APPLICANT_KEYS}
    return d


def load_project(project: Path):
    meta = pc.analysis_meta(project)
    pages = [pc.parse_page(f) for f in sorted((project / "content").glob("*.md"))]
    return meta, pages


def make_env(project: Path):
    from jinja2 import Environment, FileSystemLoader, select_autoescape
    search = [str(project / "layout"), str(TEMPLATES)]
    env = Environment(loader=FileSystemLoader(search), autoescape=select_autoescape(default=False), trim_blocks=True, lstrip_blocks=True)
    env.filters["md"] = md_filter
    env.filters["inline"] = pc.inline
    env.filters["cells"] = cells_filter
    env.globals["items"] = pc.items
    env.globals["kv"] = pc.kv
    env.globals["table"] = pc.md_table
    env.globals["facts_for"] = facts_for
    return env


def facts_for(page: dict, word: str) -> list[dict]:
    """맡는 꼴(form)에 word 가 든 사실. 예: facts_for(page, '도식'). 레이아웃이 한 자리에 놓을 사실을 고를 때 쓴다."""
    return [f for f in page.get("fact_items", []) if word in f.get("form", "")]


def page_css(size: pc.PageSize) -> str:
    """쪽 크기의 CSS. @page 는 인쇄할 종이이고, --page-w 와 --page-h 는 base.css 의 .page 가 쓴다."""
    w, h = f"{size.width_mm}mm", f"{size.height_mm}mm"
    return f"@page{{size:{w} {h}}}\n:root{{--page-w:{w};--page-h:{h}}}\n"


def css_of(project: Path, meta: dict) -> dict:
    tokens = project / "tokens.css"
    master = project / "master.css"
    return {
        "tokens_css": tokens.read_text("utf-8-sig") if tokens.exists() else (TEMPLATES / "tokens.sample.css").read_text("utf-8-sig"),
        "base_css": page_css(pc.page_size(meta)) + (TEMPLATES / "base.css").read_text("utf-8-sig"),
        "master_css": master.read_text("utf-8-sig") if master.exists() else "",
    }


def render_built(project: Path, meta: dict, built: list[dict], total: int) -> str:
    env = make_env(project)
    info = pc.applicant_info(meta)
    # applicant: 채용 문서면 모든 쪽의 레이아웃이 쓰는 지원자 정보(꼬리말의 이메일 같은 것). 아니면 None 이다.
    # 전역에 두어 import 한 조각(layout/_이름.html.j2)의 매크로 안에서도 보인다
    env.globals["applicant"] = info if info["hiring"] else None
    ctx = {"meta": meta, "pages": built, "total": total, **css_of(project, meta)}
    return env.get_template("base.html.j2").render(**ctx)


def render(project: Path, meta: dict, pages: list[pc.Page], total: int | None = None) -> str:
    """total 은 문서 전체 쪽수다. 배치 파일이 없는 쪽을 빼고 조립해도 쪽번호 줄의 전체 쪽수는 그대로다."""
    built = [build_page(p, meta, project) for p in pages]
    return render_built(project, meta, built, total or len(built))


class _PageText(HTMLParser):
    """portfolio.html 에서 쪽마다 보이는 글을 뽑는다. 쪽번호 줄(data-frame foot, pageno)과 스크립트는 뺀다."""
    VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}
    BLOCK = {"p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "td", "th", "tr", "figcaption", "dt", "dd",
             "section", "figure", "ul", "ol", "table", "pre", "blockquote", "text"}
    SKIP_FRAMES = {"foot", "pageno"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.pages: list[list[str]] = []
        self.stack: list[tuple[str, bool]] = []  # (태그, 이 요소부터 건너뛰나)
        self.line = ""

    def _skipping(self) -> bool:
        return any(s for _, s in self.stack)

    def _flush(self):
        t = re.sub(r"\s+", " ", self.line.replace("⁠", "")).strip()
        if t and self.pages:
            self.pages[-1].append(t)
        self.line = ""

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "section" and "page" in (a.get("class") or "").split():
            self._flush()
            self.pages.append([])
        if tag in self.BLOCK or tag == "br":
            self._flush()
        if tag in self.VOID:
            return
        skip = tag in ("script", "style") or a.get("data-frame") in self.SKIP_FRAMES
        self.stack.append((tag, skip))

    def handle_endtag(self, tag):
        if tag in self.BLOCK:
            self._flush()
        for i in range(len(self.stack) - 1, -1, -1):
            if self.stack[i][0] == tag:
                del self.stack[i:]
                break

    def handle_data(self, data):
        if self.pages and not self._skipping():
            self.line += data


def page_text(html: str, pages: list[pc.Page], dom_texts: list[str] | None = None) -> str:
    """쪽에 보이는 글을 쪽마다 모은 글. 역행 독자와 내용 채점자가 읽는다(references/grader.md).
    dom_texts 는 측정 스크립트가 렌더한 쪽에서 읽은 글(화면에 놓인 줄 그대로)이다. 없으면 HTML 을 직접 읽는다.
    직접 읽으면 CSS 를 모르므로 한 줄에 나란히 놓인 짧은 글이 붙어 나올 수 있다."""
    if dom_texts is not None:
        bodies = [[l.strip() for l in t.splitlines() if l.strip()] for t in dom_texts]
        how = "렌더한 쪽에서 읽었다"
    else:
        parser = _PageText()
        parser.feed(html)
        parser._flush()
        bodies = parser.pages
        how = "Edge 로 렌더하지 못해 HTML 에서 직접 읽었다. 나란한 짧은 글이 붙어 나올 수 있다"
    out = [f"<!-- build.py 가 쪽에 보이는 글을 쪽마다 모았다({how}). 쪽번호 줄은 뺐다. 그림 속 글자는 없다. 직접 고치지 않는다. -->"]
    for i, lines in enumerate(bodies):
        p = pages[i] if i < len(pages) else None
        out.append(f"\n## {i + 1}쪽" + (f" ({p.type})" if p else ""))
        out += lines
    return "\n".join(out) + "\n"


def compare(project: Path, meta: dict, pages: list[pc.Page], num: str) -> Path:
    """한 쪽의 지금 배치(layout/NN.html.j2)와 시안(layout/NN.b.html.j2)을 나란히 놓은 render/compare_NN.png 를 만든다.
    사용자가 어느 쪽이 나은지 확신하지 못할 때 둘을 같이 보여 주려는 것이다."""
    import pymupdf
    page = next((p for p in pages if p.path.stem == num), None)
    if page is None:
        raise SystemExit(f"오류: content/{num}.md 가 없다")
    alt = project / "layout" / f"{num}.b.html.j2"
    if not alt.exists():
        raise SystemExit(f"오류: 시안 {alt.relative_to(project)} 이 없다. 지금 배치를 복사해 고친 시안을 이 이름으로 둔다")
    a = build_page(page, meta, project)
    b = dict(a, template=alt.name)
    # 두 배치를 한 HTML 에 넣으면 쪽 배치 파일 안의 <style> 이 서로 덮는다. 따로 렌더해 PDF 둘을 나란히 놓는다
    srcs = []
    for tag, built in (("a", a), ("b", b)):
        html_path = project / f"compare_{num}{tag}.html"
        html_path.write_text(render_built(project, meta, [built], len(pages)), encoding="utf-8")
        pdf = project / f"compare_{num}{tag}.pdf"
        to_pdf(html_path, pdf)
        srcs.append(pymupdf.open(str(pdf)))
    w, h = srcs[0][0].rect.width, srcs[0][0].rect.height
    gap, band = 24, 26  # pt. 두 쪽 사이와 위의 이름 띠
    out = pymupdf.open()
    pg = out.new_page(width=2 * w + gap, height=h + band)
    for k, (label, x) in enumerate(((f"A  layout/{num}.html.j2", 0), (f"B  layout/{num}.b.html.j2", w + gap))):
        rect = pymupdf.Rect(x, band, x + w, band + h)
        pg.show_pdf_page(rect, srcs[k], 0)
        pg.draw_rect(rect, color=(0.75, 0.75, 0.75), width=0.6)
        pg.insert_text((x + 2, band - 9), label, fontsize=11)
    (project / "render").mkdir(exist_ok=True)
    png = project / "render" / f"compare_{num}.png"
    pg.get_pixmap(dpi=PNG_DPI).save(str(png))
    return png


VAR_RE = re.compile(r"(--[a-zA-Z0-9_-]+)\s*:\s*([^;}]+)")


def _num(v: str) -> float:
    m = re.match(r"\s*([\d.]+)", v)
    return float(m.group(1)) if m else 0.0


def sheet_html(project: Path, meta: dict) -> str:
    """master.css 와 tokens.css 의 변수를 한 장에 펼친다. 글자 단계는 그 크기로, 간격은 막대로, 색은 견본으로.
    세션과 사용자가 마스터를 한눈에 보는 용도다. 구도의 견본이 아니다."""
    css = css_of(project, meta)
    tvars = dict(VAR_RE.findall(css["tokens_css"]))
    mvars = dict(VAR_RE.findall(css["master_css"]))
    fs = sorted([(k, v) for k, v in mvars.items() if k.startswith("--fs")], key=lambda kv: -_num(kv[1]))
    fw = [(k, v) for k, v in mvars.items() if k.startswith("--fw")]
    gaps = [(k, v) for k, v in mvars.items() if k.startswith(("--gap", "--m-", "--sp"))]
    colors = [(k, v) for k, v in tvars.items() if not k.startswith(("--f-", "--radius", "--rule", "--shadow"))]
    fonts = [(k, v) for k, v in tvars.items() if k.startswith("--f-")]
    rows = ["<h2>글자 단계</h2>"]
    for k, v in fs:
        rows.append(f'<div class="sample" style="font-size:var({k});line-height:1.2"><span class="k">{k} {v.strip()}</span>포장 완료 처리 Packing 0123</div>')
    if fw:
        rows.append("<h2>굵기</h2>")
        for k, v in fw:
            rows.append(f'<div class="sample" style="font-weight:var({k})"><span class="k">{k} {v.strip()}</span>포장 완료 처리 Packing 0123</div>')
    rows.append("<h2>간격</h2>")
    for k, v in gaps:
        rows.append(f'<div class="bar"><span class="k">{k} {v.strip()}</span><i style="width:var({k})"></i></div>')
    rows.append('<h2>색</h2><div class="swatches">')
    for k, v in colors:
        rows.append(f'<div class="sw"><i style="background:var({k})"></i><span class="k">{k}<br>{v.strip()}</span></div>')
    rows.append("</div><h2>서체</h2>")
    for k, v in fonts:
        rows.append(f'<div class="sample" style="font-family:var({k})"><span class="k">{k}</span>{v.strip()}</div>')
    body = "\n".join(rows)
    return f"""<!doctype html><html lang="ko"><head><meta charset="utf-8"><title>{meta.get('프로젝트','')} 마스터 시트</title>
<style>
{css['tokens_css']}
{css['base_css']}
{css['master_css']}
.sheet{{padding:14mm 18mm;display:grid;grid-template-columns:1fr 1fr;column-gap:14mm;align-content:start;row-gap:2mm}}
.sheet h2{{grid-column:1/-1;margin-top:5mm;font-size:9pt;font-weight:400;letter-spacing:.08em;opacity:.6}}
.sheet .sample{{line-height:1.2 !important;height:auto !important;margin:0 !important;display:block;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}}
.sheet .k{{display:block;font-family:monospace;font-size:7.5pt !important;font-weight:400;opacity:.55;line-height:1.3 !important;white-space:normal}}
.sheet .bar{{display:flex;flex-direction:column;gap:1mm}}
.sheet .bar i{{display:block;height:2.5mm;background:currentColor;opacity:.35}}
.sheet .swatches{{grid-column:1/-1;display:flex;flex-wrap:wrap;gap:4mm}}
.sheet .sw i{{display:block;width:16mm;height:10mm;border:0.2mm solid rgba(0,0,0,.15)}}
</style></head><body><section class="page sheet">{body}</section></body></html>"""


def to_pdf(html_path: Path, pdf_path: Path) -> None:
    """새 PDF가 다 써질 때까지 기다린다(scripts/edge.py). 안 되면 edge.EdgeError 로 멈춘다. 예전 PDF로 PNG를 만들지 않으려는 것이다."""
    edge.print_pdf(html_path, pdf_path)


def to_png(pdf_path: Path, out_dir: Path, prefix: str = "pf", dpi: int = PNG_DPI) -> list[Path]:
    import pymupdf
    out_dir.mkdir(exist_ok=True)
    for old in out_dir.glob(f"{prefix}_*.png"):
        old.unlink()
    doc = pymupdf.open(str(pdf_path))
    outs = []
    for i, page in enumerate(doc):
        p = out_dir / f"{prefix}_{i + 1:02d}.png"
        page.get_pixmap(dpi=dpi).save(str(p))
        outs.append(p)
    return outs


def main(argv: list[str]) -> int:
    args = [a for a in argv if not a.startswith("--")]
    flags = {a.split("=", 1)[0] for a in argv if a.startswith("--")}
    compare_nums = [a.split("=", 1)[1].zfill(2) for a in argv if a.startswith("--compare=")]
    if not args:
        print(__doc__)
        return 2
    project = Path(args[0]).resolve()
    meta, pages = load_project(project)
    try:
        pc.page_size(meta)
    except ValueError as e:
        print(f"오류 {e}")
        print("쪽 크기를 정하지 못해 아무것도 만들지 않았다.")
        return 3

    if "--sheet" in flags:
        sheet = project / "master_sheet.html"
        sheet.write_text(sheet_html(project, meta), encoding="utf-8")
        print(f"만듦: {sheet}")
        if "--pdf" in flags:
            spdf = project / "master_sheet.pdf"
            try:
                to_pdf(sheet, spdf)
            except edge.EdgeError as e:
                print(f"오류 {e}")
                return 4
            if "--png" in flags:
                outs = to_png(spdf, project / "render", prefix="sheet")
                print(f"만듦: {outs[0]}")
        if not pages:
            return 0

    if not pages:
        print(f"오류: {project / 'content'} 에 쪽 파일이 없다")
        return 2

    file_errors, missing = check.check_files(project, pages)
    if file_errors:
        for line in file_errors:
            print(line)
        print("마스터가 없어 만들지 않았다. 6단계 마스터가 만든다.")
        return 3
    if missing and "--pptx" in flags:
        for p in missing:
            print(f"오류 layout/{p.path.stem}.html.j2 이 없다. 전달(--pptx)하려면 모든 쪽에 배치 파일이 있어야 한다")
        return 3
    built_pages = check.laid_out(project, pages)
    if not built_pages:
        print("오류 배치 파일이 있는 쪽이 없다. 8단계 배치가 layout/NN.html.j2 를 만든다")
        return 3

    lock_problems, _ = check.verify_locks(project)
    if lock_problems and "--force" not in flags:
        for line in lock_problems:
            print(line)
        print("잠긴 파일이 바뀌어 만들지 않았다. 사용자가 고친 것이면 `check.py <프로젝트> lock <파일>` 로 다시 잠근다. 그래도 만들려면 --force.")
        return 3

    html = render(project, meta, built_pages, total=len(pages))
    out = project / "portfolio.html"
    out.write_text(html, encoding="utf-8")
    print(f"만듦: {out} ({len(built_pages)}쪽" + (f", 배치 파일이 없는 {len(missing)}쪽 뺌)" if missing else ")"))

    try:
        if "--pdf" in flags:
            pdf = project / "portfolio.pdf"
            to_pdf(out, pdf)
            print(f"만듦: {pdf}")
            if "--png" in flags:
                pngs = to_png(pdf, project / "render")
                print(f"만듦: {pngs[0].parent} ({len(pngs)}장)")
        for num in compare_nums:
            print(f"만듦: {compare(project, meta, pages, num)}")
    except edge.EdgeError as e:
        print(f"오류 {e}")
        return 4

    if "--pptx" in flags:
        try:
            import export_pptx
            export_pptx.export(project)
        except ModuleNotFoundError as e:
            print(f"pptx 를 만들지 못했다: 모듈 {e.name} 이 없다. uv run 에 --with python-pptx 를 더한다")
        except SystemExit as e:  # Edge 없음, 파일 열려 있음 같은 export 의 오류. 검사 보고는 계속 낸다
            print(f"pptx 를 만들지 못했다: {str(e.code).removeprefix('오류: ')}")

    report = check.run_all(project, meta, pages, html_path=out)
    text_out = project / "portfolio_text.md"
    text_out.write_text(page_text(html, built_pages, report.get("texts")), encoding="utf-8")
    print(f"만듦: {text_out}")
    print(check.format_report(report))
    return 1 if report["errors"] else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
