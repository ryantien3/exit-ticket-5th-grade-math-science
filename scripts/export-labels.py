"""Write the curriculum and class labels for the BigQuery reporting views, from the seed data.

Terraform (infra/terraform/analytics/reporting.tf) reads the output file and turns it into small label views
(a literal array in SQL), so a report can show "Class 5-201" and "Multiply a fraction by ..." instead of
UUIDs and codes. The labels are curriculum and class names only: NO student names or login codes, ever.
Per-student detail stays in the app (Cloud SQL), behind the teacher sign-in.

seed_data.py is the single source; tests/test_labels.py fails when the file is out of date.

Usage, from the repo root:
    app/api/.venv/bin/python scripts/export-labels.py          # rewrite the file
    app/api/.venv/bin/python scripts/export-labels.py --check  # exit 1 if the file is out of date
"""

import argparse
import json
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "scripts"))

from seed import stable_id  # noqa: E402
from seed_data import CLASSROOM_NAME, EXIT_TICKETS, QUESTIONS, STANDARDS  # noqa: E402

LABELS_FILE = REPO / "infra" / "terraform" / "analytics" / "labels" / "labels.json"


def build_labels() -> dict:
    return {
        "classrooms": [
            {"classroom_id": str(stable_id("classroom", CLASSROOM_NAME)), "classroom_label": CLASSROOM_NAME},
        ],
        "standards": [
            {
                "standard_code": s["code"],
                "standard_domain": s["domain"],
                "subject": s["subject"],
                "standard_label": s["description"],
            }
            for s in STANDARDS
        ],
        "tickets": [{"ticket_id": str(stable_id("ticket", t["key"])), "ticket_title": t["title"]} for t in EXIT_TICKETS],
        "questions": [
            {
                "question_id": str(stable_id("question", q["key"])),
                "question_key": q["key"],
                "standard_code": q["standard"],
                "prompt": q["prompt"],
                "correct_choice": q["correct"],
            }
            for q in QUESTIONS
        ],
    }


def render() -> str:
    return json.dumps(build_labels(), indent=2, ensure_ascii=False) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="don't write; exit 1 if the file is out of date")
    args = parser.parse_args()

    wanted = render()
    current = LABELS_FILE.read_text(encoding="utf-8") if LABELS_FILE.exists() else None
    if args.check:
        if current != wanted:
            print(f"{LABELS_FILE.relative_to(REPO)} is out of date: run scripts/export-labels.py")
            return 1
        print(f"{LABELS_FILE.relative_to(REPO)} is up to date")
        return 0

    LABELS_FILE.parent.mkdir(parents=True, exist_ok=True)
    LABELS_FILE.write_text(wanted, encoding="utf-8")
    print(f"wrote {LABELS_FILE.relative_to(REPO)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
