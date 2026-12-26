#!/usr/bin/env python3
"""Writes the empty documents behind "New File" into Resources/Templates. Word, Excel and PowerPoint refuse files without content."""
import os, zipfile
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
os.makedirs("Resources/Templates", exist_ok=True)
X = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
APP = "application/vnd.openxmlformats-officedocument."
def types(parts):
    return X + '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>' + "".join(f'<Override PartName="/{p}" ContentType="{APP}{t}+xml"/>' for p, t in parts) + "</Types>"
def rels(items):
    return X + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' + "".join(f'<Relationship Id="rId{i}" Type="{REL}/{t}" Target="{f}"/>' for i, (t, f) in enumerate(items, 1)) + "</Relationships>"
def save(name, files):
    with zipfile.ZipFile("Resources/Templates/" + name, "w", zipfile.ZIP_DEFLATED) as out:
        for path, text in files: out.writestr(zipfile.ZipInfo(path, (2026, 1, 1, 0, 0, 0)), text, zipfile.ZIP_DEFLATED)

W = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
save("blank.docx", [
    ("[Content_Types].xml", types([("word/document.xml", "wordprocessingml.document.main"), ("word/styles.xml", "wordprocessingml.styles")])),
    ("_rels/.rels", rels([("officeDocument", "word/document.xml")])),
    ("word/document.xml", X + f'<w:document {W}><w:body><w:p/><w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1417" w:right="1417" w:bottom="1134" w:left="1417" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>'),
    ("word/styles.xml", X + f'<w:styles {W}><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Calibri" w:cs="Calibri"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="259" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style></w:styles>'),
    ("word/_rels/document.xml.rels", rels([("styles", "styles.xml")])),
])

S = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
save("blank.xlsx", [
    ("[Content_Types].xml", types([("xl/workbook.xml", "spreadsheetml.sheet.main"), ("xl/worksheets/sheet1.xml", "spreadsheetml.worksheet"), ("xl/styles.xml", "spreadsheetml.styles")])),
    ("_rels/.rels", rels([("officeDocument", "xl/workbook.xml")])),
    ("xl/workbook.xml", X + f'<workbook {S} xmlns:r="{REL}"><sheets><sheet name="1" sheetId="1" r:id="rId1"/></sheets></workbook>'),
    ("xl/_rels/workbook.xml.rels", rels([("worksheet", "worksheets/sheet1.xml"), ("styles", "styles.xml")])),
    ("xl/worksheets/sheet1.xml", X + f'<worksheet {S}><sheetData/></worksheet>'),
    ("xl/styles.xml", X + f'<styleSheet {S}><fonts count="1"><font><sz val="11"/><name val="Calibri"/><family val="2"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>'),
])

NS = f'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="{REL}" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"'
GROUP = '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'
def box(i, name, kind, x, y, w, h, place=True):
    where = f'<a:xfrm><a:off x="{x}" y="{y}"/><a:ext cx="{w}" cy="{h}"/></a:xfrm>' if place else ""
    shape = '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>' if place else ""
    return f'<p:sp><p:nvSpPr><p:cNvPr id="{i}" name="{name}"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="{kind}"/></p:nvPr></p:nvSpPr><p:spPr>{where}{shape}</p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang="en-US"/></a:p></p:txBody></p:sp>'
