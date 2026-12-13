# Reference outputs

`realesrgan_x4plus_600x40.png`: the output that `test_realesrgan_ncnn.py` compares the real
`RealESRGAN_x4plus` on ncnn on the CPU with. It is `write_sample(path, 600, 40)` from
`real_models.py`, upscaled 4x by the Engine with the same Model on PyTorch on the CPU
(float32), from a copy of the development Model package with its PyTorch weights only. It
comes from an implementation other than the one under test, cut into the same three tiles
(the CPU's tiles are at most 256 px on either Runtime), so the comparison measures the
two Runtimes' arithmetic rather than where their tile seams fall.

Make it again when the Model, the sample or the CPU's tile size changes: start the Engine
on that packages folder (`uv sync --group torch-cuda`), run a `job.run` on the `cpu` Device
with `target_scale` 4, and save the output here.
