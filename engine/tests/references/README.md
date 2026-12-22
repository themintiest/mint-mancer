# Reference outputs

The outputs that `test_realesrgan_ncnn.py` compares the real `RealESRGAN_x4plus` on ncnn on
the CPU with. Each is `write_sample(path, width, height)` from `real_models.py`, upscaled 4x
by the same Model on PyTorch (float32) as one tile, so that it comes from an implementation
other than the one under test and has no seams of its own.

- `realesrgan_x4plus_200x40.png`: on the CPU. The test's Job runs as one tile too, so the
  comparison measures the two Runtimes' arithmetic alone.
- `realesrgan_x4plus_600x40.png`: on CUDA, where the image fits in one tile; on the CPU, tiles
  are at most 256 px. The test's Job runs as several tiles, so the comparison includes its
  seams, wherever the free RAM puts them.

Make them again when the Model or the sample changes: start the Engine on a copy of the
development Model package with its PyTorch weights only (`uv sync --group torch-cuda`), run a
`job.run` with `target_scale` 4 for each size on the Device above, check that it reports
progress once, and save the output here.
