# AutoISA Direct-CI: CDFG Configuration Integration Plan

## Current Foundation

The current work establishes a useful asynchronous Direct-CI engine prototype. It includes:

- An engine-level testbench.
- Event and latency reporting in CSV format.
- Randomized functional testing.
- An initial experiment showing overlap between a custom instruction and independent scalar execution.
- A unified regression entry point.

At present, the execution path supports one fixed CDFG demonstration datapath with selectable latency settings. These settings exercise the same CDFG topology; they do not yet represent independently configured CDFGs.

## Next Objective

The next objective is to make CDFG integration configuration-driven. A generated CDFG should be connected through a stable interface instead of requiring its computation to be hard-coded into the shared execution engine.

The configuration boundary should identify the CDFG, describe its operand and parameter bindings, and select the RTL provider or datapath that executes it. The request, lifecycle control, result, and observability paths should remain common across different CDFGs.

## Proposed Configuration Contract

The first implementation can use a compile-time configuration or generated package. It does not need to interpret an arbitrary graph dynamically.

Suggested configuration fields include:

- `cdfg_id`: stable identity used by decode, dispatch, tracing, and result correlation.
- `operand_bindings`: number, order, and meaning of the scalar operands supplied to the CDFG.
- `parameters`: legal configuration values such as generated constants or a latency profile.
- `provider_binding`: mapping from `cdfg_id` to a concrete RTL provider, adapter, or generated datapath.
- `result_metadata`: result width, destination behavior, and optional status information.

## Suggested Development Direction

1. Define a common CDFG request/response contract carrying the hart ID, transaction ID, CDFG ID, operands, parameters, result, and status.
2. Move CDFG selection out of the hard-coded engine state machine and introduce a small provider registry or dispatcher driven by `cdfg_id`.
3. Adapt the existing `CDFG_DEMO` implementation as the first provider behind the new interface while preserving its current behavior.
4. Add a structurally different second CDFG provider to demonstrate support for different computations, rather than only different latency settings.
5. Extend event and CSV output with `cdfg_id` and a per-accept job sequence so that different CDFGs and reused transaction IDs remain distinguishable.
6. Document how to add another generated CDFG, including its configuration entry, operand mapping, provider binding, software macro, and reference model.

## Design Guidance

- Keep the CV-X-IF-facing protocol common. CDFG-specific behavior should begin behind the configuration and dispatch boundary.
- Preserve transaction identity, result backpressure, and commit/kill routing independently of the selected CDFG provider.
- Prefer an explicit provider interface over a growing opcode-specific case statement in the shared engine.
- Treat support for several compile-time CDFG providers as the immediate goal. Runtime interpretation of arbitrary CDFGs and multi-engine concurrency can remain later extensions.

## Intended Outcome

After this step, the Direct-CI substrate should no longer be tied to one demonstration graph. Integrating a new CDFG should primarily require a configuration entry and a provider that follows the common contract, while issue, queueing, lifecycle control, result delivery, and tracing remain reusable.

This document describes the recommended technical direction and is not intended as a fixed delivery schedule.
