"""Untrained proxy graphs with the tensors of contract v0.2 (docs/ARCHITECTURE.md section 8.2).

They are for cost measurements only. Their outputs have no meaning.
"""

import torch
from torch import nn

CROP = (128, 256)
CONTROL_CHANNELS = 32
STATE_SHAPE = (1, 16, 16, 32)


class Block(nn.Module):
    """Two convolutions. The controls modulate the result elementwise when they are given."""

    def __init__(self, inputs: int, outputs: int, *, modulated: bool = False) -> None:
        super().__init__()
        self.first = nn.Conv2d(inputs, outputs, 3, padding=1)
        self.second = nn.Conv2d(outputs, outputs, 3, padding=1)
        self.film = nn.Conv2d(CONTROL_CHANNELS, 2 * outputs, 1) if modulated else None

    def forward(self, x: torch.Tensor, control: torch.Tensor | None = None) -> torch.Tensor:
        x = torch.relu(self.second(torch.relu(self.first(x))))
        if self.film is None or control is None:
            return x
        scale, shift = self.film(control).chunk(2, dim=1)
        return x * (1 + scale) + shift


class ProxyGenerator(nn.Module):
    """Candidate A: encoder and decoder with skip connections. The state is at 1/8 of the crop."""

    def __init__(self, widths: tuple[int, int, int, int] = (20, 40, 80, 160)) -> None:
        super().__init__()
        state = STATE_SHAPE[1]
        ins = (4, widths[0], widths[1], widths[2] + state)
        self.down = nn.ModuleList(
            Block(i, o, modulated=True) for i, o in zip(ins, widths, strict=True)
        )
        self.up = nn.ModuleList(
            Block(widths[level + 1] + widths[level], widths[level], modulated=True)
            for level in (2, 1, 0)
        )
        self.to_rgb = nn.Conv2d(widths[0], 3, 3, padding=1)
        self.to_state = nn.Conv2d(widths[3], state, 3, padding=1)
        self.pool = nn.MaxPool2d(2)
        self.resize = nn.Upsample(scale_factor=2, mode="nearest")

    def forward(
        self,
        source_rgb: torch.Tensor,
        input_mask: torch.Tensor,
        control: torch.Tensor,
        state_in: torch.Tensor,
    ) -> tuple[torch.Tensor, torch.Tensor]:
        x = torch.cat([source_rgb, input_mask], dim=1)
        skips: list[torch.Tensor] = []
        for level, block in enumerate(self.down):
            if level == 3:
                # The state enters before the last encoder block, so all outputs depend on it.
                x = torch.cat([x, state_in], dim=1)
            x = block(x, control)
            if level < 3:
                skips.append(x)
                x = self.pool(x)
        state_out = torch.tanh(self.to_state(x))
        for block in self.up:
            x = block(torch.cat([self.resize(x), skips.pop()], dim=1), control)
        return torch.tanh(self.to_rgb(x)), state_out


class ProxyEstimator(nn.Module):
    """One backbone on the binocular crop with a vector head and a mask head.

    The control estimator has no contract yet. The output shapes are placeholders.
    """

    def __init__(
        self, widths: tuple[int, int, int, int] = (16, 32, 64, 128), values: int = 48
    ) -> None:
        super().__init__()
        ins = (3, *widths[:3])
        self.down = nn.ModuleList(Block(i, o) for i, o in zip(ins, widths, strict=True))
        self.pool = nn.MaxPool2d(2)
        # Landmarks, eyelids, blink, and iris position are one vector.
        self.to_values = nn.Linear(widths[3], values)
        self.to_mask = nn.Conv2d(widths[3], 1, 3, padding=1)
        self.resize = nn.Upsample(scale_factor=8, mode="nearest")

    def forward(self, source_rgb: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        x = source_rgb
        for level, block in enumerate(self.down):
            x = block(x)
            if level < 3:
                x = self.pool(x)
        values = self.to_values(x.mean(dim=(2, 3)))
        return values, torch.sigmoid(self.resize(self.to_mask(x)))


class ProxyDispatch(nn.Module):
    """The inputs and outputs of the generator with almost no calculation.

    The time of one call is the fixed cost of a call: the dispatch and the copies of the tensors.
    """

    def __init__(self) -> None:
        super().__init__()
        self.to_rgb = nn.Conv2d(4, 3, 1)
        self.to_state = nn.Conv2d(STATE_SHAPE[1], STATE_SHAPE[1], 1)

    def forward(
        self,
        source_rgb: torch.Tensor,
        input_mask: torch.Tensor,
        control: torch.Tensor,
        state_in: torch.Tensor,
    ) -> tuple[torch.Tensor, torch.Tensor]:
        gain = 1 + control.mean()
        rgb = self.to_rgb(torch.cat([source_rgb, input_mask], dim=1))
        return torch.tanh(rgb * gain + state_in.mean()), torch.tanh(
            self.to_state(state_in) * gain + rgb.mean()
        )


def generator_inputs(seed: int = 0) -> tuple[torch.Tensor, ...]:
    """Fixed inputs of the generator contract, in the order of forward."""
    random = torch.Generator().manual_seed(seed)
    return (
        torch.rand(1, 3, *CROP, generator=random) * 2 - 1,
        (torch.rand(1, 1, *CROP, generator=random) > 0.5).float(),
        torch.rand(1, CONTROL_CHANNELS, 1, 1, generator=random) * 2 - 1,
        torch.rand(*STATE_SHAPE, generator=random) * 2 - 1,
    )
