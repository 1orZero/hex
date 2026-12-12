#!/usr/bin/env python3
"""Print the Nix `fetchgit` output hash of a Git commit, without Nix.

`nix/package.nix` pins each Git dependency in `cargoGitDependencies` with the
hash `importCargoLock` checks through `fetchgit`: the SHA-256 of the NAR of
the commit's checked-out tree. This builds that NAR from the commit's Git
objects in a local clone, so a Mac without Nix can update the pin when the
fork's transcribe.cpp commit changes (see FORK.md, "Kiita").

    fork/nix_git_hash.py ~/.hex-fork/transcribe.cpp <commit>

It refuses submodules (`fetchgit` would fetch them) and `.gitattributes`
(a checkout could then differ from the blobs).
"""

import base64
import hashlib
import struct
import subprocess
import sys


def nar_string(data):
    return struct.pack("<Q", len(data)) + data + b"\0" * (-len(data) % 8)


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    repo, rev = sys.argv[1:]
    listing = subprocess.run(
        ["git", "-C", repo, "ls-tree", "-r", "-z", "--full-tree", rev],
        check=True,
        capture_output=True,
    ).stdout
    root = {}
    blobs = []
    for line in filter(None, listing.split(b"\0")):
        meta, path = line.split(b"\t", 1)
        mode, _, sha = meta.split(b" ")
        if mode == b"160000":
            sys.exit(f"{path.decode()} is a submodule; use nix-prefetch-git")
        if path.split(b"/")[-1] == b".gitattributes":
            sys.exit(f"{path.decode()} exists; use nix-prefetch-git")
        *folders, name = path.split(b"/")
        directory = root
        for folder in folders:
            directory = directory.setdefault(folder, {})
        directory[name] = (mode, sha)
        blobs.append(sha)

    batch = subprocess.run(
        ["git", "-C", repo, "cat-file", "--batch"],
        input=b"".join(sha + b"\n" for sha in blobs),
        check=True,
        capture_output=True,
    ).stdout
    contents = {}
    offset = 0
    for sha in blobs:
        end = batch.index(b"\n", offset)
        size = int(batch[offset:end].split(b" ")[2])
        contents[sha] = batch[end + 1 : end + 1 + size]
        offset = end + 2 + size

    digest = hashlib.sha256()
    s = lambda data: digest.update(nar_string(data))

    def node(item):
        s(b"(")
        if isinstance(item, dict):
            s(b"type"), s(b"directory")
            for name in sorted(item):
                s(b"entry"), s(b"("), s(b"name"), s(name), s(b"node")
                node(item[name])
                s(b")")
        else:
            mode, sha = item
            if mode == b"120000":
                s(b"type"), s(b"symlink"), s(b"target"), s(contents[sha])
            else:
                s(b"type"), s(b"regular")
                if mode == b"100755":
                    s(b"executable"), s(b"")
                s(b"contents"), s(contents[sha])
        s(b")")

    s(b"nix-archive-1")
    node(root)
    print("sha256-" + base64.b64encode(digest.digest()).decode())


if __name__ == "__main__":
    main()
