#!/usr/bin/env python3
"""AI-authorship check for YouTD2 pull requests.

Scores the added lines of a pull request for how strongly they deviate
from this repository's measured house style toward generic AI-generated
text. The calibration comes from the codebase itself (measured
2026-12-16, 707 first-party GDScript files, ~7,100 comment lines):

* Em/en dashes, curly quotes, the ellipsis character and emoji appear
  exactly zero times in src/, tools/ and the README.
* A list of generic AI-fluff words (delve, leverage, seamless, robust,
  comprehensive, crucial, furthermore, moreover, additionally, utilize,
  facilitate, streamline, enhance, elegant, intuitive, ...) also
  appears zero times; the house vocabulary is plain technical English.
* Comments are 15.4% of lines; a comment block averages 2.7 lines and
  15.7 words; a comment line averages 41 characters (p95: 60).
* House markers are everywhere: NOTE tags on 18% of comment lines,
  "because" explanations (291), references to the original game and
  JASS (715 combined), Public/Private banner sections (419).

The score is a heuristic, not a probability: no detector can certify
authorship. It is deliberately hard to reach the rejection threshold.
Exceeding 90 requires foreign typography, foreign vocabulary, generic
explanatory templates, over-documentation, uniform prose and a total
absence of house markers, all in the same change, on enough added
material to judge. Code that follows the house style scores low no
matter who or what wrote it, which is the point: the gate rejects
foreign-looking contributions, and the maintainer can override a
false positive with the `ai-check-override` label.

Usage:
    ai_authorship_check.py --base <sha> --head <sha>   # CI mode
    ai_authorship_check.py --diff-file <path>           # local mode
    ai_authorship_check.py --stdin < change.diff

Environment (optional, set by the workflow):
    PR_TITLE, PR_BODY, PR_LABELS (comma-separated)

Exit code: 1 when the score exceeds 90 and no override label is
present, 0 otherwise.
"""

import argparse
import math
import os
import re
import subprocess
import sys
from collections import Counter

THRESHOLD = 90
OVERRIDE_LABEL = "ai-check-override"

# Words and phrases with zero occurrences in the measured corpus.
FLUFF = [
    "delve", "leverage", "seamless", "seamlessly", "robust",
    "comprehensive", "crucial", "furthermore", "moreover",
    "additionally", "utilize", "utilise", "facilitate", "streamline",
    "enhance", "elegant", "intuitive", "cutting-edge",
    "state-of-the-art", "ensure that", "in order to",
    "responsible for", "wide range of", "when it comes to",
    "plays a crucial role", "plays a vital role", "in conclusion",
    "worth noting", "important to note", "deep dive", "game-changer",
    "game changer", "unlock", "harness", "landscape", "realm",
    "testament", "underscores", "showcases", "pivotal", "vibrant",
    "boasts", "fosters", "garner", "intricate", "meticulous",
]

# Generic explanatory templates; rare or absent in the corpus
# ("This function" 8, "This class" 6, "helper" 12, "Make sure" 5).
TEMPLATES = [
    r"this (function|method|class|script|module) (is|was|will be)",
    r"helper function", r"utility function", r"this ensures",
    r"this allows", r"this enables", r"here,? we\b", r"let's\b",
    r"we need to", r"make sure to", r"note that this",
    r"the above (code|function)", r"as (mentioned|noted) (above|earlier)",
    r"in this (section|guide|document),? we",
]

TYPOGRAPHY = {
    "em dash": "—",
    "en dash": "–",
    "curly double quote": "“",
    "curly closing quote": "”",
    "curly apostrophe": "’",
    "ellipsis character": "…",
}
EMOJI_RE = re.compile(
    "[\U0001F300-\U0001FAFF\u2600-\u27BF\uFE0F]"
)


def parse_diff(diff_text):
    """Return {path: [added lines]} for .gd and .md files."""
    added = {}
    current = None
    for line in diff_text.splitlines():
        if line.startswith("+++ b/"):
            current = line[6:].strip()
            if not (current.endswith(".gd") or current.endswith(".md")):
                current = None
            continue
        if line.startswith("+++ ") or line.startswith("--- "):
            continue
        if current is not None and line.startswith("+"):
            added.setdefault(current, []).append(line[1:])
    return added


def prose_of(added):
    """Extract prose lines: GDScript comments and Markdown text."""
    prose = []
    gd_lines = []
    comment_lines = []
    for path, lines in added.items():
        if path.endswith(".gd"):
            gd_lines.extend(lines)
            for ln in lines:
                s = ln.strip()
                if s.startswith("#"):
                    comment_lines.append(s.lstrip("#").strip())
        elif path.endswith(".md"):
            in_fence = False
            for ln in lines:
                if ln.strip().startswith("```"):
                    in_fence = not in_fence
                    continue
                if not in_fence and ln.strip():
                    prose.append(ln.strip())
    return gd_lines, comment_lines, prose


