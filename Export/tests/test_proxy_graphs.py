import pytest
import torch

from proxy_graphs import (
    CROP,
    STATE_SHAPE,
    ProxyDispatch,
    ProxyEstimator,
    ProxyGenerator,
    generator_inputs,
)


@pytest.mark.parametrize("graph", [ProxyGenerator, ProxyDispatch])
def test_generator_contract_and_state_branch(graph: type[torch.nn.Module]) -> None:
    torch.manual_seed(0)
    model = graph().eval()
    inputs = generator_inputs()
    with torch.no_grad():
        rgb, state = model(*inputs)
        other_state = model(*inputs[:3], inputs[3] + 0.5)
        other_source = model(inputs[0] * 0.5, *inputs[1:])
        other_mask = model(inputs[0], 1 - inputs[1], *inputs[2:])
        other_control = model(*inputs[:2], inputs[2] + 0.5, inputs[3])
    assert rgb.shape == (1, 3, *CROP)
    assert state.shape == STATE_SHAPE
    # A compiler can remove a state branch that the outputs do not use (ARCHITECTURE.md section 9).
    assert not torch.allclose(rgb, other_state[0])
    assert not torch.allclose(state, other_state[1])
    assert not torch.allclose(state, other_source[1])
    assert not torch.allclose(state, other_mask[1])
    assert not torch.allclose(state, other_control[1])


def test_estimator_shapes() -> None:
    values, mask = ProxyEstimator().eval()(generator_inputs()[0])
    assert values.shape == (1, 48)
    assert mask.shape == (1, 1, *CROP)