def tree(body): return f'<p:cSld><p:spTree>{GROUP}{body}</p:spTree></p:cSld>'
MAP = '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>'
def color(n, v): return f'<a:{n}><a:srgbClr val="{v}"/></a:{n}>'
colors = "".join(color(n, v) for n, v in [("dk1", "000000"), ("lt1", "FFFFFF"), ("dk2", "44546A"), ("lt2", "E7E6E6"), ("accent1", "4472C4"), ("accent2", "ED7D31"), ("accent3", "A5A5A5"), ("accent4", "FFC000"), ("accent5", "5B9BD5"), ("accent6", "70AD47"), ("hlink", "0563C1"), ("folHlink", "954F72")])
fill = '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
def font(n, f): return f'<a:{n}><a:latin typeface="{f}"/><a:ea typeface=""/><a:cs typeface=""/></a:{n}>'
theme = X + f'<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Blank"><a:themeElements><a:clrScheme name="Blank">{colors}</a:clrScheme><a:fontScheme name="Blank">{font("majorFont", "Calibri Light")}{font("minorFont", "Calibri")}</a:fontScheme><a:fmtScheme name="Blank"><a:fillStyleLst>{fill * 3}</a:fillStyleLst><a:lnStyleLst>' + "".join(f'<a:ln w="{w}">{fill}</a:ln>' for w in (6350, 12700, 19050)) + '</a:lnStyleLst><a:effectStyleLst>' + '<a:effectStyle><a:effectLst/></a:effectStyle>' * 3 + f'</a:effectStyleLst><a:bgFillStyleLst>{fill * 3}</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>'
title = (1524000, 1122363, 9144000, 2387600); sub = (1524000, 3602038, 9144000, 1655762)
master = X + f'<p:sldMaster {NS}><p:cSld><p:bg><p:bgPr><a:solidFill><a:schemeClr val="bg1"/></a:solidFill><a:effectLst/></p:bgPr></p:bg><p:spTree>{GROUP}{box(2, "Title", "title", 838200, 365125, 10515600, 1325563)}{box(3, "Text", "body", 838200, 1825625, 10515600, 4351338)}</p:spTree></p:cSld>{MAP}<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle><a:lvl1pPr algn="l"><a:defRPr sz="4400"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mj-lt"/></a:defRPr></a:lvl1pPr></p:titleStyle><p:bodyStyle><a:lvl1pPr algn="l"><a:defRPr sz="2800"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mn-lt"/></a:defRPr></a:lvl1pPr></p:bodyStyle><p:otherStyle/></p:txStyles></p:sldMaster>'
OVR = '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>'
save("blank.pptx", [
    ("[Content_Types].xml", types([("ppt/presentation.xml", "presentationml.presentation.main"), ("ppt/slideMasters/slideMaster1.xml", "presentationml.slideMaster"), ("ppt/slideLayouts/slideLayout1.xml", "presentationml.slideLayout"), ("ppt/slides/slide1.xml", "presentationml.slide"), ("ppt/theme/theme1.xml", "theme")])),
    ("_rels/.rels", rels([("officeDocument", "ppt/presentation.xml")])),
    ("ppt/presentation.xml", X + f'<p:presentation {NS}><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst><p:sldIdLst><p:sldId id="256" r:id="rId2"/></p:sldIdLst><p:sldSz cx="12192000" cy="6858000"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>'),
    ("ppt/_rels/presentation.xml.rels", rels([("slideMaster", "slideMasters/slideMaster1.xml"), ("slide", "slides/slide1.xml"), ("theme", "theme/theme1.xml")])),
    ("ppt/slideMasters/slideMaster1.xml", master),
    ("ppt/slideMasters/_rels/slideMaster1.xml.rels", rels([("slideLayout", "../slideLayouts/slideLayout1.xml"), ("theme", "../theme/theme1.xml")])),
    ("ppt/slideLayouts/slideLayout1.xml", X + f'<p:sldLayout {NS} type="title">{tree(box(2, "Title", "ctrTitle", *title) + box(3, "Subtitle", "subTitle", *sub))}{OVR}</p:sldLayout>'),
    ("ppt/slideLayouts/_rels/slideLayout1.xml.rels", rels([("slideMaster", "../slideMasters/slideMaster1.xml")])),
    ("ppt/slides/slide1.xml", X + f'<p:sld {NS}>{tree(box(2, "Title", "ctrTitle", 0, 0, 0, 0, False) + box(3, "Subtitle", "subTitle", 0, 0, 0, 0, False))}{OVR}</p:sld>'),
    ("ppt/slides/_rels/slide1.xml.rels", rels([("slideLayout", "../slideLayouts/slideLayout1.xml")])),
    ("ppt/theme/theme1.xml", theme),
])
