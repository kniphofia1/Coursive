"""Measure the offline CI fixture with tiktoken and the actual Node prompt."""

import hashlib
import pathlib
import subprocess

import tiktoken

prompt = subprocess.check_output(
    [
        "node",
        "--input-type=module",
        "-e",
        'import { UI_FABRIC } from "./src/ui-fabric.mjs"; process.stdout.write(UI_FABRIC)',
    ],
    cwd=pathlib.Path(__file__).resolve().parents[1],
)
tokens = len(tiktoken.get_encoding("cl100k_base").encode(prompt.decode("utf-8")))
print(hashlib.sha256(prompt).hexdigest(), tokens)
if tokens > 280:
    raise SystemExit("UI_FABRIC exceeds the 280-token base budget")
