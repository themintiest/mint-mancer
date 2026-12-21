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
# contract and registers a Runtime check, so it may import what an Architecture's
# implementation sees.
FAKES = TESTS / "fakes"
FAKES_MAY_IMPORT = {"architectures"}

# Each Engine module (a top-level subpackage or module of mintmancer_engine) and the
# Engine modules it may import. Imports point downward only:
#   rpc -> jobs -> image_upscaling -> architectures, with imaging, devices and packages
#   beside them.
# packages reads Package manifests and imports no other Engine module and no Runtime.
# logs (the log file and stderr capture) is used only by the entry point.
# image_upscaling belongs to the Image Upscaling Task; architectures is shared by every
# upscaling Task.
# A module missing from this map fails the check: add it here and to
# .claude/rules/architecture.md in the same change.
ALLOWED_IMPORTS: dict[str, set[str]] = {
    "rpc": {"jobs"},
    "jobs": {"image_upscaling", "architectures", "imaging", "devices", "packages"},
    "image_upscaling": {"architectures", "imaging"},
    "architectures": {"devices"},
    "imaging": set(),
    "devices": set(),
    "packages": set(),
    "logs": set(),
}

# The Task packages: each holds one Task's code (`video_upscaling` joins when it exists).
# `jobs` reaches a Task only through the Task mapping, `jobs/tasks.py`, and only its
# `prepare`, so the rest of `jobs` stays the same for every Task.
TASK_PACKAGES = {"image_upscaling"}
TASK_MAPPING = Path("jobs") / "tasks.py"
TASK_MAPPING_MAY_IMPORT = {"prepare"}

# Only these Engine modules may import torch, and only these ncnn.
TORCH_ALLOWED = {"architectures", "devices"}
NCNN_ALLOWED = {"architectures"}

# Runtimes and their companion libraries. The Engine must import and run with none of
# them installed, so none is imported at the top level of any module: only inside a
# function, once the Runtime's check has found it works.
RUNTIME_MODULES = {"torch", "torchvision", "onnxruntime", "ncnn", "spandrel"}

# Package entry points may import any Engine module.
ENTRY_POINTS = {"__init__", "__main__"}

# Generic words that say nothing about what a file or folder holds: none may be a word of
# a file name or of any folder on its path.
BANNED_NAME_WORDS = {
    "util",
    "utils",
    "helper",
    "helpers",
    "common",
    "misc",
    "manager",
    "core",
    "feature",
    "features",
}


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


def task_package_imports(path: Path, relative: Path) -> list[str]:
    """The imports of a Task package in `path`, a file of `jobs` at `relative` below the
    package, that break the rule: any in a file other than the Task mapping, and in the
    mapping any but `from <Task package> import prepare`."""
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    violations: list[str] = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            targets = [(alias.name, None) for alias in node.names]
        elif isinstance(node, ast.ImportFrom) and node.module:
            targets = [(node.module, {alias.name for alias in node.names})]
        else:
            continue
        for module, names in targets:
            if engine_module_of(module) not in TASK_PACKAGES:
                continue
            if relative == TASK_MAPPING and names is not None:
                if names <= TASK_MAPPING_MAY_IMPORT:
                    continue
                violations.append(f"{relative}: {module} {sorted(names)}")
            else:
                violations.append(f"{relative}: {module}")
    return violations


def test_jobs_imports_a_task_package_only_through_the_task_mapping():
    assert TASK_PACKAGES <= ALLOWED_IMPORTS.keys()
    violations = [
        line
        for owner, path in source_files()
        if owner == "jobs"
        for line in task_package_imports(path, path.relative_to(SOURCE))
    ]
    assert not violations, (
        f"Only {TASK_MAPPING.as_posix()} may import a Task package, and only "
        f"{sorted(TASK_MAPPING_MAY_IMPORT)}:\n" + "\n".join(violations)
    )


def test_the_task_package_check_fails_other_imports(tmp_path: Path):
    cases = {
        "from mintmancer_engine.image_upscaling import prepare\n": [],
        "from mintmancer_engine.image_upscaling import JobContext\n": [TASK_MAPPING],
        "from mintmancer_engine.image_upscaling import prepare, JobContext\n": [TASK_MAPPING],
        "import mintmancer_engine.image_upscaling\n": [TASK_MAPPING],
        "from mintmancer_engine.image_upscaling.image_upscaling_job import prepare\n": [],
    }
    other = Path("jobs") / "job_runner.py"
    for index, (source, failing) in enumerate(cases.items()):
        path = tmp_path / f"planted_{index}.py"
        path.write_text(source, encoding="utf-8")
        failed = [r for r in (TASK_MAPPING, other) if task_package_imports(path, r)]
        assert failed == [*failing, other], source
    fine = tmp_path / "fine.py"
    fine.write_text("from mintmancer_engine.architectures import Cancelled\n", encoding="utf-8")
    assert task_package_imports(fine, other) == []


