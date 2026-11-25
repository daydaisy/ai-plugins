"""portfolio.html 을 PowerPoint 로 내보낸다. 쪽마다 슬라이드 하나, 글 상자 하나하나가 따로 잡힌다.

  uv run --with jinja2 --with markdown --with python-pptx python scripts/export_pptx.py <프로젝트 폴더> [--check]

  --check  PowerPoint 가 있으면 COM 으로 PDF 를 뽑고 render/pptx_NN.png 을 만든다 (pymupdf 필요: --with pymupdf). 없으면 건너뛴다.

HTML 이 정본이고 pptx 는 내보내기다. portfolio.html 에 측정 스크립트를 덧붙인 사본(_export.html)을 Edge 헤드리스로 열어
요소마다의 자리·크기·서체·색을 JSON 으로 읽고, python-pptx 로 같은 자리에 글 상자·사각형·선·그림을 놓는다.
슬라이드 크기는 쪽 크기와 같다. analysis.md 의 '비율:'을 pfcontent.page_size 로 읽는다.
사용자가 PowerPoint 에서 손으로 마무리하는 용도라 표도 PowerPoint 표가 아니라 칸마다 글 상자와 선으로 푼다.
테마 색과 테마 글꼴은 tokens.css 에서, 마스터의 글자 스타일은 master.css 의 제목과 본문에서 온다. 쪽 유형마다 레이아웃이 하나다.
쪽 배치 파일이 요소에 data-pptx-memo="…" 를 붙였으면 그 자리에 노란 손질 메모 상자를 두고 슬라이드 노트에도 적는다.
build.py <프로젝트> --pdf --pptx 가 이 모듈을 부른다. 세션은 이 스크립트를 고치지 않는다.
"""
from __future__ import annotations

import base64
import copy
import io
import json
import math
import os
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote, urlparse

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import edge  # noqa: E402
import pfcontent as pc  # noqa: E402

# PowerPoint 는 줄 간격을 '정확히 N pt'로 주면 CSS 처럼 남는 행간을 글자 위아래에 반씩 둔다(시험 문서에서
# 기준선을 재어 확인. 글자 크기의 ±0.06em 안에서 맞는다). 첫 줄 글자의 자리에서 윗 행간만큼 올려 상자의 위를 잡는다.
LEAD_ABOVE = 0.5
# PowerPoint 의 접힘이 Edge 보다 조금 일찍 일어나는 것을 줄이려고 접히는 상자의 폭에 더하는 여유(mm).
WIDTH_SLACK_MM = 0.8
DIRECT_IMAGE_EXT = {".png", ".jpg", ".jpeg", ".gif", ".bmp", ".tif", ".tiff"}
HANGUL_RE = re.compile(r"[ᄀ-ᇿ㄰-㆏가-힯]")

# 톤의 색 변수와 테마 색 칸. 이 상수가 정본이고 references/build.md 'pptx 내보내기'의 표는 사본이다.
# (변수, 테마 칸, 슬라이드가 가리키는 이름, 변수가 없을 때의 값. None 이면 아래 FALLBACK_VAR 의 변수 값)
# 측정한 색이 어느 변수에서 왔는지 알면 그 변수의 칸을 가리킨다. 모르면 RGB 가 같은 변수를 이 순서로 찾는다.
# 그래서 강조색이 잉크와 같은 흑백 톤에서도 var(--accent) 를 쓴 글자는 강조 1 을, 변수를 모르는 같은 색은 텍스트 1 을 가리킨다.
THEME_COLORS = (
    ("--paper", "lt1", "bg1", "FFFFFF"),
    ("--ink", "dk1", "tx1", "1A1A1A"),
    ("--graphite", "dk2", "tx2", "6B6B6B"),
    ("--mist", "lt2", "bg2", "F4F4F4"),
    ("--accent", "accent1", "accent1", None),
    ("--accent-mine", "accent2", "accent2", None),
    ("--alert", "accent3", "accent3", "B42318"),
    ("--hair", "accent4", "accent4", "DEDEDE"),
)
FALLBACK_VAR = {"--accent": "--ink", "--accent-mine": "--accent"}  # tokens.md '없으면' 칸
# 톤에 없는 칸. 가리키는 도형은 없고, 사용자가 새로 만드는 차트와 하이퍼링크가 쓴다.
THEME_FILLER = {"accent5": "--graphite", "accent6": "--mist", "hlink": "--accent", "folHlink": "--graphite"}
# 서체 변수와 테마 글꼴. 고정폭(--f-num)은 테마에 칸이 없어 run 에 이름을 그대로 넣는다.
THEME_FONTS = (("--f-head", "mj"), ("--f-body", "mn"))
DEFAULT_FONT = "Malgun Gothic"  # 서체를 읽지 못했을 때의 이름. Windows 의 기본 한글 서체
NOTE_SAMPLES = 3  # 알림 한 줄에 보이는 예의 수
NOTE_TEXT_CHARS = 14  # 알림에 보이는 글의 길이
# PowerPoint 의 줄 간격 100% 는 글자 크기의 1.2배쯤이다. 마스터 스타일의 줄 간격(배수)을 CSS 의 line-height 에서 옮길 때 나눈다.
PPT_SINGLE_LINE = 1.2
# 자리 표시자 번호. 라벨 글자는 쪽마다 다르므로 레이아웃의 자리 표시자에 담고, 슬라이드는 그 번호로 가리킨다.
LABEL_PH_IDX = 13
SLIDENUM_FIELD_ID = "{B2A43C5E-7F1D-4C61-9E0A-5D3B8C2F1A74}"
FRAME_LABEL = "label"   # data-frame 값. 위 모서리 라벨. 글자는 쪽마다 다르다
FRAME_PAGENO = "pageno"  # 쪽번호 숫자. 슬라이드 번호 필드가 된다
OTHER_TYPE = "쪽"  # 유형을 모르는 쪽이 쓰는 레이아웃 이름

