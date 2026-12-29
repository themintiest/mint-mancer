# /// script
# requires-python = ">=3.13,<3.14"
# dependencies = ["cryptography==51.0.1", "jsonschema==4.26.0"]
# ///
"""Make a signing key, and pack, sign and list the Packages that the App downloads.

    uv run --script scripts/publish_packages.py new-key --out <key file>
    uv run --script scripts/publish_packages.py pack --key <key file> --package <id>
    uv run --script scripts/publish_packages.py catalog --key <key file>

`new-key` makes an Ed25519 key pair and prints the public key, which goes into the App
(`app/lib/src/services/trusted_keys.dart`). The private key is written encrypted with a
password, and never into this repository: whoever holds it can publish Packages that every
App installs.

`pack` turns a Package built by build_model_packages.py into a signed Package file,
`<id>-<version>.zip`, with its license texts beside it. `catalog` lists every Package file in
the output folder in one signed `catalog.json`. See "Publishing Packages" in engine/CLAUDE.md
for where each file is uploaded. Both check what they write against the schemas in protocol/.

A developer tool that runs on the maintainer's machine, never in CI, and apart from the
Engine's own environment: `uv run --script` gives it the dependencies named above, pinned in
publish_packages.py.lock.
"""

import argparse
import base64
import getpass
import hashlib
import json
import shutil
import sys
import time
import zipfile
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import (
    BestAvailableEncryption,
    Encoding,
    PrivateFormat,
    load_pem_private_key,
)
from jsonschema import Draft202012Validator
from referencing import Registry, Resource

ENGINE = Path(__file__).resolve().parents[1]
REPOSITORY = ENGINE.parent
PROTOCOL = REPOSITORY / "protocol"
LISTING = ENGINE / "scripts" / "catalog_listing.json"
DEFAULT_PACKAGES = ENGINE / ".dev-packages"
DEFAULT_OUT = ENGINE / "dist" / "packages"
DEFAULT_BASE_URL = "https://github.com/themintiest/mint-mancer-packages/releases/download"
# Where GitHub Releases sends a download on to.
REDIRECT_HOSTS = ["github.com", "release-assets.githubusercontent.com"]
# GitHub Releases takes files under 2 GiB.
LARGEST_FILE = 2 * 2**30 - 1

MANIFEST = "package.json"
SIGNATURES = "package.sig.json"
# What comes before the signed bytes, so that a signature of one kind of document is never
# valid for the other.
PACKAGE_CONTEXT = b"mintmancer-package-v1\n"
CATALOG_CONTEXT = b"mintmancer-catalog-v1\n"


def say(text: str) -> None:
    sys.stdout.write(text + "\n")


def sha256_of(path: Path) -> str:
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def check(document: object, schema: str, definition: str | None = None) -> None:
    """Fail unless `document` matches a schema in protocol/, or one definition of it."""
    schemas = {
        name: json.loads((PROTOCOL / name).read_text(encoding="utf-8"))
        for name in ("package.schema.json", "catalog.schema.json")
    }
    registry = Registry().with_resources(
        (contents["$id"], Resource.from_contents(contents)) for contents in schemas.values()
    )
    reference = schemas[schema]["$id"] + (f"#/$defs/{definition}" if definition else "")
    Draft202012Validator({"$ref": reference}, registry=registry).validate(document)


def password(args: argparse.Namespace, prompt: str) -> bytes:
    if args.password_stdin:
        return sys.stdin.readline().rstrip("\r\n").encode()
    return getpass.getpass(prompt).encode()


def raw_public_key(key: Ed25519PrivateKey) -> bytes:
    return key.public_key().public_bytes_raw()


def key_id(key: Ed25519PrivateKey) -> str:
    return hashlib.sha256(raw_public_key(key)).hexdigest()[:16]


def load_keys(args: argparse.Namespace) -> list[Ed25519PrivateKey]:
    keys = []
    for path in args.key:
        key = load_pem_private_key(path.read_bytes(), password(args, f"Password of {path.name}: "))
        if not isinstance(key, Ed25519PrivateKey):
            raise SystemExit(f"{path.name} isn't an Ed25519 key")
        keys.append(key)
    return keys


def signatures(keys: list[Ed25519PrivateKey], context: bytes, data: bytes) -> list[dict[str, str]]:
    return [
        {
            "key_id": key_id(key),
            "algorithm": "ed25519",
            "signature": base64.b64encode(key.sign(context + data)).decode(),
        }
        for key in keys
    ]


