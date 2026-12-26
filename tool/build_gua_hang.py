"""Builds assets/taigi/gua_hang.onnx and gua_hang_tokens.txt, the app's voice.

Guā-hâng TTS (https://huggingface.co/Ryanjelly/gua-hang-taigi-tts) is a
Matcha-TTS-style acoustic model plus a Vocos vocoder. This joins the two into
one file with the inputs of a VITS model, which sherpa-onnx already runs on
Android and iOS, and stores the weights as 16-bit floats.

    git clone https://huggingface.co/Ryanjelly/gua-hang-taigi-tts
    git -C gua-hang-taigi-tts checkout c436620d4d06566b3d2cbef76ea152906dc3f34c
    uv venv -p 3.13 env && uv pip install -p env/bin/python \
        torch==2.11.0 numpy safetensors numba onnx onnxruntime
    env/bin/python tool/build_gua_hang.py gua-hang-taigi-tts

Each token the model reads is a sound with its tone, whether it is a light
syllable and whether it starts a word. sherpa-onnx passes one character per
token, so each combination gets a character of its own; lib/taigi_sounds.dart
makes the same characters.
"""

import io
import json
import sys
from pathlib import Path

import numpy as np
import onnx
import onnx.compose
import torch
from onnx import numpy_helper
from safetensors.torch import load_file
from torch import nn
from torch.nn import functional as F

SOURCE = Path(sys.argv[1]).resolve()
OUT = Path(sys.argv[2]) if len(sys.argv) > 2 else (
    Path(__file__).resolve().parent.parent / "assets/taigi")
sys.path.insert(0, str(SOURCE / "taigi_tts_lib"))

import model as gua_hang  # noqa: E402
import tokens  # noqa: E402
import vocos_model  # noqa: E402

STEPS = 10
FIRST_SOUND = 6  # after <pad>, <blank> and the four pauses
FIRST_FINAL = FIRST_SOUND + len(tokens.INITIALS)
FIRST_CHARACTER = 0x4E00