# 쪽마다 요소를 훑어 JSON 을 <script id="pptx-data"> 에 넣는다. 좌표는 쪽 왼쪽 위 기준 mm, 글자 크기는 pt.
# window.PF_EXPORT 는 measure() 가 앞에 넣는다. 추적할 색 변수와 서체 변수 목록, 쪽 가로(pageW, mm)다.
MEASURE_JS = r"""
<script>
addEventListener('load',async()=>{
  const PF=window.PF_EXPORT||{colors:[],fontVars:[]};
  const MMPX=25.4/96;
  const unq=s=>s.replace(/^["']|["']$/g,'');
  // font-family 목록에서 영문 서체(f, 이 PC 에 있는 첫 이름)와 한글 서체(h, 한글 글리프가 있는 첫 이름)를 따로 정한다.
  // PowerPoint 는 글자마다 영문 글꼴(latin)과 한글 글꼴(ea)을 따로 저장하고, 한글은 ea 로만 그린다.
  // 없는 이름(예: 설치 안 된 JetBrains Mono)을 그대로 적으면 PowerPoint 가 제 기본 서체로 바꾸므로, 캔버스로 글자 폭을 재어 가린다.
  const GENERIC={monospace:'Consolas','ui-monospace':'Consolas',serif:'Times New Roman','ui-serif':'Times New Roman','math':'Cambria Math'};
  // 서체를 고르지 않은 것과 같은 일반 이름. 맑은 고딕으로 적으면 글상자마다 박혀 테마 글꼴을 따르지 않으므로 본문 서체로 본다
  const UNNAMED=new Set(['sans-serif','ui-sans-serif','system-ui','ui-rounded','cursive','fantasy']);
  // 다른 운영체제의 시스템 서체를 부르는 별칭. 서체 이름이 아니라서 건너뛴다
  const ALIAS=new Set(['-apple-system','blinkmacsystemfont']);
  const SYSTEM_SANS='Malgun Gothic';  // 본문 서체도 정해지지 않았을 때. Windows 의 기본 한글 서체
  const ctx=document.createElement('canvas').getContext('2d'); const presentCache={}; const hangulCache={}; const TEST='mmmmmmmmmmlli0O1WWwi 한글 漢字'; const HTEST='한글확인필요가나다';
  // @font-face 로 불러온 서체는 Chrome 에만 있고 PowerPoint 에는 없을 수 있다. 이름을 적고 알린다.
  const webFonts=new Set(); try{ document.fonts.forEach(f=>webFonts.add(unq(f.family))); }catch(e){}
  // 쪽에서 쓰지 않은 굵기나 글자 조각은 아직 불러오지 않았을 수 있다. 폭을 재는 글자만큼 불러온다
  await Promise.allSettled([...webFonts].map(n=>document.fonts.load('40px "'+n+'"',TEST+HTEST)));
  const usedWebFonts=new Set(); const useWeb=n=>{ if(webFonts.has(n))usedWebFonts.add(n); };
  const widthDiff=(name,text)=>{ const w=f=>{ctx.font='40px '+f;return ctx.measureText(text).width;}; const q='"'+name+'"'; return ['monospace','serif','sans-serif'].some(g=>w(q+','+g)!==w(g)); };
  const present=name=>{ if(name in presentCache)return presentCache[name]; return presentCache[name]=widthDiff(name,TEST); };
  const hasHangul=name=>{ if(name in hangulCache)return hangulCache[name]; return hangulCache[name]=widthDiff(name,HTEST); };
  // 일반 이름을 만나면 멈춘다. first 는 이 PC 에 없더라도 목록의 첫 이름
  const scan=s=>{ let f=null,h=null,first=null;
    for(const n of (s||'').split(',').map(x=>unq(x.trim())).filter(Boolean)){ const g=n.toLowerCase();
      if(ALIAS.has(g))continue; if(UNNAMED.has(g))break; if(GENERIC[g]){f=f||GENERIC[g];break;}
      if(!first)first=n; if(!f&&present(n))f=n; if(f&&!h&&hasHangul(n))h=n; if(f&&h)break; }
    return {f,h,first}; };
  const px=s=>parseFloat(s)||0;
  const rgb=s=>{const m=(s||'').match(/rgba?\(([^)]+)\)/);if(!m)return null;const p=m[1].split(/[\s,\/]+/).filter(Boolean).map(parseFloat);if(p.length>3&&p[3]===0)return null;return [p[0]|0,p[1]|0,p[2]|0];};
  const same=(a,b)=>String(a)===String(b);

  // 톤 변수의 값. 색은 rgb, 서체는 설치된 첫 이름
  const root=document.documentElement;
  const probe=document.createElement('div'); probe.style.cssText='position:absolute;left:-9999px;top:0'; document.body.appendChild(probe);
  const hasVar=v=>!!getComputedStyle(root).getPropertyValue(v).trim();
  const varRGB={}; PF.colors.forEach(v=>{ if(!hasVar(v))return; probe.style.color=''; probe.style.color='var('+v+')'; const c=rgb(getComputedStyle(probe).color); if(c)varRGB[v]=c; });
  const varList={}; PF.fontVars.forEach(v=>{ if(!hasVar(v))return; probe.style.fontFamily='var('+v+')'; varList[v]=getComputedStyle(probe).fontFamily; });
  probe.remove();

  // 본문 서체. --f-body, 없으면 body 의 서체. named 는 톤이 서체 이름을 정했는지
  const BASE=(()=>{ for(const s of [varList['--f-body'],getComputedStyle(document.body).fontFamily]){ const r=scan(s);
      if(r.f){ useWeb(r.f); if(r.h)useWeb(r.h); return {f:r.f,h:r.h||SYSTEM_SANS,named:true}; }
      if(r.first){ useWeb(r.first); return {f:r.first,h:r.first,named:true}; } }
    return {f:SYSTEM_SANS,h:SYSTEM_SANS,named:false}; })();
  // 요소의 서체. 목록에 쓸 수 있는 이름이 없으면 본문 서체이고 sub 를 남긴다. 한글 서체가 목록에 없으면 본문의 한글 서체
  const famCache={};
  const fam=s=>{ if(s in famCache)return famCache[s]; const r=scan(s);
    if(!r.f)return famCache[s]={f:BASE.f,h:BASE.h,sub:BASE.named&&r.first!==BASE.f};
    useWeb(r.f); if(r.h)useWeb(r.h); return famCache[s]={f:r.f,h:r.h||BASE.h}; };
  const varFont={}; Object.keys(varList).forEach(v=>{varFont[v]=fam(varList[v]);});
  const HANGUL=/[ᄀ-ᇿ㄰-㆏가-힯]+/g;

  // 요소마다 어느 변수를 썼나. 변수마다 다른 표식 값을 잠시 넣고 계산된 스타일에서 그 값을 찾는다. 상속과 currentColor 도 읽힌다.
  // 표식 값은 측정 전에 되돌린다. 변수를 거치지 않은 색은 null 이고, 내보낼 때 RGB 로 찾는다.
  const cvars=Object.keys(varRGB), fvars=Object.keys(varFont), saved={};
  const setv=(v,val)=>{ saved[v]=root.style.getPropertyValue(v); root.style.setProperty(v,val); };
  cvars.forEach((v,i)=>setv(v,'rgb(1, 2, '+(10+i)+')'));
  fvars.forEach((v,i)=>setv(v,'"pf-mark-'+i+'"'));
  const cv=s=>{ const c=rgb(s); return (c&&c[0]===1&&c[1]===2)?(cvars[c[2]-10]||null):null; };
  const fv=s=>{ const m=(s||'').match(/^\s*["']?pf-mark-(\d+)/); return m?fvars[+m[1]]:null; };  // 목록의 첫 서체가 변수일 때만
  const grab=cs=>({c:cv(cs.color),bg:cv(cs.backgroundColor),b:['Top','Right','Bottom','Left'].map(s=>cv(cs['border'+s+'Color'])),f:fv(cs.fontFamily)});
  const info=new Map();
  [document.body,...document.querySelectorAll('.page, .page *')].forEach(el=>{ const o=grab(getComputedStyle(el)); o.before=grab(getComputedStyle(el,'::before')); o.after=grab(getComputedStyle(el,'::after')); info.set(el,o); });
  Object.keys(saved).forEach(v=>{ if(saved[v])root.style.setProperty(v,saved[v]); else root.style.removeProperty(v); });
  const VI=el=>info.get(el)||{b:[]};
  const BODY_FV=VI(document.body).f;

  // 한글이 없는 서체(예: Consolas)의 run 에 든 한글은 한글 서체로 따로 run 을 만든다.
  // 테마 글꼴이 되는 서체(영문과 한글이 짝인 톤)는 나누지 않는다. 한 run 의 latin 과 ea 로 들어간다
  const THEME_LATIN=new Set([BASE.f,(varFont['--f-head']||BASE).f]);
  const splitHangul=run=>{ if(run.font===run.h||THEME_LATIN.has(run.font)||!HANGUL.test(run.t)){HANGUL.lastIndex=0;return [run];} HANGUL.lastIndex=0;
    const fv=run.h===BASE.f?BODY_FV:undefined;
    const out=[]; let i=0, m; while((m=HANGUL.exec(run.t))){ if(m.index>i)out.push(Object.assign({},run,{t:run.t.slice(i,m.index)})); out.push(Object.assign({},run,{t:m[0],font:run.h,fv})); i=m.index+m[0].length; }
    if(i<run.t.length)out.push(Object.assign({},run,{t:run.t.slice(i)})); return out; };
  const transform=(t,cs)=>{ const tt=cs.textTransform; if(tt==='uppercase')return t.toUpperCase(); if(tt==='lowercase')return t.toLowerCase(); if(tt==='capitalize')return t.replace(/(^|\s)(\S)/g,(m,a,b)=>a+b.toUpperCase()); return t; };
  const inlineLike=d=>d.startsWith('inline')||d==='contents'||d==='none';
  const ALIGN={left:'l',start:'l',right:'r',end:'r',center:'c',justify:'j','-webkit-left':'l','-webkit-right':'r','-webkit-center':'c'};
  const MARK={disc:'\u2022',circle:'\u25E6',square:'\u25AA'};
  // run 의 꼴. font 는 영문 서체, h 는 한글 서체, sub 는 CSS 에 쓸 서체 이름이 없어 본문 서체로 본 것. cv 는 글자색의 변수, fv 는 서체의 변수(알 때만)
  const runStyle=(cs,vi)=>{ const ff=fam(cs.fontFamily); const o={font:ff.f,h:ff.h,size:+(px(cs.fontSize)*0.75).toFixed(2),bold:parseInt(cs.fontWeight,10)>=600,italic:cs.fontStyle!=='normal',color:rgb(cs.color)||[0,0,0],spc:cs.letterSpacing==='normal'?0:+(px(cs.letterSpacing)*0.75).toFixed(2),ul:(cs.textDecorationLine||'').includes('underline')};
    if(ff.sub)o.sub=1; if(vi&&vi.c)o.cv=vi.c; if(vi&&vi.f)o.fv=vi.f; return o; };
  const lineH=cs=>cs.lineHeight==='normal'?px(cs.fontSize)*1.2:px(cs.lineHeight);
  // 쪽의 뼈대 갈고리. data-frame 이 붙은 요소 안의 도형은 뼈대다(pageno 는 쪽번호 숫자라 뼈대 종류가 아니다)
  const frameOf=el=>{ const f=el&&el.closest?el.closest('[data-frame]:not([data-frame="pageno"])'):null; return f?f.getAttribute('data-frame'):null; };

  const pages=[];
  document.querySelectorAll('.page').forEach(pg=>{
    const pr=pg.getBoundingClientRect(); const S=PF.pageW/pr.width;
    const X=x=>+((x-pr.left)*S).toFixed(3), Y=y=>+((y-pr.top)*S).toFixed(3), L=v=>+(v*S).toFixed(3);
    const pcs=getComputedStyle(pg);
    const paper=rgb(pcs.backgroundColor);
    const items=[];
    let titled=false;
    const put=(el,o)=>{ const f=frameOf(el); if(f)o.fr=f; items.push(o); };
    const name=el=>el.tagName.toLowerCase()+((el.className&&typeof el.className==='string')?'.'+el.className.trim().split(/\s+/).join('.'):'');
    const visible=el=>{const cs=getComputedStyle(el);if(cs.display==='none'||cs.visibility==='hidden'||parseFloat(cs.opacity)===0)return false;const r=el.getBoundingClientRect();return r.width>0&&r.height>0;};

    // 받침과 테두리. 배경이 종이색과 다르면 채운 사각형, 네 변이 같은 테두리면 사각형의 선, 아니면 변마다 선.
    function boxOf(el,r,cs){
      r=r||el.getBoundingClientRect(); cs=cs||getComputedStyle(el); const vi=VI(el);
      const bg=rgb(cs.backgroundColor); const fill=(bg&&!same(bg,paper))?bg:null;
      // 테두리 굵기는 Chrome 이 그리는 대로 기기 픽셀 단위로 내림한다(0.35mm 는 1px 로 그려진다). 그래야 PDF 와 같은 굵기다
      const sides=['Top','Right','Bottom','Left'].map((s,i)=>{const w0=px(cs['border'+s+'Width']),c=rgb(cs['border'+s+'Color']);const w=w0>0?Math.max(1,Math.floor(w0)):0;return (w>0&&cs['border'+s+'Style']!=='none'&&c)?{w,c,v:vi.b[i]||null}:null;});
      const uniform=sides.every(s=>s&&s.w===sides[0].w&&same(s.c,sides[0].c));
      if(fill||uniform){
        const o={k:'rect',n:name(el),x:X(r.left),y:Y(r.top),w:L(r.width),h:L(r.height),fill,line:uniform?{c:sides[0].c,w:L(sides[0].w)}:null,radius:L(px(cs.borderTopLeftRadius))};
        if(fill&&vi.bg)o.fv=vi.bg; if(uniform&&sides.every(s=>s.v===sides[0].v)&&sides[0].v)o.line.v=sides[0].v;
        put(el,o);
      }
      if(!uniform) sides.forEach((s,i)=>{ if(!s)return; const h=s.w/2; let x1,y1,x2,y2;
        if(i===0){x1=r.left;x2=r.right;y1=y2=r.top+h} else if(i===2){x1=r.left;x2=r.right;y1=y2=r.bottom-h} else if(i===3){x1=x2=r.left+h;y1=r.top;y2=r.bottom} else {x1=x2=r.right-h;y1=r.top;y2=r.bottom}
        const o={k:'line',n:name(el),x1:X(x1),y1:Y(y1),x2:X(x2),y2:Y(y2),c:s.c,w:L(s.w)}; if(s.v)o.cv=s.v; put(el,o);});
    }

    function isLeaf(el){
      if(!el.textContent.trim())return false;
      for(const c of el.children){ if(c.tagName==='IMG')return false; if(!inlineLike(getComputedStyle(c).display))return false; }
      return true;
    }

    // 글 상자 안의 run. 인라인 요소마다 서체·크기·굵기·색이 바뀌는 자리에서 끊는다. pg 는 쪽번호 숫자.
    function runsOf(el,pre){
      const runs=[];
      const walker=document.createTreeWalker(el,NodeFilter.SHOW_TEXT|NodeFilter.SHOW_ELEMENT,{acceptNode:n=>{
        if(n.nodeType===1){const d=getComputedStyle(n).display; if(d==='none')return NodeFilter.FILTER_REJECT; return NodeFilter.FILTER_ACCEPT;}
        return NodeFilter.FILTER_ACCEPT;}});
      let n;
      while(n=walker.nextNode()){
        if(n.nodeType===1){
          if(n.tagName==='BR'){runs.push({t:'\n'});continue;}
          const cs=getComputedStyle(n); const bg=rgb(cs.backgroundColor);
          if(bg&&!same(bg,paper)){ const v=VI(n).bg; for(const rr of n.getClientRects()){ const o={k:'rect',n:name(n),x:X(rr.left),y:Y(rr.top),w:L(rr.width),h:L(rr.height),fill:bg,line:null,radius:L(px(cs.borderTopLeftRadius))}; if(v)o.fv=v; put(n,o);} }
          continue;
        }
        let t=n.textContent.replace(/[\u2060\u200b\ufeff]/g,'');
        if(!pre) t=t.replace(/[\t\n\r ]+/g,' ');
        if(!t)continue;
        const pe=n.parentElement, pcs2=getComputedStyle(pe);
        const run=Object.assign({t:transform(t,pcs2)},runStyle(pcs2,VI(pe)));
        if(pe.closest('[data-frame="pageno"]'))run.pg=1;
        runs.push(...splitHangul(run));
      }
      if(!pre&&runs.length){ runs[0].t=runs[0].t.replace(/^ +/,''); runs[runs.length-1].t=runs[runs.length-1].t.replace(/ +$/,''); }
      if(pre&&runs.length){ runs[runs.length-1].t=runs[runs.length-1].t.replace(/\n+$/,''); }
      return runs.filter(r=>r.t);
    }

    // 글이 놓인 줄 상자들. 첫 줄의 자리와, 둘째 줄이 있으면 실제 줄 피치를 잰다(Chrome 은 line-height 를 픽셀로 맞춘다).
    function lineRects(el){
      const rg=document.createRange(); const tw=document.createTreeWalker(el,NodeFilter.SHOW_TEXT); let tn; const out=[];
      while(tn=tw.nextNode()){ if(!tn.textContent.trim())continue; rg.selectNodeContents(tn); for(const rr of rg.getClientRects()){ if(rr.width>0&&rr.height>0)out.push(rr);} }
      return out;
    }
    function measuredPitch(rects,fallback){
      if(rects.length<2)return fallback;
      const tops=[...new Set(rects.map(r=>Math.round(r.top*2)/2))].sort((a,b)=>a-b);
      if(tops.length<2)return fallback;
      const d=tops[1]-tops[0];
      return (d>fallback*0.8&&d<fallback*1.25)?d:fallback;
    }

    function textBox(el,before,after){
      const r=el.getBoundingClientRect(), cs=getComputedStyle(el);
      const bl=px(cs.borderLeftWidth),bt=px(cs.borderTopWidth),br=px(cs.borderRightWidth),bb=px(cs.borderBottomWidth);
      const pl=px(cs.paddingLeft),pt=px(cs.paddingTop),prr=px(cs.paddingRight),pb=px(cs.paddingBottom);
      const cl=r.left+bl+pl, ct=r.top+bt+pt, cw=r.width-bl-br-pl-prr, ch=r.height-bt-bb-pt-pb;
      const pre=cs.whiteSpace.startsWith('pre')&&cs.whiteSpace!=='pre-line';
      const runs=[...(before||[]),...runsOf(el,pre),...(after||[])];
      if(!runs.length)return;
      const rects=lineRects(el), g=rects[0];
      const lh=measuredPitch(rects,lineH(cs));
      const nl=new Set(rects.map(r=>Math.round(r.top))).size||1; // Chrome 이 놓은 줄 수
      const o={k:'text',n:name(el),x:X(cl),y:Y(ct),w:L(cw),h:L(ch),ft:g?Y(g.top):Y(ct),fh:g?L(g.height):0,nl,
        lh:L(lh),align:ALIGN[cs.textAlign]||'l',wrap:!(cs.whiteSpace==='nowrap'||cs.whiteSpace==='pre'),runs};
      // 쪽의 첫 h1 은 슬라이드 제목(제목 자리 표시자)이 된다
      if(el.tagName==='H1'&&!titled&&!frameOf(el)){ o.role='title'; titled=true; }
      put(el,o);
    }

    // ::before / ::after. 글이면 run 으로(절대 위치면 따로 상자), 빈 내용에 배경이 있으면 사각형.
    function pseudo(el,which){
      const cs=getComputedStyle(el,which); const c=cs.content;
      if(!c||c==='none'||c==='normal')return null;
      let text='';
      if(/counter\(/.test(c)){ const sib=[...el.parentElement.children].filter(x=>x.tagName===el.tagName); text=String(sib.indexOf(el)+1); c.replace(/"((?:[^"\\]|\\.)*)"/g,(m,s)=>{text+=s;return '';}); }
      else { const m=c.match(/"((?:[^"\\]|\\.)*)"/g); text=m?m.map(s=>s.slice(1,-1)).join(''):''; }
      text=text.replace(/\\([0-9a-fA-F]{1,6}) ?/g,(m,h)=>String.fromCodePoint(parseInt(h,16)));
      return {text,w:px(cs.width),h:px(cs.height),bg:rgb(cs.backgroundColor),abs:cs.position==='absolute'||cs.position==='fixed',cs,vi:VI(el)[which==='::before'?'before':'after']};
    }
    function emitPseudo(el,p,extra){
      const r=el.getBoundingClientRect(), ecs=getComputedStyle(el);
      if(p.abs){
        const ox=r.left+px(ecs.borderLeftWidth)+(p.cs.left==='auto'?0:px(p.cs.left)), oy=r.top+px(ecs.borderTopWidth)+(p.cs.top==='auto'?0:px(p.cs.top));
        if(p.text.trim()){
          const w=p.w>0?p.w:Math.max(px(ecs.paddingLeft),px(p.cs.fontSize)*2), lh=lineH(p.cs);
          put(el,{k:'text',n:name(el)+'::'+'marker',x:X(ox),y:Y(oy),w:L(w),h:L(lh),ft:Y(oy+(lh-px(p.cs.fontSize)*1.2)/2),fh:L(px(p.cs.fontSize)*1.2),lh:L(lh),align:ALIGN[p.cs.textAlign]||'l',wrap:false,runs:[Object.assign({t:p.text},runStyle(p.cs,p.vi))]});
        } else if(p.bg&&!same(p.bg,paper)&&p.w>0&&p.h>0){
          const o={k:'rect',n:name(el)+'::bullet',x:X(ox),y:Y(oy),w:L(p.w),h:L(p.h),fill:p.bg,line:null,radius:L(px(p.cs.borderTopLeftRadius))}; if(p.vi&&p.vi.bg)o.fv=p.vi.bg; put(el,o);
        }
      } else if(p.text){ extra.push(Object.assign({t:p.text},runStyle(p.cs,p.vi))); }
    }
    // list-style 의 번호와 점은 ::marker 라 DOM 에 없다. 안쪽 여백 자리에 따로 상자를 둔다.
    function marker(el,cs){
      if(cs.display!=='list-item')return; const ty=cs.listStyleType; if(!ty||ty==='none')return;
      const sib=[...el.parentElement.children].filter(x=>x.tagName===el.tagName); const i=sib.indexOf(el)+1;
      let t=MARK[ty]; if(!t){ if(ty==='decimal'||ty==='decimal-leading-zero')t=(ty==='decimal'?i:String(i).padStart(2,'0'))+'.'; else if(ty.startsWith('lower-alpha')||ty==='lower-latin')t=String.fromCharCode(96+i)+'.'; else if(ty.startsWith('upper-alpha')||ty==='upper-latin')t=String.fromCharCode(64+i)+'.'; else t=i+'.'; }
      if(!t)return;
      const r=el.getBoundingClientRect(), g=lineRects(el)[0], fs=px(cs.fontSize), lh=lineH(cs);
      const inside=cs.listStylePosition==='inside';
      const w=fs*2.6, x=inside?r.left+px(cs.paddingLeft):r.left-w+fs*0.4, top=g?g.top-(lh-g.height)/2:r.top;
      put(el,{k:'text',n:name(el)+'::marker',x:X(x),y:Y(top),w:L(w),h:L(lh),ft:g?Y(g.top):Y(top),fh:g?L(g.height):L(fs*1.2),lh:L(lh),align:inside?'l':'r',wrap:false,runs:[Object.assign({t},runStyle(cs,VI(el)))]});
    }

    function walk(el){
      if(!visible(el))return;
      const tag=el.tagName; if(tag==='SCRIPT'||tag==='STYLE'||tag==='NOSCRIPT')return;
      const r=el.getBoundingClientRect(), cs=getComputedStyle(el);
      if(tag==='IMG'){
        boxOf(el,r,cs);
        const cl=r.left+px(cs.borderLeftWidth)+px(cs.paddingLeft), ct=r.top+px(cs.borderTopWidth)+px(cs.paddingTop);
        const cw=r.width-px(cs.borderLeftWidth)-px(cs.borderRightWidth)-px(cs.paddingLeft)-px(cs.paddingRight);
        const ch=r.height-px(cs.borderTopWidth)-px(cs.borderBottomWidth)-px(cs.paddingTop)-px(cs.paddingBottom);
        const it={k:'img',n:name(el),x:X(cl),y:Y(ct),w:L(cw),h:L(ch),src:el.getAttribute('src')||'',abs:el.currentSrc||el.src||''};
        // object-fit. cover 는 상자 비율에 맞춰 그림을 자르고(crop 비율), contain 은 그림이 실제로 그려진 자리로 상자를 줄인다.
        const nw=el.naturalWidth, nh=el.naturalHeight, fit=cs.objectFit;
        if(nw>0&&nh>0&&cw>0&&ch>0&&(fit==='cover'||fit==='contain'||fit==='scale-down')){
          const pos=(cs.objectPosition||'50% 50%').split(' ').map(v=>v.endsWith('%')?parseFloat(v)/100:0.5);
          const s=fit==='cover'?Math.max(cw/nw,ch/nh):Math.min(cw/nw,ch/nh, fit==='scale-down'?1:Infinity);
          const dw=nw*s, dh=nh*s;
          if(fit==='cover'){ const vx=Math.max(0,(dw-cw)/dw), vy=Math.max(0,(dh-ch)/dh); it.crop={l:+(vx*pos[0]).toFixed(4),r:+(vx*(1-pos[0])).toFixed(4),t:+(vy*pos[1]).toFixed(4),b:+(vy*(1-pos[1])).toFixed(4)}; }
          else { const ox=cl+(cw-dw)*pos[0], oy=ct+(ch-dh)*pos[1]; it.x=X(ox); it.y=Y(oy); it.w=L(dw); it.h=L(dh); }
        }
        put(el,it);
        return;
      }
      boxOf(el,r,cs);
      const before=[],after=[]; const pb=pseudo(el,'::before'),pa=pseudo(el,'::after');
      if(pb)emitPseudo(el,pb,before); if(pa)emitPseudo(el,pa,after);
      marker(el,cs);
      if(isLeaf(el)){ textBox(el,before,after); return; }
      for(const c of el.children) walk(c);
    }
    for(const c of pg.children) walk(c);
    // 손질 메모. HTML 로 하기 어려운 손질을 쪽 배치 파일이 data-pptx-memo 로 적어 둔 것. PDF 에는 보이지 않는다
    const memos=[];
    pg.querySelectorAll('[data-pptx-memo]').forEach(el=>{ const t=(el.getAttribute('data-pptx-memo')||'').trim(); if(!t)return;
      const r=el.getBoundingClientRect(); memos.push({t,n:name(el),x:X(r.left),y:Y(r.top),w:L(r.width),h:L(r.height)}); });
    const pad=[pcs.paddingTop,pcs.paddingRight,pcs.paddingBottom,pcs.paddingLeft].map(v=>L(px(v)));
    pages.push({w:PF.pageW,h:+(pr.height*S).toFixed(2),bg:paper,bgv:VI(pg).bg||null,pad,items,memos});
  });
  // 마스터의 글자 스타일. 제목은 쪽의 h1 가운데 가장 흔한 크기, 본문은 body 의 꼴(master.css 가 body 에 본문 꼴을 준다)
  const styleOf=el=>{ const cs=getComputedStyle(el); return Object.assign(runStyle(cs,VI(el)),{lh:+(lineH(cs)/px(cs.fontSize)).toFixed(3)}); };
  const h1s=[...document.querySelectorAll('.page h1')]; const cnt={}; h1s.forEach(h=>{const k=getComputedStyle(h).fontSize; cnt[k]=(cnt[k]||0)+1;});
  const mode=Object.keys(cnt).sort((a,b)=>cnt[b]-cnt[a])[0]; const h1=h1s.find(h=>getComputedStyle(h).fontSize===mode)||null;
  const head=varFont['--f-head']||(h1?fam(getComputedStyle(h1).fontFamily):BASE);
  const fonts={body:BASE.f,bodyH:BASE.h,head:head.f,headH:head.h};
  const data={pages,fonts,colors:varRGB,styles:{title:h1?styleOf(h1):null,body:styleOf(document.body)},webFonts:[...usedWebFonts]};
  const s=document.createElement('script'); s.id='pptx-data'; s.type='application/json';
  s.textContent=JSON.stringify(data).replace(/</g,'\\u003c');
  document.body.appendChild(s);
});
</script>
"""


