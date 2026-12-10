"""Static checks of the Engine's source: import boundaries (.claude/rules/architecture.md),
file names and `__init__.py` files (.claude/rules/code-organization.md).

These tests read source files as text; they do not import or exercise Engine code.
"""

import ast
from pathlib import Path

ENGINE = Path(__file__).resolve().parents[1]
PACKAGE = "mintmancer_engine"
SOURCE = ENGINE / "src" / PACKAGE
TESTS = ENGINE / "tests"
# The fake upscaler, injected into the Engine process. It implements the upscaling
# contract, so it may import what an Architecture's implementation sees.
FAKES = TESTS / "fakes"
FAKES_MAY_IMPORT = {"architectures", "jobs"}

# Each Engine module (a top-level subpackage or module of mintmancer_engine) and the
# Engine modules it may import. Imports point downward only:
#   rpc -> jobs -> pipeline -> architectures, with imaging and devices beside them.
# logs (the log file and stderr capture) is used only by the entry point.
# pipeline and architectures belong to the Image Upscaling Task.
# A module missing from this map fails the check: add it here and to
# .claude/rules/architecture.md in the same change.
ALLOWED_IMPORTS: dict[str, set[str]] = {
    "rpc": {"jobs", "devices"},
    "jobs": {"pipeline", "architectures", "imaging", "devices"},
    "pipeline": {"architectures", "imaging"},
    "architectures": {"devices"},
    "imaging": set(),
    "devices": set(),
    "logs": set(),
}

# Only these Engine modules may import torch.
TORCH_ALLOWED = {"architectures", "devices"}

# Package entry points may import any Engine module.
ENTRY_POINTS = {"__init__", "__main__"}

# Generic words that say nothing about what a file holds: none may be a word of a file name.
BANNED_NAME_WORDS = {"util", "utils", "helper", "helpers", "common", "misc", "manager"}


def imported_modules(path: Path) -> list[str]:
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    names: list[str] = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            names.extend(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom):
            if node.level:
                raise AssertionError(f"{path}: use absolute imports, not relative ones")
            if node.module:
                names.append(node.module)
    return names


def engine_module_of(name: str) -> str | None:
    """`mintmancer_engine.jobs.run` -> `jobs`; anything outside the package -> None."""
    parts = name.split(".")
    if parts[0] != PACKAGE:
        return None
    return parts[1] if len(parts) > 1 else "__init__"


def source_files() -> list[tuple[str, Path]]:
    files = []
    for path in sorted(SOURCE.rglob("*.py")):
        relative = path.relative_to(SOURCE)
        owner = relative.parts[0].removesuffix(".py")
        files.append((owner, path))
    return files


def test_every_engine_module_is_in_the_layer_map():
    unknown = {
        owner for owner, _ in source_files() if owner not in ENTRY_POINTS | ALLOWED_IMPORTS.keys()
    }
    assert not unknown, f"Add {sorted(unknown)} to ALLOWED_IMPORTS and architecture.md"


def test_engine_modules_import_only_downward():
    violations = []
    for owner, path in source_files():
        if owner in ENTRY_POINTS:
            continue
        for name in imported_modules(path):
            target = engine_module_of(name)
            if target in (None, owner):
                continue
            if target not in ALLOWED_IMPORTS.get(owner, set()):
                violations.append(f"{path.relative_to(ENGINE)}: {owner} -> {target}")
    assert not violations, "Imports against the layer direction:\n" + "\n".join(violations)


def test_only_architectures_and_devices_import_torch():
    violations = [
        str(path.relative_to(ENGINE))
        for owner, path in source_files()
        if owner not in TORCH_ALLOWED
        for name in imported_modules(path)
        if name.split(".")[0] == "torch"
    ]
    assert not violations, "torch imported outside architectures/devices:\n" + "\n".join(violations)


def test_tests_use_only_the_public_package_surface():
    violations = [
        f"{path.relative_to(ENGINE)}: {name}"
        for path in sorted(TESTS.rglob("*.py"))
        if not path.is_relative_to(FAKES)
        for name in imported_modules(path)
        if engine_module_of(name) not in (None, "__init__")
    ]
    assert not violations, (
        "Tests drive the Engine process over stdio; they must not import Engine internals:\n"
        + "\n".join(violations)
    )


def test_the_fake_upscaler_uses_only_the_contract_and_the_model_table():
    violations = [
        f"{path.relative_to(ENGINE)}: {name}"
        for path in sorted(FAKES.rglob("*.py"))
        for name in imported_modules(path)
        if engine_module_of(name) not in {None, "__init__", *FAKES_MAY_IMPORT}
    ]
    assert not violations, (
        "The fake may import only "
        + str(sorted(FAKES_MAY_IMPORT))
        + ":\n"
        + ("\n".join(violations))
    )


def banned_file_names(paths: list[Path]) -> list[str]:
    """The files whose names contain a generic word, such as `utils.py` or `job_manager.py`."""
    return [str(path) for path in paths if BANNED_NAME_WORDS & set(path.stem.lower().split("_"))]


def definitions_in_init(path: Path) -> list[str]:
    """The functions and classes defined in an `__init__.py`, which only lists public names."""
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    return [
        f"{path}:{node.lineno}: {node.name}"
        for node in ast.walk(tree)
        if isinstance(node, ast.FunctionDef | ast.AsyncFunctionDef | ast.ClassDef)
    ]


def python_files(root: Path) -> list[Path]:
    return [path for path in sorted(root.rglob("*.py")) if "__pycache__" not in path.parts]


def test_no_file_has_a_generic_name():
    violations = banned_file_names(python_files(SOURCE) + python_files(TESTS))
    assert not violations, "Name files for what they contain:\n" + "\n".join(violations)


def test_init_files_define_no_functions_or_classes():
    violations = [
        line
        for path in python_files(SOURCE)
        if path.name == "__init__.py"
        for line in definitions_in_init(path)
    ]
    assert not violations, "An __init__.py only lists public names:\n" + "\n".join(violations)


def test_the_name_check_fails_generic_names():
    planted = [Path(name) for name in ("utils.py", "job_helpers.py", "Manager.py", "common.py")]
    fine = [Path(name) for name in ("image_files.py", "__init__.py", "tiled.py", "commonwealth.py")]
    assert banned_file_names(planted + fine) == [str(path) for path in planted]


def test_the_init_check_fails_a_definition(tmp_path: Path):
    init = tmp_path / "__init__.py"
    init.write_text("from os import path\n\n__all__ = ['path']\n", encoding="utf-8")
    assert definitions_in_init(init) == []
    init.write_text("def helper() -> None: ...\n\nclass Thing: ...\n", encoding="utf-8")
    assert len(definitions_in_init(init)) == 2
