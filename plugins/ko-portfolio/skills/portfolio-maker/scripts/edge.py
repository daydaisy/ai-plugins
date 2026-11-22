"""Edge 헤드리스 호출. build.py(PDF), check.py(검사용 DOM), export_pptx.py(측정 DOM)가 같이 쓴다.

일부 환경에서 Edge가 헤드리스로 불리면 실행 파일이 바로 끝나고 인쇄는 2초쯤 뒤에 하는 일이 보고됐다.
그대로 두면 build.py가 예전 PDF로 PNG를 만든다. 그래서 둘을 한다.
- 호출마다 새 임시 프로필(--user-data-dir)을 준다. 사용자의 Edge 창과 같은 프로필이면 실행 중인 Edge에 일을 넘기고 먼저 끝날 수 있다.
- PDF는 파일의 수정 시각과 크기가 바뀌고, 끝 표시(%%EOF)가 있고, 크기가 멈출 때까지 기다린다. 시간 안에 안 되면 오류를 낸다.
"""
from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

EDGE = os.environ.get("EDGE", r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe")

# 인쇄 뒤 PDF를 기다리는 시간(초). 쪽 렌더에 주는 가상 시간이 12초이고, 보고된 늦음은 2초 안팎이었다.
PDF_WAIT_S = 60.0
# 크기가 멈췄는지 보는 간격(초). 두 번 연달아 같으면 다 쓴 것으로 본다.
PDF_POLL_S = 0.5


class EdgeError(RuntimeError):
    pass


def found() -> bool:
    return Path(EDGE).exists()


def _run(args: list[str], timeout: int) -> subprocess.CompletedProcess:
    """Edge 를 한 번 부른다. 시간 초과와 실행 실패는 EdgeError 로 올려 부르는 쪽이 오류 보고로 끝내게 한다."""
    profile = tempfile.mkdtemp(prefix="pf-edge-")
    cmd = [EDGE, "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check",
           f"--user-data-dir={profile}", *args]
    try:
        return subprocess.run(cmd, capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise EdgeError(f"Edge가 {timeout}초 안에 끝나지 않았다. 쪽이 무겁거나 Edge가 멈췄다") from None
    except OSError as e:
        raise EdgeError(f"Edge를 실행하지 못했다: {e}") from None
    finally:
        shutil.rmtree(profile, ignore_errors=True)


def _stat(p: Path) -> tuple[int, int] | None:
    try:
        st = p.stat()
    except FileNotFoundError:
        return None
    return st.st_mtime_ns, st.st_size


def _complete(p: Path) -> bool:
    """PDF 끝에 %%EOF가 있으면 다 쓴 것이다. 끝 1KB만 본다."""
    try:
        with p.open("rb") as f:
            f.seek(max(0, p.stat().st_size - 1024))
            return b"%%EOF" in f.read()
    except OSError:
        return False


def print_pdf(html_path: Path, pdf_path: Path, budget_ms: int = 12000, timeout: int = 120) -> None:
    """HTML을 PDF로 인쇄하고, 새 PDF가 다 써질 때까지 기다린다. 안 되면 EdgeError."""
    if not found():
        raise EdgeError(f"Edge를 찾지 못했다 ({EDGE}). 환경변수 EDGE로 경로를 준다")
    before = _stat(pdf_path)
    _run(["--no-pdf-header-footer", f"--virtual-time-budget={budget_ms}",
          f"--print-to-pdf={pdf_path}", html_path.resolve().as_uri()], timeout)
    end = time.monotonic() + PDF_WAIT_S
    last = None
    while time.monotonic() < end:
        now = _stat(pdf_path)
        if now is not None and now != before and now[1] > 0 and _complete(pdf_path):
            if now == last:
                return
            last = now
        else:
            last = None
        time.sleep(PDF_POLL_S)
    if _stat(pdf_path) == before:
        raise EdgeError(f"Edge가 {PDF_WAIT_S:.0f}초 안에 PDF를 새로 쓰지 않았다: {pdf_path}. "
                        "예전 PDF로 그림을 만들지 않으려고 멈췄다. PDF가 다른 프로그램에 열려 있는지 본다")
    raise EdgeError(f"Edge가 쓴 PDF가 {PDF_WAIT_S:.0f}초 안에 끝나지 않았다: {pdf_path}")


def dump_dom(html_path: Path, budget_ms: int, timeout: int, marker: str) -> str:
    """측정 스크립트가 돈 뒤의 DOM. marker가 없으면 한 번 더 부른다. 그래도 없으면 빈 글을 돌려준다."""
    if not found():
        raise EdgeError(f"Edge를 찾지 못했다 ({EDGE}). 환경변수 EDGE로 경로를 준다")
    dom = ""
    for _ in range(2):
        r = _run(["--dump-dom", f"--virtual-time-budget={budget_ms}", html_path.resolve().as_uri()], timeout)
        dom = r.stdout.decode("utf-8", "replace")
        if marker in dom:
            return dom
    return dom