# ── 측정 ──────────────────────────────────────────────────────────────────────

def page_size(project: Path) -> pc.PageSize:
    """analysis.md 의 '비율:' 로 정한 쪽 크기. 모르는 비율이면 멈춘다."""
    try:
        return pc.page_size(pc.analysis_meta(project))
    except ValueError as e:
        raise SystemExit(f"오류: {e}") from None


def measure(project: Path, size: pc.PageSize) -> dict:
    """portfolio.html 에 측정 스크립트를 덧붙인 사본을 Edge 로 열어 JSON 을 읽는다. 사본은 끝나면 지운다."""
    html_path = project / "portfolio.html"
    if not html_path.exists():
        raise SystemExit(f"오류: {html_path} 가 없다. 먼저 build.py <프로젝트> 를 돌린다")
    if not edge.found():
        raise SystemExit(f"오류: Edge 를 찾지 못했다 ({edge.EDGE}). 환경변수 EDGE 로 경로를 준다")
    html = html_path.read_text("utf-8")
    config = {"colors": [c[0] for c in THEME_COLORS], "fontVars": [f[0] for f in THEME_FONTS], "pageW": size.width_mm}
    script = f"<script>window.PF_EXPORT={json.dumps(config)};</script>" + MEASURE_JS
    patched = html.replace("</body>", script + "</body>", 1) if "</body>" in html else html + script
    tmp = project / "_export.html"
    tmp.write_text(patched, encoding="utf-8")
    try:
        # 새 임시 프로필로 부르고, 측정 JSON 이 없으면 한 번 더 부른다(scripts/edge.py)
        dom = edge.dump_dom(tmp, budget_ms=12000, timeout=180, marker='id="pptx-data"')
    except edge.EdgeError as e:
        raise SystemExit(f"오류: {e}") from None
    finally:
        tmp.unlink(missing_ok=True)
    m = re.search(r'<script id="pptx-data"[^>]*>(.*?)</script>', dom, re.S)
    if not m:
        raise SystemExit("오류: 측정 JSON 을 읽지 못했다. portfolio.html 이 Edge 에서 열리는지 본다")
    return json.loads(m.group(1))


