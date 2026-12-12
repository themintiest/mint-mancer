"""SPAN: the Swift Parameter-free Attention Network, for Models such as 4xNomos8k_span_otf_medium.

Vendored from the SPAN authors' repository (https://github.com/hongyuanyu/SPAN), commit
ee5bc38627838afcfe01b51545469613a157186b, file basicsr/archs/span_arch.py. That repository is
a fork of BasicSR and is released under the Apache License 2.0. The file carries no notice
of its own; the repository's license file carries BasicSR's:

    Copyright 2018-2022 BasicSR Authors

    Licensed under the Apache License, Version 2.0 (the "License");
    you may not use this file except in compliance with the License.
    You may obtain a copy of the License at

        http://www.apache.org/licenses/LICENSE-2.0

    Unless required by applicable law or agreed to in writing, software
    distributed under the License is distributed on an "AS IS" BASIS,
    WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
    See the License for the specific language governing permissions and
    limitations under the License.

Changed for MintMancer: the classes are defined inside `build_span()`, so that importing this
file doesn't import PyTorch. The registry decorator and the benchmark under `__main__` are
removed. Every network built here loads trained weights and only runs inference, so
`Conv3XC` drops its training path: its three convolutions are fused into `eval_conv` once,
by `SPAN.fuse()` after the weights are loaded, instead of before every forward pass. The
input mean is a non-persistent buffer, so it moves to the network's Device with it. The
helpers `_make_pair`, `activation` and `sequential` are replaced by the PyTorch calls they
make here. Type hints are added and the code is formatted for this project.
"""

from typing import Any


