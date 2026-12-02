"""The BigQuery label file (infra/terraform/analytics/labels/labels.json) matches the seed data and holds no
student data. No database needed."""

import importlib.util
import json
from pathlib import Path

from seed_data import QUESTIONS, STANDARDS, student_display_names

REPO = Path(__file__).resolve().parents[3]
LABELS_FILE = REPO / "infra" / "terraform" / "analytics" / "labels" / "labels.json"


def load_exporter():
    spec = importlib.util.spec_from_file_location("export_labels", REPO / "scripts" / "export-labels.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_label_file_is_up_to_date():
    # If this fails: app/api/.venv/bin/python scripts/export-labels.py, then terraform plan in analytics/.
    assert LABELS_FILE.read_text(encoding="utf-8") == load_exporter().render()


def test_every_standard_and_question_has_a_label():
    labels = json.loads(LABELS_FILE.read_text(encoding="utf-8"))
    assert {s["standard_code"] for s in labels["standards"]} == {s["code"] for s in STANDARDS}
    assert {q["question_key"] for q in labels["questions"]} == {q["key"] for q in QUESTIONS}


def test_no_student_data_in_the_labels():
    # BigQuery gets curriculum and class labels only. Names and login codes stay in Cloud SQL.
    # Full names only: some word problems use a first name that's also on the roster ("Maya ran 2/3 of a
    # mile"); that's a character in a question, not a student.
    text = LABELS_FILE.read_text(encoding="utf-8")
    for name in student_display_names():
        assert name not in text
    for forbidden in ("display_name", "login_code", "student"):
        assert forbidden not in text
