"""Draft the GitHub release of a version tag. The Release workflow runs it on GitHub's
runners, whose Python has the standard library only:

    python3 installer/draft_release.py check-tag <tag>
    python3 installer/draft_release.py draft <tag> <commit> <folder>

`check-tag` fails unless the tag is `v` and the App's version in app/pubspec.yaml, without
its build number. `draft` checks that too, then checks the installer in the folder against
the `.sha256` file next to it, fills in release-notes.md and creates a draft release with
both files. It fails when the tag no longer points to the commit the installer was built
from, or already has a release, published or draft, and changes nothing in it. It calls
the `gh` command, which reads GH_TOKEN and GH_REPO.
"""

import argparse
import hashlib
import json
import logging
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

logger = logging.getLogger("draft_release")

INSTALLER = Path(__file__).resolve().parent
PUBSPEC = INSTALLER.parent / "app" / "pubspec.yaml"
NOTES_TEMPLATE = INSTALLER / "release-notes.md"
SETUP = "MintMancer-Setup.exe"
CHECKSUM = f"{SETUP}.sha256"


def fail(message: str) -> SystemExit:
    """An error to raise, which GitHub shows on the workflow run's page."""
    return SystemExit(f"::error::{message}")


def app_version() -> str:
    """The App's version, `1.2.3`, without the build number."""
    found = re.search(r"^version:[ \t]*(\S+)", PUBSPEC.read_text(encoding="utf-8"), re.MULTILINE)
    version = found[1].partition("+")[0] if found else ""
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise fail(f"{PUBSPEC.name} has no version of the form 1.2.3+4")
    return version


def check_tag(tag: str) -> str:
    """The App's version, once `tag` is known to name it."""
    version = app_version()
    if tag != f"v{version}":
        raise fail(f"The tag {tag} doesn't match the App's version {version} in {PUBSPEC.name}")
    logger.info("The tag %s matches the App's version", tag)
    return version


def check_files(folder: Path) -> str:
    """The installer's SHA-256, once it matches the checksum file built with it."""
    for name in (SETUP, CHECKSUM):
        if not (folder / name).is_file():
            raise fail(f"{name} is missing")
    with (folder / SETUP).open("rb") as setup:
        actual = hashlib.file_digest(setup, "sha256").hexdigest()
    # sha256sum's format: the checksum, a space, a space or `*`, and the file's name.
    line = (folder / CHECKSUM).read_text(encoding="utf-8").strip()
    if line not in (f"{actual}  {SETUP}", f"{actual} *{SETUP}"):
        raise fail(f"{CHECKSUM} doesn't match {SETUP}, whose SHA-256 is {actual}")
    logger.info("%s matches its checksum, %s", SETUP, actual)
    return actual


def release_notes(version: str, sha256: str) -> str:
    notes = NOTES_TEMPLATE.read_text(encoding="utf-8")
    for name, value in {"version": version, "sha256": sha256}.items():
        placeholder = "{{" + name + "}}"
        if placeholder not in notes:
            raise fail(f"{NOTES_TEMPLATE.name} has no {placeholder}")
        notes = notes.replace(placeholder, value)
    if left := re.search(r"\{\{.*?\}\}", notes):
        raise fail(f"{NOTES_TEMPLATE.name} has an unknown placeholder, {left[0]}")
    return notes


def run_gh(*arguments: str) -> str:
    gh = shutil.which("gh")
    if gh is None:
        raise fail("The gh command is missing")
    done = subprocess.run(  # noqa: S603  # a fixed tool, with an argument list
        [gh, *arguments], stdout=subprocess.PIPE, text=True, encoding="utf-8"
    )
    if done.returncode != 0:
        raise fail(f"gh {arguments[0]} failed with exit code {done.returncode}")
    return done.stdout


def check_commit(tag: str, commit: str) -> None:
    """The tag may have been moved while CI built the installer."""
    tagged = run_gh(
        "api", f"repos/{{owner}}/{{repo}}/commits/refs/tags/{tag}", "--jq", ".sha"
    ).strip()
    if tagged != commit:
        raise fail(f"{tag} now points to {tagged}, but the installer was built from {commit}")


def check_no_release(tag: str) -> None:
    """GitHub allows a second draft for a tag that has a release, so this looks first. A
    draft may hold a maintainer's edits, so it isn't replaced either."""
    listed = run_gh(
        "api",
        "--paginate",
        "repos/{owner}/{repo}/releases?per_page=100",
        "--jq",
        ".[] | {tag_name, draft} | @json",
    )
    for release in map(json.loads, listed.splitlines()):
        if release["tag_name"] != tag:
            continue
        if release["draft"]:
            raise fail(f"{tag} already has a draft release: delete it, then run this job again")
        raise fail(f"{tag} is already published, and its files are never replaced")


def draft(tag: str, commit: str, folder: Path) -> None:
    version = check_tag(tag)
    notes = release_notes(version, check_files(folder))
    check_commit(tag, commit)
    check_no_release(tag)
    with tempfile.TemporaryDirectory() as temporary:
        notes_file = Path(temporary) / "notes.md"
        notes_file.write_text(notes, encoding="utf-8")
        try:
            url = run_gh(
                "release",
                "create",
                tag,
                "--draft",
                "--verify-tag",
                "--title",
                f"MintMancer {version}",
                "--notes-file",
                str(notes_file),
                str(folder / SETUP),
                str(folder / CHECKSUM),
            )
        except SystemExit:
            logger.error(
                "If a draft was left behind, it may lack files: delete it, don't publish it"
            )
            raise
    logger.info("Drafted %s", url.strip())


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    parser = argparse.ArgumentParser(description=__doc__.partition("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check-tag").add_argument("tag")
    draft_command = commands.add_parser("draft")
    draft_command.add_argument("tag")
    draft_command.add_argument("commit")
    draft_command.add_argument("folder", type=Path)
    arguments = parser.parse_args()
    if arguments.command == "check-tag":
        check_tag(arguments.tag)
    else:
        draft(arguments.tag, arguments.commit, arguments.folder)


if __name__ == "__main__":
    main()
