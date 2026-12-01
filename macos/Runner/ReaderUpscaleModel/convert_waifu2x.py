"""Build Waifu2xArt2x.mlmodel from the original waifu2x weight export."""

import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder
from coremltools.models.utils import save_spec


SOURCE = (
    "https://raw.githubusercontent.com/nagadomi/waifu2x/"
    "cc385f97a9debfe611316aabfd5d8bb30ba2dbeb/"
    "models/upconv_7/art/scale2.0x_model.json"
)
SOURCE_SHA256 = "8e5e66b0826607d29c038d5b8399b71fe9cc23950eb5ec57be5ab1f865f1ca31"
TILE = 128
HALO = 7


def convert(weights_path, output_path):
    original = weights_path.read_bytes()
    if hashlib.sha256(original).hexdigest() != SOURCE_SHA256:
        raise ValueError(f"Expected the pinned waifu2x weights from {SOURCE}")

    layers = json.loads(original)
    builder = NeuralNetworkBuilder(
        [("rgb", datatypes.Array(1, 3, TILE + 2 * HALO, TILE + 2 * HALO))],
        [("upscaled", datatypes.Array(1, 3, TILE * 2, TILE * 2))],
        disable_rank5_shape_mapping=True,
        use_float_arraytype=True,
    )
    previous = "rgb"
    for index, layer in enumerate(layers):
        name = f"conv{index + 1}"
        deconvolution = layer["class_name"] == "nn.SpatialFullConvolution"
        channels_in = layer["nInputPlane"]
        channels_out = layer["nOutputPlane"]
        height, width = layer["kH"], layer["kW"]
        weights = np.asarray(layer["weight"], dtype=np.float32)
        if deconvolution:
            # Torch and Core ML transposed convolutions both store input channels first.
            weights = weights.reshape(channels_in, channels_out, height, width)
            weights = weights.transpose(2, 3, 0, 1)
        else:
            weights = weights.reshape(channels_out, channels_in, height, width)
            weights = weights.transpose(2, 3, 1, 0)
        builder.add_convolution(
            name=name,
            kernel_channels=channels_in,
            output_channels=channels_out,
            height=height,
            width=width,
            stride_height=layer["dH"],
            stride_width=layer["dW"],
            border_mode="valid",
            groups=1,
            W=weights,
            b=np.asarray(layer["bias"], dtype=np.float32),
            has_bias=not deconvolution,
            is_deconv=deconvolution,
            input_name=previous,
            output_name=name,
            padding_top=layer["padH"],
            padding_bottom=layer["padH"],
            padding_left=layer["padW"],
            padding_right=layer["padW"],
        )
        if deconvolution:
            builder.add_clip("clip_rgb", name, "upscaled", min_value=0.0, max_value=1.0)
        else:
            previous = f"leaky_relu{index + 1}"
            builder.add_activation(previous, "LEAKYRELU", name, previous, params=[0.1])

    metadata = builder.spec.description.metadata
    metadata.author = "nagadomi"
    metadata.license = "MIT"
    metadata.shortDescription = "waifu2x UpConv7 Art 2×, scale only."
    metadata.userDefined["source"] = SOURCE
    metadata.userDefined["source_sha256"] = SOURCE_SHA256
    save_spec(builder.spec, str(output_path))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("weights", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    convert(args.weights, args.output)
