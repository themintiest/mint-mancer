"""The memory that one image took on its Device, from readings taken between its tiles, for
the log: on a machine without Python, the log is the only record of it.

- On a GPU that the implementation reaches through Vulkan: the highest `heapUsage` of its
  device-local heap read after each tile, over its value before the first one. ncnn keeps
  its pools over the whole image, so the most it holds is after the last tile. Without a
  reading (no VK_EXT_memory_budget), unavailable. Through anything else, such as CUDA,
  which Vulkan's reading doesn't count, it isn't read.
- On the CPU: the process's peak commit charge at the end, over its commit charge at the
  start. That peak covers the process's whole life, so an image that didn't raise it gets
  no figure.

Nothing samples inside a tile: the readings are what the Engine sees between tiles.
"""

from mintmancer_engine.architectures.contract import DeviceFacts
from mintmancer_engine.devices import GPU, Commit, gpu_memory_used_bytes, process_commit


class PeakMemory:
    """Readings of one image's memory, started before its first tile."""

    def __init__(self, device: DeviceFacts, *, vulkan: bool) -> None:
        self._gpu_id = device.id if device.kind == GPU else None
        self._vulkan = vulkan
        self._gpu_start: int | None = None
        self._gpu_peak: int | None = None
        self._commit_start: Commit | None = None
        if self._gpu_id is not None:
            if vulkan:
                self._gpu_start = self._gpu_peak = gpu_memory_used_bytes(self._gpu_id)
        else:
            self._commit_start = process_commit()

    def after_tile(self) -> None:
        if self._gpu_id is None or self._gpu_peak is None:
            return
        used = gpu_memory_used_bytes(self._gpu_id)
        self._gpu_peak = None if used is None else max(self._gpu_peak, used)

    def summary(self, largest_tile_pixels: int) -> str:
        """The peak, and the KiB it took per input pixel of the largest tile, in words."""
        if self._gpu_id is not None:
            if not self._vulkan:
                return "peak GPU memory not read for this Runtime"
            if self._gpu_start is None or self._gpu_peak is None:
                return "peak GPU memory unavailable"
            return "peak GPU memory " + _figures(
                self._gpu_peak - self._gpu_start, largest_tile_pixels
            )
        end = process_commit()
        if self._commit_start is None or end is None:
            return "peak commit unavailable"
        if end.peak <= self._commit_start.peak:
            return "peak commit not raised by this image"
        return "peak commit " + _figures(end.peak - self._commit_start.now, largest_tile_pixels)


def _figures(peak_bytes: int, pixels: int) -> str:
    return f"{peak_bytes / 2**20:.1f} MiB; {peak_bytes / 1024 / max(pixels, 1):.1f} KiB per pixel"
