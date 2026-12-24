#!/usr/bin/env python3
"""Run the SSH hidden-output filter checks without an iOS device."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
checks = r'''
import Foundation

let input = Array("before<start>secret<end>\u{0007}after".utf8)
for split in 0...input.count {
    var state = HiddenOutputState(start: "<start>", end: "<end>")
    let first = state.visibleOutput(Array(input.prefix(split)))
    let second = first.finished ? (Array(input.dropFirst(split)), false) : state.visibleOutput(Array(input.dropFirst(split)))
    assert(String(decoding: first.output + second.0, as: UTF8.self) == "beforeafter", "split \(split)")
    assert(first.finished || second.1, "missing terminator at split \(split)")
}
var inactive = HiddenOutputState()
assert(inactive.visibleOutput(Array("visible".utf8)).output == Array("visible".utf8))
print("SSH hidden-output checks passed")
'''

with tempfile.TemporaryDirectory(prefix="kaiterm-hidden-output-") as directory:
    temporary = Path(directory)
    main = temporary / "main.swift"
    executable = temporary / "check"
    main.write_text(checks)
    subprocess.run(["xcrun", "swiftc", str(root / "KaiTerm/HiddenOutputState.swift"), str(main), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
