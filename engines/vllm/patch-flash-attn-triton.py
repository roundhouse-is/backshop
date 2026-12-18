#!/usr/bin/env python3
"""Patch flash-attn Triton AMD bwd_prefill_onekernel autotune keys for Triton 3.9+.

Triton 3.9 rejects @triton.autotune(key=...) entries that are not parameters
of the decorated @triton.jit kernel. flash-attn 2.8.3 lists forward-kernel key
names in _bwd_preprocess, bwd_kernel_causal, and bwd_kernel_noncausal.

Idempotent: exits 0 if already patched, non-zero if the target file exists
with unexpected content or fails AST validation after patching.
"""

from __future__ import annotations

import ast
import importlib.util
import pathlib
import re
import sys

OLD_KEYS = (
    "IS_CAUSAL",
    "dropout_p",
    "MAX_SEQLENS_Q",
    "MAX_SEQLENS_K",
    "ACTUAL_HEAD_DIM",
    "IS_VARLEN",
    "HQ",
    "HK",
)

REPLACEMENTS: dict[str, tuple[str, ...]] = {
    "preprocess_autotune_keys": ("ACTUAL_HEAD_DIM", "IS_VARLEN", "max_seqlen_q"),
    "causal_autotune_keys": (
        "dropout_p",
        "max_seqlen_q",
        "max_seqlen_k",
        "ACTUAL_HEAD_DIM",
        "IS_VARLEN",
        "HQ",
        "HK",
    ),
    "noncausal_autotune_keys": (
        "dropout_p",
        "max_seqlen_q",
        "max_seqlen_k",
        "ACTUAL_HEAD_DIM",
        "IS_VARLEN",
        "HQ",
        "HK",
    ),
}

KERNEL_KEY_MAP = {
    "_bwd_preprocess": "preprocess_autotune_keys",
    "bwd_kernel_causal": "causal_autotune_keys",
    "bwd_kernel_noncausal": "noncausal_autotune_keys",
}


def find_target() -> pathlib.Path:
    spec = importlib.util.find_spec("flash_attn")
    if not spec or not spec.submodule_search_locations:
        raise SystemExit("flash_attn package not found")
    root = pathlib.Path(next(iter(spec.submodule_search_locations)))
    return root / "flash_attn_triton_amd" / "bwd_prefill_onekernel.py"


def parse_string_list(expr: str) -> tuple[str, ...] | None:
    try:
        val = ast.literal_eval(expr.strip())
    except (SyntaxError, ValueError):
        return None
    if isinstance(val, list) and all(isinstance(x, str) for x in val):
        return tuple(val)
    return None


def validate_ast(source: str, path: pathlib.Path) -> None:
    tree = ast.parse(source, filename=str(path))
    found_kernels: set[str] = set()
    for node in ast.walk(tree):
        if not isinstance(node, ast.FunctionDef) or node.name not in KERNEL_KEY_MAP:
            continue
        found_kernels.add(node.name)
        key_var = KERNEL_KEY_MAP[node.name]
        arg_names = {a.arg for a in node.args.args}
        expected = REPLACEMENTS[key_var]
        unknown = [k for k in expected if k not in arg_names]
        if unknown:
            raise SystemExit(
                f"{path}: {node.name} missing patched autotune key args: {unknown}"
            )
        has_autotune = False
        for dec in node.decorator_list:
            if (
                isinstance(dec, ast.Call)
                and isinstance(dec.func, ast.Attribute)
                and dec.func.attr == "autotune"
            ):
                has_autotune = True
                key_kw = next((kw for kw in dec.keywords if kw.arg == "key"), None)
                if (
                    key_kw is None
                    or not isinstance(key_kw.value, ast.Name)
                    or key_kw.value.id != key_var
                ):
                    raise SystemExit(
                        f"{path}: {node.name} @triton.autotune key= is not {key_var}"
                    )
        if not has_autotune:
            raise SystemExit(f"{path}: {node.name} missing @triton.autotune decorator")

    missing = set(KERNEL_KEY_MAP) - found_kernels
    if missing:
        raise SystemExit(f"{path}: missing expected kernel defs: {sorted(missing)}")

    # Verify every assignment to the three key variables in source holds the patched tuple.
    assigned: dict[str, int] = {k: 0 for k in REPLACEMENTS}
    for node in ast.walk(tree):
        if isinstance(node, ast.Assign) and len(node.targets) == 1:
            t = node.targets[0]
            if isinstance(t, ast.Name) and t.id in REPLACEMENTS:
                vals = ast.literal_eval(node.value)
                if tuple(vals) != REPLACEMENTS[t.id]:
                    raise SystemExit(
                        f"{path}:{node.lineno}: {t.id} = {vals!r}, expected {list(REPLACEMENTS[t.id])!r}"
                    )
                assigned[t.id] += 1
    for var, count in assigned.items():
        if count == 0:
            raise SystemExit(f"{path}: no assignment found for {var}")


def patch_source(source: str, path: pathlib.Path) -> tuple[str, int, int]:
    pattern = re.compile(
        r"^(?P<indent>[ \t]*)(?P<var>preprocess_autotune_keys|causal_autotune_keys|noncausal_autotune_keys)"
        r"\s*=\s*(?P<rhs>\[[^\]]*\])",
        re.MULTILINE,
    )
    changed = 0
    already = 0

    def repl(match: re.Match[str]) -> str:
        nonlocal changed, already
        indent = match.group("indent")
        var = match.group("var")
        rhs = match.group("rhs")
        current = parse_string_list(rhs)
        target = REPLACEMENTS[var]
        if current == target:
            already += 1
            return match.group(0)
        if current != OLD_KEYS:
            raise SystemExit(
                f"{path}: unexpected {var} value: {current!r} (expected {OLD_KEYS!r} or {target!r})"
            )
        changed += 1
        items = ", ".join(f'"{k}"' for k in target)
        return f"{indent}{var} = [{items}]"

    new_source = pattern.sub(repl, source)
    if changed + already == 0:
        raise SystemExit(f"{path}: found no *_autotune_keys assignments to patch")
    validate_ast(new_source, path)
    return new_source, changed, already


def main() -> int:
    target = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else find_target()
    if not target.is_file():
        print(f"skip: {target} does not exist")
        return 0
    original = target.read_text(encoding="utf-8")
    patched, changed, already = patch_source(original, target)
    if changed:
        target.write_text(patched, encoding="utf-8")
    print(
        f"patch-flash-attn-triton: {target} (changed={changed}, already_patched={already})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