def new_key(args: argparse.Namespace) -> None:
    out = args.out.resolve()
    if out.is_relative_to(REPOSITORY):
        raise SystemExit("Keep the private key outside the repository: choose another --out")
    if out.exists():
        raise SystemExit(f"{out} exists already, and a key is never overwritten")
    secret = password(args, "Password for the new key: ")
    if len(secret) < 12:
        raise SystemExit("Use a password of at least 12 characters")
    if not args.password_stdin and getpass.getpass("The same password again: ").encode() != secret:
        raise SystemExit("The passwords differ")
    key = Ed25519PrivateKey.generate()
    pem = key.private_bytes(Encoding.PEM, PrivateFormat.PKCS8, BestAvailableEncryption(secret))
    # "x": never over a file made since the check above.
    with out.open("xb") as file:
        file.write(pem)
    out.chmod(0o600)
    say(f"Private key: {out}")
    say("Keep a copy of it and its password in another safe place. Never share either.")
    public_key(key)


def public_key(key: Ed25519PrivateKey) -> None:
    say(f"Key id: {key_id(key)}")
    say(f"Public key: {base64.b64encode(raw_public_key(key)).decode()}")


def show_public_key(args: argparse.Namespace) -> None:
    for key in load_keys(args):
        public_key(key)


def newest(folder: Path) -> Path:
    """The folder of the newest version of the Package in `folder`."""
    versions = [path.parent for path in folder.glob(f"*/{MANIFEST}")]
    if not versions:
        raise SystemExit(f"No Package in {folder}: build it first")
    return max(versions, key=lambda path: [int(part) for part in path.name.split(".")])


def zip_entry(name: str) -> zipfile.ZipInfo:
    """An entry of a Package file, with a fixed date: packing the same Package again gives the
    same file, whose SHA-256 the Catalog lists."""
    entry = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
    entry.compress_type = zipfile.ZIP_DEFLATED
    entry.external_attr = 0o644 << 16
    return entry


