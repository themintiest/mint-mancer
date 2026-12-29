MintMancer enlarges images with AI, entirely on your own PC. Your images never leave your computer. MintMancer goes online only to list and download more Models, and only when you ask it to.

- Enlarges a PNG, JPEG or WebP image to 2×, 3× or 4× its size with Real-ESRGAN, one image at a time. The result can be up to 16,384 px on each side.
- Compares the result with the original before you export it.
- Runs on your graphics card when it can, and on the processor (CPU) otherwise.
- In English and Vietnamese, with light and dark themes.

## Requirements

- Windows 10 or 11, 64-bit (x64).
- For speed, a graphics card whose driver supports Vulkan and half-precision (FP16) calculations. Without one, MintMancer uses the processor, which is much slower.

You don't need Python, CUDA or an internet connection: the installer contains everything it takes to enlarge images. Only downloading more Models needs a connection.

## Install

1. Download `MintMancer-Setup.exe` below, under **Assets**.
2. Check the file, as described in the next section.
3. Run it and follow the steps. It installs for your Windows account only and doesn't ask for administrator rights. Windows will probably show a warning first: see "The Windows warning" below.

## Check the file

The SHA-256 of `MintMancer-Setup.exe` {{version}} is:

```text
{{sha256}}
```

To compare it with the file you downloaded, open PowerShell from the Start menu and run this. If the file you just downloaded is in another folder or has another name, change the path: a browser that finds an older `MintMancer-Setup.exe` in Downloads saves the new one as, for example, `MintMancer-Setup (1).exe`.

```powershell
(Get-FileHash "$HOME\Downloads\MintMancer-Setup.exe").Hash -eq "{{sha256}}"
```

`True` means your file is the one published here. If PowerShell says it can't find the path, correct the path and run the command again. If you see `False` for the right file, don't run it: delete it and download it again.

## The Windows warning

This installer isn't digitally signed, so Windows can't tell who made it. When you run it, Microsoft Defender SmartScreen will probably show a blue window titled "Windows protected your PC", which says that it stopped an unrecognized app. Your browser may also warn you about the download.

If the check above showed `True` and you want to go on, choose **More info**, then **Run anyway**. The window lists the publisher as unknown, which is expected for an unsigned installer.

**TODO before publishing: replace this line with the screenshot of the SmartScreen window.**

If Smart App Control is turned on in Windows 11, Windows may block the installer with no way to continue. MintMancer can't be installed on that PC while it is on.

## Tested on

**TODO before publishing: fill in one row for each PC tested with this installer, and delete this line. List only results that were recorded.**

| Windows version | Graphics card and driver | Ran on | Result |
|---|---|---|---|
| TODO | TODO | TODO | TODO |

Not tested: a PC without a graphics card that MintMancer can use, where it should run on the processor (CPU). **TODO before publishing: list the other kinds of hardware nobody has tested.**