def fields(ids):
    """The model's eight fields, from ids laid out as in taigi_sounds.dart."""
    sound = ids >= FIRST_SOUND
    n = ids - FIRST_SOUND
    phone = torch.where(sound, n // 40 + FIRST_SOUND, ids)
    slot = torch.where(ids == 1, 1, torch.where(
        ~sound, 2, torch.where(phone < FIRST_FINAL, 3, 4)))
    tone = torch.where(sound, n // 4 % 10 + 1, 0)
    light = torch.where(sound, n // 2 % 2 + 1, 0)
    start = torch.where(sound, n % 2 + 1, 0)
    none = torch.zeros_like(ids)  # tone changes were learned, not given
    return torch.stack([phone, slot, tone, light, start, none, none, none], -1)


def rotary(self, x):
    """As the original, without its cache, so any length can be exported."""
    x = x.permute(2, 0, 1, 3)
    rotated, rest = x[..., : self.d], x[..., self.d :]
    half = self.d // 2
    theta = 1.0 / (self.base ** (torch.arange(0, self.d, 2).float() / self.d))
    angle = torch.arange(x.shape[0]).float()[:, None] * theta[None]
    angle = torch.cat([angle, angle], 1)[:, None, None, :]
    turned = torch.cat([-rotated[..., half:], rotated[..., :half]], -1)
    rotated = rotated * angle.cos() + turned * angle.sin()
    return torch.cat((rotated, rest), -1).permute(1, 2, 0, 3)


def whole(length, max_length=None):
    """The mask of one sentence on its own: nothing is padding."""
    return torch.arange(max_length)[None] < length[:, None]


class Voice(nn.Module):
    def __init__(self):
        super().__init__()
        meta = json.loads((SOURCE / "models/acoustic.json").read_text())
        self.acoustic = gua_hang.MatchaTaigi(
            meta["field_sizes"], meta["n_mels"], meta["mel_mean"], meta["mel_std"])
        self.acoustic.load_state_dict(load_file(SOURCE / "models/c2.safetensors"))
        vocos_model.WEIGHTS = str(SOURCE / "models/vocos-mel-24khz/vocos.safetensors")
        self.vocoder = vocos_model.load()
        # The inverse Fourier transform as a transposed convolution.
        size, hop = 1024, 256
        window = torch.hann_window(size)
        k = torch.arange(size // 2 + 1)[:, None] * torch.arange(size)[None]
        angle = 2 * torch.pi * (k % size) / size
        weight = torch.full((size // 2 + 1, 1), 2.0 / size)
        weight[0] = weight[-1] = 1.0 / size
        self.register_buffer("inverse", torch.cat(
            [angle.cos() * weight * window, -angle.sin() * weight * window])[:, None])
        self.register_buffer("window2", (window ** 2)[None, None])
        self.hop, self.trim = hop, size // 2

    def plan(self, x, x_length, noise_scale, length_scale, noise_scale_w):
        """The noise to start from, the frames to keep and what to aim for."""
        mu, logw, mask = self.acoustic.encoder(fields(x), x_length)
        # Frames per token, then repeat each token that many times.
        frames = (torch.ceil(torch.exp(logw) * mask) * length_scale)[0, 0]
        ends = torch.cumsum(frames, 0)
        total = ends[-1].clamp(min=1).long()
        padded = (total + 3) // 4 * 4  # the decoder halves the length twice
        at = torch.arange(padded).float()
        owner = (at[:, None] >= ends[None]).long().sum(1)
        inside = (owner < x.shape[1]).float()
        mu = mu[:, :, owner.clamp(max=x.shape[1] - 1)] * inside
        keep = (at < total).float()[None, None]
        # noise_scale_w has no use here, but sherpa-onnx always passes it.
        y = torch.randn_like(mu) * (noise_scale + 0 * noise_scale_w)
        return y, keep, mu

    def step(self, y, keep, mu, t):
        return y + self.acoustic.decoder.estimator(y, keep, mu, t) / STEPS

    def speak(self, y, keep):
        mel = (y * self.acoustic.mel_std + self.acoustic.mel_mean)
        mel = mel[:, :, : keep.sum().long()]
        h = self.vocoder.head.out(self.vocoder.backbone(mel)).transpose(1, 2)
        size, phase = h.chunk(2, 1)
        size = torch.exp(size).clamp(max=1e2)
        audio = F.conv_transpose1d(
            torch.cat([size * phase.cos(), size * phase.sin()], 1),
            self.inverse, stride=self.hop)
        overlap = F.conv_transpose1d(
            torch.ones_like(mel[:, :1]), self.window2, stride=self.hop)
        return (audio / overlap.clamp(min=1e-8))[:, :, self.trim : -self.trim]


def halve(model):
    """Weights as 16-bit floats, widened again when the model is loaded."""
    keep, casts = [], []
    for weight in model.graph.initializer:
        values = numpy_helper.to_array(weight)
        if values.dtype == np.float32 and values.size > 1024:
            name = weight.name
            weight.CopyFrom(numpy_helper.from_array(
                values.astype(np.float16), name + "_16"))
            casts.append(onnx.helper.make_node(
                "Cast", [name + "_16"], [name], to=onnx.TensorProto.FLOAT))
        keep.append(weight)
    nodes = casts + list(model.graph.node)
    del model.graph.node[:]
    model.graph.node.extend(nodes)


def export(voice, part, inputs, names, outputs, dynamic):
    """One of the voice's three parts as a graph, its names starting with it."""
    voice.forward = getattr(voice, part)
    file = io.BytesIO()
    with torch.no_grad():
        torch.onnx.export(
            voice, inputs, file, input_names=names, output_names=outputs,
            opset_version=17, dynamo=False, dynamic_axes=dynamic)
        result = voice.forward(*inputs)
    model = onnx.load_from_string(file.getvalue())
    return onnx.compose.add_prefix(model, part + "/").graph, result


def join(plan, step, speak):
    """plan, then step in a loop, then speak. Written out step by step, the
    engine would keep its own prepared copy of the weights for each step."""
    helper, kind = onnx.helper, onnx.TensorProto

    def same(source, target):
        return helper.make_node("Identity", [source], [target])

    body = helper.make_graph(
        [
            helper.make_node("Cast", ["i"], ["i_float"], to=kind.FLOAT),
            helper.make_node("Div", ["i_float", "steps_float"], ["step/t"]),
            same("y_in", "step/y"), same("plan/keep", "step/keep"),
            same("plan/mu", "step/mu"), *step.node,
            same("step/next", "y_out"), same("go_in", "go_out"),
        ],
        "step",
        [
            helper.make_tensor_value_info("i", kind.INT64, []),
            helper.make_tensor_value_info("go_in", kind.BOOL, []),
            helper.make_tensor_value_info("y_in", kind.FLOAT, [1, 100, None]),
        ],
        [
            helper.make_tensor_value_info("go_out", kind.BOOL, []),
            helper.make_tensor_value_info("y_out", kind.FLOAT, [1, 100, None]),
        ],
    )
    inputs = ["x", "x_length", "noise_scale", "length_scale", "noise_scale_w"]
    for value in plan.input:
        value.name = value.name.removeprefix("plan/")
    speak.output[0].name = "y"
    graph = helper.make_graph(
        [
            *(same(name, "plan/" + name) for name in inputs), *plan.node,
            helper.make_node("Loop", ["steps", "go", "plan/y"], ["speak/y"],
                             body=body),
            same("plan/keep", "speak/keep"), *speak.node,
            same("speak/audio", "y"),
        ],
        "gua_hang", list(plan.input), list(speak.output),
        [
            *plan.initializer, *step.initializer, *speak.initializer,
            helper.make_tensor("steps", kind.INT64, [], [STEPS]),
            helper.make_tensor("steps_float", kind.FLOAT, [], [STEPS]),
            helper.make_tensor("go", kind.BOOL, [], [True]),
        ],
    )
    model = helper.make_model(
        graph, opset_imports=[helper.make_opsetid("", 17)])
    model.ir_version = 8  # for the engine in the app
    return model


def main():
    gua_hang.MATMUL_CONV = False  # as the original does on a CPU
    gua_hang.sequence_mask = whole
    gua_hang.RotaryPositionalEmbeddings.forward = rotary
    voice = Voice().eval()
    one = torch.ones(1)
    x = torch.randint(FIRST_SOUND, 6000, (1, 41))
    x[:, ::2] = 1
    path = OUT / "gua_hang.onnx"
    time = {name: {2: "T"} for name in ("y", "keep", "mu", "next")}
    plan, (y, keep, mu) = export(
        voice, "plan", (x, torch.tensor([41]), one * 0.667, one, one),
        ["x", "x_length", "noise_scale", "length_scale", "noise_scale_w"],
        ["y", "keep", "mu"], {"x": {1: "L"}, **time})
    step, _ = export(voice, "step", (y, keep, mu, torch.tensor(0.5)),
                     ["y", "keep", "mu", "t"], ["next"], time)
    speak, _ = export(voice, "speak", (y, keep), ["y", "keep"], ["audio"],
                      {**time, "audio": {2: "S"}})
    model = join(plan, step, speak)
    halve(model)
    onnx.helper.set_model_props(model, {
        "model_type": "vits", "comment": "Gua-hang TTS, CC BY-SA 4.0",
        "language": "Taigi", "sample_rate": "24000", "n_speakers": "1",
        "frontend": "characters", "add_blank": "1", "blank_id": "1",
        "use_eos_bos": "0", "bos_id": "0", "eos_id": "0", "punctuation": "",
    })
    onnx.checker.check_model(model)
    onnx.save(model, str(path))
    count = FIRST_SOUND + (len(tokens.PHONES) - FIRST_SOUND) * 40
    (OUT / "gua_hang_tokens.txt").write_text("".join(
        f"{chr(FIRST_CHARACTER + i)} {i}\n" for i in range(2, count)))
    print(path, path.stat().st_size)
    print("sounds:", " ".join(p[2:] for p in tokens.PHONES[FIRST_SOUND:]))


if __name__ == "__main__":
    main()