def pack(args: argparse.Namespace) -> None:
    keys = load_keys(args)
    args.out.mkdir(parents=True, exist_ok=True)
    for package_id in args.package:
        folder = newest(args.packages_dir / package_id)
        data = (folder / MANIFEST).read_bytes()
        manifest = json.loads(data)
        check(manifest, "package.schema.json")
        for entry in manifest["files"]:
            if sha256_of(folder / entry["path"]) != entry["sha256"]:
                raise SystemExit(f"{package_id}: {entry['path']} doesn't match its checksum")
        signed = {"format": 1, "signatures": signatures(keys, PACKAGE_CONTEXT, data)}
        check(signed, "catalog.schema.json", "PackageSignatures")
        name = f"{manifest['id']}-{manifest['version']}"
        target = args.out / f"{name}.zip"
        if target.exists():
            raise SystemExit(f"{target.name} exists already: a published version never changes")
        partial = target.with_suffix(".part")
        with zipfile.ZipFile(partial, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.writestr(zip_entry(MANIFEST), data)
            archive.writestr(zip_entry(SIGNATURES), json.dumps(signed, indent=2) + "\n")
            for entry in manifest["files"]:
                source = folder / entry["path"]
                packed = zip_entry(entry["path"])
                # Known before it is written, so that a file over 2 GiB fits.
                packed.file_size = source.stat().st_size
                with source.open("rb") as file, archive.open(packed, "w") as target_file:
                    shutil.copyfileobj(file, target_file, 1 << 20)
        if partial.stat().st_size > LARGEST_FILE:
            partial.unlink()
            raise SystemExit(f"{name} is over GitHub Releases' 2 GiB for one file")
        # The license files in the order of the manifest, one after another.
        texts = b"".join((folder / path).read_bytes() for path in manifest["license"]["files"])
        (args.out / f"{name}.licenses.txt").write_bytes(texts)
        partial.replace(target)
        say(f"{target.name}: {target.stat().st_size} bytes, SHA-256 {sha256_of(target)}")


def download(path: Path, url: str) -> dict[str, Any]:
    return {"url": url, "size": path.stat().st_size, "sha256": sha256_of(path)}


def check_signed_by(keys: list[Ed25519PrivateKey], path: Path) -> None:
    """Fail unless the Package file at `path` has a signature by each of `keys`: an App that
    trusts only one of them would accept the Catalog, and refuse the Package once downloaded."""
    with zipfile.ZipFile(path) as archive:
        data = archive.read(MANIFEST)
        signed = json.loads(archive.read(SIGNATURES))
    # Ed25519 gives the same signature every time.
    for signature in signatures(keys, PACKAGE_CONTEXT, data):
        if signature not in signed["signatures"]:
            raise SystemExit(
                f"{path.name} has no signature by key {signature['key_id']}: pack a new version "
                "of the Package with every key, or pass --accept-other-keys if every App in use "
                "trusts the key that signed it"
            )


def catalog_entry(path: Path, base_url: str, listing: dict[str, Any]) -> dict[str, Any]:
    with zipfile.ZipFile(path) as archive:
        data = archive.read(MANIFEST)
        unpacked = len(data) + sum(
            info.file_size
            for info in archive.infolist()
            if info.filename not in (MANIFEST, SIGNATURES)
        )
    manifest = json.loads(data)
    listed = listing.get(manifest["id"])
    if listed is None:
        raise SystemExit(f"Describe {manifest['id']} in {LISTING.name} first")
    models = manifest.get("models", [])
    runtimes = {runtime for model in models for runtime in model["weights"]}
    if manifest["kind"] == "runtime":
        runtimes = {manifest["runtime"]["id"]}
    texts = path.with_name(f"{path.stem}.licenses.txt")
    return {
        "id": manifest["id"],
        "version": manifest["version"],
        "kind": manifest["kind"],
        "min_app_version": listed["min_app_version"],
        "compatible_engine": manifest["compatible_engine"],
        "runtimes": sorted(runtimes),
        "models": [model["id"] for model in models],
        "summary": listed["summary"],
        "file": download(path, f"{base_url}/{path.stem}/{path.name}"),
        "unpacked_size": unpacked,
        "license": {
            "id": manifest["license"]["id"],
            "text": download(texts, f"{base_url}/catalog/{texts.name}"),
        },
    }


def catalog(args: argparse.Namespace) -> None:
    keys = load_keys(args)
    listing = json.loads(LISTING.read_text(encoding="utf-8"))
    files = sorted(args.out.glob("*.zip"))
    if not args.accept_other_keys:
        for path in files:
            check_signed_by(keys, path)
    entries = [catalog_entry(path, args.base_url.rstrip("/"), listing) for path in files]
    ids = [entry["id"] for entry in entries]
    if len(set(ids)) != len(ids):
        raise SystemExit("Two versions of one Package: keep only the one to offer in --out")
    expires = datetime.now(UTC) + timedelta(days=args.days)
    contents = {
        "schema_version": 1,
        # The time, so that a later Catalog always has a higher version.
        "version": int(time.time()),
        "expires": expires.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "redirect_hosts": REDIRECT_HOSTS,
        "packages": entries,
    }
    check(contents, "catalog.schema.json", "Catalog")
    data = json.dumps(contents, ensure_ascii=False, indent=2).encode()
    signed = {
        "format": 1,
        "catalog": base64.b64encode(data).decode(),
        "signatures": signatures(keys, CATALOG_CONTEXT, data),
    }
    check(signed, "catalog.schema.json")
    target = args.out / "catalog.json"
    target.write_text(json.dumps(signed, indent=2) + "\n", encoding="utf-8")
    say(f"{target}: version {contents['version']}, expires {contents['expires']}")
    for entry in entries:
        say(f"  {entry['id']} {entry['version']}: {entry['file']['url']}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(required=True)

    def command(name: str, run: Any, about: str) -> argparse.ArgumentParser:  # noqa: ANN401
        added = commands.add_parser(name, help=about)
        added.set_defaults(run=run)
        added.add_argument(
            "--password-stdin",
            action="store_true",
            help="read each key's password from a line of stdin instead of asking",
        )
        return added

    def uses_keys(added: argparse.ArgumentParser) -> None:
        added.add_argument(
            "--key",
            type=Path,
            action="append",
            required=True,
            help="a private key; give it again to sign with a second key as well",
        )

    making = command("new-key", new_key, "make a key pair")
    making.add_argument("--out", type=Path, required=True, help="the private key's file")
    uses_keys(command("public-key", show_public_key, "print the public key of a private key"))
    packing = command("pack", pack, "make signed Package files")
    listing = command("catalog", catalog, "list the Package files in a signed Catalog")
    for added in (packing, listing):
        uses_keys(added)
        added.add_argument("--out", type=Path, default=DEFAULT_OUT, help="the output folder")
    packing.add_argument("--package", action="append", required=True, help="a Package id")
    packing.add_argument(
        "--packages-dir", type=Path, default=DEFAULT_PACKAGES, help="where the Packages are built"
    )
    listing.add_argument("--base-url", default=DEFAULT_BASE_URL, help="where releases are served")
    listing.add_argument("--days", type=int, default=365, help="how long the Catalog is valid")
    listing.add_argument(
        "--accept-other-keys",
        action="store_true",
        help="list Packages without a signature by each --key, for when a key is lost",
    )
    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
