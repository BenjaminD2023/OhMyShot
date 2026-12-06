"""Draw screen-style charts and more tables with headless Chrome, at 1x and 2x, with their truth as JSON, for comparing
VLM packs (Docs/ocr.md › PaddleOCR-VL-1.8). Tables go beside tables.py's (same truth: rows of cells), charts to their own
folder (truth: {"rows": [[label, value, …], …], "labelled": bool}, a row a category, its values as written on the chart
when `labelled`, else only as the axis lets one estimate them).

charts.py TABLES_DIR CHARTS_DIR
"""
import html, json, subprocess, sys
from pathlib import Path

tables_out, charts_out = Path(sys.argv[1]).absolute(), Path(sys.argv[2]).absolute()
tables_out.mkdir(parents=True, exist_ok=True)
charts_out.mkdir(parents=True, exist_ok=True)
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
FONT = "-apple-system,'PingFang SC',sans-serif"
LIGHT = ("#1d1d1f", "#ffffff", "#d2d2d7", "#f5f5f7", "#6e6e73")
DARK = ("#e6e6e6", "#1e1e1e", "#3a3a3a", "#2a2a2a", "#9a9a9f")
COLORS = ["#0a84ff", "#ff9f0a", "#30d158", "#bf5af2", "#ff453a", "#64d2ff"]


def shoot(name, page, folder, bg, size="760,420"):
    (folder / f"{name}.html").write_text(page)
    for scale in (1, 2):
        png = folder / f"{name}_{scale}x.png"
        subprocess.run([CHROME, "--headless", "--disable-gpu", "--hide-scrollbars", f"--force-device-scale-factor={scale}",
                        f"--window-size={size}", f"--screenshot={png}", (folder / f"{name}.html").as_uri()],
                       capture_output=True, timeout=60)
        subprocess.run(["magick", str(png), "-trim", "-bordercolor", bg, "-border", str(10 * scale), "+repage", str(png)], check=True)