# ── 테마 ──────────────────────────────────────────────────────────────────────

A_NS = "http://schemas.openxmlformats.org/drawingml/2006/main"
P_NS = "http://schemas.openxmlformats.org/presentationml/2006/main"
NSDECL = f'xmlns:a="{A_NS}" xmlns:p="{P_NS}"'


def _hex(c) -> str:
    return "%02X%02X%02X" % (int(c[0]), int(c[1]), int(c[2]))


class Palette:
    """톤의 색과 테마 칸. ref() 가 측정한 색을 슬라이드가 가리킬 이름(tx1, accent1 …)으로 바꾼다. 마스터에 없는 색이면 None."""

    def __init__(self, measured: dict):
        self.present = {v: _hex(c) for v, c in (measured or {}).items()}
        self.value: dict[str, str] = {}
        for var, _slot, _ref, default in THEME_COLORS:
            self.value[var] = self.present.get(var) or default or self.value.get(FALLBACK_VAR.get(var, ""), "000000")
        self.ref_of = {var: ref for var, _slot, ref, _d in THEME_COLORS}

    def ref(self, color, var: str | None = None) -> str | None:
        if not color:
            return None
        h = _hex(color)
        if var in self.ref_of and self.present.get(var) == h:
            return self.ref_of[var]
        for v, _slot, ref, _d in THEME_COLORS:
            if self.present.get(v) == h:
                return ref
        return None

    def slots(self) -> dict[str, str]:
        out = {slot: self.value[var] for var, slot, _r, _d in THEME_COLORS}
        out.update({slot: self.value[var] for slot, var in THEME_FILLER.items()})
        return out


class Fonts:
    """제목 서체와 본문 서체. typeface() 가 run 의 서체를 테마 글꼴 참조(+mj, +mn)로 바꾼다. 테마에 없는 서체면 None.
    head_h, body_h 는 짝이 되는 한글 서체."""

    def __init__(self, data: dict):
        f = data.get("fonts") or {}
        self.head, self.body = f.get("head") or "", f.get("body") or ""
        self.head_h, self.body_h = f.get("headH") or self.head, f.get("bodyH") or self.body

    def typeface(self, run: dict, title: bool = False) -> str | None:
        font, var = run.get("font") or "", run.get("fv")
        if var == "--f-head" and font == self.head:
            return "+mj"
        if var == "--f-body" and font == self.body:
            return "+mn"
        if var:  # 다른 변수(예: --f-num)를 거친 서체. 이름이 같아도 테마를 따르게 하지 않는다
            return None
        # 변수를 모르면 이름으로. 제목과 본문이 같은 서체면 쪽 제목(h1)은 제목, 나머지는 본문으로 보낸다
        if font == self.head and (title or font != self.body):
            return "+mj"
        if font == self.body:
            return "+mn"
        return None

    def slots(self, run: dict, title: bool = False) -> dict[str, str]:
        """run 의 latin, ea, cs 자리에 넣을 값. 한글은 ea 로 그려지므로 한글 서체를 따로 넣는다."""
        font = run.get("font") or ""
        hangul = run.get("h") or font
        face = self.typeface(run, title)
        latin, cs = (f"{face}-lt", f"{face}-cs") if face else (font, font)
        if face == "+mj" and hangul == self.head_h:
            ea = "+mj-ea"
        elif self.body_h and hangul == self.body_h:
            ea = "+mn-ea"
        else:
            ea = hangul
        return {"a:latin": latin, "a:ea": ea, "a:cs": cs}


def _q(tag: str):
    from pptx.oxml.ns import qn
    return qn(tag)


def _sub(parent, tag: str, **attrs):
    from lxml import etree
    e = etree.SubElement(parent, _q(tag))
    for k, v in attrs.items():
        e.set(k, str(v))
    return e


def _set_fill(parent, color, ref: str | None):
    """parent 아래에 a:solidFill 을 둔다. 테마 칸이면 schemeClr, 아니면 srgbClr."""
    fill = _sub(parent, "a:solidFill")
    if ref:
        _sub(fill, "a:schemeClr", val=ref)
    else:
        _sub(fill, "a:srgbClr", val=_hex(color))
    return fill


def _write_theme(prs, name: str, pal: Palette, fonts: Fonts, body_style: dict | None) -> bool:
    """테마 파트의 이름, 색 칸, 글꼴, 새 글 상자의 기본 꼴(objectDefaults/txDef)을 바꾼다.
    테마 파트는 python-pptx 가 일반 파트로 들고 있어 XML 을 직접 고친다."""
    try:
        from lxml import etree
        from pptx.opc.constants import RELATIONSHIP_TYPE as RT
        part = prs.slide_master.part.part_related_by(RT.THEME)
        root = etree.fromstring(part.blob)
        ns = {"a": A_NS}
        root.set("name", name)
        cs = root.find(".//a:clrScheme", ns)
        cs.set("name", name)
        for slot, hexv in pal.slots().items():
            el = cs.find(f"a:{slot}", ns)
            for c in list(el):
                el.remove(c)
            _sub(el, "a:srgbClr", val=hexv)
        fs = root.find(".//a:fontScheme", ns)
        fs.set("name", name)
        for tag, font, hangul in (("majorFont", fonts.head, fonts.head_h), ("minorFont", fonts.body, fonts.body_h)):
            el = fs.find(f"a:{tag}", ns)
            if el is None or not font:
                return False
            for sub, face in (("latin", font), ("ea", hangul), ("cs", font)):
                e = el.find(f"a:{sub}", ns)
                if e is not None:
                    e.set("typeface", face)
            for f in el.findall("a:font", ns):  # 한국어 스크립트 지정도 한글 서체로
                if f.get("script") in ("Hang",):
                    f.set("typeface", hangul)
        # 새 글 상자의 꼴. 안쪽 여백 0, 본문 크기와 줄 간격, 잉크색, 본문 테마 글꼴. 이미 있는 도형에는 닿지 않는다
        od = root.find(".//a:objectDefaults", ns)
        if od is not None and body_style:
            old = od.find("a:txDef", ns)
            if old is not None:
                od.remove(old)
            tx = etree.Element(_q("a:txDef"))
            ext = od.find("a:extLst", ns)
            (ext.addprevious(tx) if ext is not None else od.append(tx))
            _sub(_sub(tx, "a:spPr"), "a:noFill")
            _sub(_sub(tx, "a:bodyPr", wrap="square", lIns=0, tIns=0, rIns=0, bIns=0, rtlCol=0), "a:spAutoFit")
            lst = _sub(tx, "a:lstStyle")
            _style_ppr(lst, "a:defPPr", body_style, pal, "+mn", bullets=False)
        part._blob = etree.tostring(root, xml_declaration=True, encoding="UTF-8", standalone=True)
        return True
    except Exception:  # noqa: BLE001
        return False


def _style_ppr(parent, tag: str, st: dict, pal: Palette, face: str, bullets: bool = True, **attrs):
    """마스터 스타일의 한 단계(lvl1pPr 등). 왼쪽 맞춤, 들여쓰기 0, 줄 간격은 CSS line-height 를 배수로, 글머리표 없음."""
    p = _sub(parent, tag, marL=0, indent=0, algn="l", defTabSz=457200, rtl=0, eaLnBrk=0, latinLnBrk=0, hangingPunct=1, **attrs)
    ln = _sub(p, "a:lnSpc")
    _sub(ln, "a:spcPct", val=int(round(st.get("lh", PPT_SINGLE_LINE) / PPT_SINGLE_LINE * 100000)))
    _sub(_sub(p, "a:spcBef"), "a:spcPts", val=0)
    _sub(_sub(p, "a:spcAft"), "a:spcPts", val=0)
    if bullets:
        _sub(p, "a:buNone")
    r = _sub(p, "a:defRPr", sz=int(round(st["size"] * 100)), kern=1200)
    if st.get("bold"):
        r.set("b", "1")
    if st.get("spc"):
        r.set("spc", str(int(round(st["spc"] * 100))))
    _set_fill(r, st.get("color") or [0, 0, 0], pal.ref(st.get("color"), st.get("cv")))
    # face 가 None 이면 테마 글꼴을 쓰지 못한 경우라 서체 이름을 그대로 넣는다
    latin = st.get("font") or DEFAULT_FONT
    names = {"a:latin": latin, "a:ea": st.get("h") or latin, "a:cs": latin}
    for sub, suf in (("a:latin", "lt"), ("a:ea", "ea"), ("a:cs", "cs")):
        _sub(r, sub, typeface=f"{face}-{suf}" if face else names[sub])
    return p


