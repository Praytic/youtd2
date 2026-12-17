#!/usr/bin/env python3
"""AI-authorship check for YouTD2 pull request descriptions.

Scores only the pull request title and description, never the
committed files (owner's ruling, 2026-12-16). Code and documentation
in the diff are judged by the gdstyle gate and the Vale prose rules;
this check exists because a generic AI-written description tells the
reviewer nothing about what the author actually did or tested.

The calibration comes from this repository's measured house style
(2026-12-16, 707 first-party GDScript files, about 7,100 comment
lines, 25 Markdown files):

* Em/en dashes, curly quotes, the ellipsis character and emoji appear
  exactly zero times in src/, tools/ and the README.
* A list of generic AI-fluff words (delve, leverage, seamless,
  robust, comprehensive, crucial, furthermore, moreover,
  additionally, utilize, facilitate, streamline, enhance, elegant,
  intuitive, ...) also appears zero times. The house vocabulary is
  plain technical English.
* House prose is short and direct, explains why (because, 291
  times), and cites the original game and JASS (715 combined).

The score is a heuristic, not a probability: no detector can certify
authorship. It is deliberately hard to reach the rejection
threshold. Exceeding 90 requires foreign typography, foreign
vocabulary, generic PR templates, heavy markdown structure and
uniform prose rhythm in the same description, on enough text to
judge. Short descriptions are evidence-gated and cannot be
rejected. A maintainer can override a false positive with the
`ai-check-override` label. Code spans, fenced blocks, URLs and
quoted lines are stripped before scoring, so quoting foreign text
(for example listing the fluff words) does not count against the
author.

Usage:
    ai_description_check.py                 # CI: reads PR_TITLE,
                                            # PR_BODY, PR_LABELS
    ai_description_check.py --body-file <path> [--title <text>]
    ai_description_check.py --stdin < description.md

Exit code: 1 when the score exceeds 90 and no override label is
present, 0 otherwise.
"""

import argparse
import math
import os
import re
import sys

THRESHOLD = 90
OVERRIDE_LABEL = "ai-check-override"
MIN_WORDS_TO_REJECT = 60

# Words and phrases with zero occurrences in the measured corpus.
FLUFF = [
    "delve", "leverage", "seamless", "seamlessly", "robust",
    "comprehensive", "crucial", "furthermore", "moreover",
    "additionally", "utilize", "utilise", "facilitate", "streamline",
    "enhance", "elegant", "intuitive", "cutting-edge",
    "state-of-the-art", "in order to", "responsible for",
    "wide range of", "when it comes to", "plays a crucial role",
    "plays a vital role", "in conclusion", "worth noting",
    "important to note", "deep dive", "game-changer", "game changer",
    "harness", "landscape", "realm", "testament", "underscores",
    "showcases", "pivotal", "vibrant", "boasts", "fosters", "garner",
    "intricate", "meticulous",
]

# Generic PR-description templates.
TEMPLATES = [
    r"this (pr|pull request) (introduces|adds|implements|aims|seeks|brings)",
    r"this (change|update|commit) (introduces|aims|seeks)",
    r"key changes", r"summary of (the )?changes", r"test plan",
    r"the following changes", r"in this (pr|pull request),? we",
    r"please let me know if", r"happy to (make|adjust|address)",
    r"as requested", r"this (function|method|class|script) (is|was)",
    r"helper function", r"utility function", r"this ensures",
    r"this allows", r"this enables", r"here,? we\b", r"let's\b",
    r"we need to", r"make sure to", r"note that this",
    r"as (mentioned|noted) (above|earlier)",
]

TYPOGRAPHY = {
    "em dash": "—",
    "en dash": "–",
    "curly double quote": "“",
    "curly closing quote": "”",
    "curly apostrophe": "’",
    "ellipsis character": "…",
}
EMOJI_RE = re.compile("[\U0001F300-\U0001FAFF\u2600-\u27BF\uFE0F]")


def strip_non_prose(text):
    """Remove fenced blocks, code spans, URLs and quoted lines."""
    text = re.sub(r"```.*?```", " ", text, flags=re.S)
    text = re.sub(r"`[^`]*`", " ", text)
    text = re.sub(r"https?://\S+", " ", text)
    lines = [ln for ln in text.splitlines() if not ln.strip().startswith(">")]
    return "\n".join(lines)


