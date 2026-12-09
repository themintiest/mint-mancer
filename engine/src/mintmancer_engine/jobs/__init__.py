"""Jobs: the Tasks the Engine runs, keyed by Task id."""

from dataclasses import dataclass


@dataclass(frozen=True)
class TaskInfo:
    media_type: str


# Task id -> Task. The one mapping the Engine dispatches Jobs from.
TASKS: dict[str, TaskInfo] = {
    "image_upscaling": TaskInfo(media_type="image"),
}