# Tables unlike tables.py's: no rules between cells, zebra rows, many columns in small type, a list of files.
TABLES = {
    "t-files-en": (False, "plain", 13, [["Name", "Date Modified", "Size", "Kind"],
                                        ["Invoice-2026-11.pdf", "Nov 30, 2026", "248 KB", "PDF Document"],
                                        ["Roadmap.key", "Dec 2, 2026", "18.4 MB", "Keynote Presentation"],
                                        ["screenshot.png", "Today", "1.2 MB", "PNG image"],
                                        ["notes.md", "Yesterday", "6 KB", "Markdown"],
                                        ["Archive.zip", "Oct 14, 2026", "312.7 MB", "ZIP archive"]]),
    "t-stocks-zh": (False, "zebra", 13, [["代码", "名称", "最新价", "涨跌幅", "成交量"],
                                         ["600519", "贵州茅台", "1,486.20", "+1.32%", "2.41万"],
                                         ["000858", "五粮液", "132.55", "-0.87%", "8.96万"],
                                         ["300750", "宁德时代", "246.10", "+2.05%", "15.3万"],
                                         ["601318", "中国平安", "52.38", "-0.15%", "31.7万"],
                                         ["002594", "比亚迪", "318.90", "+0.64%", "6.02万"]]),
    "t-wide-en": (False, "grid", 11, [["ID", "Customer", "Plan", "Seats", "MRR", "Start", "Renewal", "Status"],
                                      ["1042", "Acme Corp", "Team", "25", "$1,250", "2025-03-01", "2027-03-01", "Active"],
                                      ["1043", "Globex", "Business", "120", "$7,800", "2024-11-15", "2026-11-15", "Overdue"],
                                      ["1044", "Initech", "Team", "8", "$400", "2026-06-20", "2027-06-20", "Trial"],
                                      ["1045", "Umbrella", "Enterprise", "540", "$32,400", "2023-01-10", "2027-01-10", "Active"]]),
    "t-zebra-dark": (True, "zebra", 13, [["Job", "Branch", "Duration", "Result"],
                                         ["build-macos", "main", "6m 12s", "passed"],
                                         ["test-kit", "main", "11m 48s", "failed"],
                                         ["lint", "feature/ocr", "48s", "passed"],
                                         ["notarize", "release/0.2", "3m 05s", "skipped"],
                                         ["deploy-docs", "main", "1m 37s", "passed"]]),
    # Cells starting in lower case (file names, identifiers, commands), which a model may capitalize.
    "l-git": (False, "rule", 13, [["commit", "author", "message", "date"], ["3c0429f", "ray", "fix(overlay): rebuild panels", "2026-12-06"],
                                  ["d2e9636", "morax", "fix(all-in-one): dash covered edge", "2026-12-06"],
                                  ["5823ef9", "morax", "docs(changelog): restored areas", "2026-12-04"],
                                  ["2e478fa", "morax", "feat(menu-bar): launcher tiles", "2026-12-04"]]),
    "l-npm": (False, "rule", 13, [["package", "current", "wanted", "latest", "location"],
                                  ["react", "19.1.0", "19.1.2", "19.2.0", "node_modules/react"],
                                  ["typescript", "5.8.3", "5.8.3", "5.9.2", "node_modules/typescript"],
                                  ["vite", "6.3.5", "6.3.6", "7.1.4", "node_modules/vite"],
                                  ["eslint", "9.28.0", "9.35.0", "9.35.0", "node_modules/eslint"]]),
    "l-css": (False, "rule", 13, [["property", "value", "inherited"], ["display", "flex", "no"], ["color", "rgb(29, 29, 31)", "yes"],
                                  ["font-size", "13px", "yes"], ["margin-top", "auto", "no"], ["z-index", "10", "no"]]),
    "l-files": (False, "rule", 13, [["name", "size", "modified"], ["index.html", "4 KB", "today"], ["main.swift", "12 KB", "yesterday"],
                                    ["package.json", "1 KB", "2 days ago"], ["readme.md", "3 KB", "last week"],
                                    ["icon@2x.png", "88 KB", "last month"]]),
}
for tid, (dark, style, px, rows) in TABLES.items():
    fg, bg, line, head, _ = DARK if dark else LIGHT
    cell = {"plain": "border:none;border-bottom:1px solid transparent", "zebra": "border:none", "grid": f"border:1px solid {line}",
            "rule": "border:none;border-bottom:1px solid #e5e5ea"}[style]
    zebra = f"tr:nth-child(even) td{{background:{head}}}" if style == "zebra" else ""
    body = "".join("<tr>" + "".join((f"<th>{html.escape(c)}</th>" if i == 0 else f"<td>{html.escape(c)}</td>") for c in r) + "</tr>"
                   for i, r in enumerate(rows))
    page = f"""<!doctype html><meta charset=utf-8><style>
    body{{margin:0;background:{bg};color:{fg};font:{px}px {FONT}}}
    table{{border-collapse:collapse;margin:12px}} th,td{{{cell};padding:5px 12px;text-align:left}}
    th{{font-weight:600;border-bottom:1px solid {line}}} {zebra}</style><table>{body}</table>"""
    shoot(tid, page, tables_out, bg, "900,300")
    (tables_out / f"{tid}.json").write_text(json.dumps(rows, ensure_ascii=False))


