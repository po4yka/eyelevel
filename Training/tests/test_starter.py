from eyelevel_data.coverage import goals


def test_complete_starter():
    plan = goals([])
    assert [g.split for g in plan] == ["train"] * 5 + ["validation"] * 2 + ["evaluator"] + [
        "test"
    ] * 4
    assert sum(len(g.steps()) for g in plan) == 294
    assert sum(g.visits * len(g.steps()) for g in plan) == 420
    repeated = {g.scenario: (g.visits, g.days) for g in plan if g.visits > 1}
    assert repeated == {"camera": (10, 2), "fine": (2, 2)}
