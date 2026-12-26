"""Local PDF editor. Render through PDFKit on macOS and PDFium on Windows.

The installer packages this module with pypdf (BSD-3-Clause, see its LICENSE).
Page coordinates from Flutter use the displayed crop width/height as units,
measured from the top left, allowing x > 1 on an expanded note margin.
"""
import hashlib
import json
import math
import os
import re
import sys
import tempfile
from pathlib import Path

from pypdf import PdfReader, PdfWriter
from pypdf.generic import ArrayObject, DictionaryObject, FloatObject, NameObject, NumberObject, RectangleObject, TextStringObject


def digest(file):
    h = hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def array(values):
    return ArrayObject([FloatObject(v) for v in values])


def geometry(page):
    box = page.cropbox
    w, h = float(box.width), float(box.height)
    return (h, w) if page.rotation % 180 else (w, h)


def pdf_point(box, rotation, x, y):
    u, v = {0: (x, 1-y), 90: (y, x), 180: (1-x, y), 270: (1-y, 1-x)}[rotation % 360]
    return float(box.left) + u * float(box.width), float(box.bottom) + v * float(box.height)


def enlarged(box, rotation, fraction):
    x0, y0, x1, y1 = map(float, box)
    if rotation % 360 == 0:
        x1 += (x1-x0) * fraction
    elif rotation % 360 == 90:
        y1 += (y1-y0) * fraction
    elif rotation % 360 == 180:
        x0 -= (x1-x0) * fraction
    else:
        y0 -= (y1-y0) * fraction
    return RectangleObject((x0, y0, x1, y1))


def add_stroke(writer, original, item, margin):
    index = item["page"] - 1
    if not 0 <= index < len(original.pages):
        raise ValueError("页码无效")
    page = original.pages[index]
    pts = item["points"]
    if not pts or not all(math.isfinite(x) and math.isfinite(y) and 0<=x<=1+margin/100+1e-7 and 0<=y<=1 for x,y in pts):
        raise ValueError("笔迹超出页面")
    points = [pdf_point(page.cropbox, page.rotation, x, y) for x,y in pts]
    if all(p == points[0] for p in points):
        points.append((points[0][0]+0.05, points[0][1]+0.05))
    xs, ys = zip(*points)
    argb = int(item.get("argb", 0xff1f3b91))
    fraction = float(item.get("width", .003))
    if not math.isfinite(fraction) or fraction <= 0 or not 0 <= argb <= 0xffffffff:
        raise ValueError("笔迹样式无效")
    width = geometry(page)[0] * fraction
    rgb = [((argb >> shift) & 255) / 255 for shift in (16, 8, 0)]
    opacity = (argb >> 24) / 255
    square = bool(item.get("square"))
    marker = bool(item.get("marker"))
    rect = (min(xs)-width,min(ys)-width,max(xs)+width,max(ys)+width)
    annot = DictionaryObject({
        NameObject("/Type"): NameObject("/Annot"), NameObject("/Subtype"): NameObject("/Ink"),
        NameObject("/CoursiveInk"): NumberObject(1),
        NameObject("/Rect"): array(rect), NameObject("/F"): NumberObject(4),
        NameObject("/C"): array(rgb),
        NameObject("/CoursiveARGB"): NumberObject(argb),
        NameObject("/CoursiveWidth"): FloatObject(fraction),
        NameObject("/CoursiveSquare"): NumberObject(int(square)),
        NameObject("/CoursiveMarker"): NumberObject(int(marker)),
        NameObject("/BS"): DictionaryObject({NameObject("/W"):FloatObject(width),NameObject("/S"):NameObject("/S")}),
        NameObject("/InkList"): ArrayObject([array(v for p in points for v in p)]),
    })
    identity = item.get("id")
    if identity:
        annot[NameObject("/NM")] = TextStringObject("coursive:" + identity)
        annot[NameObject("/CoursiveGesture")] = TextStringObject(item.get("gesture") or identity)
    pressure = item.get("pressure") or [1.0] * len(pts)
    if len(pressure) != len(pts) or any(not 0 <= p <= 1 for p in pressure):
        raise ValueError("笔迹压感无效")
    if len(pressure) < len(points):
        pressure = pressure + [pressure[-1]]
    annot[NameObject("/CoursivePressure")] = array(pressure)
    # Explicit appearance for readers that don't synthesize ink appearances.
    from pypdf.generic import DecodedStreamObject
    appearance=DecodedStreamObject()
    appearance.update({NameObject("/Type"):NameObject("/XObject"),NameObject("/Subtype"):NameObject("/Form"),
                       NameObject("/BBox"):array([0,0,rect[2]-rect[0],rect[3]-rect[1]]),
                       NameObject("/Resources"):DictionaryObject()})
    style = DictionaryObject({NameObject("/Type"): NameObject("/ExtGState"),
                            NameObject("/CA"): FloatObject(opacity),
                            NameObject("/BM"): NameObject("/Darken" if marker else "/Normal")})
    appearance["/Resources"][NameObject("/ExtGState")] = DictionaryObject({NameObject("/Pen"): style})
    ops = [f"/Pen gs {rgb[0]:.6f} {rgb[1]:.6f} {rgb[2]:.6f} RG {width:.5f} w {2 if square else 1} J 1 j"]
    for i, ((x, y), (u, v)) in enumerate(zip(points, points[1:])):
        scale = 1 if marker else .35 + .325 * (pressure[i] + pressure[i + 1])
        ops.append(f"{width * scale:.5f} w {x-rect[0]:.5f} {y-rect[1]:.5f} m "
                   f"{u-rect[0]:.5f} {v-rect[1]:.5f} l S")
    appearance.set_data(("\n".join(ops)+"\n").encode())
    annot[NameObject("/AP")]=DictionaryObject({NameObject("/N"):writer._add_object(appearance)})
    writer.add_annotation(index,annot)