# ── 조립 ──────────────────────────────────────────────────────────────────────

class Ctx:
    """한 슬라이드를 채우는 동안 쓰는 값."""

    def __init__(self, pal: Palette, fonts: Fonts, slide_no: int):
        self.pal, self.fonts, self.slide_no = pal, fonts, slide_no


def _fill_rpr(rPr, run: dict, text: str, ctx: Ctx, title: bool, full: bool):
    """run 의 꼴을 rPr 에 넣는다. full 이 아니면(문단 끝, 줄바꿈) 크기와 서체만."""
    rPr.set("lang", "ko-KR" if HANGUL_RE.search(text) else "en-US")
    if run.get("size"):
        rPr.set("sz", str(int(round(run["size"] * 100))))
    if full:
        rPr.set("b", "1" if run.get("bold") else "0")
        rPr.set("i", "1" if run.get("italic") else "0")
        if run.get("ul"):
            rPr.set("u", "sng")
        rPr.set("spc", str(int(round((run.get("spc") or 0) * 100))))
        if run.get("color"):
            _set_fill(rPr, run["color"], ctx.pal.ref(run["color"], run.get("cv")))
    if not run.get("font"):
        return
    for sub, face in ctx.fonts.slots(run, title).items():
        _sub(rPr, sub, typeface=face)


def _pageno_parts(piece: str, n: int):
    """쪽번호 숫자를 (앞 글, 필드, 뒤 글)로. 숫자가 이 슬라이드 번호가 아니면 None(그대로 글로 둔다).
    '01' 처럼 0 을 채운 꼴은 앞의 0 을 글로 두고 번호만 필드로 둔다. 10쪽이 넘게 늘리면 '010' 이 된다."""
    m = re.fullmatch(r"(\s*)(\d+)(\s*)", piece)
    if not m or int(m.group(2)) != n:
        return None
    digits = m.group(2)
    return m.group(1) + digits[: len(digits) - len(str(n))], str(n), m.group(3)


def _add_text(slide, it: dict, Mm, Pt, ctx: Ctx):
    from pptx.enum.text import MSO_ANCHOR, MSO_AUTO_SIZE, PP_ALIGN

    title = it.get("role") == "title"
    lh, fh = it["lh"], it.get("fh") or 0
    # 첫 줄 글자의 자리에서 PowerPoint 의 윗 행간만큼 올린다
    y = (it["ft"] - LEAD_ABOVE * (lh - fh)) if fh else it["y"]
    x, w = it["x"], it["w"]
    if it["wrap"]:
        if it["align"] == "r":
            x -= WIDTH_SLACK_MM
        elif it["align"] == "c":
            x -= WIDTH_SLACK_MM / 2
        w += WIDTH_SLACK_MM
    pitch = round(lh / 25.4 * 72, 2)  # Chrome 의 줄 피치(pt)
    # 줄바꿈(pre 의 개행, <br>)으로 나뉜 줄 목록. 줄마다 (run, 글) 조각의 목록
    lines: list[list[tuple[dict, str]]] = [[]]
    for run in it["runs"]:
        for j, piece in enumerate(run["t"].split("\n")):
            if j:
                lines.append([])
            if piece:
                lines[-1].append((run, piece))
    # PowerPoint 는 '정확히' 줄 간격을 1pt 단위로 반올림한다(측정: 13.5→14, 16.3→16).
    # 줄이 명시적으로 나뉜 상자(코드)는 줄마다 문단을 두고 정수 간격을 번갈아 누적 오차를 0.5pt 안에 가둔다.
    # 접혀서 생긴 줄은 그럴 수 없으니 상자를 누적 오차의 절반만큼 반대로 옮겨 가운데 줄을 맞춘다.
    rounded = math.floor(pitch + 0.5)
    per_line = len(lines) > 1 and abs(rounded - pitch) > 0.05
    nl = it.get("nl") or 1
    if not per_line and nl > 1:
        y -= (nl - 1) * (rounded - pitch) / 2 * 25.4 / 72
    h = max(it["y"] + it["h"] - y, lh)
    tb = slide.shapes.add_textbox(Mm(x), Mm(y), Mm(w), Mm(h))
    tb.name = it.get("n", "text")
    tf = tb.text_frame
    tf.word_wrap = bool(it["wrap"])
    tf.auto_size = MSO_AUTO_SIZE.NONE
    tf.margin_left = tf.margin_right = tf.margin_top = tf.margin_bottom = 0
    tf.vertical_anchor = MSO_ANCHOR.TOP
    align = {"l": PP_ALIGN.LEFT, "r": PP_ALIGN.RIGHT, "c": PP_ALIGN.CENTER, "j": PP_ALIGN.JUSTIFY}[it["align"]]

    def new_para(i: int, spacing_pt: float):
        p = tf.paragraphs[0] if i == 0 else tf.add_paragraph()
        p.alignment = align
        p.line_spacing = Pt(spacing_pt)
        p.space_before = p.space_after = Pt(0)
        # 한글과 라틴 단어를 글자 사이에서 끊지 않는다 (CSS 의 word-break:keep-all 과 같게)
        pPr = p._p.get_or_add_pPr()
        pPr.set("eaLnBrk", "0")
        pPr.set("latinLnBrk", "0")
        pPr.set("hangingPunct", "1")
        return p

    def add_run(p, run: dict, piece: str):
        r = p.add_run()
        r.text = piece
        _fill_rpr(r._r.get_or_add_rPr(), run, piece, ctx, title, full=True)

    def add_line(p, pieces):
        for run, piece in pieces:
            parts = _pageno_parts(piece, ctx.slide_no) if run.get("pg") else None
            if not parts:
                add_run(p, run, piece)
                continue
            before, num, after = parts
            if before:
                add_run(p, run, before)
            # 슬라이드 번호 필드. 쪽을 옮기거나 더하면 번호가 그에 맞게 바뀐다
            fld = _sub(p._p, "a:fld", id=SLIDENUM_FIELD_ID, type="slidenum")
            end = p._p.find(_q("a:endParaRPr"))
            if end is not None:
                end.addprevious(fld)
            _fill_rpr(_sub(fld, "a:rPr"), run, num, ctx, title, full=True)
            _sub(fld, "a:t").text = num
            if after:
                add_run(p, run, after)

    if per_line:
        cum_prev = 0
        for i, pieces in enumerate(lines):
            cum = math.floor(pitch * (i + 1) + 0.5)
            p = new_para(i, max(cum - cum_prev, 1))
            cum_prev = cum
            add_line(p, pieces)
            # 빈 줄도 같은 크기로 서게 문단 끝 속성에 크기와 서체를 둔다
            ref = pieces[0][0] if pieces else it["runs"][0]
            _fill_rpr(p._p.get_or_add_endParaRPr(), ref, "", ctx, title, full=False)
    else:
        p = new_para(0, pitch)
        for i, pieces in enumerate(lines):
            if i:
                # 줄바꿈 요소에도 크기와 서체를 준다. 없으면 PowerPoint 가 기본 18pt 로 본다
                p.add_line_break()
                ref = pieces[0][0] if pieces else it["runs"][0]
                _fill_rpr(p._p.findall(_q("a:br"))[-1].get_or_add_rPr(), ref, "", ctx, title, full=False)
            add_line(p, pieces)
    return tb


def _add_rect(slide, it: dict, Mm, ctx: Ctx):
    from pptx.enum.shapes import MSO_SHAPE
    radius = it.get("radius") or 0
    shape_type = MSO_SHAPE.ROUNDED_RECTANGLE if radius > 0.05 else MSO_SHAPE.RECTANGLE
    sh = slide.shapes.add_shape(shape_type, Mm(it["x"]), Mm(it["y"]), Mm(max(it["w"], 0.01)), Mm(max(it["h"], 0.01)))
    sh.name = it.get("n", "rect")
    if shape_type == MSO_SHAPE.ROUNDED_RECTANGLE:
        sh.adjustments[0] = min(0.5, radius / max(min(it["w"], it["h"]), 0.01))
    sh.shadow.inherit = False
    if it.get("fill"):
        sh.fill.solid()
        _paint(sh.fill.fore_color, it["fill"], ctx.pal.ref(it["fill"], it.get("fv")))
    else:
        sh.fill.background()
    if it.get("line"):
        _paint(sh.line.color, it["line"]["c"], ctx.pal.ref(it["line"]["c"], it["line"].get("v")))
        sh.line.width = Mm(it["line"]["w"])
    else:
        sh.line.fill.background()
    if sh.has_text_frame:
        sh.text_frame.text = ""
    return sh


# 손질 메모 상자. 사용자가 PowerPoint 에서 찾아 손보고 지우는 것이라 문서의 어떤 톤과도 다른 노랑으로 눈에 띄게 둔다.
MEMO_FILL, MEMO_INK = "FFF1A8", "5C4400"
MEMO_W_MM = 62.0
MEMO_PT = 10
MEMO_CHAR_MM = 3.6  # 10pt 한글 한 자의 폭 안팎. 상자 높이를 어림하는 데만 쓴다
MEMO_LINE_MM = 4.6  # 10pt 줄 높이 안팎


def _add_memo(slide, memo: dict, size: pc.PageSize, Mm, Pt):
    """쪽 배치 파일이 data-pptx-memo 로 남긴 손질 메모를 그 요소의 왼쪽 위에 노란 상자로 둔다. 같은 글은 슬라이드 노트에도 있다."""
    from pptx.dml.color import RGBColor
    from pptx.enum.shapes import MSO_SHAPE
    from pptx.enum.text import MSO_ANCHOR, MSO_AUTO_SIZE
    text = f"손질 메모: {memo['t']}"
    per_line = max(8, int((MEMO_W_MM - 4) / MEMO_CHAR_MM))
    h = 3 + math.ceil(len(text) / per_line) * MEMO_LINE_MM
    x = min(max(memo["x"], 0.0), size.width_mm - MEMO_W_MM)
    y = min(max(memo["y"], 0.0), size.height_mm - h)
    sh = slide.shapes.add_shape(MSO_SHAPE.RECTANGLE, Mm(x), Mm(y), Mm(MEMO_W_MM), Mm(h))
    sh.name = "손질 메모"
    sh.shadow.inherit = False
    sh.fill.solid()
    sh.fill.fore_color.rgb = RGBColor.from_string(MEMO_FILL)
    sh.line.color.rgb = RGBColor.from_string(MEMO_INK)
    sh.line.width = Mm(0.3)
    tf = sh.text_frame
    tf.word_wrap = True
    tf.auto_size = MSO_AUTO_SIZE.NONE
    tf.margin_left = tf.margin_right = Mm(2)
    tf.margin_top = tf.margin_bottom = Mm(1.5)
    tf.vertical_anchor = MSO_ANCHOR.TOP
    r = tf.paragraphs[0].add_run()
    r.text = text
    r.font.size = Pt(MEMO_PT)
    r.font.color.rgb = RGBColor.from_string(MEMO_INK)
    return sh