def svg_bars(title, labels, series, names, unit, dark, labelled, horizontal=False, maximum=None):
    fg, bg, line, _, muted = DARK if dark else LIGHT
    w, h, left, top, right, bottom = 680, 360, 70 if not horizontal else 110, 50, 30, 50
    pw, ph = w - left - right, h - top - bottom
    maximum = maximum or max(v for s in series for v in s) * 1.15
    parts = [f'<text x="{w / 2}" y="26" text-anchor="middle" font-size="16" font-weight="600" fill="{fg}">{html.escape(title)}</text>']
    steps = 5
    for i in range(steps + 1):
        v = maximum * i / steps
        if horizontal:
            x = left + pw * i / steps
            parts.append(f'<line x1="{x}" y1="{top}" x2="{x}" y2="{top + ph}" stroke="{line}"/>')
            parts.append(f'<text x="{x}" y="{top + ph + 18}" text-anchor="middle" font-size="11" fill="{muted}">{v:g}{unit}</text>')
        else:
            y = top + ph - ph * i / steps
            parts.append(f'<line x1="{left}" y1="{y}" x2="{left + pw}" y2="{y}" stroke="{line}"/>')
            parts.append(f'<text x="{left - 8}" y="{y + 4}" text-anchor="end" font-size="11" fill="{muted}">{v:g}{unit}</text>')
    n, k = len(labels), len(series)
    band = (ph if horizontal else pw) / n
    bar = band * 0.7 / k
    for i, label in enumerate(labels):
        for j, s in enumerate(series):
            v = s[i]
            length = (pw if horizontal else ph) * v / maximum
            offset = i * band + band * 0.15 + j * bar
            if horizontal:
                y = top + offset
                parts.append(f'<rect x="{left}" y="{y}" width="{length}" height="{bar - 2}" rx="3" fill="{COLORS[j]}"/>')
                if labelled:
                    parts.append(f'<text x="{left + length + 6}" y="{y + bar / 2 + 3}" font-size="12" fill="{fg}">{v:g}{unit}</text>')
            else:
                x = left + offset
                parts.append(f'<rect x="{x}" y="{top + ph - length}" width="{bar - 2}" height="{length}" rx="3" fill="{COLORS[j]}"/>')
                if labelled:
                    parts.append(f'<text x="{x + bar / 2 - 1}" y="{top + ph - length - 6}" text-anchor="middle" font-size="12" fill="{fg}">{v:g}{unit}</text>')
        if horizontal:
            parts.append(f'<text x="{left - 8}" y="{top + i * band + band / 2 + 4}" text-anchor="end" font-size="12" fill="{fg}">{html.escape(label)}</text>')
        else:
            parts.append(f'<text x="{left + i * band + band / 2}" y="{top + ph + 20}" text-anchor="middle" font-size="12" fill="{fg}">{html.escape(label)}</text>')
    if names:
        for j, name in enumerate(names):
            x = w - right - 90 * (len(names) - j)
            parts.append(f'<rect x="{x}" y="34" width="10" height="10" rx="2" fill="{COLORS[j]}"/>'
                         f'<text x="{x + 14}" y="43" font-size="12" fill="{fg}">{html.escape(name)}</text>')
    return w, h, bg, parts


def svg_line(title, labels, values, unit, dark):
    fg, bg, line, _, muted = DARK if dark else LIGHT
    w, h, left, top, right, bottom = 680, 360, 70, 50, 40, 50
    pw, ph = w - left - right, h - top - bottom
    maximum = max(values) * 1.2
    parts = [f'<text x="{w / 2}" y="26" text-anchor="middle" font-size="16" font-weight="600" fill="{fg}">{html.escape(title)}</text>']
    for i in range(6):
        y = top + ph - ph * i / 5
        parts.append(f'<line x1="{left}" y1="{y}" x2="{left + pw}" y2="{y}" stroke="{line}"/>')
        parts.append(f'<text x="{left - 8}" y="{y + 4}" text-anchor="end" font-size="11" fill="{muted}">{maximum * i / 5:.1f}</text>')
    points = []
    for i, (label, v) in enumerate(zip(labels, values)):
        x = left + pw * (i + 0.5) / len(labels)
        y = top + ph - ph * v / maximum
        points.append((x, y))
        parts.append(f'<text x="{x}" y="{top + ph + 20}" text-anchor="middle" font-size="12" fill="{fg}">{html.escape(label)}</text>')
        parts.append(f'<text x="{x}" y="{y - 12}" text-anchor="middle" font-size="12" fill="{fg}">{v:g}{unit}</text>')
    parts.append(f'<polyline points="{" ".join(f"{x},{y}" for x, y in points)}" fill="none" stroke="{COLORS[0]}" stroke-width="2.5"/>')
    parts += [f'<circle cx="{x}" cy="{y}" r="4" fill="{COLORS[0]}"/>' for x, y in points]
    return w, h, bg, parts


