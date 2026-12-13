# Reference outputs

The outputs that `test_realesrgan_ncnn.py` compares the real `RealESRGAN_x4plus` on ncnn on
the CPU with. Each is `write_sample(path, width, height)` from `real_models.py`, upscaled 4x
by the Engine with the same Model on PyTorch on the CPU (float32), from a copy of the
development Model package with its PyTorch weights only, so that it comes from an
implementation other than the one under test.

- `realesrgan_x4plus_200x40.png`: one tile on any machine, so the comparison measures the
  two Runtimes' arithmetic alone.
- `realesrgan_x4plus_600x40.png`: several tiles. The CPU's tile size follows the free RAM,
  so this machine's seams can fall elsewhere than the reference's (it was made with tiles of
  256 px), and the test allows for that.

Make them again when the Model or the sample changes: start the Engine on that packages
folder (`uv sync --group torch-cuda`), run a `job.run` on the `cpu` Device with
`target_scale` 4 for each size, and save the output here.