def _add_line(slide, it: dict, Mm, ctx: Ctx):
    from pptx.enum.shapes import MSO_CONNECTOR
    from lxml import etree
    ln = slide.shapes.add_connector(MSO_CONNECTOR.STRAIGHT, Mm(it["x1"]), Mm(it["y1"]), Mm(it["x2"]), Mm(it["y2"]))
    ln.name = it.get("n", "line")
    _paint(ln.line.color, it["c"], ctx.pal.ref(it["c"], it.get("cv")))
    ln.line.width = Mm(it["w"])
    # 테마의 선 효과(그림자)를 물려받지 않는다. 머리카락선에 그림자가 붙으면 PDF 보다 굵고 어둡게 보인다
    spPr = ln._element.spPr
    if spPr.find(_q("a:effectLst")) is None:
        spPr.append(etree.Element(_q("a:effectLst")))
    return ln


def _paint(color_format, color, ref: str | None):
    """python-pptx 의 색 칸에 테마 칸이나 RGB 를 넣는다."""
    from pptx.dml.color import RGBColor
    from pptx.enum.dml import MSO_THEME_COLOR
    names = {"tx1": "TEXT_1", "tx2": "TEXT_2", "bg1": "BACKGROUND_1", "bg2": "BACKGROUND_2"}
    if ref:
        color_format.theme_color = getattr(MSO_THEME_COLOR, names.get(ref) or ref.upper().replace("ACCENT", "ACCENT_"))
    else:
        color_format.rgb = RGBColor(int(color[0]), int(color[1]), int(color[2]))


def _image_source(it: dict, project: Path):
    """img 의 src 를 python-pptx 가 받는 파일 경로나 바이트로. 프로젝트 기준 상대 경로를 절대 경로로 푼다."""
    src = it.get("src") or ""
    absu = it.get("abs") or ""
    path = None
    if src.startswith("data:"):
        head, _, b64 = src.partition(",")
        data = base64.b64decode(b64) if ";base64" in head else unquote(b64).encode("latin-1")
        return io.BytesIO(data), "data:"
    if absu.startswith("file:"):
        path = Path(unquote(urlparse(absu).path.lstrip("/")))
    elif src and not re.match(r"^[a-z]+:", src):
        path = (project / unquote(src)).resolve()
    if path is None or not path.exists():
        return None, src
    if path.suffix.lower() in DIRECT_IMAGE_EXT:
        return str(path), str(path)
    # webp, svg 등은 PNG 로 바꿔 넣는다
    try:
        from PIL import Image
        buf = io.BytesIO()
        Image.open(path).convert("RGBA").save(buf, format="PNG")
        buf.seek(0)
        return buf, str(path)
    except Exception:  # noqa: BLE001
        pass
    try:
        import pymupdf
        pix = pymupdf.open(str(path))[0].get_pixmap(dpi=200)
        return io.BytesIO(pix.tobytes("png")), str(path)
    except Exception:  # noqa: BLE001
        return None, str(path)


# ── 마스터와 레이아웃 ───────────────────────────────────────────────────────────

def _project_info(project: Path, n_pages: int) -> tuple[str, list[str]]:
    """문서 이름(analysis.md 의 프로젝트)과 쪽마다의 유형(content/NN.md 의 유형 머리). 모르면 폴더 이름과 '쪽'."""
    name, types = project.name, []
    try:
        sys.path.insert(0, str(HERE))
        import pfcontent as pc
        if (project / "analysis.md").exists():
            name = pc.parse_doc(project / "analysis.md").meta.get("프로젝트") or name
        files = sorted((project / "content").glob("*.md")) if (project / "content").exists() else []
        types = [pc.parse_page(f).type or OTHER_TYPE for f in files]
        types = [t if t in pc.TYPES else OTHER_TYPE for t in types]
    except Exception:  # noqa: BLE001
        pass
    types = (types + [OTHER_TYPE] * n_pages)[:n_pages]
    return name, types


def _reset_layouts(prs, names: list[str]) -> dict:
    """기본 레이아웃을 유형마다 하나씩 빈 레이아웃으로 바꾸고 남는 것은 지운다. 이름 → 레이아웃."""
    from pptx.oxml import parse_xml
    layouts = list(prs.slide_layouts)
    out = {}
    for i, name in enumerate(names):
        lay = layouts[min(i, len(layouts) - 1)]
        if name in out or lay in out.values():
            out[name] = lay  # 유형이 기본 레이아웃 수보다 많으면 마지막 것을 같이 쓴다
            continue
        el = lay._element
        for c in list(el):
            el.remove(c)
        for k in list(el.attrib):
            del el.attrib[k]
        el.set("preserve", "1")
        el.set("userDrawn", "1")
        fresh = parse_xml(
            f'<p:sldLayout {NSDECL}><p:cSld name=""><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
            '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'
            '</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>')
        for c in list(fresh):
            el.append(c)
        el.find(_q("p:cSld")).set("name", name)
        out[name] = lay
    for lay in layouts:
        if lay not in out.values():
            prs.slide_layouts.remove(lay)
    return out


def _setup_master(prs, name: str, data: dict, pal: Palette, fonts: Fonts, size: pc.PageSize, Mm):
    """마스터의 이름, 바탕(종이색 테마 칸), 제목과 본문 자리 표시자, 글자 스타일. 날짜, 바닥글, 번호 자리 표시자는 지운다."""
    page_w, page_h = size.width_mm, size.height_mm
    from pptx.oxml import parse_xml
    master = prs.slide_master
    el = master._element
    cSld = el.find(_q("p:cSld"))
    cSld.set("name", name)
    old_bg = cSld.find(_q("p:bg"))
    if old_bg is not None:
        cSld.remove(old_bg)
    pages = data.get("pages") or []
    paper = pages[0].get("bg") if pages else None
    # 테마를 쓰지 못했으면 종이색을 RGB 로 칠한다
    fill = '<a:schemeClr val="bg1"/>' if pal.ref(paper, pages[0].get("bgv") if pages else None) == "bg1" or not paper else f'<a:srgbClr val="{_hex(paper)}"/>'
    cSld.insert(0, parse_xml(f'<p:bg {NSDECL}><p:bgPr><a:solidFill>{fill}</a:solidFill><a:effectLst/></p:bgPr></p:bg>'))
    styles = data.get("styles") or {}
    title_st, body_st = styles.get("title"), styles.get("body")
    pad = pages[0].get("pad") if pages else None
    t_item = _first_title(pages, title_st)
    # 본문 자리 표시자의 아래 끝. 쪽 아래 절반에 있는 뼈대(쪽번호 줄)의 위에서 멈춘다
    foot_tops = [min(it.get("y", page_h), it.get("y1", page_h), it.get("y2", page_h))
                 for pg in pages for it in pg.get("items", []) if it.get("fr")]
    foot_tops = [y for y in foot_tops if y > page_h / 2]
    from pptx.enum.shapes import PP_PLACEHOLDER
    for sp in list(master.placeholders):
        if sp.placeholder_format.type in (PP_PLACEHOLDER.DATE, PP_PLACEHOLDER.FOOTER, PP_PLACEHOLDER.SLIDE_NUMBER):
            sp._element.getparent().remove(sp._element)
    for sp in master.placeholders:
        bp = sp._element.txBody.find(_q("a:bodyPr"))
        for k in ("lIns", "tIns", "rIns", "bIns"):
            bp.set(k, "0")
        bp.set("anchor", "t")
        is_title = sp.placeholder_format.type == PP_PLACEHOLDER.TITLE
        if is_title and t_item:
            sp.left, sp.top, sp.width, sp.height = Mm(t_item["x"]), Mm(t_item["y"]), Mm(t_item["w"]), Mm(t_item["h"])
        elif not is_title and pad:  # 본문. 울타리 안, 제목 아래
            top = (t_item["y"] + t_item["h"] + 4) if t_item else pad[0]
            bottom = min(foot_tops + [page_h - pad[2]])
            sp.left, sp.top = Mm(pad[3]), Mm(top)
            sp.width, sp.height = Mm(page_w - pad[1] - pad[3]), Mm(max(bottom - top, 10))
    tx = el.find(_q("p:txStyles"))
    faces = ("+mj", "+mn") if fonts.head and fonts.body else (None, None)
    for tag, st, face in (("p:titleStyle", title_st, faces[0]), ("p:bodyStyle", body_st, faces[1])):
        if not st:
            continue
        sty = tx.find(_q(tag))
        old = sty.find(_q("a:lvl1pPr"))
        new = _style_ppr(sty, "a:lvl1pPr", st, pal, face)
        if old is not None:
            old.addprevious(new)
            sty.remove(old)


def _first_title(pages: list, title_st: dict | None):
    """마스터 제목 자리 표시자의 자리. 제목 스타일과 같은 크기인 첫 쪽 제목."""
    for pg in pages:
        for it in pg.get("items", []):
            if it.get("role") == "title" and (not title_st or abs(it["runs"][0].get("size", 0) - title_st["size"]) < 0.01):
                return it
    return None


def _next_id(spTree) -> int:
    ids = [int(e.get("id")) for e in spTree.iter(_q("p:cNvPr")) if (e.get("id") or "").isdigit()]
    return max(ids + [1]) + 1


def _make_placeholder(sp, ph_type: str, idx: int | None, keep_xfrm: bool):
    """슬라이드의 글 상자를 자리 표시자로. 모양과 글의 꼴은 슬라이드에 그대로 두어 보이는 것은 같다."""
    nv = sp.find(_q("p:nvSpPr"))
    c = nv.find(_q("p:cNvSpPr"))
    c.attrib.pop("txBox", None)
    if c.find(_q("a:spLocks")) is None:
        _sub(c, "a:spLocks", noGrp=1)
    nvPr = nv.find(_q("p:nvPr"))
    ph = _sub(nvPr, "p:ph", type=ph_type)
    nvPr.insert(0, ph)
    if idx is not None:
        ph.set("idx", str(idx))
        ph.set("sz", "quarter")
    if not keep_xfrm:
        x = sp.find(_q("p:spPr")).find(_q("a:xfrm"))
        if x is not None:
            x.getparent().remove(x)
    # 문단 끝 속성을 마지막 run 의 꼴로. 비어 있으면 자리 표시자의 스타일(제목 26pt 등)을 따르므로 문단마다 둔다
    for p in sp.iter(_q("a:p")):
        runs = [e for e in p if e.tag in (_q("a:r"), _q("a:fld"))]
        if not runs or p.find(_q("a:endParaRPr")) is not None:
            continue
        src = runs[-1].find(_q("a:rPr"))
        end = copy.deepcopy(src) if src is not None else None
        if end is not None:
            end.tag = _q("a:endParaRPr")
            p.append(end)


