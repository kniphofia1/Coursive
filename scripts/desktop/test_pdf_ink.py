"""Exercise the same editor entry point used by the packaged application."""
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from pypdf import PdfReader, PdfWriter
from pypdf.annotations import Text
from pypdf.generic import RectangleObject

spec = importlib.util.spec_from_file_location("notes", Path(__file__).with_name("pdf-notes.py"))
notes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(notes)


class EditableInk(unittest.TestCase):
    def test_crop_rotation_pressure_and_idempotent_update(self):
        with tempfile.TemporaryDirectory() as temp:
            source, dest = Path(temp, "source.pdf"), Path(temp, "out.pdf")
            pdf = PdfWriter()
            for index in range(4):
                page = pdf.add_blank_page(600, 800)
                page.cropbox = RectangleObject([38, 51, 560, 720])
                page.rotate(index * 90)
                pdf.add_annotation(index, Text(rect=(50, 60, 70, 80), text="original"))
            pdf.write(source)
            before = source.read_bytes()
            for revision in range(2):
                marks = [dict(id=f"pen-{p}", gesture="cross", page=p, points=[[.2,.3],[.4,.7],[.9,.4]],
                              pressure=[.1,.4,.9], width=.01+revision*.002) for p in range(1, 5)]
                edit = dict(strokes=marks, revision=notes.handle("info", source, dest)["revision"], margin=0)
                with patch.object(sys, "stdin", io.StringIO(json.dumps(edit))):
                    notes.handle("save", source, dest)
                rows = notes.handle("info", source, dest)["ink"]
                self.assertEqual(len(rows), 4)
                for index, page in enumerate(PdfReader(dest).pages):
                    self.assertEqual(len(page.annotations), 2)
                    original, ink = (ref.get_object() for ref in page.annotations)
                    self.assertEqual(original["/Contents"], "original")
                    self.assertEqual(ink["/Subtype"], "/Ink")
                    appearance = ink["/AP"]["/N"].get_data()
                    self.assertGreaterEqual(appearance.count(b" w "), 3)
                    self.assertEqual(rows[index]["id"], marks[index]["id"])
                    self.assertEqual(rows[index]["pressure"], marks[index]["pressure"])
                    for a, b in zip(rows[index]["points"], marks[index]["points"], strict=True):
                        for x,y in zip(a,b,strict=True):
                            self.assertAlmostEqual(x, y, places=6)
            self.assertEqual(before, source.read_bytes())


if __name__ == "__main__":
    unittest.main()