def build_span(
    num_in_ch: int,
    num_out_ch: int,
    feature_channels: int = 48,
    upscale: int = 4,
    bias: bool = True,
    img_range: float = 255.0,
    rgb_mean: tuple[float, float, float] = (0.4488, 0.4371, 0.4040),
) -> Any:  # noqa: ANN401  # a torch.nn.Module; PyTorch is optional, so not named here
    """A SPAN with untrained weights. Imports PyTorch. Call `fuse()` after loading weights."""
    import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

    nn = torch.nn
    F = torch.nn.functional

    def conv_layer(
        in_channels: int, out_channels: int, kernel_size: int, bias: bool = True
    ) -> torch.nn.Conv2d:
        """
        Re-write convolution layer for adaptive `padding`.
        """
        padding = (kernel_size - 1) // 2
        return nn.Conv2d(in_channels, out_channels, kernel_size, padding=padding, bias=bias)

    def pixelshuffle_block(
        in_channels: int, out_channels: int, upscale_factor: int = 2, kernel_size: int = 3
    ) -> torch.nn.Sequential:
        """
        Upsample features according to `upscale_factor`.
        """
        conv = conv_layer(in_channels, out_channels * (upscale_factor**2), kernel_size)
        pixel_shuffle = nn.PixelShuffle(upscale_factor)
        return nn.Sequential(conv, pixel_shuffle)

    def bias_of(conv: torch.nn.Conv2d) -> torch.Tensor:
        """A convolution's bias. Every convolution in SPAN has one."""
        if conv.bias is None:
            raise ValueError("A SPAN convolution has no bias")
        return conv.bias

    def weight_and_bias(conv: torch.nn.Conv2d) -> tuple[torch.Tensor, torch.Tensor]:
        """Copies of a convolution's weight and bias."""
        return conv.weight.data.clone().detach(), bias_of(conv).data.clone().detach()

    class Conv3XC(nn.Module):
        def __init__(
            self,
            c_in: int,
            c_out: int,
            gain1: int = 1,
            gain2: int = 0,
            s: int = 1,
            bias: bool = True,
            relu: bool = False,
        ) -> None:
            super().__init__()
            self.stride = s
            self.has_relu = relu
            gain = gain1

            self.sk = nn.Conv2d(
                in_channels=c_in, out_channels=c_out, kernel_size=1, padding=0, stride=s, bias=bias
            )
            self.conv = nn.Sequential(
                nn.Conv2d(
                    in_channels=c_in, out_channels=c_in * gain, kernel_size=1, padding=0, bias=bias
                ),
                nn.Conv2d(
                    in_channels=c_in * gain,
                    out_channels=c_out * gain,
                    kernel_size=3,
                    stride=s,
                    padding=0,
                    bias=bias,
                ),
                nn.Conv2d(
                    in_channels=c_out * gain,
                    out_channels=c_out,
                    kernel_size=1,
                    padding=0,
                    bias=bias,
                ),
            )

            self.eval_conv = nn.Conv2d(
                in_channels=c_in, out_channels=c_out, kernel_size=3, padding=1, stride=s, bias=bias
            )

        def update_params(self) -> None:
            convs = [conv for conv in self.conv if isinstance(conv, nn.Conv2d)]
            (w1, b1), (w2, b2), (w3, b3) = (weight_and_bias(conv) for conv in convs)

            w = (
                F.conv2d(w1.flip(2, 3).permute(1, 0, 2, 3), w2, padding=2, stride=1)
                .flip(2, 3)
                .permute(1, 0, 2, 3)
            )
            b = (w2 * b1.reshape(1, -1, 1, 1)).sum((1, 2, 3)) + b2

            weight_concat = (
                F.conv2d(w.flip(2, 3).permute(1, 0, 2, 3), w3, padding=0, stride=1)
                .flip(2, 3)
                .permute(1, 0, 2, 3)
            )
            bias_concat = (w3 * b.reshape(1, -1, 1, 1)).sum((1, 2, 3)) + b3

            sk_w, sk_b = weight_and_bias(self.sk)
            target_kernel_size = 3

            h_pixels_to_pad = (target_kernel_size - 1) // 2
            w_pixels_to_pad = (target_kernel_size - 1) // 2
            sk_w = F.pad(sk_w, [h_pixels_to_pad, h_pixels_to_pad, w_pixels_to_pad, w_pixels_to_pad])

            self.eval_conv.weight.data = weight_concat + sk_w
            bias_of(self.eval_conv).data = bias_concat + sk_b

        def forward(self, x: torch.Tensor) -> torch.Tensor:
            out = self.eval_conv(x)
            if self.has_relu:
                out = F.leaky_relu(out, negative_slope=0.05)
            return out

    class SPAB(nn.Module):
        def __init__(
            self,
            in_channels: int,
            mid_channels: int | None = None,
            out_channels: int | None = None,
            bias: bool = False,
        ) -> None:
            super().__init__()
            if mid_channels is None:
                mid_channels = in_channels
            if out_channels is None:
                out_channels = in_channels

            self.in_channels = in_channels
            self.c1_r = Conv3XC(in_channels, mid_channels, gain1=2, s=1)
            self.c2_r = Conv3XC(mid_channels, mid_channels, gain1=2, s=1)
            self.c3_r = Conv3XC(mid_channels, out_channels, gain1=2, s=1)
            self.act1 = torch.nn.SiLU(inplace=True)
            self.act2 = nn.LeakyReLU(0.1, inplace=True)

        def forward(self, x: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
            out1 = self.c1_r(x)
            out1_act = self.act1(out1)

            out2 = self.c2_r(out1_act)
            out2_act = self.act1(out2)

            out3 = self.c3_r(out2_act)

            sim_att = torch.sigmoid(out3) - 0.5
            out = (out3 + x) * sim_att

            return out, out1, sim_att

    class SPAN(nn.Module):
        """
        Swift Parameter-free Attention Network for Efficient Super-Resolution
        """

        mean: torch.Tensor

        def __init__(
            self,
            num_in_ch: int,
            num_out_ch: int,
            feature_channels: int = 48,
            upscale: int = 4,
            bias: bool = True,
            img_range: float = 255.0,
            rgb_mean: tuple[float, float, float] = (0.4488, 0.4371, 0.4040),
        ) -> None:
            super().__init__()

            in_channels = num_in_ch
            out_channels = num_out_ch
            self.img_range = img_range
            self.register_buffer("mean", torch.Tensor(rgb_mean).view(1, 3, 1, 1), persistent=False)

            self.conv_1 = Conv3XC(in_channels, feature_channels, gain1=2, s=1)
            self.block_1 = SPAB(feature_channels, bias=bias)
            self.block_2 = SPAB(feature_channels, bias=bias)
            self.block_3 = SPAB(feature_channels, bias=bias)
            self.block_4 = SPAB(feature_channels, bias=bias)
            self.block_5 = SPAB(feature_channels, bias=bias)
            self.block_6 = SPAB(feature_channels, bias=bias)

            self.conv_cat = conv_layer(
                feature_channels * 4, feature_channels, kernel_size=1, bias=True
            )
            self.conv_2 = Conv3XC(feature_channels, feature_channels, gain1=2, s=1)

            self.upsampler = pixelshuffle_block(
                feature_channels, out_channels, upscale_factor=upscale
            )

        def fuse(self) -> None:
            """Fuse each Conv3XC's convolutions into its `eval_conv`, from the loaded weights."""
            with torch.no_grad():
                for module in self.modules():
                    if isinstance(module, Conv3XC):
                        module.update_params()

        def forward(self, x: torch.Tensor) -> torch.Tensor:
            x = (x - self.mean.type_as(x)) * self.img_range

            out_feature = self.conv_1(x)

            out_b1, _, _att1 = self.block_1(out_feature)
            out_b2, _, _att2 = self.block_2(out_b1)
            out_b3, _, _att3 = self.block_3(out_b2)

            out_b4, _, _att4 = self.block_4(out_b3)
            out_b5, _, _att5 = self.block_5(out_b4)
            out_b6, out_b5_2, _att6 = self.block_6(out_b5)

            out_b6 = self.conv_2(out_b6)
            out = self.conv_cat(torch.cat([out_feature, out_b6, out_b1, out_b5_2], 1))
            output = self.upsampler(out)

            return output

    return SPAN(num_in_ch, num_out_ch, feature_channels, upscale, bias, img_range, rgb_mean)
