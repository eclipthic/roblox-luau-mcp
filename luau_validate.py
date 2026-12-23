"""Lightweight Luau static checks for the Roblox Luau MCP helper.

This is intentionally NOT a full Luau parser or type checker. It provides:
  * lexical errors: unterminated strings/comments, bracket mismatches
  * a heuristic block keyword balance (function/if/for/while/do/repeat vs end/until)
  * warnings for common Roblox/Luau mistakes, checked against an API snapshot
  * informational notes for executor-only APIs
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

MAX_CODE_CHARS = 500_000
MAX_DIAGNOSTICS = 200

_PAIRS = {")": "(", "]": "[", "}": "{"}

_GLOBAL_DEPRECATIONS = {
    "wait": ("task.wait", "global wait() is legacy; use task.wait()"),
    "spawn": ("task.spawn", "global spawn() is legacy; use task.spawn()"),
    "delay": ("task.delay", "global delay() is legacy; use task.delay()"),
    "elapsedTime": ("os.clock", "elapsedTime() is deprecated; use os.clock()"),
    "tick": ("os.clock / DateTime", "tick() is legacy; prefer os.clock() or DateTime"),
}

_METHOD_CASE = {
    "findfirstchild": "FindFirstChild",
    "findfirstchildofclass": "FindFirstChildOfClass",
    "findfirstchildwhichisa": "FindFirstChildWhichIsA",
    "findfirstdescendant": "FindFirstDescendant",
    "waitforchild": "WaitForChild",
    "getchildren": "GetChildren",
    "getdescendants": "GetDescendants",
    "getservice": "GetService",
    "isdescendantof": "IsDescendantOf",
    "isa": "IsA",
    "destroy": "Destroy",
    "remove": "Destroy",
    "clone": "Clone",
    "connect": "Connect",
    "disconnect": "Disconnect",
    "getpropertychangedsignal": "GetPropertyChangedSignal",
    "changestate": "ChangeState",
    "raycast": "Raycast",
    "worldtoviewportpoint": "WorldToViewportPoint",
    "worldtoscreenpoint": "WorldToScreenPoint",
}

_EXECUTOR_GLOBALS = {
    "Drawing",
    "getgenv",
    "gethui",
    "hookfunction",
    "hookmetamethod",
    "setclipboard",
    "firetouchinterest",
    "fireclickdetector",
    "getconnections",
    "getrawmetatable",
    "setreadonly",
    "isreadonly",
    "getnilinstances",
    "getloadedmodules",
    "identifyexecutor",
    "decompile",
    "getscriptbytecode",
    "getsenv",
    "syn",
}


@dataclass(slots=True)
class Token:
    kind: str  # name | number | string | op
    value: str
    line: int
    column: int
    raw: str


def _advance_pos(segment: str, line: int, column: int) -> tuple[int, int]:
    i = 0
    n = len(segment)
    while i < n:
        ch = segment[i]
        if ch == "\n":
            line += 1
            column = 1
            i += 1
        elif ch == "\r":
            line += 1
            column = 1
            i += 1
            if i < n and segment[i] == "\n":
                i += 1
        else:
            column += 1
            i += 1
    return line, column


def _long_bracket_level(code: str, i: int) -> int:
    if i >= len(code) or code[i] != "[":
        return -1
    j = i + 1
    while j < len(code) and code[j] == "=":
        j += 1
    if j < len(code) and code[j] == "[":
        return j - i - 1
    return -1


def _is_name_start(ch: str) -> bool:
    return ch == "_" or "A" <= ch <= "Z" or "a" <= ch <= "z"


def _is_name_part(ch: str) -> bool:
    return _is_name_start(ch) or "0" <= ch <= "9"


def _tokenize(code: str) -> tuple[list[Token], list[dict[str, Any]], int]:
    tokens: list[Token] = []
    errors: list[dict[str, Any]] = []
    n = len(code)
    i = 0
    line = 1
    column = 1

    def lex_error(ln: int, col: int, message: str) -> None:
        if len(errors) < MAX_DIAGNOSTICS:
            errors.append({"line": ln, "column": col, "message": message})

    while i < n:
        ch = code[i]

        if ch in " \t\f\v":
            i += 1
            column += 1
            continue
        if ch == "\r":
            i += 1
            if i < n and code[i] == "\n":
                i += 1
            line += 1
            column = 1
            continue
        if ch == "\n":
            i += 1
            line += 1
            column = 1
            continue

        start_line, start_col = line, column

        # Comments
        if ch == "-" and i + 1 < n and code[i + 1] == "-":
            level = _long_bracket_level(code, i + 2)
            if level >= 0:
                opener_len = level + 2
                closer = "]" + "=" * level + "]"
                content_start = i + 2 + opener_len
                end_at = code.find(closer, content_start)
                if end_at == -1:
                    lex_error(start_line, start_col, "Unterminated long comment")
                    i = n
                    break
                end = end_at + len(closer)
                raw = code[i:end]
                line, column = _advance_pos(raw, line, column)
                i = end
            else:
                nl = code.find("\n", i + 2)
                if nl == -1:
                    i = n
                    break
                i = nl
            continue

        # Long bracket string [[...]] / [=[...]=]
        if ch == "[":
            level = _long_bracket_level(code, i)
            if level >= 0:
                opener_len = level + 2
                closer = "]" + "=" * level + "]"
                content_start = i + opener_len
                end_at = code.find(closer, content_start)
                if end_at == -1:
                    lex_error(start_line, start_col, "Unterminated long string")
                    i = n
                    break
                end = end_at + len(closer)
                raw = code[i:end]
                tokens.append(Token("string", code[content_start:end_at], start_line, start_col, raw))
                line, column = _advance_pos(raw, line, column)
                i = end
                continue

        # Quoted string
        if ch in "\"'":
            quote = ch
            j = i + 1
            buf: list[str] = []
            closed = False
            while j < n:
                c = code[j]
                if c == quote:
                    j += 1
                    closed = True
                    break
                if c == "\\":
                    if j + 1 < n:
                        nxt = code[j + 1]
                        if nxt in "\\\"'":
                            buf.append(nxt)
                        elif nxt == "n":
                            buf.append("\n")
                        elif nxt == "r":
                            buf.append("\r")
                        elif nxt == "t":
                            buf.append("\t")
                        else:
                            buf.append(nxt)
                        j += 2
                        continue
                    j += 1
                    break
                if c in "\r\n":
                    break
                buf.append(c)
                j += 1
            raw = code[i:j]
            if not closed:
                lex_error(start_line, start_col, "Unterminated string literal")
            else:
                tokens.append(Token("string", "".join(buf), start_line, start_col, raw))
            line, column = _advance_pos(raw, line, column)
            i = j
            continue

        # Backtick interpolated string: kept as a single string token
        if ch == "`":
            j = i + 1
            buf = []
            closed = False
            while j < n:
                c = code[j]
                if c == "`":
                    j += 1
                    closed = True
                    break
                if c == "\\" and j + 1 < n:
                    buf.append(code[j + 1])
                    j += 2
                    continue
                buf.append(c)
                j += 1
            raw = code[i:j]
            if not closed:
                lex_error(start_line, start_col, "Unterminated interpolated string literal")
            else:
                tokens.append(Token("string", "".join(buf), start_line, start_col, raw))
            line, column = _advance_pos(raw, line, column)
            i = j
            continue

        # Numbers
        if ch.isdigit() or (ch == "." and i + 1 < n and code[i + 1].isdigit()):
            j = i
            if ch == "0" and j + 1 < n and code[j + 1] in "xXbB":
                j += 2
                while j < n and (code[j].isalnum() or code[j] == "_"):
                    j += 1
            else:
                while j < n and (code[j].isdigit() or code[j] == "_"):
                    j += 1
                if j < n and code[j] == "." and not (j + 1 < n and code[j + 1] == "."):
                    j += 1
                    while j < n and (code[j].isdigit() or code[j] == "_"):
                        j += 1
                if j < n and code[j] in "eE":
                    k = j + 1
                    if k < n and code[k] in "+-":
                        k += 1
                    if k < n and code[k].isdigit():
                        j = k
                        while j < n and (code[j].isdigit() or code[j] == "_"):
                            j += 1
            raw = code[i:j]
            tokens.append(Token("number", raw, start_line, start_col, raw))
            i = j
            column += len(raw)
            continue

        # Identifiers / keywords
        if _is_name_start(ch):
            j = i + 1
            while j < n and _is_name_part(code[j]):
                j += 1
            raw = code[i:j]
            tokens.append(Token("name", raw, start_line, start_col, raw))
            i = j
            column += len(raw)
            continue

        # Operators
        op = None
        for candidate in (
            "...", "..=", "..", "==", "~=", "<=", ">=", "+=", "-=", "*=", "/=",
            "%=", "^=", "//=", "->", "::", "//",
        ):
            if code.startswith(candidate, i):
                op = candidate
                break
        if op is None:
            op = ch
        tokens.append(Token("op", op, start_line, start_col, op))
        i += len(op)
        column += len(op)

    return tokens, errors, line


def _check_blocks(tokens: list[Token]) -> dict[str, Any]:
    stack: list[dict[str, Any]] = []
    unexpected: list[dict[str, Any]] = []
    ignored_if_expressions = 0

    expr_prev_ops = {
        "=", "(", "[", "{", ",", "..", "..=", "+", "-", "*", "/", "//", "%",
        "^", "==", "~=", "<=", ">=", "<", ">", "+=", "-=", "*=", "/=", "%=",
        "^=", "//=", "->", "::", ":", "?",
    }
    expr_prev_names = {"return", "and", "or", "not"}

    for idx, tok in enumerate(tokens):
        if tok.kind != "name":
            continue
        word = tok.value
        prev = tokens[idx - 1] if idx > 0 else None

        if word == "function":
            stack.append({"type": "function", "line": tok.line, "await_do": False})
        elif word in ("for", "while"):
            stack.append({"type": "loop", "line": tok.line, "await_do": True})
        elif word == "do":
            if stack and stack[-1]["type"] == "loop" and stack[-1]["await_do"]:
                stack[-1]["await_do"] = False
            else:
                stack.append({"type": "do", "line": tok.line, "await_do": False})
        elif word == "repeat":
            stack.append({"type": "repeat", "line": tok.line, "await_do": False})
        elif word == "if":
            if prev is not None and (
                (prev.kind == "op" and prev.value in expr_prev_ops)
                or (prev.kind == "name" and prev.value in expr_prev_names)
            ):
                ignored_if_expressions += 1
            else:
                stack.append({"type": "if", "line": tok.line, "await_do": False})
        elif word == "end":
            if not stack:
                unexpected.append({"keyword": "end", "line": tok.line, "message": "'end' has no matching block opener"})
            elif stack[-1]["type"] == "repeat":
                unexpected.append({"keyword": "end", "line": tok.line, "message": "'end' cannot close a 'repeat' block"})
            else:
                stack.pop()
        elif word == "until":
            if not stack:
                unexpected.append({"keyword": "until", "line": tok.line, "message": "'until' has no matching 'repeat'"})
            elif stack[-1]["type"] != "repeat":
                unexpected.append({"keyword": "until", "line": tok.line, "message": "'until' cannot close a '" + stack[-1]["type"] + "' block"})
            else:
                stack.pop()

    unclosed = [
        {
            "keyword": entry["type"],
            "line": entry["line"],
            "message": (
                "'for'/'while' loop has no matching 'do'/'end'"
                if entry["type"] == "loop"
                else "'" + entry["type"] + "' block has no matching closer"
            ),
        }
        for entry in stack
    ]
    return {
        "heuristic": True,
        "balanced": not unclosed and not unexpected,
        "unclosed": unclosed[:50],
        "unexpected_closers": unexpected[:50],
        "ignored_if_expressions": ignored_if_expressions,
    }


def _dedupe(items: list[dict[str, Any]]) -> list[dict[str, Any]]:
    seen: set[tuple[str, str]] = set()
    result: list[dict[str, Any]] = []
    for item in items:
        key = (item.get("code", ""), item.get("message", ""))
        if key in seen:
            continue
        seen.add(key)
        result.append(item)
    return result


def validate_luau(
    code: str,
    *,
    known_services: set[str] | None = None,
    known_classes: set[str] | None = None,
    not_creatable_classes: set[str] | None = None,
) -> dict[str, Any]:
    if not isinstance(code, str):
        raise TypeError("code must be a string")
    if len(code) > MAX_CODE_CHARS:
        return {
            "ok": False,
            "errors": [{"line": 0, "column": 0, "message": f"code exceeds {MAX_CODE_CHARS} characters"}],
            "warnings": [],
            "notes": [],
            "block_balance": None,
            "stats": {"lines": code.count("\n") + 1, "characters": len(code), "tokens": 0},
            "limitations": "Static checks skipped: input too large.",
        }

    tokens, errors, final_line = _tokenize(code)

    # Bracket matching
    stack: list[Token] = []
    for tok in tokens:
        if tok.kind != "op":
            continue
        if tok.value in "([{":
            stack.append(tok)
        elif tok.value in ")]}":
            if not stack:
                if len(errors) < MAX_DIAGNOSTICS:
                    errors.append({
                        "line": tok.line, "column": tok.column,
                        "message": f"Unexpected '{tok.value}' with no opening bracket",
                    })
            elif stack[-1].value != _PAIRS[tok.value]:
                opener = stack[-1]
                if len(errors) < MAX_DIAGNOSTICS:
                    errors.append({
                        "line": tok.line, "column": tok.column,
                        "message": (
                            f"Mismatched '{tok.value}': expected to close '{opener.value}' "
                            f"opened at line {opener.line}"
                        ),
                    })
            else:
                stack.pop()
    for opener in stack:
        if len(errors) < MAX_DIAGNOSTICS:
            errors.append({
                "line": opener.line, "column": opener.column,
                "message": f"Unclosed '{opener.value}' (never closed)",
            })

    warnings: list[dict[str, Any]] = []
    notes: list[dict[str, Any]] = []

    def add_warning(token: Token, code_name: str, message: str) -> None:
        if len(warnings) < MAX_DIAGNOSTICS:
            warnings.append({"line": token.line, "column": token.column, "code": code_name, "message": message})

    def add_note(token: Token, code_name: str, message: str) -> None:
        if len(notes) < MAX_DIAGNOSTICS:
            notes.append({"line": token.line, "column": token.column, "code": code_name, "message": message})

    total = len(tokens)
    for i, tok in enumerate(tokens):
        if tok.kind != "name":
            continue
        name = tok.value
        prev = tokens[i - 1] if i > 0 else None
        nxt = tokens[i + 1] if i + 1 < total else None
        prev_value = prev.value if prev else ""

        # Deprecated globals
        if name in _GLOBAL_DEPRECATIONS and nxt is not None and nxt.value == "(":
            if prev_value not in (".", ":") and prev_value != "function":
                replacement, msg = _GLOBAL_DEPRECATIONS[name]
                add_warning(tok, "deprecated_luau_global", f"{msg} (replacement: {replacement})")

        # Method name case sensitivity / deprecated aliases
        if prev_value in (".", ":") and nxt is not None and nxt.value == "(":
            lower = name.lower()
            if lower in _METHOD_CASE and name != _METHOD_CASE[lower]:
                add_warning(
                    tok, "method_name_case",
                    f"Roblox member names are case-sensitive: use :{_METHOD_CASE[lower]}() instead of :{name}()",
                )

        # Executor-only APIs
        if name in _EXECUTOR_GLOBALS:
            is_decl_local = prev is not None and prev.value in ("local", "function")
            if not is_decl_local:
                add_note(
                    tok, "executor_api",
                    f"'{name}' is an executor-provided API, not vanilla Roblox; availability varies by executor",
                )

        # game:GetService("Name") checks
        if name == "GetService" and prev_value in (".", ":") and nxt is not None and nxt.value == "(":
            if i + 2 < total and tokens[i + 2].kind == "string":
                arg = tokens[i + 2]
                plain = arg.raw[:1] in "\"'" and "\\" not in arg.raw[1:-1]
                if known_services is not None and plain and arg.value not in known_services:
                    add_warning(
                        arg, "unknown_service",
                        f"GetService(\"{arg.value}\") does not match any Service-tagged class in the API snapshot",
                    )

    # Instance.new checks
    for i in range(total - 3):
        if (
            tokens[i].value == "Instance"
            and tokens[i + 1].value == "."
            and tokens[i + 2].value == "new"
            and tokens[i + 3].value == "("
        ):
            call_tok = tokens[i]
            depth = 1
            j = i + 4
            has_comma_top_level = False
            while j < total and depth > 0:
                t = tokens[j]
                if t.kind == "op":
                    if t.value == "(":
                        depth += 1
                    elif t.value == ")":
                        depth -= 1
                    elif t.value == "," and depth == 1:
                        has_comma_top_level = True
                j += 1
            if has_comma_top_level:
                add_warning(
                    call_tok, "instance_new_second_arg",
                    "Instance.new(className, parent) second argument is deprecated; set .Parent after creation",
                )
            if i + 4 < total and tokens[i + 4].kind == "string":
                cls_tok = tokens[i + 4]
                plain = cls_tok.raw[:1] in "\"'" and "\\" not in cls_tok.raw[1:-1]
                if plain:
                    cls_name = cls_tok.value
                    if known_classes is not None and cls_name not in known_classes:
                        add_warning(
                            cls_tok, "unknown_class",
                            f"Instance.new(\"{cls_name}\"): class not found in the API snapshot",
                        )
                    elif not_creatable_classes is not None and cls_name in not_creatable_classes:
                        add_warning(
                            cls_tok, "not_creatable_class",
                            f"Instance.new(\"{cls_name}\"): class is tagged NotCreatable in the API snapshot",
                        )

    warnings = _dedupe(warnings)[:MAX_DIAGNOSTICS]
    notes = _dedupe(notes)[:MAX_DIAGNOSTICS]
    errors = errors[:MAX_DIAGNOSTICS]

    api_status = (
        "GetService/Instance.new names checked against API snapshot"
        if known_services is not None or known_classes is not None
        else "API snapshot unavailable: service/class name checks skipped"
    )
    return {
        "ok": len(errors) == 0,
        "errors": errors,
        "warnings": warnings,
        "notes": notes,
        "block_balance": _check_blocks(tokens),
        "stats": {
            "lines": final_line,
            "characters": len(code),
            "tokens": len(tokens),
        },
        "api_checks": api_status,
        "limitations": (
            "Lexical checks + heuristic lint only, not a full Luau parser/typechecker. "
            "Run the script in an executor or Studio to confirm syntax and runtime behavior."
        ),
    }
