# MintMancer

MintMancer is an open-source Windows desktop app that upscales images with AI, entirely on your own machine.

## Project Status

The first release is out: get it under [Download](#download). It upscales images; video upscaling is planned next.

## Download

**[Download MintMancer for Windows](https://github.com/themintiest/mint-mancer/releases/latest)**: this link always leads to the latest release, with its requirements and how to install it.

## Goals

- **Local and offline**: your images never leave your computer. The app goes online only to list and download more Models, and only when you ask it to.
- **GPU-accelerated**: uses an NVIDIA, AMD or Intel GPU through Vulkan when its driver supports Vulkan and FP16 calculations, and falls back to the CPU, which is much slower, otherwise.
- **Easy to install**: one offline installer, with no need to install Python, CUDA or AI frameworks yourself, and no administrator rights.
- **Easy to use**: sensible defaults for people who have never opened a terminal.

## First Release (MVP)

- AI image upscaling with Real-ESRGAN (`RealESRGAN_x4plus`).
- Single image at a time: PNG, JPEG or WebP.
- 2×, 3× or 4×, up to 16,384 px on each side of the result.
- Before/after preview, then export.
- Windows 10 and 11, 64-bit (x64).
- English and Vietnamese.
- Light and Dark themes.

Video upscaling, frame interpolation, more models, and macOS and Linux support are planned for later.

## Technology

- **Desktop app**: Flutter.
- **Processing engine**: Python, with [ncnn](https://github.com/Tencent/ncnn) running the AI model on the GPU through Vulkan, or on the CPU. The engine can also use PyTorch with CUDA, which the installer doesn't include: today that is for development only.

## License

GPL-3.0-or-later, with additional permissions to combine MintMancer with NVIDIA's CUDA libraries and with the Microsoft Visual C++ runtime libraries. See [`LICENSE`](LICENSE) and [`LICENSE-ADDITIONAL-PERMISSION.md`](LICENSE-ADDITIONAL-PERMISSION.md). Contributions require DCO sign-off; see [`CONTRIBUTING.md`](CONTRIBUTING.md).
