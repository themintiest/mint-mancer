"""A tiny RRDBNet Model for tests: real-shaped weights that run in milliseconds."""

import io


def tiny_rrdbnet_x2_weights(**scales: float) -> bytes:
    """A BasicSR checkpoint, `{"params": ...}`, of an x2 RRDBNet with 2 blocks of 8
    features growing by 4, with random weights. `scales` multiplies the weights of the
    convolutions it names."""
    import torch

    feat, grow, in_ch = 8, 4, 3 * 4  # x2 unshuffles its 3 input channels into 12
    shapes = {"conv_first": (feat, in_ch)}
    for block in range(2):
        for rdb in (1, 2, 3):
            for conv in range(1, 6):
                out = feat if conv == 5 else grow
                shapes[f"body.{block}.rdb{rdb}.conv{conv}"] = (out, feat + (conv - 1) * grow)
    for name in ("conv_body", "conv_up1", "conv_up2", "conv_hr"):
        shapes[name] = (feat, feat)
    shapes["conv_last"] = (3, feat)
    generator = torch.Generator().manual_seed(0)
    params = {}
    for name, (out, inp) in shapes.items():
        scale = scales.get(name, 1.0)
        params[f"{name}.weight"] = torch.randn(out, inp, 3, 3, generator=generator) * 0.05 * scale
        params[f"{name}.bias"] = torch.zeros(out)
    params["conv_last.bias"] += 0.5  # Mid-grey, so that the output isn't clipped to black.
    buffer = io.BytesIO()
    torch.save({"params": params}, buffer)
    return buffer.getvalue()
