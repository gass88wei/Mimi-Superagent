"""Build the standalone December 17 replay without embedding raw sessions."""

import csv
import json
import sys
from pathlib import Path

here = Path(__file__).resolve().parent
source = here.parents[2] / "frontend/web/shared/optical/sweep05-v45.js"
rows = []
with (here / "1217.csv").open() as data:
    for r in csv.DictReader(data):
        rows.append(
            {
                k: v if k in ("actor", "outcome") else float(v) if v else None
                for k, v in r.items()
            }
        )
page = (here / "replay.html").read_text()
page = page.replace("/*__RENDERER__*/", source.read_text()).replace(
    "/*__EVENTS__*/[]", json.dumps(rows)
)
Path(sys.argv[1]).write_text(page)