def score(title, body):
    raw = (title + "\n" + body).strip()
    text = strip_non_prose(raw)
    lower = text.lower()
    words = re.findall(r"[A-Za-z][A-Za-z'-]*", text)
    signals = []
    total = 0.0

    # 1. Foreign typography (max 25). Zero occurrences in the corpus.
    typo_points = 0.0
    for name, ch in TYPOGRAPHY.items():
        n = text.count(ch)
        if n:
            typo_points += 8 + min(n, 8)
            signals.append((f"{name} x{n}", "foreign typography"))
    n_emoji = len(EMOJI_RE.findall(text))
    if n_emoji:
        typo_points += 8 + min(n_emoji, 8)
        signals.append((f"emoji x{n_emoji}", "foreign typography"))
    total += min(typo_points, 25)

    # 2. AI-fluff vocabulary (max 30). Zero occurrences in the corpus.
    fluff_hits = [
        term for term in FLUFF
        if re.search(r"\b" + re.escape(term) + r"\b", lower)
    ]
    if fluff_hits:
        total += min(3 * len(fluff_hits), 30)
        signals.append(
            (", ".join(sorted(fluff_hits)),
             "vocabulary absent from the codebase")
        )

    # 3. Generic PR templates (max 25).
    template_hits = [pat for pat in TEMPLATES if re.search(pat, lower)]
    if template_hits:
        total += min(5 * len(template_hits), 25)
        signals.append(
            (f"{len(template_hits)} template patterns",
             "generic description style")
        )

    # 4. Markdown structure (max 15): house descriptions are short
    # plain text; headed, bulleted, checkboxed walls are foreign.
    body_lines = [ln for ln in body.splitlines() if ln.strip()]
    structure = 0.0
    headings = sum(1 for ln in body_lines if re.match(r"#{1,6}\s", ln.strip()))
    if headings >= 3:
        structure += 6
        signals.append((f"{headings} markdown headings", "heavy structure"))
    elif headings == 2:
        structure += 3
        signals.append((f"{headings} markdown headings", "heavy structure"))
    if body_lines:
        bullets = sum(
            1 for ln in body_lines if re.match(r"[-*+]\s", ln.strip())
        )
        if bullets >= 5 and bullets / len(body_lines) > 0.4:
            structure += 5
            signals.append(
                (f"{bullets} bullet lines of {len(body_lines)}",
                 "heavy structure")
            )
    if re.search(r"-\s*\[[ xX]\]", body):
        structure += 4
        signals.append(("checkbox list", "heavy structure"))
    total += min(structure, 15)

    # 5. Prose uniformity (max 10).
    sentences = [
        s for s in re.split(r"[.!?]+\s+", text)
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

    # Relief for house markers.
    house = {
        "NOTE tags": len(re.findall(r"\bNOTE:", text)),
        "because-explanations": len(re.findall(r"\bbecause\b", lower)),
        "original/JASS references": len(
            re.findall(r"\b(jass|original)\b", lower)
        ),
    }
    relief = min(2 * house["NOTE tags"], 6)
    relief += min(1 * house["because-explanations"], 5)
    relief += min(3 * house["original/JASS references"], 9)
    total = max(0.0, total - relief)
    if relief:
        signals.append(
            (f"house markers present ({house})", f"score relief -{relief:.0f}")
        )

    thin = len(words) < MIN_WORDS_TO_REJECT
    capped = False
    if thin and total > THRESHOLD:
        total = float(THRESHOLD)
        capped = True

    return total, signals, {"words": len(words), "thin": thin, "capped": capped}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--title", default=None)
    ap.add_argument("--body-file")
    ap.add_argument("--stdin", action="store_true")
    args = ap.parse_args()

    title = args.title if args.title is not None else os.environ.get("PR_TITLE", "")
    if args.body_file:
        body = open(args.body_file, encoding="utf-8", errors="replace").read()
    elif args.stdin:
        body = sys.stdin.read()
    else:
        body = os.environ.get("PR_BODY", "") or ""
    labels = [
        x.strip() for x in os.environ.get("PR_LABELS", "").split(",") if x.strip()
    ]

    total, signals, stats = score(title, body)
    verdict = "REJECT" if total > THRESHOLD else "PASS"

    lines = []
    lines.append("AI-authorship check (PR description only, committed files are not scored)")
    lines.append(f"Scored title and description: {stats['words']} words.")
    if signals:
        lines.append("Signals:")
        for what, kind in signals:
            lines.append(f"  - [{kind}] {what}")
    else:
        lines.append("Signals: none.")
    if stats["capped"]:
        lines.append(
            f"Description is under {MIN_WORDS_TO_REJECT} words, so the "
            f"score is capped at {THRESHOLD}: authorship cannot be "
            "judged on this little text."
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
            "Verdict: REJECT. The description reads as generic "
            "AI-generated text. Rewrite it in your own words: what "
            "changed, why, and how it was tested. A maintainer can "
            f"apply the {OVERRIDE_LABEL} label if this is a false "
            "positive."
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
