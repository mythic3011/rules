#!/usr/bin/env python3
"""Build-time POSIX shell bundler driven by repository manifest data."""
from __future__ import annotations

import argparse
import hashlib
import heapq
import json
import os
import re
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

DEFAULT_ROOT = Path(__file__).resolve().parents[1]
_WORD_CHARS = frozenset(" \t;|&(){}<>")
_COMMENT_BOUNDARY_CHARS = frozenset(" \t\n;|&(){}")
_DEFAULT_CONTRACT: BundleContract | None = None


class ShbundleError(Exception):
    """User-facing builder/validation error."""


@dataclass(frozen=True)
class ModuleSpec:
    name: str
    path: str
    depends: tuple[str, ...]
    before: tuple[str, ...]
    after: tuple[str, ...]


@dataclass(frozen=True)
class AppSpec:
    name: str
    entry: str
    depends: tuple[str, ...]
    output: str
    manifest: str | None
    checksum: str | None


@dataclass(frozen=True)
class BundleContract:
    schema_version: int
    module_begin: str
    module_end: str
    name_pattern: re.Pattern[str]
    set_options_pattern: re.Pattern[str]
    main_dispatch_pattern: re.Pattern[str]
    function_pattern: re.Pattern[str]
    side_effect_checks: tuple[tuple[str, re.Pattern[str]], ...]
    allowed_top_keys: frozenset[str]
    allowed_module_keys: frozenset[str]
    allowed_app_keys: frozenset[str]


@dataclass(frozen=True)
class TopLevelLine:
    line_index: int
    text: str
    is_main_dispatch: bool = False


@dataclass(frozen=True)
class ParsedModule:
    lines: tuple[str, ...]
    top_level: tuple[TopLevelLine, ...]
    main_dispatch_lines: frozenset[int]
    body_lines: frozenset[int]


@dataclass(frozen=True)
class Manifest:
    schema_version: int
    generated_root: str
    modules: dict[str, ModuleSpec]
    apps: dict[str, AppSpec]
    root: Path
    path: Path
    relpath: str
    contract: BundleContract
    paths_to_modules: dict[str, str] = field(default_factory=dict, repr=False, compare=False)
    source_cache: dict[str, str] = field(default_factory=dict, repr=False, compare=False)
    parsed_cache: dict[str, ParsedModule] = field(default_factory=dict, repr=False, compare=False)
    validated_apps: set[str] = field(default_factory=set, repr=False, compare=False)