def test_only_architectures_and_devices_import_torch():
    violations = [
        str(path.relative_to(ENGINE))
        for owner, path in source_files()
        if owner not in TORCH_ALLOWED
        for name in imported_modules(path)
        if name.split(".")[0] == "torch"
    ]
    assert not violations, "torch imported outside architectures/devices:\n" + "\n".join(violations)


def test_only_architectures_imports_ncnn():
    violations = [
        str(path.relative_to(ENGINE))
        for owner, path in source_files()
        if owner not in NCNN_ALLOWED
        for name in imported_modules(path)
        if name.split(".")[0] == "ncnn"
    ]
    assert not violations, "ncnn imported outside architectures:\n" + "\n".join(violations)


def top_level_imports(path: Path) -> list[str]:
    """The modules imported when `path` is imported: at module level, in classes, and in
    blocks such as `if` and `try`, but not inside functions."""
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    names: list[str] = []
    pending: list[ast.AST] = list(tree.body)
    while pending:
        node = pending.pop()
        if isinstance(node, ast.FunctionDef | ast.AsyncFunctionDef | ast.Lambda):
            continue
        if isinstance(node, ast.Import):
            names.extend(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module:
            names.append(node.module)
        pending.extend(ast.iter_child_nodes(node))
    return names


def runtime_imports_at_top_level(paths: list[Path]) -> list[str]:
    return [
        f"{path}: {name}"
        for path in paths
        for name in top_level_imports(path)
        if name.split(".")[0] in RUNTIME_MODULES
    ]


def test_no_module_imports_a_runtime_at_the_top_level():
    violations = runtime_imports_at_top_level(python_files(SOURCE))
    assert not violations, (
        "Import a Runtime inside a function, so the Engine starts without it:\n"
        + "\n".join(violations)
    )


def test_the_runtime_import_check_fails_a_top_level_import(tmp_path: Path):
    fine = tmp_path / "fine.py"
    fine.write_text("def load() -> None:\n    import torch\n", encoding="utf-8")
    planted = [tmp_path / f"planted_{i}.py" for i in range(4)]
    for path, source in zip(
        planted,
        [
            "import torch\n",
            "from torch import nn\n",
            "try:\n    import onnxruntime.capi\nexcept ImportError:\n    pass\n",
            "class Upscaler:\n    import torch\n",
        ],
        strict=True,
    ):
        path.write_text(source, encoding="utf-8")
    assert len(runtime_imports_at_top_level([fine, *planted])) == len(planted)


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


def test_the_fake_upscaler_uses_only_architectures():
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


def has_generic_word(name: str) -> bool:
    return bool(BANNED_NAME_WORDS & set(name.lower().split("_")))


def banned_names(paths: list[Path], root: Path) -> list[str]:
    """The files under `root` whose name, or a folder on whose path below `root`, contains
    a generic word, such as `utils.py`, `job_manager.py` or `core/jobs.py`."""
    banned = []
    for path in paths:
        relative = path.relative_to(root)
        if any(has_generic_word(name) for name in (*relative.parent.parts, path.stem)):
            banned.append(str(relative))
    return banned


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


def test_no_file_or_folder_has_a_generic_name():
    violations = banned_names(python_files(SOURCE), SOURCE) + banned_names(
        python_files(TESTS), TESTS
    )
    assert not violations, "Name files and folders for what they contain:\n" + "\n".join(violations)


def test_init_files_define_no_functions_or_classes():
    violations = [
        line
        for path in python_files(SOURCE)
        if path.name == "__init__.py"
        for line in definitions_in_init(path)
    ]
    assert not violations, "An __init__.py only lists public names:\n" + "\n".join(violations)


def test_the_name_check_fails_generic_names():
    root = Path("src")
    planted = [
        root / name
        for name in (
            "utils.py",
            "job_helpers.py",
            "Manager.py",
            "common.py",
            "core.py",
            "feature_flags.py",
        )
    ]
    fine = [
        root / name
        for name in ("image_files.py", "__init__.py", "tiled.py", "commonwealth.py", "scores.py")
    ]
    assert banned_names(planted + fine, root) == [str(path.relative_to(root)) for path in planted]


def test_the_name_check_fails_generic_folder_names():
    root = Path("src")
    planted = [
        root / "core" / "jobs.py",
        root / "features" / "image" / "__init__.py",
        root / "jobs" / "upscale_helpers" / "tiles.py",
    ]
    fine = [root / "image_upscaling" / "image_upscaling_job.py", root / "scores" / "jobs.py"]
    assert banned_names(planted + fine, root) == [str(path.relative_to(root)) for path in planted]


def test_the_name_check_looks_only_below_its_root():
    root = Path("core") / "src"
    assert banned_names([root / "jobs" / "tiles.py"], root) == []


def test_the_init_check_fails_a_definition(tmp_path: Path):
    init = tmp_path / "__init__.py"
    init.write_text("from os import path\n\n__all__ = ['path']\n", encoding="utf-8")
    assert definitions_in_init(init) == []
    init.write_text("def helper() -> None: ...\n\nclass Thing: ...\n", encoding="utf-8")
    assert len(definitions_in_init(init)) == 2