def comment_blocks(gd_lines):
    blocks, cur = [], []
    for ln in gd_lines:
        if ln.strip().startswith("#"):
            cur.append(ln)
        elif cur:
            blocks.append(cur)
            cur = []
    if cur:
        blocks.append(cur)
    return blocks


def score(added, pr_text):
    gd_lines, comment_lines, md_prose = prose_of(added)
    prose_lines = comment_lines + md_prose
    prose_text = "\n".join(prose_lines)
    if pr_text:
        prose_text += "\n" + pr_text
    all_added_text = "\n".join(
        ln for lines in added.values() for ln in lines
    )
    if pr_text:
        all_added_text += "\n" + pr_text
    lower = prose_text.lower()
    words = re.findall(r"[A-Za-z][A-Za-z'-]*", prose_text)
    signals = []  # (points, label)
    total = 0.0

    # 1. Foreign typography (max 25). Zero occurrences in the corpus.
    typo_points = 0.0
    for name, ch in TYPOGRAPHY.items():
        n = all_added_text.count(ch)
        if n:
            typo_points += 6 + min(n, 10)
            signals.append((f"{name} x{n}", "foreign typography"))
    n_emoji = len(EMOJI_RE.findall(all_added_text))
    if n_emoji:
        typo_points += 6 + min(n_emoji, 10)
        signals.append((f"emoji x{n_emoji}", "foreign typography"))
    total += min(typo_points, 25)

    # 2. AI-fluff vocabulary (max 30). Zero occurrences in the corpus.
    fluff_hits = []
    for term in FLUFF:
        if re.search(r"\b" + re.escape(term) + r"\b", lower):
            fluff_hits.append(term)
    if fluff_hits:
        total += min(3 * len(fluff_hits), 30)
        signals.append(
            (", ".join(sorted(fluff_hits)), "vocabulary absent from the codebase")
        )

    # 3. Generic explanatory templates (max 20).
    template_hits = [
        pat for pat in TEMPLATES if re.search(pat, lower)
    ]
    if template_hits:
        total += min(4 * len(template_hits), 20)
        signals.append(
            (f"{len(template_hits)} template patterns", "generic explanation style")
        )

    # 4. Over-documentation vs the house shape (max 20).
    over_points = 0.0
    gd_nonempty = [ln for ln in gd_lines if ln.strip()]
    if len(gd_nonempty) >= 40:
        ratio = len(comment_lines) / len(gd_nonempty)
        if ratio > 0.50:
            over_points += 8
            signals.append(
                (f"comment ratio {ratio:.0%} (house: 15%)", "over-documentation")
            )
        elif ratio > 0.35:
            over_points += 6
            signals.append(
                (f"comment ratio {ratio:.0%} (house: 15%)", "over-documentation")
            )
        elif ratio > 0.28:
            over_points += 3
            signals.append(
                (f"comment ratio {ratio:.0%} (house: 15%)", "over-documentation")
            )
    blocks = comment_blocks(gd_lines)
    if len(blocks) >= 3:
        mean_block = sum(len(b) for b in blocks) / len(blocks)
        if mean_block > 6:
            over_points += 5
            signals.append(
                (f"mean comment block {mean_block:.1f} lines (house: 2.7, p95: 6)",
                 "over-documentation")
            )
        elif mean_block > 4.5:
            over_points += 2.5
            signals.append(
                (f"mean comment block {mean_block:.1f} lines (house: 2.7)",
                 "over-documentation")
            )
    if len(comment_lines) >= 10:
        mean_len = sum(len(c) for c in comment_lines) / len(comment_lines)
        if mean_len > 75:
            over_points += 4
            signals.append(
                (f"mean comment line {mean_len:.0f} chars (house: 41, p95: 60)",
                 "over-documentation")
            )
        elif mean_len > 65:
            over_points += 2
            signals.append(
                (f"mean comment line {mean_len:.0f} chars (house: 41)",
                 "over-documentation")
            )
    if len(comment_lines) >= 20:
        doc_share = sum(
            1 for ln in gd_lines if ln.strip().startswith("##")
        ) / len(comment_lines)
        if doc_share > 0.60:
            over_points += 6
            signals.append(
                (f"doc comments are {doc_share:.0%} of comments "
                 "(house: 18%, concentrated in core files)",
                 "over-documentation")
            )
        elif doc_share > 0.40:
            over_points += 3
            signals.append(
                (f"doc comments are {doc_share:.0%} of comments (house: 18%)",
                 "over-documentation")
            )
    total += min(over_points, 20)

    # 5. Prose uniformity (max 10): many sentences, all the same length.
    sentences = [
        s for s in re.split(r"[.!?]+\s+", prose_text)
        if len(re.findall(r"[A-Za-z]+", s)) >= 4
    ]
    if len(sentences) >= 8:
        lens = [len(re.findall(r"[A-Za-z]+", s)) for s in sentences]
        mean = sum(lens) / len(lens)
        var = sum((x - mean) ** 2 for x in lens) / len(lens)
        cv = math.sqrt(var) / mean if mean else 0
        if cv < 0.35 and 14 <= mean <= 28:
            total += 10
            signals.append(
                (f"{len(sentences)} sentences, mean {mean:.0f} words, "
                 f"length variation {cv:.2f}", "uniform prose rhythm")
            )
        elif cv < 0.45 and 14 <= mean <= 28:
            total += 5
            signals.append(
                (f"{len(sentences)} sentences, mean {mean:.0f} words, "
                 f"length variation {cv:.2f}", "uniform prose rhythm")
            )

    # 6. Absence of house markers in a large change (max 10).
    house = {
        "NOTE tags": len(re.findall(r"\bNOTE\b", prose_text)),
        "because-explanations": len(re.findall(r"\bbecause\b", lower)),
        "original/JASS references": len(
            re.findall(r"\b(jass|original)\b", lower)
        ),
        "banner sections": len(re.findall(r"#{3,}", all_added_text)),
    }
    if len(gd_nonempty) >= 150:
        present = sum(1 for v in house.values() if v > 0)
        if present == 0:
            total += 10
            signals.append(
                ("no NOTE/because/JASS/banner markers in a large change",
                 "missing house markers")
            )
        elif present == 1:
            total += 5
            signals.append(
                ("only one kind of house marker in a large change",
                 "missing house markers")
            )

    # Negative evidence: house markers pull the score down.
    relief = 0.0
    relief += min(2 * house["NOTE tags"], 10)
    relief += min(1 * house["because-explanations"], 5)
    relief += min(3 * house["original/JASS references"], 9)
    relief += min(3 * house["banner sections"], 6)
    if re.search(r"\b(TODO|FIXME)\b", prose_text):
        relief += 2
    total = max(0.0, total - relief)
    if relief:
        signals.append(
            (f"house markers present ({house})", f"score relief -{relief:.0f}")
        )

    # Evidence gate: thin changes cannot be judged with certainty.
    evidence_lines = len(gd_nonempty) + len(md_prose)
    thin = evidence_lines < 60 and len(words) < 250
    capped = False
    if thin and total > THRESHOLD:
        total = float(THRESHOLD)
        capped = True

    return total, signals, {
        "gd_lines": len(gd_nonempty),
        "comment_lines": len(comment_lines),
        "md_lines": len(md_prose),
        "prose_words": len(words),
        "thin_evidence": thin,
        "capped": capped,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base")
    ap.add_argument("--head")
    ap.add_argument("--diff-file")
    ap.add_argument("--stdin", action="store_true")
    args = ap.parse_args()

    if args.base and args.head:
        diff = subprocess.run(
            ["git", "diff", "-U0", f"{args.base}...{args.head}"],
            capture_output=True, text=True, check=True,
        ).stdout
    elif args.diff_file:
        diff = open(args.diff_file, encoding="utf-8", errors="replace").read()
    elif args.stdin:
        diff = sys.stdin.read()
    else:
        ap.error("give --base/--head, --diff-file, or --stdin")

    added = parse_diff(diff)
    pr_text = "\n".join(
        x for x in [os.environ.get("PR_TITLE", ""), os.environ.get("PR_BODY", "")]
        if x
    )
    labels = [
        x.strip() for x in os.environ.get("PR_LABELS", "").split(",") if x.strip()
    ]

    total, signals, stats = score(added, pr_text)
    verdict = "REJECT" if total > THRESHOLD else "PASS"

    lines = []
    lines.append("AI-authorship check (house-style deviation score)")
    lines.append(
        f"Scored {stats['gd_lines']} added GDScript lines "
        f"({stats['comment_lines']} comment lines), "
        f"{stats['md_lines']} added Markdown lines, "
        f"{stats['prose_words']} prose words."
    )
    if signals:
        lines.append("Signals:")
        for what, kind in signals:
            lines.append(f"  - [{kind}] {what}")
    else:
        lines.append("Signals: none.")
    if stats["capped"]:
        lines.append(
            "Evidence is thin (small change), so the score is capped at "
            f"{THRESHOLD}: authorship cannot be judged on this little text."
        )
    lines.append(f"Score: {total:.0f}/100 (rejection threshold: over {THRESHOLD})")
    if verdict == "REJECT" and OVERRIDE_LABEL in labels:
        lines.append(
            f"Verdict: would reject, but the {OVERRIDE_LABEL} label is "
            "present, so the check passes on maintainer override."
        )
        verdict = "PASS (override)"
    elif verdict == "REJECT":
        lines.append(
            "Verdict: REJECT. The change reads as generic AI-generated "
            "text rather than this codebase's house style. Rewrite it in "
            "the house style (see docs/gdscript_style.md), or ask a "
            f"maintainer to apply the {OVERRIDE_LABEL} label if this is "
            "a false positive."
        )
    else:
        lines.append("Verdict: PASS.")
    report = "\n".join(lines)
    print(report)

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as fh:
            fh.write("## AI-authorship check\n\n```\n" + report + "\n```\n")

    return 1 if verdict == "REJECT" else 0


if __name__ == "__main__":
    sys.exit(main())
