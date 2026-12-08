# MintMancer

MintMancer is an open-source desktop application for AI-powered image and video processing that runs entirely on your own machine.

## Project Status

In design. No release is available yet.

## Goals

- **Local and offline**: your images never leave your computer, and the app makes no network calls.
- **GPU-accelerated**: uses an NVIDIA GPU through CUDA when one is available, and falls back to the CPU otherwise.
- **Easy to install**: one installer, with no need to install Python, CUDA or AI frameworks yourself.
- **Easy to use**: sensible defaults for people who have never opened a terminal.

## First Release (MVP)

- AI image upscaling with Real-ESRGAN.
- Single image at a time: PNG, JPEG or WebP.
- Any upscale factor up to 4×.
- Before/after preview, then export.
- Windows only.
- English and Vietnamese.
- Light and Dark themes.

Video upscaling, frame interpolation, more models, more GPU types, and macOS and Linux support are planned for later.

## Technology

- **Desktop app**: Flutter.
- **Processing engine**: Python, PyTorch and CUDA.

## License

GPL-3.0-or-later, with an additional permission to combine MintMancer with NVIDIA's CUDA libraries. See [`LICENSE`](LICENSE) and [`LICENSE-ADDITIONAL-PERMISSION.md`](LICENSE-ADDITIONAL-PERMISSION.md). Contributions require DCO sign-off; see [`CONTRIBUTING.md`](CONTRIBUTING.md).