def svg_pie(title, labels, values, dark):
    import math
    fg, bg, *_ = DARK if dark else LIGHT
    w, h, cx, cy, r = 680, 360, 250, 195, 130
    parts = [f'<text x="{w / 2}" y="26" text-anchor="middle" font-size="16" font-weight="600" fill="{fg}">{html.escape(title)}</text>']
    total, angle = sum(values), -math.pi / 2
    for i, (label, v) in enumerate(zip(labels, values)):
        a = 2 * math.pi * v / total
        x1, y1 = cx + r * math.cos(angle), cy + r * math.sin(angle)
        x2, y2 = cx + r * math.cos(angle + a), cy + r * math.sin(angle + a)
        parts.append(f'<path d="M{cx},{cy} L{x1},{y1} A{r},{r} 0 {1 if a > math.pi else 0} 1 {x2},{y2} Z" fill="{COLORS[i]}" stroke="{bg}" stroke-width="2"/>')
        angle += a
        y = 90 + i * 34
        parts.append(f'<rect x="440" y="{y - 11}" width="14" height="14" rx="3" fill="{COLORS[i]}"/>'
                     f'<text x="462" y="{y}" font-size="13" fill="{fg}">{html.escape(label)}  {v:g}%</text>')
    return w, h, bg, parts


CHARTS = {
    "c-bars-en": (svg_bars("Monthly signups", ["Jan", "Feb", "Mar", "Apr", "May", "Jun"], [[42, 57, 61, 48, 73, 80]], None, "", False, True),
                  [["Jan", "42"], ["Feb", "57"], ["Mar", "61"], ["Apr", "48"], ["May", "73"], ["Jun", "80"]], True),
    "c-bars-unlabelled": (svg_bars("Weekly active users (k)", ["Mon", "Tue", "Wed", "Thu", "Fri"], [[20, 35, 30, 45, 40]], None, "", False, False, maximum=50),
                          [["Mon", "20"], ["Tue", "35"], ["Wed", "30"], ["Thu", "45"], ["Fri", "40"]], False),
    "c-line-zh": (svg_line("季度营收（亿元）", ["Q1", "Q2", "Q3", "Q4"], [12.4, 15.1, 13.8, 18.6], "", False),
                  [["Q1", "12.4"], ["Q2", "15.1"], ["Q3", "13.8"], ["Q4", "18.6"]], True),
    "c-hbars-dark": (svg_bars("Browser share", ["Chrome", "Safari", "Edge", "Firefox", "Other"], [[64.2, 18.7, 5.3, 2.8, 9.0]], None, "%", True, True, horizontal=True, maximum=80),
                     [["Chrome", "64.2%"], ["Safari", "18.7%"], ["Edge", "5.3%"], ["Firefox", "2.8%"], ["Other", "9%"]], True),
    "c-grouped-en": (svg_bars("Sales by region", ["North", "South", "East", "West"], [[120, 98, 143, 87], [135, 104, 160, 95]], ["2025", "2026"], "", False, True),
                     [["North", "120", "135"], ["South", "98", "104"], ["East", "143", "160"], ["West", "87", "95"]], True),
    "c-pie-en": (svg_pie("Monthly budget", ["Rent", "Food", "Transport", "Savings", "Other"], [35, 22, 12, 18, 13], False),
                 [["Rent", "35%"], ["Food", "22%"], ["Transport", "12%"], ["Savings", "18%"], ["Other", "13%"]], True),
}
for cid, ((w, h, bg, parts), rows, labelled) in CHARTS.items():
    page = f"""<!doctype html><meta charset=utf-8><style>body{{margin:0;background:{bg};font-family:{FONT}}}</style>
    <svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" style="margin:12px">{"".join(parts)}</svg>"""
    shoot(cid, page, charts_out, bg)
    (charts_out / f"{cid}.json").write_text(json.dumps({"rows": rows, "labelled": labelled}, ensure_ascii=False))
print("ok")