def _layout_placeholder(sp, ph_type: str, idx: int | None, prompt: str, name: str, new_id: int):
    """슬라이드의 글 상자를 본떠 레이아웃 자리 표시자를 만든다. 첫 문단과 첫 run 의 꼴이 lstStyle 이 되고 글은 안내 문구가 된다."""
    e = copy.deepcopy(sp)
    _make_placeholder(e, ph_type, idx, keep_xfrm=True)
    e.find(_q("p:nvSpPr")).find(_q("p:nvPr")).find(_q("p:ph")).set("hasCustomPrompt", "1")
    cnv = e.find(_q("p:nvSpPr")).find(_q("p:cNvPr"))
    cnv.set("id", str(new_id))
    cnv.set("name", name)
    body = e.find(_q("p:txBody"))
    p0 = body.find(_q("a:p"))
    pPr = p0.find(_q("a:pPr"))
    r0 = next((x for x in p0 if x.tag in (_q("a:r"), _q("a:fld"))), None)
    rPr = r0.find(_q("a:rPr")) if r0 is not None else None
    lst = body.find(_q("a:lstStyle"))
    for c in list(lst):
        lst.remove(c)
    lvl = copy.deepcopy(pPr) if pPr is not None else _sub(lst, "a:lvl1pPr")
    lvl.tag = _q("a:lvl1pPr")
    lvl.set("marL", "0")
    lvl.set("indent", "0")
    _sub(lvl, "a:buNone")
    if rPr is not None:
        d = copy.deepcopy(rPr)
        d.tag = _q("a:defRPr")
        d.attrib.pop("lang", None)
        lvl.append(d)
    lst.append(lvl)
    for p in body.findall(_q("a:p")):
        body.remove(p)
    p = _sub(body, "a:p")
    r = _sub(p, "a:r")
    _sub(r, "a:rPr", lang="ko-KR")
    _sub(r, "a:t").text = prompt
    return e


def _frame_sig(it: dict, n: int) -> str:
    """뼈대 도형의 같음을 견주는 열쇠. 쪽번호 숫자는 '#' 으로, 좌표는 0.01mm 로 맞춘다."""
    def norm(v):
        if isinstance(v, float):
            return round(v, 2)
        if isinstance(v, dict):
            return {k: norm(x) for k, x in v.items()}
        if isinstance(v, list):
            return [norm(x) for x in v]
        return v
    d = norm(it)
    for r in d.get("runs", []):
        parts = _pageno_parts(r["t"], n) if r.get("pg") else None
        if parts:
            r["t"] = parts[0] + "#" + parts[2]
    return json.dumps(d, sort_keys=True, ensure_ascii=False)


def _is_label_text(it: dict) -> bool:
    """라벨 안의 글(쪽마다 다른 문구). 쪽번호 숫자만 든 상자는 뼈대로 친다."""
    return it.get("k") == "text" and it.get("fr") == FRAME_LABEL and any(r["t"].strip() and not r.get("pg") for r in it.get("runs", []))


def _move_shape(sp, src_part, dst_part, dst_tree):
    """도형 하나를 마스터나 레이아웃으로 옮긴다(복사본). 그림이면 관계를 다시 잇는다. 필드 글은 PowerPoint 관례대로 ‹#›."""
    e = copy.deepcopy(sp)
    from pptx.opc.constants import RELATIONSHIP_TYPE as RT
    for blip in e.iter(_q("a:blip")):
        rid = blip.get(_q("r:embed"))
        if rid:
            blip.set(_q("r:embed"), dst_part.relate_to(src_part.related_part(rid), RT.IMAGE))
    for fld in e.iter(_q("a:fld")):
        if fld.get("type") == "slidenum":
            fld.find(_q("a:t")).text = "‹#›"
    e.find(".//" + _q("p:cNvPr")).set("id", str(_next_id(dst_tree)))
    dst_tree.append(e)


def _has_pageno(it: dict) -> bool:
    return any(r.get("pg") for r in it.get("runs", []))


def _lift_frames(prs, slides: list, types: list[str], layouts: dict) -> dict:
    """쪽의 뼈대(data-frame)를 마스터와 레이아웃으로 옮긴다.
    모든 슬라이드에서 같은 뼈대 도형은 마스터로, 한 유형의 모든 슬라이드에서 같으면 그 유형의 레이아웃으로 옮기고 슬라이드에서는 지운다.
    라벨 글자는 쪽마다 다르므로 슬라이드에 두고 레이아웃의 라벨 자리 표시자를 가리키게 한다. 쪽 제목(h1)은 제목 자리 표시자가 된다."""
    counts = {"master": 0, "layout": 0, "label": 0, "title": 0, "pageno_kept": False}
    # 0 을 채운 쪽번호('01')는 앞의 0 을 글로 두므로 1~9쪽과 10쪽부터의 상자가 다르다. 필드는 0 을 채우지 못한다.
    # 채운 0 의 길이가 쪽마다 다르면 쪽번호가 든 상자는 옮기지 않고 슬라이드에 둔다. 옮기면 10쪽부터 '010' 이 보인다
    pads = {(_pageno_parts(r["t"], i + 1) or ("?",))[0].strip()
            for i, (_s, placed) in enumerate(slides) for it, _sp in placed if it.get("fr")
            for r in it.get("runs", []) if r.get("pg")}
    keep_pageno = len(pads) > 1
    # 슬라이드마다 뼈대 도형의 열쇠 → 도형. 같은 열쇠가 한 쪽에 둘 있으면 차례 번호를 붙인다
    keyed: list[dict] = []
    for i, (slide, placed) in enumerate(slides):
        d: dict = {}
        for it, sp in placed:
            if not it.get("fr") or _is_label_text(it):
                continue
            if keep_pageno and _has_pageno(it):
                counts["pageno_kept"] = True
                continue
            k = _frame_sig(it, i + 1)
            j = 0
            while (k, j) in d:
                j += 1
            d[(k, j)] = sp
        keyed.append(d)
    by_type: dict[str, list[int]] = {}
    for i, t in enumerate(types):
        by_type.setdefault(t, []).append(i)
    master = prs.slide_master
    m_tree = master._element.find(_q("p:cSld")).find(_q("p:spTree"))
    every = set.intersection(*(set(d) for d in keyed)) if keyed else set()
    for key in sorted(every, key=lambda k: list(keyed[0]).index(k)):
        _move_shape(keyed[0][key], slides[0][0].part, master.part, m_tree)
        for d in keyed:
            sp = d.pop(key)
            sp.getparent().remove(sp)
        counts["master"] += 1
    for t, idxs in by_type.items():
        lay = layouts[t]
        l_tree = lay._element.find(_q("p:cSld")).find(_q("p:spTree"))
        common = set.intersection(*(set(keyed[i]) for i in idxs))
        first = idxs[0]
        for key in sorted(common, key=lambda k: list(keyed[first]).index(k)):
            _move_shape(keyed[first][key], slides[first][0].part, lay.part, l_tree)
            for i in idxs:
                sp = keyed[i].pop(key)
                sp.getparent().remove(sp)
            counts["layout"] += 1
        # 제목 자리 표시자와 라벨 자리 표시자. 레이아웃 것은 그 유형의 첫 슬라이드를 본뜬다
        first_placed = slides[first][1]
        t_sp = next((sp for it, sp in first_placed if it.get("role") == "title"), None)
        if t_sp is not None:
            l_tree.append(_layout_placeholder(t_sp, "title", None, "제목", "제목", _next_id(l_tree)))
        label_first = [(it, sp) for it, sp in first_placed if _is_label_text(it)]
        for j, (it, sp) in enumerate(label_first):
            l_tree.append(_layout_placeholder(sp, "body", LABEL_PH_IDX + j, "라벨", "라벨" if not j else f"라벨 {j + 1}", _next_id(l_tree)))
        ref_xfrm = [_xfrm(sp) for _it, sp in label_first]
        for i in idxs:
            for it, sp in slides[i][1]:
                if it.get("role") == "title":
                    _make_placeholder(sp, "title", None, keep_xfrm=True)
                    counts["title"] += 1
            labels = [(it, sp) for it, sp in slides[i][1] if _is_label_text(it)]
            for j, (it, sp) in enumerate(labels[: len(label_first)]):
                # 한 줄, 왼쪽 맞춤이고 그 유형 첫 쪽의 라벨과 x, y, 높이가 같으면 접지 않게 하고 자리를 레이아웃에서 받는다.
                # 그래야 레이아웃에서 라벨을 옮기면 그 유형의 쪽들도 같이 옮겨진다
                follow = it.get("nl", 1) == 1 and it.get("align") == "l" and _xfrm(sp)[:2] == ref_xfrm[j][:2] and _xfrm(sp)[3] == ref_xfrm[j][3]
                if follow:
                    sp.find(_q("p:txBody")).find(_q("a:bodyPr")).set("wrap", "none")
                _make_placeholder(sp, "body", LABEL_PH_IDX + j, keep_xfrm=not follow)
                counts["label"] += 1
    # 레이아웃의 라벨 자리 표시자도 접지 않게(첫 쪽 라벨 폭에 묶이지 않게)
    for lay in {id(v): v for v in layouts.values()}.values():
        for sp in lay._element.iter(_q("p:sp")):
            ph = sp.find(".//" + _q("p:ph"))
            if ph is not None and ph.get("idx") and int(ph.get("idx")) >= LABEL_PH_IDX:
                sp.find(_q("p:txBody")).find(_q("a:bodyPr")).set("wrap", "none")
    return counts


def _xfrm(sp) -> tuple:
    x = sp.find(_q("p:spPr")).find(_q("a:xfrm"))
    off, ext = x.find(_q("a:off")), x.find(_q("a:ext"))
    return int(off.get("x")), int(off.get("y")), int(ext.get("cx")), int(ext.get("cy"))


def build_pptx(data: dict, project: Path, out: Path, size: pc.PageSize) -> dict:
    if not data.get("pages"):
        raise SystemExit("오류: 측정한 쪽이 없다. portfolio.html 에 .page 가 있는지 본다")
    # 마스터와 레이아웃을 만들다 예상 못한 XML 로 실패하면, 마스터 없이 빈 레이아웃과 RGB, 서체 이름으로 다시 만든다
    master_error = None
    try:
        prs, info = _compose(data, project, size, with_master=True)
    except Exception as e:  # noqa: BLE001
        master_error = f"{type(e).__name__}: {e}"
        prs, info = _compose(data, project, size, with_master=False)
    info["master_error"] = master_error
    # 사용자가 손으로 고친 파일이 다시 내보내기로 사라지지 않게 이전 파일은 portfolio_prev.pptx 로 민다
    prev = None
    locked = f"오류: {out.name} 이 열려 있어 저장하지 못했다. PowerPoint 에서 닫고 다시 돌린다"
    if out.exists():
        prev = out.with_name("portfolio_prev.pptx")
        try:
            out.replace(prev)
        except PermissionError:
            raise SystemExit(locked) from None
    try:
        prs.save(str(out))
    except PermissionError:
        raise SystemExit(locked) from None
    info["prev"] = prev
    return info