def _unique_object_pairs(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    obj: dict[str, Any] = {}
    for key, value in pairs:
        if key in obj:
            raise ShbundleError(f"duplicate JSON key: {key}")
        obj[key] = value
    return obj


def _req_obj(value: Any, label: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise ShbundleError(f"invalid manifest: {label} must be an object")
    return value


def _req_str(value: Any, label: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ShbundleError(f"invalid manifest: {label} must be a non-empty string")
    return value


def _str_set(value: Any, label: str) -> frozenset[str]:
    if not isinstance(value, list) or not value:
        raise ShbundleError(f"invalid manifest: {label} must be a non-empty array of strings")
    items = [_req_str(item, f"{label}[{i}]") for i, item in enumerate(value)]
    if len(items) != len(set(items)):
        raise ShbundleError(f"invalid manifest: {label} contains duplicate keys")
    return frozenset(items)


def _str_tuple(value: Any, label: str) -> tuple[str, ...]:
    if value is None:
        return ()
    if not isinstance(value, list):
        raise ShbundleError(f"invalid manifest: {label} must be an array of strings")
    out: list[str] = []
    seen: set[str] = set()
    for i, item in enumerate(value):
        if not isinstance(item, str) or not item:
            raise ShbundleError(f"invalid manifest: {label}[{i}] must be a non-empty string")
        if item not in seen:
            seen.add(item)
            out.append(item)
    return tuple(out)


def _compile_re(value: Any, label: str) -> re.Pattern[str]:
    try:
        return re.compile(_req_str(value, label))
    except re.error as exc:
        raise ShbundleError(f"invalid manifest: {label} has invalid regex: {exc}") from exc


def _unknown_keys(value: Mapping[str, Any], allowed: frozenset[str], label: str) -> None:
    extra = sorted(set(value) - allowed)
    if extra:
        raise ShbundleError(f"invalid manifest: {label} has unknown keys: {', '.join(extra)}")


def _declared_path(value: Any, label: str) -> str:
    text = _req_str(value, label).replace("\\", "/")
    if text.startswith(("/", "~")):
        raise ShbundleError(f"invalid manifest: {label} must be a relative path")
    parts: list[str] = []
    for part in text.split("/"):
        if part in ("", "."):
            continue
        if part == "..":
            if not parts:
                raise ShbundleError(f"invalid manifest: {label} escapes the repository root")
            parts.pop()
        else:
            parts.append(part)
    if not parts:
        raise ShbundleError(f"invalid manifest: {label} must be a relative path")
    return "/".join(parts)


def _inside(path: Path, container: Path) -> bool:
    p, c = path.resolve(), container.resolve()
    return p == c or c in p.parents


def _posix_relpath(path: Path, root: Path) -> str:
    try:
        return path.resolve().relative_to(root.resolve()).as_posix()
    except ValueError:
        return path.resolve().as_posix()


def load_json(path: Path) -> dict[str, Any]:
    try:
        raw = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise ShbundleError(f"invalid manifest: cannot read {path}: {exc}") from exc
    try:
        value = json.loads(raw, object_pairs_hook=_unique_object_pairs)
    except json.JSONDecodeError as exc:
        raise ShbundleError(f"invalid manifest: {exc}") from exc
    return _req_obj(value, "root")


def default_manifest_path() -> Path:
    candidates: list[Path] = []
    for candidate in sorted(DEFAULT_ROOT.glob("*/manifest.json")):
        if not candidate.is_file():
            continue
        try:
            data = load_json(candidate)
        except ShbundleError:
            continue
        if isinstance(data.get("modules"), dict) and isinstance(data.get("apps"), dict):
            candidates.append(candidate)
    if len(candidates) != 1:
        found = ", ".join(str(p) for p in candidates) or "none"
        raise ShbundleError(f"unable to discover unique bundle manifest: {found}")
    return candidates[0]


def load_contract(data: Mapping[str, Any]) -> BundleContract:
    raw = _req_obj(data.get("contract"), "contract")
    sv = raw.get("schemaVersion")
    if type(sv) is not int or sv < 1:
        raise ShbundleError("invalid manifest: contract.schemaVersion must be a positive integer")
    markers = _req_obj(raw.get("markers"), "contract.markers")
    patterns = _req_obj(raw.get("patterns"), "contract.patterns")
    checks = raw.get("sideEffectChecks")
    if not isinstance(checks, list):
        raise ShbundleError("invalid manifest: contract.sideEffectChecks must be an array")
    compiled_checks = tuple(
        (
            _req_str(_req_obj(item, f"contract.sideEffectChecks[{i}]").get("label"), f"contract.sideEffectChecks[{i}].label"),
            _compile_re(item.get("pattern"), f"contract.sideEffectChecks[{i}].pattern"),
        )
        for i, item in enumerate(checks)
    )
    allowed = _req_obj(raw.get("allowedKeys"), "contract.allowedKeys")
    return BundleContract(
        schema_version=sv,
        module_begin=_req_str(markers.get("moduleBegin"), "contract.markers.moduleBegin"),
        module_end=_req_str(markers.get("moduleEnd"), "contract.markers.moduleEnd"),
        name_pattern=_compile_re(patterns.get("name"), "contract.patterns.name"),
        set_options_pattern=_compile_re(patterns.get("setOptions"), "contract.patterns.setOptions"),
        main_dispatch_pattern=_compile_re(patterns.get("mainDispatch"), "contract.patterns.mainDispatch"),
        function_pattern=_compile_re(patterns.get("function"), "contract.patterns.function"),
        side_effect_checks=compiled_checks,
        allowed_top_keys=_str_set(allowed.get("root"), "contract.allowedKeys.root"),
        allowed_module_keys=_str_set(allowed.get("module"), "contract.allowedKeys.module"),
        allowed_app_keys=_str_set(allowed.get("app"), "contract.allowedKeys.app"),
    )


def default_contract() -> BundleContract:
    global _DEFAULT_CONTRACT
    if _DEFAULT_CONTRACT is None:
        _DEFAULT_CONTRACT = load_contract(load_json(default_manifest_path()))
    return _DEFAULT_CONTRACT


def load_manifest(manifest: str | os.PathLike[str] | None = None) -> Manifest:
    path = default_manifest_path() if manifest is None else Path(manifest)
    if not path.is_absolute():
        path = Path.cwd() / path
    path = path.resolve()
    if not path.is_file():
        raise ShbundleError(f"invalid manifest: file not found: {path}")
    root = path.parent.parent if path.parent.name == "shell" else path.parent
    data = load_json(path)
    contract = load_contract(data)
    _unknown_keys(data, contract.allowed_top_keys, "root")
    sv = data.get("schemaVersion")
    if sv != contract.schema_version:
        raise ShbundleError(f"invalid manifest: schemaVersion must be {contract.schema_version}")

    generated_root = _declared_path(data.get("generatedRoot"), "generatedRoot")
    modules: dict[str, ModuleSpec] = {}
    paths_to_modules: dict[str, str] = {}
    for name, raw_spec in _req_obj(data.get("modules", {}), "modules").items():
        if not contract.name_pattern.match(name):
            raise ShbundleError(f"invalid manifest: module name {name!r} must match {contract.name_pattern.pattern}")
        spec = _req_obj(raw_spec, f"modules.{name}")
        _unknown_keys(spec, contract.allowed_module_keys, f"modules.{name}")
        rel = _declared_path(spec.get("path"), f"modules.{name}.path")
        if rel in paths_to_modules:
            raise ShbundleError(f"duplicate module path: {rel} ({paths_to_modules[rel]}, {name})")
        paths_to_modules[rel] = name
        modules[name] = ModuleSpec(
            name=name,
            path=rel,
            depends=_str_tuple(spec.get("depends"), f"modules.{name}.depends"),
            before=_str_tuple(spec.get("before"), f"modules.{name}.before"),
            after=_str_tuple(spec.get("after"), f"modules.{name}.after"),
        )

    apps: dict[str, AppSpec] = {}
    outputs: dict[str, str] = {}
    for name, raw_spec in _req_obj(data.get("apps", {}), "apps").items():
        if not contract.name_pattern.match(name):
            raise ShbundleError(f"invalid manifest: app name {name!r} must match {contract.name_pattern.pattern}")
        spec = _req_obj(raw_spec, f"apps.{name}")
        _unknown_keys(spec, contract.allowed_app_keys, f"apps.{name}")
        output = _declared_path(spec.get("output"), f"apps.{name}.output")
        if output in outputs:
            raise ShbundleError(f"duplicate output path: {output} (apps: {outputs[output]}, {name})")
        outputs[output] = name
        apps[name] = AppSpec(
            name=name,
            entry=_declared_path(spec.get("entry"), f"apps.{name}.entry"),
            depends=_str_tuple(spec.get("depends"), f"apps.{name}.depends"),
            output=output,
            manifest=_declared_path(spec["manifest"], f"apps.{name}.manifest") if spec.get("manifest") is not None else None,
            checksum=_declared_path(spec["checksum"], f"apps.{name}.checksum") if spec.get("checksum") is not None else None,
        )

    loaded = Manifest(
        schema_version=sv,
        generated_root=generated_root,
        modules=modules,
        apps=apps,
        root=root,
        path=path,
        relpath=_posix_relpath(path, root),
        contract=contract,
        paths_to_modules=paths_to_modules,
    )
    validate_manifest(loaded)
    return loaded


def entry_module_name(manifest: Manifest, app: AppSpec) -> str | None:
    if manifest.paths_to_modules:
        return manifest.paths_to_modules.get(app.entry)
    matches = [name for name, m in manifest.modules.items() if m.path == app.entry]
    return matches[0] if len(matches) == 1 else None


def _requires_map(
    manifest: Manifest,
    names: Iterable[str] | None = None,
    entry: str | None = None,
) -> dict[str, set[str]]:
    scope = set(manifest.modules if names is None else names)
    requires: dict[str, set[str]] = {n: set() for n in scope}
    for n in scope:
        m = manifest.modules[n]
        for target in (*m.depends, *m.after):
            if target in scope:
                requires[n].add(target)
        for target in m.before:
            if target in scope:
                requires[target].add(n)
        if entry is not None and n != entry:
            requires[entry].add(n)
    return requires


def _find_cycle(requires: Mapping[str, set[str]], nodes: set[str]) -> list[str] | None:
    adj = {n: sorted(requires.get(n, set()) & nodes) for n in nodes}
    state: dict[str, int] = {}
    stack: list[str] = []

    def dfs(u: str) -> list[str] | None:
        state[u] = 1
        stack.append(u)
        for v in adj.get(u, ()):
            st = state.get(v)
            if st is None:
                found = dfs(v)
                if found:
                    return found
            elif st == 1:
                return stack[stack.index(v) :] + [v]
        stack.pop()
        state[u] = 2
        return None

    for start in sorted(nodes):
        if start not in state:
            found = dfs(start)
            if found:
                return found
    return None


def _kahn_order(requires: Mapping[str, set[str]]) -> list[str]:
    nodes = set(requires)
    succ: dict[str, set[str]] = {n: set() for n in nodes}
    indeg: dict[str, int] = {n: 0 for n in nodes}
    for n, deps in requires.items():
        for d in deps:
            if d in nodes and n not in succ[d]:
                succ[d].add(n)
                indeg[n] += 1
    ready = [n for n, d in indeg.items() if d == 0]
    heapq.heapify(ready)
    order: list[str] = []
    while ready:
        n = heapq.heappop(ready)
        order.append(n)
        for nxt in sorted(succ[n]):
            indeg[nxt] -= 1
            if indeg[nxt] == 0:
                heapq.heappush(ready, nxt)
    if len(order) != len(nodes):
        rem = nodes - set(order)
        cycle = _find_cycle(requires, rem) or _find_cycle(requires, nodes)
        if cycle:
            raise ShbundleError(f"dependency cycle: {' -> '.join(cycle)}")
        raise ShbundleError("unorderable modules: " + ", ".join(sorted(rem)))
    return order


def topological_order(manifest: Manifest, app_name: str) -> tuple[list[str], str, set[str]]:
    app = manifest.apps.get(app_name)
    if app is None:
        known = ", ".join(sorted(manifest.apps)) or "(none)"
        raise ShbundleError(f"unknown app: {app_name!r}; choose one of: {known}")
    entry = entry_module_name(manifest, app)
    if entry is None:
        raise ShbundleError(f"app {app.name!r} has no valid entrypoint: {app.entry}")
    included: set[str] = set()
    stack = [*app.depends, entry]
    while stack:
        name = stack.pop()
        if name in included:
            continue
        mod = manifest.modules.get(name)
        if mod is None:
            raise ShbundleError(f"unknown dependency: {name!r} (referenced by app {app.name!r})")
        included.add(name)
        for dep in mod.depends:
            if dep not in manifest.modules:
                raise ShbundleError(f"unknown dependency: {dep!r} (referenced by module {name!r})")
            stack.append(dep)
    return _kahn_order(_requires_map(manifest, included, entry)), entry, included


def _parse_heredoc_op(raw: str, i: int) -> tuple[tuple[str, bool] | None, int]:
    n = len(raw)
    j = i + 2
    strip_tabs = j < n and raw[j] == "-"
    if strip_tabs:
        j += 1
    if j < n and raw[j] == "<":
        return None, i + 3
    while j < n and raw[j] in " \t":
        j += 1
    delim: list[str] = []
    while j < n and raw[j] not in " \t;|&()<>":
        ch = raw[j]
        if ch == "\\":
            j += 1
            if j < n:
                delim.append(raw[j])
                j += 1
        elif ch in ("'", '"'):
            q = ch
            j += 1
            while j < n and raw[j] != q:
                if q == '"' and raw[j] == "\\" and j + 1 < n and raw[j + 1] in ('"', "\\", "$", "`"):
                    j += 1
                delim.append(raw[j])
                j += 1
            j += j < n
        else:
            delim.append(ch)
            j += 1
    return ((("".join(delim), strip_tabs), j) if delim else (None, i + 2))


def parse_module_source(source: str, contract: BundleContract | None = None) -> ParsedModule:
    """Parse POSIX shell source with stateful quote, ${...}, $(...), heredoc, and function tracking."""
    contract = contract or default_contract()
    if source.startswith("\ufeff"):
        source = source[1:]
    lines = source.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    if lines and lines[-1] == "":
        lines.pop()

    stack: list[str] = []
    func_depth = 0
    case_stack: list[tuple[int, bool]] = []
    heredocs: list[tuple[str, bool]] = []
    active_hd: tuple[str, bool] | None = None
    top_level: list[TopLevelLine] = []
    main_lines: set[int] = set()
    body_lines: set[int] = set()
    pending_func = False
    stmt_chars: list[str] = []

    def emit(s: str) -> None:
        if func_depth == 0:
            stmt_chars.append(s)

    def flush(idx: int, *, allow_main: bool) -> None:
        nonlocal pending_func
        stmt = "".join(stmt_chars).strip()
        stmt_chars.clear()
        if not stmt:
            return
        is_main = bool(contract.main_dispatch_pattern.match(stmt))
        top_level.append(TopLevelLine(line_index=idx, text=stmt, is_main_dispatch=is_main))
        if is_main and allow_main:
            main_lines.add(idx)
        pending_func = bool(contract.function_pattern.match(stmt) and not stmt.endswith("{"))

    for idx, raw in enumerate(lines):
        if active_hd is not None:
            body_lines.add(idx)
            delim, strip_tabs = active_hd
            if (raw.lstrip("\t") if strip_tabs else raw) == delim:
                active_hd = heredocs.pop(0) if heredocs else None
            continue

        started_in_body = func_depth > 0 or bool(stack)
        if started_in_body:
            body_lines.add(idx)

        word_buf: list[str] = []
        cmd_pos = True
        semi_count = 0
        i, n = 0, len(raw)

        def end_word() -> None:
            nonlocal cmd_pos
            if not word_buf:
                return
            w = "".join(word_buf)
            word_buf.clear()
            depth = len(stack)
            if w == "case" and cmd_pos:
                case_stack.append((depth, False))
                cmd_pos = False
            elif w == "in" and case_stack and case_stack[-1] == (depth, False):
                case_stack[-1] = (depth, True)
                cmd_pos = False
            elif w == "esac" and case_stack and case_stack[-1][0] == depth:
                case_stack.pop()
                cmd_pos = False
            elif w in ("then", "do", "else", "elif", "if", "while", "until", "for"):
                cmd_pos = w in ("then", "do", "else", "elif")
            elif "=" not in w or w.startswith("="):
                cmd_pos = False

        while i < n:
            ch = raw[i]
            top = stack[-1] if stack else None
            nxt = raw[i + 1] if i + 1 < n else ""

            if top == "SINGLE":
                if ch == "'":
                    stack.pop()
                emit(ch)
                i += 1
            elif top == "DOUBLE":
                if ch == "\\":
                    emit(raw[i : i + 2])
                    i += 2
                elif ch == '"':
                    stack.pop()
                    emit(ch)
                    i += 1
                elif ch == "$" and nxt in ("{", "("):
                    stack.append("PARAM" if nxt == "{" else "CMD_SUB")
                    emit("$" + nxt)
                    i += 2
                elif ch == "`":
                    stack.append("BACKTICK")
                    emit(ch)
                    i += 1
                else:
                    emit(ch)
                    i += 1
            elif top == "PARAM":
                if ch == "\\":
                    emit(raw[i : i + 2])
                    i += 2
                elif ch in ("'", '"'):
                    stack.append("SINGLE" if ch == "'" else "DOUBLE")
                    emit(ch)
                    i += 1
                elif ch == "$" and nxt == "{":
                    stack.append("PARAM")
                    emit("${")
                    i += 2
                else:
                    if ch == "}":
                        stack.pop()
                    emit(ch)
                    i += 1
            elif ch == "\\":
                emit(raw[i : i + 2])
                word_buf.clear()
                i += 2
            elif ch in ("'", '"'):
                end_word()
                stack.append("SINGLE" if ch == "'" else "DOUBLE")
                emit(ch)
                i += 1
            elif ch == "#":
                end_word()
                if (raw[i - 1] if i > 0 else " ") in _COMMENT_BOUNDARY_CHARS:
                    break
                emit(ch)
                i += 1
            elif ch == "$" and nxt in ("{", "("):
                end_word()
                stack.append("PARAM" if nxt == "{" else "CMD_SUB")
                emit("$" + nxt)
                i += 2
            elif ch == "`":
                end_word()
                if top == "BACKTICK":
                    stack.pop()
                else:
                    stack.append("BACKTICK")
                emit(ch)
                i += 1
            elif ch == "<" and nxt == "<":
                end_word()
                hd, next_i = _parse_heredoc_op(raw, i)
                if hd is not None:
                    heredocs.append(hd)
                emit(raw[i:next_i])
                i = next_i
            elif ch == "(":
                end_word()
                stack.append("SUBSHELL")
                emit(ch)
                i += 1
            elif ch == ")":
                end_word()
                in_case = bool(case_stack and case_stack[-1] == (len(stack), True))
                if top == "SUBSHELL" or (top == "CMD_SUB" and not in_case):
                    stack.pop()
                elif in_case:
                    cmd_pos = True
                emit(ch)
                i += 1
            elif ch == "{":
                end_word()
                if not stack:
                    prefix = "".join(stmt_chars).strip()
                    cand = (prefix + " {").strip()
                    if (prefix and contract.function_pattern.match(cand)) or (not prefix and pending_func):
                        stack.append("FUNC_BRACE")
                        func_depth += 1
                        stmt_chars[:] = [cand]
                        flush(idx, allow_main=False)
                        pending_func = False
                        cmd_pos = True
                        i += 1
                        continue
                stack.append("GROUP_BRACE")
                emit(ch)
                cmd_pos = True
                i += 1
            elif ch == "}":
                end_word()
                if top in ("FUNC_BRACE", "GROUP_BRACE"):
                    stack.pop()
                    if top == "FUNC_BRACE":
                        func_depth -= 1
                        cmd_pos = True
                        i += 1
                        continue
                emit(ch)
                i += 1
            elif ch == ";":
                end_word()
                cmd_pos = True
                if not stack:
                    semi_count += 1
                    flush(idx, allow_main=False)
                else:
                    emit(ch)
                i += 1
            elif ch in ("|", "&"):
                end_word()
                cmd_pos = True
                emit(ch)
                i += 1
            elif ch in _WORD_CHARS:
                end_word()
                emit(ch)
                i += 1
            else:
                word_buf.append(ch)
                emit(ch)
                i += 1

        end_word()
        if not stack and stmt_chars:
            text = "".join(stmt_chars).strip()
            allow = not started_in_body and semi_count == 0 and (raw.strip() == text or raw.rstrip().endswith(text))
            flush(idx, allow_main=allow)
        elif stack and func_depth == 0 and stmt_chars:
            stmt_chars.append(" ")
        if heredocs and active_hd is None:
            active_hd = heredocs.pop(0)

    return ParsedModule(tuple(lines), tuple(top_level), frozenset(main_lines), frozenset(body_lines))


def read_module_source(manifest: Manifest, module: ModuleSpec) -> str:
    cached = manifest.source_cache.get(module.name)
    if cached is not None:
        return cached
    path = (manifest.root / module.path).resolve()
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise ShbundleError(f"missing module path: {module.name} ({module.path})") from exc
    manifest.source_cache[module.name] = text
    return text


def get_parsed_module(manifest: Manifest, module: ModuleSpec) -> ParsedModule:
    cached = manifest.parsed_cache.get(module.name)
    if cached is None:
        cached = parse_module_source(read_module_source(manifest, module), manifest.contract)
        manifest.parsed_cache[module.name] = cached
    return cached


def _parsed_for(source: str, contract: BundleContract | None, parsed: ParsedModule | None) -> tuple[BundleContract, ParsedModule]:
    c = contract or default_contract()
    return c, (parsed or parse_module_source(source, c))


def exported_functions(source: str, contract: BundleContract | None = None, *, _parsed: ParsedModule | None = None) -> list[str]:
    c, p = _parsed_for(source, contract, _parsed)
    return [m.group(1) or m.group(2) for item in p.top_level if (m := c.function_pattern.match(item.text))]


def toplevel_main_dispatch(source: str, contract: BundleContract | None = None, *, _parsed: ParsedModule | None = None) -> bool:
    _, p = _parsed_for(source, contract, _parsed)
    return any(item.is_main_dispatch for item in p.top_level)


def toplevel_side_effects(source: str, contract: BundleContract | None = None, *, _parsed: ParsedModule | None = None) -> list[str]:
    c, p = _parsed_for(source, contract, _parsed)
    hits: list[str] = []
    seen: set[str] = set()
    for item in p.top_level:
        if item.is_main_dispatch or c.set_options_pattern.match(item.text) or c.function_pattern.match(item.text):
            continue
        for label, pattern in c.side_effect_checks:
            if label not in seen and pattern.search(item.text):
                seen.add(label)
                hits.append(label)
    return hits


def strip_module_source(text: str, contract: BundleContract | None = None, *, _parsed: ParsedModule | None = None) -> str:
    c, p = _parsed_for(text, contract, _parsed)
    lines = p.lines
    idx = int(bool(lines) and lines[0].startswith("#!"))
    while idx < len(lines) and not lines[idx].strip():
        idx += 1
    set_idx: int | None = None
    for scan in range(idx, len(lines)):
        s = lines[scan].strip()
        if not s or s.startswith("#"):
            continue
        if scan not in p.body_lines and c.set_options_pattern.match(s):
            set_idx = scan
        break
    kept: list[str] = []
    skip_blank = False
    for i in range(idx, len(lines)):
        if i == set_idx:
            skip_blank = True
            continue
        if skip_blank:
            if not lines[i].strip():
                continue
            skip_blank = False
        if i not in p.main_dispatch_lines:
            kept.append(lines[i])
    return "\n".join(kept).rstrip()


def _check_modules(manifest: Manifest, names: Iterable[str], entry_names: set[str], skip_func_entries: bool = False) -> None:
    functions: dict[str, list[str]] = {}
    for name in names:
        mod = manifest.modules[name]
        src = read_module_source(manifest, mod)
        parsed = get_parsed_module(manifest, mod)
        if name not in entry_names:
            if toplevel_main_dispatch(src, manifest.contract, _parsed=parsed):
                raise ShbundleError(f'non-entry module {name!r} invokes main "$@"' )
            effects = toplevel_side_effects(src, manifest.contract, _parsed=parsed)
            if effects:
                raise ShbundleError(f"top-level side effect in non-entry module {name!r}: {effects[0]}")
            if skip_func_entries:
                for fn in exported_functions(src, manifest.contract, _parsed=parsed):
                    functions.setdefault(fn, []).append(name)
        if not skip_func_entries:
            for fn in exported_functions(src, manifest.contract, _parsed=parsed):
                functions.setdefault(fn, []).append(name)
    for fn, owners in sorted(functions.items()):
        uniq = list(dict.fromkeys(owners))
        if len(uniq) > 1:
            raise ShbundleError(f"duplicate function name {fn!r} in modules: {', '.join(uniq)}")


def validate_manifest(manifest: Manifest) -> None:
    gen_root = (manifest.root / manifest.generated_root).resolve()
    if not _inside(gen_root, manifest.root):
        raise ShbundleError(f"output escapes generatedRoot: {manifest.generated_root}")
    for m in manifest.modules.values():
        for dep in m.depends:
            if dep not in manifest.modules:
                raise ShbundleError(f"unknown dependency: {dep!r} (referenced by module {m.name!r})")
        for label, refs in (("before", m.before), ("after", m.after)):
            for rel in refs:
                if rel not in manifest.modules:
                    raise ShbundleError(f"unknown before/after reference: {rel!r} (module {m.name!r} {label})")
        path = (manifest.root / m.path).resolve()
        if not _inside(path, manifest.root) or not path.is_file():
            raise ShbundleError(f"missing module path: {m.name} ({m.path})")
    for app in manifest.apps.values():
        for dep in app.depends:
            if dep not in manifest.modules:
                raise ShbundleError(f"unknown dependency: {dep!r} (referenced by app {app.name!r})")
        entry_path = (manifest.root / app.entry).resolve()
        if not _inside(entry_path, manifest.root) or not entry_path.is_file() or entry_module_name(manifest, app) is None:
            raise ShbundleError(f"app {app.name!r} has no valid entrypoint: {app.entry}")
        out = (manifest.root / app.output).resolve()
        if not _inside(out, gen_root) or out == gen_root or not _inside(out, manifest.root):
            raise ShbundleError(f"output escapes generatedRoot: {app.output}")
        if (app.manifest is None) != (app.checksum is None):
            raise ShbundleError(f"app {app.name!r} must define both manifest and checksum")
        for label, decl in (("manifest", app.manifest), ("checksum", app.checksum)):
            if decl is not None and (not _inside((manifest.root / decl).resolve(), gen_root) or not _inside((manifest.root / decl).resolve(), manifest.root)):
                raise ShbundleError(f"{label} escapes generatedRoot: {decl}")
    if manifest.modules:
        _kahn_order(_requires_map(manifest))
    entry_names = {n for app in manifest.apps.values() if (n := entry_module_name(manifest, app)) is not None}
    _check_modules(manifest, sorted(manifest.modules), entry_names, skip_func_entries=True)
    for app_name in sorted(manifest.apps):
        validate_app(manifest, app_name)


def validate_app(manifest: Manifest, app_name: str) -> tuple[list[str], str, set[str]]:
    order, entry, included = topological_order(manifest, app_name)
    if app_name not in manifest.validated_apps:
        _check_modules(manifest, order, {entry})
        manifest.validated_apps.add(app_name)
    return order, entry, included


def render_bundle(manifest: Manifest, app_name: str) -> str:
    order, _, _ = validate_app(manifest, app_name)
    chunks = ["#!/bin/sh", "set -eu", "", "# GENERATED FILE — DO NOT EDIT", f"# App: {app_name}", f"# Manifest: {manifest.relpath}", ""]
    for name in order:
        mod = manifest.modules[name]
        src = strip_module_source(read_module_source(manifest, mod), manifest.contract, _parsed=get_parsed_module(manifest, mod))
        chunks.append(manifest.contract.module_begin.format(name=name))
        if src:
            chunks.append(src)
        chunks.extend((manifest.contract.module_end.format(name=name), ""))
    chunks.extend(('main "$@"', ""))
    return "\n".join(chunks)


def atomic_write_text(path: Path, content: str, mode: int = 0o755) -> None:
    encoded = content.encode("utf-8")
    if path.is_file():
        try:
            if path.read_bytes() == encoded and (os.stat(path).st_mode & 0o777) == mode:
                return
        except OSError:
            pass
    path.parent.mkdir(parents=True, exist_ok=True)
    fd: int | None = None
    tmp_path: Path | None = None
    try:
        fd, tmp = tempfile.mkstemp(prefix=".shbundle-", suffix=".tmp", dir=str(path.parent))
        tmp_path = Path(tmp)
        os.fchmod(fd, mode)
        with os.fdopen(fd, "wb") as handle:
            fd = None
            handle.write(encoded)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_path, path)
        tmp_path = None
    finally:
        for action in ((lambda: os.close(fd)) if fd is not None else None, (lambda: tmp_path.unlink()) if tmp_path is not None else None):
            if action:
                try:
                    action()
                except OSError:
                    pass


def build_app(manifest: Manifest, app_name: str) -> Path:
    app = manifest.apps.get(app_name)
    if app is None:
        known = ", ".join(sorted(manifest.apps)) or "(none)"
        raise ShbundleError(f"unknown app: {app_name!r}; choose one of: {known}")
    content = render_bundle(manifest, app_name)
    res = subprocess.run(["/bin/sh", "-n"], input=content, text=True, capture_output=True, timeout=15, check=False)
    if res.returncode != 0:
        raise ShbundleError(f"generated bundle {app_name!r} failed /bin/sh -n: {(res.stderr or res.stdout or '').strip()}")
    output = (manifest.root / app.output).resolve()
    atomic_write_text(output, content)
    if app.manifest and app.checksum:
        digest = hashlib.sha256(content.encode("utf-8")).hexdigest()
        meta = {"artifact": output.relative_to(manifest.root).as_posix(), "schemaVersion": 1, "buildFormat": "posix-shell-bundle", "sha256": digest}
        atomic_write_text((manifest.root / app.manifest).resolve(), json.dumps(meta, indent=2, sort_keys=True) + "\n", mode=0o644)
        atomic_write_text((manifest.root / app.checksum).resolve(), f"{digest}  {output.name}\n", mode=0o644)
    return output


def build_all(manifest: Manifest) -> list[Path]:
    return [build_app(manifest, name) for name in sorted(manifest.apps)]


def format_graph(manifest: Manifest, app_name: str) -> str:
    order, entry, included = topological_order(manifest, app_name)
    app = manifest.apps[app_name]
    lines = [f"app: {app.name}", f"output: {app.output}", f"entry: {entry}", f"order: {', '.join(order)}"]
    edges = {
        f"{a} -> {b}"
        for name in included
        for a, b in [
            *((name, d) for d in manifest.modules[name].depends if d in included),
            *((name, o) for o in manifest.modules[name].after if o in included),
            *((o, name) for o in manifest.modules[name].before if o in included),
        ]
    }
    if edges:
        lines.extend(("constraints:", *(f"  {e}" for e in sorted(edges))))
    return "\n".join(lines) + "\n"


def format_list(manifest: Manifest) -> str:
    return "\n".join([
        "modules:",
        *(f"  {n}  {manifest.modules[n].path}" + (f"  depends={','.join(manifest.modules[n].depends)}" if manifest.modules[n].depends else "") for n in sorted(manifest.modules)),
        "apps:",
        *(f"  {n}  {manifest.apps[n].output}  entry={manifest.apps[n].entry}" + (f"  depends={','.join(manifest.apps[n].depends)}" if manifest.apps[n].depends else "") for n in sorted(manifest.apps)),
    ]) + "\n"


def main(argv: Sequence[str] | None = None) -> int:
    shared = argparse.ArgumentParser(add_help=False)
    shared.add_argument("--manifest", default=None, help="manifest path (default: discovered from repository bundle data)")
    parser = argparse.ArgumentParser(prog="shbundle.py", description="Deterministic POSIX shell bundle builder")
    sub = parser.add_subparsers(dest="command", required=True)
    b = sub.add_parser("build", parents=[shared], help="build one app or all apps")
    b.add_argument("app", nargs="?", default=None, help="app name from the manifest")
    b.add_argument("--all", action="store_true", help="build every app")
    sub.add_parser("check", parents=[shared], help="validate the manifest and sources")
    g = sub.add_parser("graph", parents=[shared], help="print an app dependency graph")
    g.add_argument("app", help="app name from the manifest")
    sub.add_parser("list", parents=[shared], help="list modules and apps")
    args = parser.parse_args(argv)
    try:
        manifest = load_manifest(args.manifest)
        if args.command == "check":
            print(f"ok  {manifest.relpath}  ({len(manifest.modules)} modules, {len(manifest.apps)} apps)")
        elif args.command == "list":
            sys.stdout.write(format_list(manifest))
        elif args.command == "graph":
            sys.stdout.write(format_graph(manifest, args.app))
        elif args.command == "build":
            if args.all and args.app:
                raise ShbundleError("build accepts an app name or --all, not both")
            if args.all:
                written = build_all(manifest)
                print("built 0 apps" if not written else "\n".join(f"wrote {_posix_relpath(p, manifest.root)}" for p in written))
            elif args.app:
                print(f"wrote {_posix_relpath(build_app(manifest, args.app), manifest.root)}")
            else:
                raise ShbundleError("build requires an app name or --all")
        return 0
    except ShbundleError as exc:
        print(str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
