#!/usr/bin/env python3
"""Run the SSH action runner and output filter without an iOS device."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
session = (root / "KaiTerm/SSHSession.swift").read_text()
configuration = (root / "KaiTerm/SSHConfiguration.swift").read_text()


def section(source, start, end):
    return source[source.index(start):source.index(end, source.index(start))]


source = "import Foundation\n"
source += section(configuration, "struct SSHStartupAction {", "struct SSHProxyConfiguration {")
source += section(session, "private final class SSHStartupActionRunner {", "private struct SSHError:")
source += """
final class EchoFilter {
    var hiddenInputEcho = "probe"
    var hiddenInputMarker = ""
    var hiddenInputBuffer = ""
"""
source += section(session, "    private func sanitizeHiddenInputEcho(", "    private func write(").replace("private func", "func", 1)
source += r'''
}

func checkActions() {
    let prompt = "\u{001B}[32mroot@host\u{001B}[0m:~# "
    let runner = SSHStartupActionRunner(actions: [SSHStartupAction(name: "Root shell", commands: [
        SSHActionCommand(command: "sudo bash", mode: .text),
        SSHActionCommand(command: "test-secret", mode: .password),
        SSHActionCommand(command: "echo done", mode: .text)
    ])])
    assert(runner.consume("user@host:~$ ").command == " sudo bash\r")
    let password = runner.consume(" sudo bash\r\n[sudo] password for user: ")
    assert(password.command == "test-secret\r")
    assert(password.message == nil)
    let probe = runner.consume("\r\n" + prompt)
    let marker = probe.hiddenInputMarker!
    assert(probe.command!.contains("printf"))
    assert(runner.consume(marker + "0\u{0007}").command == nil)
    assert(runner.consume("\u{001B}[32mroot@host").command == nil)
    assert(runner.consume("\u{001B}[0m:~# ").command == " echo done\r")

    let response = Array((probe.command! + "\r\n\r\u{001B}[2K" + marker + "0\u{0007}" + prompt).utf8)
    for split in 0...response.count {
        let filter = EchoFilter()
        filter.hiddenInputMarker = marker
        let first = filter.sanitizeHiddenInputEcho(Array(response.prefix(split)))
        let second = filter.sanitizeHiddenInputEcho(Array(response.dropFirst(split)))
        let visible = String(decoding: first + second, as: UTF8.self)
        assert(visible == "\r\u{001B}[2K" + marker + "0\u{0007}" + prompt, "Split \(split): \(visible.debugDescription)")
    }
    let finalProbe = runner.consume("echo done\r\ndone\r\n" + prompt)
    assert(runner.consume(finalProbe.hiddenInputMarker! + "7\u{0007}").message == nil)
    assert(runner.consume(prompt).message!.contains("exited with code 7"))
    print("SSH password actions, fragmented probes, prompt redraws, and failure checks passed")
}
func checkPromptsAndStagger() {
    for prompt in ["user@host:~$ ", "$ ", "# ", "host% ", "> "] {
        let runner = SSHStartupActionRunner(actions: [SSHStartupAction(name: "A", commands: [SSHActionCommand(command: "uptime", mode: .text)])])
        assert(runner.consume("Last login: today\r\n" + prompt).command == " uptime\r", "prompt \(prompt)")
    }
    // A broad password prompt (colon anywhere after "password") is recognised.
    let broad = SSHStartupActionRunner(actions: [SSHStartupAction(name: "B", commands: [
        SSHActionCommand(command: "su -", mode: .text), SSHActionCommand(command: "pw", mode: .password)
    ])])
    assert(broad.consume("$ ").command == " su -\r")
    assert(broad.consume(" su -\r\nPassword (root): ").command == "pw\r")

    let staggered = SSHStartupActionRunner(actions: [SSHStartupAction(name: "C", commands: [
        SSHActionCommand(command: "first", mode: .text), SSHActionCommand(command: "second", mode: .text)
    ])], commandStagger: 0.2)
    assert(staggered.consume("$ ").command == " first\r")
    let probe = staggered.consume("first\r\n$ ")
    let marker = probe.hiddenInputMarker!
    _ = staggered.consume(marker + "0\u{0007}$ ")
    assert(staggered.pollTimeout().command == nil, "second command must wait for the stagger")
    Thread.sleep(forTimeInterval: 0.3)
    assert(staggered.pollTimeout().command == " second\r")
    print("SSH prompt variants and command stagger checks passed")
}
checkActions()
checkPromptsAndStagger()
'''

with tempfile.TemporaryDirectory(prefix="kaiterm-ssh-actions-") as directory:
    temporary = Path(directory)
    swift = temporary / "main.swift"
    executable = temporary / "check"
    swift.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-module-cache-path", str(temporary / "modules"), str(swift), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