def managed(page):
    for i, ref in enumerate(page.get("/Annots") or []):
        annotation = ref.get_object()
        if annotation.get("/Subtype") == "/Ink" and annotation.get("/CoursiveInk") == 1:
            yield i, annotation


def read_points(page, coords):
    box = page.cropbox
    result = []
    for x,y in zip(coords[::2],coords[1::2]):
        u = (float(x)-float(box.left))/float(box.width)
        v = (float(y)-float(box.bottom))/float(box.height)
        a,b = {0:(u,1-v),90:(v,u),180:(1-u,v),270:(1-v,1-u)}[page.rotation%360]
        result.append([a,b])
    return result


def handle(op, source, dest):
    original=PdfReader(source)
    if original.is_encrypted or not 1 <= len(original.pages) <= 5000:
        raise ValueError("无法编辑加密 PDF 或超大文档")
    exists=dest.exists()
    doc=PdfReader(dest) if exists else original
    origin=digest(source)
    meta=doc.metadata or {}
    if exists and (meta.get("/CoursiveSourceSHA256")!=origin or len(doc.pages)!=len(original.pages)):
        raise ValueError("同名批注文件与当前原件不匹配")
    old=int(meta.get("/CoursiveRightMargin",0)) if exists else 0
    rev=digest(dest) if exists else ""
    if op=="info":
        ink = []
        if exists:
            for n,(page,ref) in enumerate(zip(doc.pages,original.pages),1):
                for index,mark in managed(page):
                    for coords in mark["/InkList"]:
                        ink.append(dict(page=n, index=index, points=read_points(ref,coords),
                            id=str(mark.get("/NM", f"pdf-{n}-{index}")).removeprefix("coursive:"),
                            gesture=mark.get("/CoursiveGesture"),
                            pressure=[float(p) for p in mark.get("/CoursivePressure", [])],
                            argb=int(mark.get("/CoursiveARGB", 0xff1f3b91)),
                            width=float(mark.get("/CoursiveWidth", .003)),
                            square=bool(mark.get("/CoursiveSquare", 0)), marker=bool(mark.get("/CoursiveMarker", 0))))
        return dict(ink=ink,revision=rev,margin=old,canExpand=all(list(p.cropbox)==list(p.mediabox) for p in original.pages),sizes=[geometry(p) for p in original.pages])
    edit=json.load(sys.stdin)
    if edit["revision"]!=rev:
        raise ValueError("批注文件已被其他窗口修改；当前笔迹仍在窗口中")
    margin=edit["margin"]
    if margin not in (0,25,50) or margin<old:
        raise ValueError("白边不可缩小，以免裁掉笔迹")
    writer=PdfWriter(clone_from=doc)
    if margin!=old:
        for page,ref in zip(writer.pages,original.pages):
            if list(ref.cropbox)!=list(ref.mediabox):
                raise ValueError("此文件含隐藏的裁剪区域，无法安全扩边；可在原页上书写")
            box=enlarged(ref.cropbox,ref.rotation,margin/100)
            page.mediabox=box;page.cropbox=RectangleObject(box)
    strokes = edit["strokes"]
    names = {"coursive:" + row["id"] for row in strokes if row.get("id")}
    if exists:
        for page in writer.pages:
            for i, mark in reversed(list(managed(page))):
                if edit.get("replaceInk") or mark.get("/NM") in names:
                    del page.annotations[i]
    for stroke in strokes:
        add_stroke(writer,original,stroke,margin)
    writer.add_metadata({"/CoursiveSourceSHA256":origin,"/CoursiveRightMargin":str(margin)})
    with tempfile.NamedTemporaryFile(dir=dest.parent,prefix=".coursive-pdf-",delete=False) as tmp:
        staging=Path(tmp.name)
    try:
        writer.write(staging)
        if len(PdfReader(staging).pages)!=len(original.pages):
            raise ValueError("保存后页数不一致")
        os.replace(staging,dest)
    finally:
        staging.unlink(missing_ok=True)
    return dict(revision=digest(dest))


