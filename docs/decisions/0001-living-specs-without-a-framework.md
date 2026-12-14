# 0001. Living specs without a spec framework

**Date:** 14 December 2026

**Status:** accepted

## Context

One person develops the project, with coding agents, in sequence. A spec framework such as OpenSpec adds steps that move a task through statuses and an archive step that merges change files into the specs. For one developer these steps cost more than they give. Capable models plan and check their own work. A procedure in the agent guide is followed literally and competes with the plan of the model. Such models get more value from two things: context that the code cannot show, and checks that they can run.

## Decision

1. The project uses no spec framework and no task statuses.
2. A spec is a normal document that describes the current behavior of one capability. A change of behavior and the change of its spec are in the same commit.
3. A spec uses the Requirement and Scenario format. Each Scenario is an acceptance criterion that names its test.
4. A decision with a tradeoff that is not obvious gets a short decision record in `docs/decisions/`.
5. A plan is temporary. It is in the plan mode of the tool or in `.plans/`, which Git ignores.
6. A mechanical check replaces the archive step. A map links code paths to spec files. A pre-commit hook gives a warning when the code of a path changes and its spec does not. The commit trailer `Spec-Impact: none` states that the behavior did not change.
7. A long autonomous run keeps a state file `.work/<task>/progress.md` in Git: the goal, the criteria for done, the decisions, and the dead ends. The file is deleted in the change that completes the task.
8. All of this is plain Markdown and `AGENTS.md`. No part depends on the commands of one tool.

## Consequences

- There is no separate review of intent before the code, and no set of parallel proposals. This is accepted for one developer who works in sequence.
- A model that corrects a failing test can also change a spec to agree with a wrong implementation. Thus the diff of `docs/specs/` is reviewed first and separately. A commit that changes code, its test, and its spec together gets special attention.
- Without the mechanical check the specs become old. The map and the hook are added in the change that adds the first spec. Until then no code has a spec, and the check has nothing to compare.

## When to decide again

When several agents make changes that overlap at the same time, the changes are not merged in sequence. A model with one folder for each change, merged into the specs at the end, is then better.
