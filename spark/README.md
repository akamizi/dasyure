# SPARK Core

This directory contains small, stable units whose behavior is important enough
to carry explicit SPARK contracts.

Code belongs here when it is shared across subsystems and has a clear, stable
contract: string classifiers, path splitters, identifier validators, bounds
logic, normalization rules, and other pure decision helpers. Runtime code may
depend on these packages directly; `spark_helpers.gpr` is the independent proof
gate used before the platform image builds.
