# Testing

Test behaviour through the public seams, and assert only on what the other side of the seam can observe.

## Seam 1: the protocol

- **Engine tests** start the real Engine process (`python -m mintmancer_engine`) and talk to it over stdio. They assert on JSON-RPC messages, output files and exit codes. Tests import nothing from `mintmancer_engine` except `__version__`; only the fake upscaler imports `architectures`: the contract, the registry and the Runtime checks (enforced by `test_import_boundaries.py`). Packages are installed into a temporary packages folder for each test, never read from the machine.
- **App tests** pump the whole App against a fake Engine that speaks the schema, and assert on what is on screen.
- Every protocol message in a test is validated against the protocol schema.

## Seam 2: the upscaling contract

- The Engine's tests use a fake upscaler, a nearest-neighbour upscaler registered through `tiled()`, so the whole suite runs on CPU. It lives in `engine/tests/fakes/` and is injected into the real Engine process as `sitecustomize` through `PYTHONPATH`, so the Engine carries no test code. It registers its own Runtime, `fake`, whose check can be made to fail; its Models come from a Model package that the tests install, as every Model does. It can blur its input before enlarging it, so that each output pixel depends on input pixels farther away, as a real Model's does and as seams need. It can simulate running out of memory above a tile size, slow tiles, output that isn't finite, unexpected failures, a crash of the Engine's process, a Job's thread that can't be started, a Runtime that leaves a child process running, an unavailable Runtime and a Runtime that can use only the CPU. On a GPU, its `fake` Runtime's memory is read through Vulkan, as ncnn's is, and its spare Runtime's isn't, as PyTorch's on CUDA isn't. It can also stand in for the real Runtimes, `torch` and `ncnn`, to show which one a Job runs on, and give the real PyTorch's GPUs another name or CUDA compute capability, and make it run out of GPU memory as a network moves to FP32. To give the Engine hardware the machine doesn't have, it can also replace the two fixed tools the Engine starts, the Vulkan probe and `nvidia-smi`, with scripts of its own: a probe that crashes, hangs or reports given GPUs (with their Vulkan driver versions, and with or without `VK_EXT_memory_budget`), and an `nvidia-smi` that reports given drivers.
- A test that needs a real GPU or PyTorch is marked `@pytest.mark.gpu`. It is skipped by default; run it with `uv run pytest -m gpu`.
- The real `RealESRGAN_x4plus` on ncnn on the CPU is not marked: it runs in CI, which builds the ncnn Runtime package and the Model's ncnn weights first. Like every test of a real Model, it installs development Packages into its temporary packages folder, and is skipped where they aren't built, except in CI (`MINTMANCER_REQUIRE_DEV_PACKAGES`), where it fails.

## Seam 3: the Engine supervisor (App)

- The App's Engine lifecycle (starting, the handshake and its timeout, running and cancelling Jobs, restarts, giving up, waiting for a stopped Engine to exit, planned changes and retrying) is tested through the interface of `EngineSupervisor` (`app/lib/src/services/engine_supervisor.dart`) in `app/test/engine_supervisor_test.dart`. Tests assert on its status, the outcomes of its Jobs, its record of Engine events, and what the fake Engine process saw: the requests it got, whether it was killed, and whether its pipes are still read.
- They run against the same fake Engine process as the App tests (`app/test/support/fake_engine.dart`), never a mocked connection, on real time with short `EngineTimings`.
- Whole-App tests keep only what the user sees of the lifecycle: the message when the Engine stops during a Job, Try again on the restarted Engine, the failed screen with Try again, the message when the Engine doesn't come back after a planned change, a cancel that times out, a stopped Job's files being deleted, and the switch to the CPU for the session.

## Pure decision units

A unit that is pure and does no IO, and only decides from the events it is fed, may be tested directly, with table tests, and with a fake clock when it measures time. Today those are the App's Engine restart policy (`app/lib/src/services/engine_restart_policy.dart`) and its choice of Device (`app/lib/src/services/device_choice.dart`). Everything else is tested through the seams.

## Fakes

Fakes stand in at exactly two points: the upscaling contract (Engine) and the Engine process (App, at seams 1 and 3), plus the Engine's fixed tools that report hardware, which the fake upscaler replaces, and the clock of a pure decision unit. Everything else is real.

## Bugs

A bug fix starts with a test at one of the seams that fails on the bug, then passes with the fix.

## Static checks

The import-boundary tests read source files without running them. They are the one kind of test that looks at code structure, and they stay limited to the rules in `architecture.md`, `security.md` and `code-organization.md`.
