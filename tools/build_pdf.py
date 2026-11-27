"""Build the Canvas PDF: title page + REPORT.md + REVIEW.md + RUNBOOK.md (with screenshots).
Usage:  python tools/build_pdf.py [repo-url]
Writes  build/lab14-report.html, then print it with Chrome/Edge headless (see the end of this file).
"""
import re
import sys
from pathlib import Path

import markdown

ROOT = Path(__file__).resolve().parent.parent
REPO_URL = sys.argv[1] if len(sys.argv) > 1 else "https://github.com/&lt;your-login&gt;/lab14-review"


def md(path, demote_title=False):
    text = (ROOT / path).read_text(encoding="utf-8")
    # links to local files are useless on paper: keep the text, drop the link
    # (?<!!): leave images ![..](screenshots/..) alone
    text = re.sub(r"(?<!!)\[([^\]]+)\]\(((?:evidence|screenshots)/[^)]*|REVIEW\.md|RUNBOOK\.md|REPORT\.md)\)",
                  lambda m: m.group(1), text)
    # images: keep them (they are the screenshots)
    text = text.replace("](screenshots/", "](../screenshots/")
    if demote_title:
        text = re.sub(r"^# ", "## ", text, count=1, flags=re.M)
    return markdown.markdown(text, extensions=["tables", "fenced_code", "sane_lists"])


CSS = """
@page { size: A4; margin: 16mm 14mm 16mm 14mm; }
body { font-family: "Segoe UI", Arial, sans-serif; font-size: 10pt; line-height: 1.42; color: #1b1b1b; }
h1 { font-size: 20pt; margin: 0 0 6pt; }
h2 { font-size: 15pt; border-bottom: 2px solid #2b6cb0; padding-bottom: 3pt; margin-top: 18pt;
     break-after: avoid; }
h3 { font-size: 12pt; margin-top: 12pt; break-after: avoid; color: #1f4f82; }
.part > h2:first-child, .part > h1:first-child { break-before: page; }
p, li { orphans: 3; widows: 3; }
code { font-family: Consolas, monospace; font-size: 8.6pt; background: #f1f3f5; padding: 0 2px; border-radius: 3px; }
pre { background: #1e1e1e; color: #e6e6e6; padding: 7pt 9pt; border-radius: 5px; font-size: 8.2pt;
      line-height: 1.32; white-space: pre-wrap; word-break: break-all; break-inside: avoid; }
pre code { background: none; color: inherit; padding: 0; font-size: inherit; }
table { border-collapse: collapse; width: 100%; margin: 6pt 0 10pt; font-size: 8.4pt; break-inside: auto; }
tr { break-inside: avoid; }
th, td { border: 1px solid #c9d1d9; padding: 3pt 5pt; vertical-align: top; text-align: left; }
th { background: #eaf1f8; }
td code, th code { font-size: 7.8pt; }
blockquote { border-left: 4px solid #d69e2e; background: #fffbea; margin: 8pt 0; padding: 4pt 10pt; }
img { max-width: 100%; display: block; margin: 3pt auto 12pt; border: 1px solid #d0d7de; break-inside: avoid; }
p:has(> img) { break-inside: avoid; }
hr { border: 0; border-top: 1px solid #ddd; margin: 14pt 0; }
.cover { height: 250mm; display: flex; flex-direction: column; justify-content: center; }
.cover h1 { font-size: 26pt; line-height: 1.2; }
.cover .sub { font-size: 14pt; color: #444; margin-bottom: 26pt; }
.cover table { font-size: 11pt; width: auto; }
.cover td { border: none; padding: 3pt 14pt 3pt 0; }
.cover .toc { margin-top: 26pt; font-size: 11pt; }
"""

cover = f"""
<section class="cover">
  <h1>Lab Work 14 — High Availability,<br>Security and Cost Optimization</h1>
  <div class="sub">Local Alternative (Docker Compose "region") — incident review</div>
  <table>
    <tr><td><b>Student</b></td><td>Сапашев Артур (Sapashev Artur)</td></tr>
    <tr><td><b>Variant</b></td><td>Local Alternative (no AWS)</td></tr>
    <tr><td><b>Date</b></td><td>2026-11-27 (all times UTC)</td></tr>
    <tr><td><b>Repository</b></td><td>{REPO_URL}</td></tr>
  </table>
  <div class="toc"><b>Contents</b>
    <ol>
      <li>Report — Tasks 1–5, Explain answers, problems, secrets check</li>
      <li>Screenshots — every command, its output and result, with a caption</li>
      <li>Appendix A — REVIEW.md (the document for the head of IT)</li>
      <li>Appendix B — RUNBOOK.md (database failover)</li>
    </ol>
  </div>
</section>
"""

html = f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<title>Lab 14 — Sapashev Artur</title><style>{CSS}</style></head><body>
{cover}
<div class="part">{md("REPORT.md", demote_title=True)}</div>
<div class="part"><h2>Appendix A — REVIEW.md</h2>{md("REVIEW.md", demote_title=True)}</div>
<div class="part"><h2>Appendix B — RUNBOOK.md</h2>{md("RUNBOOK.md", demote_title=True)}</div>
</body></html>"""

out = ROOT / "build" / "lab14-report.html"
out.parent.mkdir(exist_ok=True)
out.write_text(html, encoding="utf-8")
print(out)
# Print:  chrome --headless=new --no-pdf-header-footer --print-to-pdf=build/lab14-report.pdf build/lab14-report.html
