"""Check the staged tree for release mistakes without printing file contents."""
import os
from pathlib import Path
import re
import subprocess
import sys
import urllib.parse

BLOCKED = re.compile(
    r"(^|/)(\.env($|\.)|\.secrets/|auth\.json$|id_(rsa|ed25519)$)|"
    r"\.(app|xcarchive|mlmodelc|mlpackage|xcresult)(/|$)|"
    r"\.(p8|p12|pfx|pem|cer|key|mobileprovision|provisionprofile|log|xcuserstate|"
    r"mlmodel|safetensors|gguf|onnx|tflite|wav|mp3|m4a|caf|flac|aiff|v1)$", re.I)
CHECKS = {
    "local path": rb"/Users/" rb"(?!example/)[^/\s\"']+/|" rb"/private/var/" rb"folders/[^/\s]+/",
    "signing team": rb"""(?:DEVELOPMENT_TEAM|DevelopmentTeam|teamID)\s*[:=]\s*["']?[A-Z0-9]{10}\b""",
    "device identifier": rb"\b[0-9A-F]{8}-[0-9A-F]{16}\b",
    "private key": rb"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----",
    "access token": rb"\b(?:sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{32,}|github_pat_[A-Za-z0-9_]{40,})",
    "URL credentials": rb"https?://[^/\s:@]+:[^/\s@]+@",
}
LINK = re.compile(r'''(?:!?\[[^]\n]*\]\(|(?:src|href)=["'])([^)"'\s]+)''')


def risks(name, data):
    if BLOCKED.search(name):
        yield "private or generated file"
    if len(data) > 5 * 1024 * 1024:
        yield "large file"
    for label, pattern in CHECKS.items():
        if re.search(pattern, data):
            yield label


def self_test():
    for name, data in [
        ("export.caf", b""), ("bundle/model.mlmodelc/weights/weight.bin", b""),
        ("private.p12", b""), ("test", b"DEVELOPMENT_TEAM=" + b"X" * 10),
        ("test", b"/Users/" + b"person/Downloads"),
        ("test", b"sk-" + b"e" * 27),
        ("test", b"-----BEGIN " + b"PRIVATE KEY-----"),
    ]:
        if not list(risks(name, data)):
            raise ValueError("A source guard accepted a negative fixture")
    if list(risks("Sources/Example.swift", b"https://example.com/v1")):
        raise ValueError("The safe source fixture failed")


def main():
    self_test()
    files = subprocess.check_output(["git", "ls-files", "-s", "-z"]).split(b"\0")
    entries = {}
    for entry in filter(None, files):
        metadata, raw_path = entry.split(b"\t", 1)
        mode, digest, stage = metadata.split()
        if mode not in (b"100644", b"100755") or stage != b"0":
            sys.exit("Unexpected symlink, submodule or merge conflict")
        entries[os.fsdecode(raw_path)] = digest
    problems = []
    with subprocess.Popen(["git", "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as git:
        for name, digest in entries.items():
            git.stdin.write(digest + b"\n")
            git.stdin.flush()
            sha, kind, size = git.stdout.readline().split()
            if sha != digest or kind != b"blob":
                sys.exit("Failed to read the staged object")
            data = git.stdout.read(int(size))
            if git.stdout.read(1) != b"\n":
                sys.exit("Incomplete object")
            problems.extend((name, risk) for risk in risks(name, data))
            if name.endswith(".md"):
                for link in LINK.findall(data.decode()):
                    parsed = urllib.parse.urlsplit(link)
                    if parsed.scheme or not parsed.path:
                        continue
                    target = os.path.normpath(Path(name).parent / urllib.parse.unquote(parsed.path))
                    if target not in entries and not any(p.startswith(target + "/") for p in entries):
                        problems.append((name, "missing local reference"))
        git.stdin.close()
        if git.wait():
            sys.exit("Git object inspection failed")
    for path, issue in problems:
        print(f"{path!r} - {issue}", file=sys.stderr)
    if problems:
        sys.exit(1)
    print(f"Checked {len(entries)} staged files, local Markdown references and negative fixtures.")


if __name__ == "__main__":
    main()