def _compose(data: dict, project: Path, size: pc.PageSize, with_master: bool):
    """프레젠테이션을 짓는다. with_master 가 거짓이면 이전 방식이다(기본 마스터, 빈 레이아웃, RGB 색, 서체 이름)."""
    from pptx import Presentation
    from pptx.util import Emu, Mm, Pt

    prs = Presentation()
    prs.slide_width, prs.slide_height = Emu(size.width_emu), Emu(size.height_emu)
    pal, fonts = Palette(data.get("colors")), Fonts(data)
    name, types = _project_info(project, len(data["pages"]))
    styles = data.get("styles") or {}
    theme_ok = _write_theme(prs, name, pal, fonts, styles.get("body")) if fonts.body else False
    if not theme_ok or not with_master:
        # 테마를 쓰지 못했거나 마스터를 쓰지 않으면 run 과 도형이 테마를 가리키지 않게 한다. 색은 RGB, 서체는 이름으로 들어간다
        pal, fonts = Palette({}), Fonts({})
    if with_master:
        _setup_master(prs, name, data, pal, fonts, size, Mm)
        layouts = _reset_layouts(prs, list(dict.fromkeys(types)))
    else:
        layouts = {t: prs.slide_layouts[6] for t in types}  # 기본 템플릿의 빈 화면
    content_files = sorted((project / "content").glob("*.md")) if (project / "content").exists() else []
    order = {"rect": 0, "line": 1, "img": 2, "text": 3}
    missing_images: list[str] = []
    memo_count = 0
    slides = []  # (슬라이드, [(측정 항목, 도형 요소)])
    for i, pg in enumerate(data["pages"]):
        slide = prs.slides.add_slide(layouts[types[i]])
        ctx = Ctx(pal, fonts, i + 1)
        # 종이색이면 칠하지 않고 마스터의 바탕을 따른다
        if pg.get("bg") and pal.ref(pg["bg"], pg.get("bgv")) != "bg1":
            slide.background.fill.solid()
            _paint(slide.background.fill.fore_color, pg["bg"], pal.ref(pg["bg"], pg.get("bgv")))
        placed = []
        for it in sorted(pg["items"], key=lambda d: order.get(d["k"], 9)):
            k = it["k"]
            sh = None
            if k == "rect":
                sh = _add_rect(slide, it, Mm, ctx)
            elif k == "line":
                sh = _add_line(slide, it, Mm, ctx)
            elif k == "img":
                src, shown = _image_source(it, project)
                if src is None:
                    missing_images.append(f"{i + 1:02d}쪽: {shown}")
                    continue
                sh = slide.shapes.add_picture(src, Mm(it["x"]), Mm(it["y"]), Mm(it["w"]), Mm(it["h"]))
                sh.name = it.get("n", "img")
                crop = it.get("crop")
                if crop:  # object-fit:cover 가 자른 만큼 그림을 자른다
                    sh.crop_left, sh.crop_right = crop.get("l", 0), crop.get("r", 0)
                    sh.crop_top, sh.crop_bottom = crop.get("t", 0), crop.get("b", 0)
            elif k == "text":
                sh = _add_text(slide, it, Mm, Pt, ctx)
            if sh is not None:
                placed.append((it, sh._element))
        slides.append((slide, placed))
        cname = content_files[i].name if i < len(content_files) else ""
        notes = [f"{i + 1}쪽 — content/{cname}" if cname else f"{i + 1}쪽"]
        for memo in pg.get("memos") or []:
            _add_memo(slide, memo, size, Mm, Pt)
            notes.append(f"손질 메모: {memo['t']}")
            memo_count += 1
        slide.notes_slide.notes_text_frame.text = "\n".join(notes)
    if with_master:
        lifted = _lift_frames(prs, slides, types, layouts)
    else:
        lifted = {"master": 0, "layout": 0, "label": 0, "title": 0, "pageno_kept": False}
    # 슬라이드에 남은 도형만 센다. 마스터와 레이아웃으로 옮긴 것은 lifted 에 있다
    counts = {"rect": 0, "line": 0, "img": 0, "text": 0}
    for _slide, placed in slides:
        for it, sp in placed:
            if sp.getparent() is not None:
                counts[it["k"]] = counts.get(it["k"], 0) + 1
    used = {t: types.count(t) for t in dict.fromkeys(types)} if with_master else {}
    return prs, {"pages": len(data["pages"]), "theme_ok": theme_ok, "missing_images": missing_images, "counts": counts,
                 "layouts": used, "lifted": lifted, "theme_colors": sorted(pal.present), "memos": memo_count}


def _font_notes(data: dict) -> list[str]:
    """테마 글꼴을 따르지 않는 한글과, CSS 에 쓸 서체 이름이 없어 본문 서체로 넣은 글을 알리는 줄."""
    fonts = Fonts(data)
    direct: dict[str, list[str]] = {}
    unnamed: list[str] = []
    for i, pg in enumerate(data["pages"]):
        for it in pg["items"]:
            if it["k"] != "text":
                continue
            text = "".join(r["t"] for r in it["runs"]).strip()
            spot = f"{i + 1}쪽 {it.get('n', '')} '{text[:NOTE_TEXT_CHARS]}'"
            title = it.get("role") == "title"
            for font in {fonts.slots(r, title)["a:ea"] for r in it["runs"] if HANGUL_RE.search(r["t"])}:
                if not font.startswith("+"):
                    direct.setdefault(font, []).append(spot)
            if any(r.get("sub") for r in it["runs"]):
                unnamed.append(spot)

    def sample(spots: list[str]) -> str:
        return ", ".join(spots[:NOTE_SAMPLES]) + (" 등" if len(spots) > NOTE_SAMPLES else "")

    out = [f"알림: 한글이 테마 글꼴이 아니라 '{font}'(으)로 들어간 글 상자 {len(spots)}개 — {sample(spots)}. 톤의 서체여야 하면 CSS 를 var(--f-body) 로 고치고 다시 내보낸다"
           for font, spots in direct.items()]
    if unnamed:
        out.append(f"알림: CSS 에 이 PC 에서 쓸 서체 이름이 없어 본문 서체로 넣은 글 상자 {len(unnamed)}개 — {sample(unnamed)}. PDF 에는 시스템 서체로 보이므로 CSS 를 var(--f-body) 로 고친다")
    return out


def export(project: Path) -> Path:
    try:
        import pptx  # noqa: F401
    except ModuleNotFoundError:
        raise SystemExit("오류: python-pptx 가 없다. uv run 에 --with python-pptx 를 더한다") from None
    size = page_size(project)
    data = measure(project, size)
    out = project / "portfolio.pptx"
    info = build_pptx(data, project, out, size)
    c = info["counts"]
    print(f"만듦: {out} ({info['pages']}쪽, 슬라이드에 글 상자 {c['text']}, 사각형 {c['rect']}, 선 {c['line']}, 그림 {c['img']})")
    lf = info["lifted"]
    if info["master_error"]:
        print(f"알림: 마스터와 레이아웃을 만들지 못해 이전 방식(기본 마스터, 빈 레이아웃, RGB 색, 서체 이름)으로 내보냈다 — {info['master_error']}")
    else:
        lay = ", ".join(f"{t} {n}쪽" for t, n in info["layouts"].items())
        print(f"레이아웃: {lay}. 뼈대 도형을 마스터로 {lf['master']}개, 레이아웃으로 {lf['layout']}개 옮겼다. 라벨 자리 표시자 {lf['label']}, 제목 자리 표시자 {lf['title']}")
    if lf.get("pageno_kept"):
        print("알림: 0 을 채운 쪽번호가 10쪽을 넘어 쪽번호가 든 뼈대는 슬라이드마다 두었다. 새 슬라이드에는 쪽번호가 나오지 않는다")
    if info.get("prev"):
        print(f"알림: 이전 {out.name} 은 {info['prev'].name} 으로 밀었다. 손으로 고친 것이면 다른 이름으로 저장해 둔다")
    if not info["theme_ok"]:
        print("알림: 테마를 쓰지 못해 테마 색과 테마 글꼴은 Office 기본값이다. 글자와 도형에는 RGB 색과 서체 이름을 직접 넣었다")
    elif not info["theme_colors"]:
        print("알림: tokens.css 의 색 변수를 읽지 못해 테마 색 칸은 기본값이다. 글자와 도형의 색은 RGB 로 들어 있다")
    for note in _font_notes(data):
        print(note)
    for wf in data.get("webFonts") or []:
        print(f"알림: 웹폰트 '{wf}' 는 PowerPoint 를 여는 PC 에 설치돼 있어야 그대로 보인다")
    for m in info["missing_images"]:
        print(f"경고 그림을 넣지 못했다 — {m}")
    if info.get("memos"):
        print(f"알림: 손질 메모 {info['memos']}개를 노란 상자와 슬라이드 노트로 넣었다. PowerPoint 에서 손본 뒤 상자를 지운다")
    return out


# ── 확인 (--check) ─────────────────────────────────────────────────────────────

def pptx_to_pdf(pptx_path: Path, pdf_path: Path) -> str:
    """PowerPoint 가 있으면 COM 으로 PDF 를 뽑는다. 창 없이 열고, 우리가 띄운 PowerPoint 만 닫는다.
    사용자가 PowerPoint 를 이미 쓰고 있으면 그 인스턴스에 붙어 문서만 열고 닫는다. 그래서 check() 는 사본을 넘긴다.
    돌려주는 값: ok, no_powerpoint, 또는 오류 글."""
    q = lambda s: str(s).replace("'", "''")  # noqa: E731
    ps = f"""
$ErrorActionPreference = 'Stop'
$was = @(Get-Process POWERPNT -ErrorAction SilentlyContinue).Count -gt 0
try {{ $app = New-Object -ComObject PowerPoint.Application }} catch {{ Write-Output 'NO_POWERPOINT'; exit 0 }}
try {{
  $pres = $app.Presentations.Open('{q(pptx_path.resolve())}', -1, 0, 0)
  try {{ $pres.SaveAs('{q(pdf_path.resolve())}', 32) }} finally {{ $pres.Close() }}
  Write-Output 'OK'
}} finally {{
  if (-not $was) {{ try {{ $app.Quit() }} catch {{}} }}
  [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($app)
}}
"""
    enc = base64.b64encode(ps.encode("utf-16-le")).decode("ascii")
    try:
        r = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-EncodedCommand", enc], capture_output=True, timeout=240)
    except Exception as e:  # noqa: BLE001
        return f"PowerShell 실행 실패: {e}"
    out = r.stdout.decode("utf-8", "replace") + r.stderr.decode("utf-8", "replace")
    if "NO_POWERPOINT" in out:
        return "no_powerpoint"
    if "OK" in out and pdf_path.exists():
        return "ok"
    return "PowerPoint 변환 실패: " + out.strip()[-400:]


def check(project: Path, pptx_path: Path) -> int:
    import shutil
    pdf = project / "portfolio_pptx.pdf"
    # 사용자가 같은 portfolio.pptx 를 열어 두었으면 COM 의 Open 이 그 문서를 돌려주고 Close 가 그것을 닫는다. 사본을 연다.
    tmp = project / "_check.pptx"
    shutil.copyfile(pptx_path, tmp)
    try:
        status = pptx_to_pdf(tmp, pdf)
    finally:
        tmp.unlink(missing_ok=True)
    if status == "no_powerpoint":
        print("확인 건너뜀: 이 PC 에 PowerPoint 가 없다")
        return 0
    if status != "ok":
        print("경고 " + status)
        return 1
    print(f"만듦: {pdf} (PowerPoint 로 변환)")
    try:
        sys.path.insert(0, str(HERE))
        import build
        pngs = build.to_png(pdf, project / "render", prefix="pptx")
        print(f"만듦: {pngs[0].parent / 'pptx_NN.png'} ({len(pngs)}장). render/pf_NN.png 과 나란히 본다")
    except ImportError as e:
        print(f"알림: 모듈 {e.name} 이 없어 PNG 는 만들지 않았다 (--with pymupdf)")
    return 0


def main(argv: list[str]) -> int:
    args = [a for a in argv if not a.startswith("--")]
    flags = {a for a in argv if a.startswith("--")}
    if not args:
        print(__doc__)
        return 2
    project = Path(args[0]).resolve()
    out = export(project)
    if "--check" in flags:
        return check(project, out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