def navigation(source, request):
    reader = PdfReader(source)
    count = len(reader.pages)
    if reader.is_encrypted or not 1 <= count <= 5000:
        raise ValueError("PDF unavailable")
    query = str(request.get("query", "")).strip()
    if len(query) > 200:
        raise ValueError("search is too long")
    items = []
    if not query:
        pending = iter(reader.outline)
        parents = []
        while len(items) < 500 and len(parents) < 64:
            entry = next(pending, None)
            if entry is None:
                if not parents:
                    break
                pending = parents.pop()
            elif isinstance(entry, list):
                parents.append(pending)
                pending = iter(entry)
            else:
                page = reader.get_destination_page_number(entry)
                if page is not None and 0 <= page < count:
                    items.append(dict(page=page+1, title=str(entry.title)[:200]))
        return dict(items=items, next=0)
    first = int(request.get("from", 1))
    if not 1 <= first <= count:
        raise ValueError("invalid page")
    end = min(first + 15, count)
    for number in range(first, end+1):
        text = reader.pages[number-1].extract_text() or ""
        match = re.search(re.escape(query), text, re.IGNORECASE)
        if match:
            snippet = text[max(0, match.start()-36):match.end()+60]
            items.append(dict(page=number, title=" ".join(snippet.split())))
    return dict(items=items, next=end+1 if end < count else 0)


def main():
    op, *args = sys.argv[1:]
    windows_backend = None
    if sys.platform == "win32" and op in ("probe", "study", "render"):
        try:
            import pdf_windows as windows_backend
        except (ImportError, OSError):
            print("PDF 组件不可用：请重新安装包含 PDF 组件的 Windows 版", file=sys.stderr)
            sys.exit(69)
        if op == "probe":
            return
    src, dst, *rest = args
    source, dest = Path(src), Path(dst)
    if op == "navigation":
        print(json.dumps(navigation(source, json.load(sys.stdin))))
        return
    if op == "study" and windows_backend is not None:
        try:
            windows_backend.render_study(source, dest, int(rest[0]) if rest else None)
        except windows_backend.PageLimit:
            sys.exit(65)
        return
    if op == "render":
        if windows_backend is not None:
            chosen = dest if dest.is_file() and dest != source else source
            windows_backend.render_notes(chosen, int(rest[0]), rest[1] if len(rest) > 1 else "")
            return
        renderer=Path(sys.argv[0]).resolve().with_name("coursive-pdf-notes-render")
        os.execv(renderer, [str(renderer), str(dest if dest.is_file() and dest!=source else source), str(int(rest[0])), *rest[1:]])
    if op not in ("info","save") or source.resolve()==dest.resolve():
        raise ValueError("无效的 PDF 操作")
    # A persistent, private lock path prevents two first writes from racing.
    if sys.platform == "win32":
        lockdir = Path(os.environ.get("LOCALAPPDATA", Path.home())) / "Coursive/PDFLocks"
    else:
        lockdir = Path.home() / "Library/Caches/Coursive/PDFLocks"
    lockdir.mkdir(mode=0o700,parents=True,exist_ok=True)
    lock=lockdir/hashlib.sha256(os.fsencode(dest.resolve())).hexdigest()
    with lock.open("a+b") as stream:
        if sys.platform == "win32":
            import msvcrt
            stream.seek(0)
            msvcrt.locking(stream.fileno(), msvcrt.LK_LOCK, 1)
        else:
            import fcntl
            fcntl.flock(stream, fcntl.LOCK_EX if op == "save" else fcntl.LOCK_SH)
        print(json.dumps(handle(op,source,dest)))


if __name__=="__main__":
    try:
        main()
    except Exception as error:
        sys.exit(str(error))
