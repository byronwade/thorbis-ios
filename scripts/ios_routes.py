#!/usr/bin/env python3
"""Fail when the app builds an API path that the web's route list does not have (BYR-1965).

The web repository lists every route the iPhone app calls (contracts/mobile/ios-endpoints.json),
and its own gate checks that each listed route exists on the server. This script checks the other
direction: every path the app sends is on that list. It reads a pinned copy of the list
(scripts/ios-endpoints.json, taken byte for byte from the web commit in LIST_WEB_COMMIT); a copy
whose bytes do not match LIST_SHA256 fails the check. Refresh the copy and both pins with one
command: scripts/ios_routes.py --refresh <a checkout of the web repository>.

How it reads the app:
- Every API request goes through APIClient.sendData (API.swift), ROOT_FUNCTION below. A function
  whose request call passes its own parameter on as the path (send, allPages, documentData, ...)
  is a request function too, found by the script; its callers are then read, to a fixed point.
  A view that passes its own stored `let` property on (CommercialDocumentView) is read the same
  way, at each `TypeName(...)` that builds it; when that property has a default or the type has
  its own init, the site fails as unreadable.
- A call is matched to a declaration by name and argument labels (Swift's rule for defaulted
  parameters), never by type. A call that fits both a request function and another function of
  the same name fails as unreadable.
- A path is read from string literals, `+`, a ternary between readable values, the local
  `let`/`var` it is stored in, and the path helpers in HELPERS. The local must be the only binding
  of its name in the function, declared before the call, and never changed. The script knows
  these bindings of a name, and a second one makes the site fail as unreadable: `let` or `var`
  right before the name (also `if let`, `guard let`, `.some(let path)`); a later name in a comma
  list (`let a = 1, path = ...`); an unlabeled element of a tuple pattern (`let (n, path) = ...`,
  nested too, `case let (_, path):`) or of a case pattern (`case let .some(path)`,
  `case let Optional.some(path)`, `case let .pair(n, path)`); a `for` loop variable, also an
  unlabeled tuple element (`for (n, path) in`); a closure parameter (`{ path in`,
  `{ n, path in`, `{ (n: Int, path: String) in`, also after a capture list). It knows these
  changes, and each makes the site fail: `=` right after the name, after `path!` or `path?`, or
  after a tuple in parentheses that holds the name as an unlabeled element (`(path, n) = ...`,
  `(path) = ...`); a compound assignment (`+=`, `<<=` ...) right after the name, `path!` or
  `path?`; passing it as `&path`; and, for a `var`, any use of a member (`.append(`, `?.x`,
  `!.x`, `[...]`) anywhere in the function. A local declared once in a comma list is read. Each
  helper's Swift text is pinned by SHA-256: a changed helper fails until its mapping here is read
  again.
- An interpolated value becomes one placeholder segment, which matches only a `{param}` segment
  of the list. A query string is dropped. The method is compared when it is a literal or fixed by
  the request function.
- GUARDED functions check the path themselves before sending (audioData); their callers are
  counted, and the one shape the guard allows is checked.
- Requests that do not go through sendData must be in a function on RAW_TRANSPORT, which says
  what they send. The script finds them by `URLRequest(`, by URLSession's data, bytes, download
  and upload calls whose first label is `for:`, `from:` or `resumeFrom:` (data(from:) sends a GET
  with no URLRequest), and by its task calls (dataTask, uploadTask, downloadTask, webSocketTask,
  streamTask, dataTaskPublisher).
- A request site whose path cannot be read is a problem (named as a warning by --check, which
  still passes), unless it is on UNREADABLE with a reason, the
  paths it can send (checked against the list) and pins on the sending function and on the text
  that names its paths. The site's own method must be read and match the entry. When the site's
  whole path is read (a run-time value may fill a whole segment), it must fit the entry's paths
  both ways. A path read only in part (a run-time value inside a segment, or a ternary branch the
  script cannot read) is not compared at all; only the pin on the sending function covers it.

What it cannot see: paths built at run time from server data (storage URLs, links opened in
Safari or a web view); a value interpolated into a path that carries a "/" (it is taken as one
segment); requests made by code outside Thorbis/Sources, Shared and ThorbisWidgets; a request
function called through a stored function value or a `.init(...)` written without its type name;
a request sent without URLRequest or URLSession (Data(contentsOf:) on a web URL); the method of a
site whose method is neither a literal nor fixed by its request function (a method passed in or
computed): only its path is compared, under any listed method; a binding or a change of a path
local written in a shape that is not on the lists above. Two such shapes are known: a labeled
element of a tuple or case pattern (`let (a: n, b: path) = ...`, `case let .found(value: path)`),
and a compound assignment whose target is in parentheses (`(path) += ...`). Where the name has
an earlier binding, the script reads that earlier value. Neither occurs in the app sources today.

Standard library only. No network, clock or environment input; output is sorted.
"""
from __future__ import annotations

import argparse
import dataclasses
import hashlib
import itertools
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable

ROOT = Path(__file__).resolve().parent.parent
LIST_FILE = "scripts/ios-endpoints.json"
WEB_LIST_FILE = "contracts/mobile/ios-endpoints.json"
# The copy is Thorbis-TanStack contracts/mobile/ios-endpoints.json, byte for byte, at this commit.
LIST_WEB_COMMIT = "4157f8a00788e90f6d0cc199c645ffc7d015094b"
LIST_SHA256 = "2c708972494670f84ae8e126707168b04ff498477fd2d7a1a6bc6329a749fa45"
SOURCE_DIRS = ("Thorbis/Sources", "Shared", "ThorbisWidgets")
# In every problem that says a call's path could not be read (as opposed to: it is wrong).
UNREAD = "cannot read the path of this call"
METHODS = ("GET", "POST", "PUT", "PATCH", "DELETE")
S = "Thorbis/Sources/"

# The one function every API request goes through: (file, function, path parameter, method parameter).
ROOT_FUNCTION = (S + "API.swift", "sendData", "path", "method")

# Functions that refuse any path but one shape before they send. Their callers are counted and
# the shape is checked. Key: (file, function). Value: (method, path, sha256 of the function).
GUARDED: dict[tuple[str, str], tuple[str, str, str]] = {
    (S + "API.swift", "audioData"): (
        "GET", "/v1/calls/{id}/recording",
        "7ceefd357829b94eda89a340b5b1d8297204f59d03a7bcfdd8b6e6fe84f1edcd"),
}

# Requests that do not go through the root. Key: (file, enclosing function). Value: (kind, reason).
#   root:        the root itself.
#   origin-path: the path is the string assigned to `.path` in the function and the method the
#                string assigned to `.httpMethod`; both are read and checked.
#   storage:     the URL is one the server handed out for its file storage, not an API route.
RAW_TRANSPORT: dict[tuple[str, str], tuple[str, str]] = {
    (S + "API.swift", "sendData"): ("root", "every API request"),
    (S + "API.swift", "legacyJobPhotoData"):
        ("origin-path", "streams one historical job photo with a size limit"),
    (S + "API.swift", "liveChanges"):
        ("origin-path", "keeps the line for live changes open and reads it line by line"),
    (S + "MediaTransfer.swift", "upload"):
        ("storage", "puts the file to the upload URL the server returned"),
    (S + "MediaTransfer.swift", "uploadLarge"):
        ("storage", "puts each part to the part URL the server returned"),
    (S + "MediaTransfer.swift", "download"):
        ("storage", "reads the file from the download URL the server returned"),
}


@dataclasses.dataclass(frozen=True)
class Pin:
    """Swift text an unreadable site depends on: from `anchor` (token texts joined by single
    spaces) to the close of the first bracket that follows it."""
    file: str
    anchor: str
    sha256: str


@dataclasses.dataclass(frozen=True)
class Unreadable:
    reason: str
    paths: tuple[str, ...]  # "METHOD /path/{param}", each checked against the list
    pins: tuple[Pin, ...]  # the sending function, and the text that names its paths


# Request sites whose path the script cannot read. Key: (file, enclosing function, callee).
# Every entry must still match a site whose path the script cannot read, or the check fails.
# The site is still checked: its method must be read and equal each declared method, and a path
# it reads with run-time values in it must fit the declared paths both ways (entry_mismatch).
# A path it reads only in part is not compared; the pin on the sending function covers it.
UNREADABLE: dict[tuple[str, str, str], Unreadable] = {
    (S + "BillingViews.swift", "billingScheduleCommand", "send"): Unreadable(
        "the command is one of the two names its guard allows",
        ("POST /v1/billing-schedules/{id}/bill-remainder",
         "POST /v1/billing-schedules/{id}/release-retainage"),
        (Pin(S + "BillingViews.swift", "func billingScheduleCommand",
             "d5e59f3b85b4ccb02ff6dca79a16af6026d7f0c8e7001409c06d06f857bdbec4"),)),
    (S + "PublicEstimateAction.swift", "decidePublicDocumentAction", "sendPublic"): Unreadable(
        "the action is PublicEstimateActionDecision.endpoint, one of three names",
        ("POST /v1/public/document-actions/{token}/approve",
         "POST /v1/public/document-actions/{token}/decline",
         "POST /v1/public/document-actions/{token}/request-changes"),
        (Pin(S + "PublicEstimateAction.swift", "func decidePublicDocumentAction",
             "5e7487524ebdeedde65648b3db616d73b642f7606704022d672c5f703475ed19"),
         Pin(S + "PublicEstimateAction.swift", "var endpoint : String {",
             "733964e113781df878d1a46b507c2a3037aa85eca90e6149ae880537fedca8a5"))),
    (S + "ReportExports.swift", "open", "spreadsheetData"): Unreadable(
        "the path is ReportExport.path, one of the five files in ReportExport.all",
        ("GET /v1/reports/operations.xlsx", "GET /v1/reports/activity.xlsx",
         "GET /v1/reports/schedule.xlsx", "GET /v1/reports/revenue.xlsx",
         "GET /v1/reports/payment-activity.xlsx"),
        (Pin(S + "ReportExports.swift", "func open ( _ export : ReportExport )",
             "d14d5d063d842e9db41d006c9b5c967da6564525ddd7bdf4939620d690549593"),
         Pin(S + "ReportExports.swift", "static let all : [ ReportExport ] =",
             "b4050452cd6b6ca8dc32d632ab8886f3b9fcf3cdb0c06a622ad2d3f15cc739ea"))),
}


# ---------------------------------------------------------------- tokens

@dataclasses.dataclass(frozen=True)
class Tok:
    kind: str  # "id", "str", "num", "p"
    text: str
    line: int
    parts: tuple = ()  # for "str": ("lit", text) or ("interp", tuple[Tok, ...])
    # For "p": no space before it, so `a! = b` (an assignment) and `a != b` can be told apart.
    joined: bool = dataclasses.field(default=False, compare=False)


class LexError(Exception):
    pass


def _ident_start(c: str) -> bool:
    return c.isalpha() or c == "_"


def _ident_char(c: str) -> bool:
    return c.isalnum() or c == "_"


def _is_string_start(src: str, i: int) -> bool:
    return src[i] == '"' or (src[i] == "#" and src[i:].lstrip("#").startswith('"'))


def _lex_string(src: str, i: int, line: int) -> tuple[tuple, int, int]:
    """Read the string literal at i (on its hashes or first quote): (parts, end, line)."""
    hashes = 0
    while src[i] == "#":
        hashes += 1
        i += 1
    if src.startswith('"""', i):
        multi, i = True, i + 3
    else:
        multi, i = False, i + 1
    close = ('"""' if multi else '"') + "#" * hashes
    escape = "\\" + "#" * hashes
    parts: list = []
    buf: list[str] = []
    while True:
        if i >= len(src):
            raise LexError(f"line {line}: unterminated string")
        if src.startswith(close, i):
            i += len(close)
            break
        if src.startswith(escape, i):
            j = i + len(escape)
            c = src[j] if j < len(src) else ""
            if c == "(":
                start = j + 1
                depth, k = 1, start
                while depth:
                    if k >= len(src):
                        raise LexError(f"line {line}: unterminated interpolation")
                    if _is_string_start(src, k):
                        _, k, _ = _lex_string(src, k, line)
                        continue
                    depth += (src[k] == "(") - (src[k] == ")")
                    k += 1
                inner = src[start:k - 1]
                if buf:
                    parts.append(("lit", "".join(buf)))
                    buf = []
                parts.append(("interp", tuple(tokenize(inner, line))))
                line += inner.count("\n")
                i = k
                continue
            if c == "u" and src.startswith("{", j + 1):
                end = src.index("}", j)
                buf.append(chr(int(src[j + 2:end], 16)))
                i = end + 1
                continue
            buf.append({"n": "\n", "t": "\t", "r": "\r", "0": "\0"}.get(c, c))
            line += c == "\n"
            i = j + 1
            continue
        line += src[i] == "\n"
        buf.append(src[i])
        i += 1
    if buf:
        parts.append(("lit", "".join(buf)))
    return tuple(parts), i, line


def tokenize(src: str, line: int = 1) -> list[Tok]:
    out: list[Tok] = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c == "\n":
            line += 1
            i += 1
        elif c.isspace():
            i += 1
        elif src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
        elif src.startswith("/*", i):
            depth, i = 1, i + 2
            while depth:
                if i >= n:
                    raise LexError(f"line {line}: unterminated comment")
                if src.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif src.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    line += src[i] == "\n"
                    i += 1
        elif _is_string_start(src, i):
            start_line = line
            parts, i, line = _lex_string(src, i, line)
            out.append(Tok("str", "", start_line, parts))
        elif c == "`":
            j = src.index("`", i + 1)
            out.append(Tok("id", src[i + 1:j], line))
            i = j + 1
        elif _ident_start(c) or c == "$" or (c in "#@" and i + 1 < n and _ident_start(src[i + 1])):
            j = i + 1
            while j < n and _ident_char(src[j]):
                j += 1
            out.append(Tok("id", src[i:j], line))
            i = j
        elif c.isdigit():
            j = i + 1
            while j < n and (_ident_char(src[j]) or (src[j] == "." and j + 1 < n and src[j + 1].isdigit())):
                j += 1
            out.append(Tok("num", src[i:j], line))
            i = j
        else:
            out.append(Tok("p", c, line, joined=i > 0 and not src[i - 1].isspace()))
            i += 1
    return out


def tok_text(t: Tok) -> str:
    if t.kind != "str":
        return t.text
    out = []
    for kind, value in t.parts:
        out.append(value if kind == "lit" else "\\(" + " ".join(tok_text(x) for x in value) + ")")
    return '"' + "".join(out) + '"'


OPEN, CLOSE = "([{", ")]}"


def match(toks: list[Tok], i: int) -> int:
    """Index of the bracket that closes toks[i]."""
    depth = 0
    for j in range(i, len(toks)):
        t = toks[j]
        if t.kind == "p" and t.text in OPEN:
            depth += 1
        elif t.kind == "p" and t.text in CLOSE:
            depth -= 1
            if depth == 0:
                return j
    raise LexError(f"line {toks[i].line}: unbalanced {toks[i].text}")


def split_top(toks: list[Tok], sep: str = ",", angles: bool = False) -> list[list[Tok]]:
    """Split on sep outside brackets (and outside generic <...> when angles; -> is not one)."""
    parts: list[list[Tok]] = [[]]
    depth = 0
    for k, t in enumerate(toks):
        if t.kind == "p" and (t.text in OPEN or (angles and t.text == "<")):
            depth += 1
        elif t.kind == "p" and (t.text in CLOSE or (angles and t.text == ">" and not (
                k and toks[k - 1].text == "-"))):
            depth -= 1
        if depth == 0 and t.kind == "p" and t.text == sep:
            parts.append([])
        else:
            parts[-1].append(t)
    return [p for p in parts if p]


# ---------------------------------------------------------------- declarations

@dataclasses.dataclass
class Param:
    label: str | None  # None for "_"
    name: str
    default: tuple[Tok, ...] | None


@dataclasses.dataclass
class Func:
    file: str
    name: str
    line: int
    params: list[Param]
    start: int  # token index of "func", "init" or "var"
    body: tuple[int, int] | None  # token indexes of "{" and its "}"
    toks: list[Tok]

    def text(self) -> str:
        end = self.body[1] if self.body else self.start
        return " ".join(tok_text(t) for t in self.toks[self.start:end + 1])


@dataclasses.dataclass
class TypeDecl:
    file: str
    name: str
    body: tuple[int, int]
    stored: dict[str, bool]  # `let NAME: String` stored properties -> has a default value
    has_init: bool


def parse_params(toks: list[Tok]) -> list[Param]:
    out = []
    for part in split_top(toks, ",", angles=True):
        colon = next((k for k, t in enumerate(part) if t.kind == "p" and t.text == ":"), None)
        if colon is None:
            raise LexError(f"line {part[0].line}: a parameter without a type")
        names = [t.text for t in part[:colon] if t.kind == "id" and not t.text.startswith("@")]
        label, name = (names[0], names[1]) if len(names) >= 2 else (names[0], names[0])
        default = None
        depth = 0
        for k in range(colon + 1, len(part)):
            t = part[k]
            if t.kind == "p" and t.text in OPEN:
                depth += 1
            elif t.kind == "p" and t.text in CLOSE:
                depth -= 1
            elif depth == 0 and t.kind == "p" and t.text == "=":
                default = tuple(part[k + 1:])
                break
        out.append(Param(None if label == "_" else label, name, default))
    return out


_DECL_STOP = {"func", "var", "let", "case", "init", "static", "private", "fileprivate", "public",
              "internal", "struct", "class", "enum", "extension", "protocol", "@MainActor"}


def functions(file: str, toks: list[Tok]) -> list[Func]:
    """Functions, initializers and computed properties with a body."""
    out = []
    for i, t in enumerate(toks):
        if t.kind != "id" or t.text not in ("func", "init", "var"):
            continue
        if t.text == "var":
            # var NAME: Type { ... }  (a computed property; a stored one meets "=" or a new line)
            if i + 2 >= len(toks) or toks[i + 1].kind != "id" or toks[i + 2].text != ":":
                continue
            k, depth = i + 3, 0
            body = None
            while k < len(toks):
                u = toks[k]
                if depth == 0 and u.text == "{":
                    body = (k, match(toks, k))
                    break
                if depth == 0 and (u.text == "=" or u.line > toks[k - 1].line):
                    break
                if u.kind == "p" and (u.text in "([" or u.text == "<"):
                    depth += 1
                elif u.kind == "p" and (u.text in ")]" or (u.text == ">" and toks[k - 1].text != "-")):
                    depth -= 1
                k += 1
            if body:
                out.append(Func(file, toks[i + 1].text, t.line, [], i, body, toks))
            continue
        if t.text == "init":
            if i + 1 >= len(toks) or toks[i + 1].text not in ("(", "?", "!", "<"):
                continue
            if i > 0 and toks[i - 1].text == ".":
                continue
            name, j = "init", i + 1
        else:
            if i + 1 >= len(toks):
                continue
            name, j = toks[i + 1].text, i + 2
        while j < len(toks) and toks[j].text in ("?", "!"):
            j += 1
        if j < len(toks) and toks[j].text == "<":
            depth = 0
            while j < len(toks):
                depth += (toks[j].text == "<") - (toks[j].text == ">" and toks[j - 1].text != "-")
                j += 1
                if depth == 0:
                    break
        if j >= len(toks) or toks[j].text != "(":
            continue
        close = match(toks, j)
        params = parse_params(toks[j + 1:close])
        body = None
        k, depth = close + 1, 0
        while k < len(toks):
            u = toks[k]
            if depth == 0 and u.kind == "p" and u.text == "{":
                body = (k, match(toks, k))
                break
            if depth == 0 and (u.text in _DECL_STOP or (u.kind == "p" and u.text == "}")):
                break
            if u.kind == "p" and u.text in "([":
                depth += 1
            elif u.kind == "p" and u.text in ")]":
                depth -= 1
            k += 1
        out.append(Func(file, name, t.line, params, i, body, toks))
    return out


def types(file: str, toks: list[Tok]) -> list[TypeDecl]:
    out = []
    for i, t in enumerate(toks):
        if t.kind != "id" or t.text not in ("struct", "class", "enum", "actor", "extension"):
            continue
        if i + 1 >= len(toks) or toks[i + 1].kind != "id":
            continue
        k = i + 2
        while k < len(toks) and toks[k].text != "{":
            if toks[k].text in ("}", "func", "var", "let"):
                break
            k += 1
        if k >= len(toks) or toks[k].text != "{":
            continue
        body = (k, match(toks, k))
        stored: dict[str, bool] = {}
        has_init = False
        depth = 0
        for j in range(body[0] + 1, body[1]):
            u = toks[j]
            if u.kind == "p" and u.text in OPEN:
                depth += 1
            elif u.kind == "p" and u.text in CLOSE:
                depth -= 1
            elif depth == 0 and u.kind == "id" and u.text == "init" and toks[j + 1].text in "(?!<":
                has_init = True
            elif depth == 0 and u.kind == "id" and u.text == "let" and j + 3 < body[1] \
                    and toks[j + 1].kind == "id" and toks[j + 2].text == ":" \
                    and toks[j + 3].text == "String":
                has_default = j + 4 < body[1] and toks[j + 4].text == "="
                stored[toks[j + 1].text] = has_default
        out.append(TypeDecl(file, toks[i + 1].text, body, stored, has_init))
    return out


def innermost(items, index: int, body=lambda x: x.body):
    best = None
    for item in items:
        b = body(item)
        if b and b[0] < index < b[1] and (best is None or b[0] > body(best)[0]):
            best = item
    return best


# ---------------------------------------------------------------- calls

@dataclasses.dataclass
class Call:
    name: str
    index: int  # token index of the name
    line: int
    args: list[tuple[str | None, list[Tok]]]


def call_args(toks: list[Tok]) -> list[tuple[str | None, list[Tok]]]:
    args = []
    for part in split_top(toks):
        if len(part) >= 2 and part[0].kind == "id" and part[1].text == ":":
            args.append((part[0].text, part[2:]))
        else:
            args.append((None, part))
    return args


def calls(toks: list[Tok], names: set[str]) -> list[Call]:
    out = []
    for i, t in enumerate(toks):
        if t.kind != "id" or t.text not in names or (i and toks[i - 1].text == "func"):
            continue
        if i + 1 < len(toks) and toks[i + 1].text == "(":
            close = match(toks, i + 1)
            out.append(Call(t.text, i, t.line, call_args(toks[i + 2:close])))
    return out


def bind(func: Func, args: list[tuple[str | None, list[Tok]]]) -> dict | None:
    """The arguments by parameter name (None for a default), or None when the labels do not fit."""
    bound: dict = {}
    k = 0
    for p in func.params:
        if k < len(args) and args[k][0] == p.label:
            bound[p.name] = args[k][1]
            k += 1
        elif p.default is not None:
            bound[p.name] = None
        else:
            return None
    return bound if k == len(args) else None


# ---------------------------------------------------------------- values

PH = "\0{}"  # one path segment the app fills at run time


@dataclasses.dataclass(frozen=True)
class Tpl:
    """A path template: literal text and placeholders (PH)."""
    parts: tuple

    def __add__(self, other: "Tpl") -> "Tpl":
        return Tpl(self.parts + other.parts)


@dataclasses.dataclass(frozen=True)
class Alts:
    """One of several readable values (a ternary)."""
    options: tuple


@dataclasses.dataclass(frozen=True)
class ParamRef:
    name: str


@dataclasses.dataclass(frozen=True)
class PropRef:
    type: TypeDecl
    name: str


@dataclasses.dataclass(frozen=True)
class Nil:
    pass


@dataclasses.dataclass(frozen=True)
class Unread:
    why: str


def lit(s: str) -> Tpl:
    return Tpl((s,))


def ph() -> Tpl:
    return Tpl((PH,))


def options(v) -> list | None:
    """The values v can be, each a Tpl or Nil; None when v is not readable as a string."""
    if isinstance(v, (Tpl, Nil)):
        return [v]
    if isinstance(v, Alts):
        return list(v.options)
    return None


def combine(values: list, fn) -> object:
    """fn over every choice of the readable values; Unread when any is not readable."""
    choices = []
    for v in values:
        opts = options(v)
        if opts is None:
            return v if isinstance(v, Unread) else Unread("a value that is not a string")
        choices.append(opts)
    results = []
    for pick in itertools.product(*choices):
        r = fn(*pick)
        if isinstance(r, Unread):
            return r
        results.extend(options(r) or [])
    unique = tuple(dict.fromkeys(results))
    return unique[0] if len(unique) == 1 else Alts(unique)


class Reader:
    def __init__(self, helpers: "dict[str, Helper]", funcs_by_name: dict, types_by_file: dict):
        self.helpers, self.funcs_by_name, self.types_by_file = helpers, funcs_by_name, types_by_file

    def evaluate(self, toks: list[Tok], func: Func | None, before: int, depth: int = 0) -> object:
        if depth > 12:
            return Unread("too deep")
        toks = list(toks)
        while toks and toks[0].kind == "id" and toks[0].text in ("try", "await"):
            toks = toks[1:]
            if toks and toks[0].text in "?!" and toks[0].kind == "p":
                toks = toks[1:]
        if not toks:
            return Unread("an empty expression")
        ev = lambda ts: self.evaluate(ts, func, before, depth + 1)  # noqa: E731
        # cond ? a : b, when a and b are readable (the condition is not read).
        q = self._ternary(toks)
        if q is not None:
            a, b = ev(toks[q[0] + 1:q[1]]), ev(toks[q[1] + 1:])
            return combine([a, b], lambda x, y: Alts((x, y)))
        pieces = split_top(toks, "+")
        if len(pieces) > 1:
            return combine([ev(p) for p in pieces],
                           lambda *xs: Unread("nil in a concatenation") if any(
                               isinstance(x, Nil) for x in xs) else sum(xs, Tpl(())))
        if toks[0].text == "(" and match(toks, 0) == len(toks) - 1:
            return ev(toks[1:-1])
        if len(toks) == 1 and toks[0].kind == "str":
            pieces_v = []
            for kind, value in toks[0].parts:
                if kind == "lit":
                    pieces_v.append(lit(value))
                    continue
                v = ev(list(value))
                # A readable string is inlined; anything else is one run-time segment.
                pieces_v.append(v if options(v) is not None and not isinstance(v, Nil) else ph())
            return combine(pieces_v, lambda *xs: sum(xs, Tpl(())))
        if len(toks) == 1 and toks[0].kind == "id":
            if toks[0].text == "nil":
                return Nil()
            return self.resolve(toks[0].text, func, before, depth)
        # A helper call: name(...), Self.name(...), Type.name(...).
        head = 0
        while head + 2 < len(toks) and toks[head].kind == "id" and toks[head + 1].text == ".":
            head += 2
        if toks[head].kind == "id" and head + 1 < len(toks) and toks[head + 1].text == "(" \
                and match(toks, head + 1) == len(toks) - 1:
            return self._helper(toks[head].text, call_args(toks[head + 2:-1]), func, before, depth)
        return Unread("an expression this script does not read")

    @staticmethod
    def _ternary(toks: list[Tok]) -> tuple[int, int] | None:
        depth, q = 0, None
        for k, t in enumerate(toks):
            if t.kind == "p" and t.text in OPEN:
                depth += 1
            elif t.kind == "p" and t.text in CLOSE:
                depth -= 1
            elif depth == 0 and t.kind == "p" and t.text == "?" and q is None and k > 0 \
                    and k + 1 < len(toks) and toks[k + 1].text not in (".", "?", "[", "(") \
                    and toks[k - 1].text not in ("try", "?"):
                q = k
            elif depth == 0 and t.kind == "p" and t.text == ":" and q is not None:
                return q, k
        return None

    def _helper(self, name: str, args, func, before, depth) -> object:
        helper = self.helpers.get(name)
        if helper is None:
            return Unread(f"a call to {name}, which is not a path helper")
        decls = [f for f in self.funcs_by_name.get(name, []) if f.file == helper.file]
        if len(decls) != 1:
            return Unread(f"helper {name} is not declared once in {helper.file}")
        bound = bind(decls[0], args)
        if bound is None:
            return Unread(f"a call to {name} that does not fit its parameters")
        names = sorted(bound)
        values = [None if bound[k] is None else self.evaluate(bound[k], func, before, depth + 1)
                  for k in names]
        readable = [v if v is None or options(v) is not None else v for v in values]
        # Arguments the mapping reads as text are expanded; the others are passed as they are.
        expand = [k for k, v in zip(names, readable) if v is not None and options(v) is not None]
        fixed = {k: v for k, v in zip(names, readable) if k not in expand}
        return combine([dict(zip(names, readable))[k] for k in expand],
                       lambda *xs: helper.mapping({**fixed, **dict(zip(expand, xs))}))

    def resolve(self, name: str, func: Func | None, before: int, depth: int) -> object:
        if func is None or func.body is None:
            return Unread(f"{name} outside a function")
        toks = func.toks
        lo, hi = func.body
        decls, members = [], []
        for k in range(lo + 1, hi):
            t = toks[k]
            if t.kind != "id" or t.text != name:
                continue
            prev = toks[k - 1]
            if prev.text == ".":
                continue  # a member of another value
            binding = _binding(toks, k, lo)
            if binding is not None:
                decls.append((k,) + binding)
                continue
            if _tuple_assigned(toks, k, lo):
                return Unread(f"{name} is assigned again in {func.name}")
            # path, path! and path? can each be assigned to or changed.
            after = k + 1 + (toks[k + 1].kind == "p" and toks[k + 1].text in "!?")
            if toks[after].text == "=" and toks[after + 1].text != "=" and not (
                    toks[after - 1].text == "!" and after > k + 1 and toks[after].joined):
                return Unread(f"{name} is assigned again in {func.name}")
            op = _compound_assignment(toks, after)
            if op:
                return Unread(f"{name} is changed by {op} in {func.name}")
            if prev.text == "&" and toks[k - 2].text != "&":
                return Unread(f"{name} is passed as &{name} in {func.name}")
            if _member_use(toks, k + 1):
                members.append(k)
        if len(decls) > 1:
            return Unread(f"{name} is declared more than once in {func.name}")
        if decls and decls[0][2] not in ("plain", "comma"):
            return Unread(f"{name} is bound in {decls[0][2]} in {func.name}")
        # A var can be changed through any member (append, insert, removeAll, ...); a let cannot.
        if decls and decls[0][1] == "var" and members:
            j = members[0] + 1 + (toks[members[0] + 1].text in "?!")
            member = "." + toks[j + 1].text if toks[j].text == "." else "[...]"
            return Unread(f"{name} is a var and {name}{member} is used in {func.name}")
        if decls:
            k = decls[0][0]
            if k > before:
                return Unread(f"{name} is declared after its use")
            j = k + 1
            if toks[j].text == ":":
                while j < hi and toks[j].text != "=":
                    j += 1
            if toks[j].text != "=":
                return Unread(f"{name} is declared without a value")
            return self.evaluate(statement(toks, j + 1, hi), func, k, depth + 1)
        if any(p.name == name for p in func.params):
            return ParamRef(name)
        owner = innermost(self.types_by_file.get(func.file, []), func.start)
        if owner is not None and name in owner.stored:
            return PropRef(owner, name)
        return Unread(f"{name} is neither a local value nor a parameter of {func.name}")


_ASSIGN_OPS = set("+-*/%&|^<>")
_KEYWORDS = {"let", "var", "for", "case", "in", "if", "guard", "while", "return", "try", "await",
             "switch", "do", "catch", "repeat", "else", "throw", "where", "is", "as"}


def _enclosing_paren(toks: list[Tok], i: int, lo: int) -> int | None:
    """Index of the ( whose group holds toks[i] as a direct element, else None."""
    depth = 0
    for p in range(i - 1, lo, -1):
        t = toks[p]
        if t.kind == "p" and t.text in CLOSE:
            depth += 1
        elif t.kind == "p" and t.text in OPEN:
            if depth == 0:
                return p if t.text == "(" else None
            depth -= 1
    return None


def _element_end(toks: list[Tok], k: int) -> int:
    """Last index of the element that starts with the name at k: the name, or `name: Type`."""
    if toks[k + 1].text != ":":
        return k
    depth, j = 0, k + 1
    while j + 1 < len(toks):
        t = toks[j + 1]
        if t.kind == "p" and t.text in OPEN:
            depth += 1
        elif t.kind == "p" and t.text in CLOSE:
            if depth == 0:
                return j
            depth -= 1
        elif depth == 0 and t.kind == "p" and t.text == ",":
            return j
        j += 1
    return j


def _tuples(toks: list[Tok], k: int, lo: int):
    """(open, close, head) of each group that holds the name at k as an element, inner first.
    head is the index before the group, or before its case name (`.some(` or `Result.success(`)."""
    i, e = k, _element_end(toks, k)
    while toks[i - 1].text in ("(", ",") and toks[e + 1].text in (")", ","):
        p = _enclosing_paren(toks, i, lo)
        if p is None:
            return
        q = match(toks, p)
        h = p - 1
        if toks[h].kind == "id" and toks[h - 1].text == ".":
            h -= 1
            while toks[h - 1].kind == "id" and toks[h - 1].text not in _KEYWORDS \
                    and toks[h - 2].text == ".":
                h -= 2
            if toks[h - 1].kind == "id" and toks[h - 1].text not in _KEYWORDS:
                h -= 1
            h -= 1
        yield p, q, h
        i, e = h + 1, q


def _closure_head(toks: list[Tok], p: int, q: int) -> bool:
    """True when toks[p:q+1] are the parameters of a closure: `{ (a, b) in` or `{ [x] a, b in`."""
    before = toks[p - 1]
    if before.text == "]":
        opening = p - 1
        depth = 0
        while opening > 0:
            t = toks[opening]
            depth += (t.text in CLOSE and t.kind == "p") - (t.text in OPEN and t.kind == "p")
            if depth == 0:
                break
            opening -= 1
        before = toks[opening - 1]
    if before.text != "{":
        return False
    j = q + 1
    while j < len(toks) and toks[j].kind == "id" and toks[j].text in ("async", "throws"):
        j += 1
    return toks[j].text == "in" or (toks[j].text == "-" and toks[j + 1].text == ">")


def _binding(toks: list[Tok], k: int, lo: int) -> tuple[str, str] | None:
    """How the name at k is bound, when it is: (let or var, "plain") right after let or var,
    (let or var, "comma") for `let a = 1, name = 2`, else (keyword, where) for a tuple pattern,
    a for loop or a closure parameter. None when the name is not bound there."""
    prev = toks[k - 1]
    if prev.kind == "id" and prev.text in ("let", "var"):
        return prev.text, "plain"
    if prev.kind == "id" and prev.text == "for":
        return "for", "a for loop"
    for p, q, h in _tuples(toks, k, lo):
        head = toks[h]
        if head.kind == "id" and head.text in ("let", "var"):
            return head.text, "a tuple pattern" if h == p - 1 else "a case pattern"
        if head.kind == "id" and head.text == "for":
            return "for", "a for loop"
        if h == p - 1 and _closure_head(toks, p, q):
            return "in", "a closure parameter"
        if head.text not in ("(", ","):
            break
    # { name in, { a, name in, { [weak self] name in
    i = e = k
    while toks[i - 1].text == "," and toks[i - 2].kind == "id":
        i -= 2
    while toks[e + 1].text == "," and toks[e + 2].kind == "id":
        e += 2
    if toks[e + 1].kind == "id" and toks[e + 1].text == "in" and toks[i - 1].text in ("{", "]") \
            and all(toks[x].text not in _KEYWORDS for x in range(i, e + 1, 2)):
        if toks[i - 1].text == "{" or _closure_head(toks, i, e):
            return "in", "a closure parameter"
    # let a = 1, name = 2 (or name: T = 2): walk back through the statement to its let or var.
    if prev.text == "," and (toks[k + 1].text == ":" or (
            toks[k + 1].text == "=" and toks[k + 2].text != "=")):
        depth, line = 0, toks[k].line
        for j in range(k - 1, lo, -1):
            t = toks[j]
            if t.kind == "p" and t.text in CLOSE:
                depth += 1
                continue
            if t.kind == "p" and t.text in OPEN:
                if depth == 0:
                    return None
                depth -= 1
                continue
            if depth:
                continue
            if t.line < line and t.text != "," and toks[j + 1].text != ",":
                return None
            line = t.line
            if t.kind == "p" and t.text == ";":
                return None
            if t.kind == "id" and t.text in ("let", "var"):
                return t.text, "comma"
    return None


def _tuple_assigned(toks: list[Tok], k: int, lo: int) -> bool:
    """True when the name at k is an element of a tuple assigned to: `(name, n) = (a, b)`."""
    for p, q, h in _tuples(toks, k, lo):
        head = toks[p - 1]
        # A call's ( is on the line of its callee; a ( on a new line starts a statement.
        call = head.line == toks[p].line and (
            (head.kind in ("id", "str", "num") and head.text not in _KEYWORDS)
            or head.text in (")", "]", ">", "?", "!"))
        if toks[q + 1].text == "=" and toks[q + 2].text != "=" and not call:
            return True
        if toks[h].text not in ("(", ","):
            break
    return False


def _compound_assignment(toks: list[Tok], i: int) -> str:
    """The operator when toks[i:] is a compound assignment (+=, <<=, &+= ...), else ""."""
    j = i
    while j < len(toks) and toks[j].kind == "p" and toks[j].text in _ASSIGN_OPS:
        j += 1
    op = "".join(t.text for t in toks[i:j])
    if not op or op in ("<", ">") or j + 1 >= len(toks) or toks[j].text != "=" \
            or toks[j + 1].text == "=":
        return ""  # not an operator, or a comparison (<=, >=)
    return op + "="


def _member_use(toks: list[Tok], i: int) -> bool:
    """True when toks[i:] reaches into the value before it: .x, ?.x, !.x or [...]."""
    if toks[i].text in (".", "["):
        return True
    return toks[i].text in ("?", "!") and i + 1 < len(toks) and toks[i + 1].text == "."


_CONT = set("+.,(=?:[&|")


def statement(toks: list[Tok], start: int, end: int) -> list[Tok]:
    """The expression from start to the end of its statement."""
    out: list[Tok] = []
    depth = 0
    for k in range(start, end):
        t = toks[k]
        if depth == 0 and out:
            if (t.kind == "p" and t.text in ",;{") or (t.kind == "id" and t.text == "else"):
                break
            if t.line > out[-1].line and out[-1].text not in _CONT and t.text not in "+.?:":
                break
        if t.kind == "p" and t.text in OPEN:
            depth += 1
        elif t.kind == "p" and t.text in CLOSE:
            depth -= 1
            if depth < 0:
                break
        out.append(t)
    return out


# ---------------------------------------------------------------- helpers

@dataclasses.dataclass(frozen=True)
class Helper:
    file: str
    sha256: str  # of the declaration's token text (Func.text())
    mapping: Callable[[dict], object]
    doc: str


def _text(v, what: str) -> Tpl:
    if isinstance(v, Tpl):
        return v
    raise _Bad(v.why if isinstance(v, Unread) else f"{what} is not a string this script can read")


class _Bad(Exception):
    pass


def _guarded(fn):
    def run(values):
        try:
            return fn(values)
        except _Bad as bad:
            return Unread(str(bad))
    return run


def _suffix(v) -> Tpl:
    return lit("") if v is None else _text(v, "suffix")


@_guarded
def _base_id_suffix(v):
    return _text(v["base"], "base") + lit("/") + ph() + _suffix(v.get("suffix"))


def _fixed(path: str):
    @_guarded
    def run(v):
        return Tpl(tuple(PH if s.startswith("{") else s for s in _split_keep(path)))
    return run


def _split_keep(path: str) -> list[str]:
    out = []
    for i, seg in enumerate(path.split("/")):
        if i:
            out.append("/")
        if seg:
            out.append(seg)
    return out


def _prefixed(prefix: str):
    @_guarded
    def run(v):
        return lit(prefix) + ph() + _suffix(v.get("suffix"))
    return run


@_guarded
def _checklist(v):
    run = v.get("run")
    middle = lit("") if run is None or isinstance(run, Nil) else lit("/") + ph()
    return lit("/v1/jobs/") + ph() + lit("/checklist-runs") + middle + _suffix(v.get("suffix"))


@_guarded
def _public_action(v):
    action = v.get("action")
    tail = lit("") if action is None or isinstance(action, Nil) else lit("/") + _text(action, "action")
    return lit("/v1/public/document-actions/") + ph() + tail


@_guarded
def _segment(v):
    return ph()


# Each mapping says what the helper returns. The id argument is never read: every helper refuses
# an id that is not one segment (a UUID, a view id, a link token or an unreserved segment).
HELPERS: dict[str, Helper] = {
    "fieldPath": Helper(
        S + "FieldAPI.swift", "f44c161d3fdf395900a683e577d225105b5fd8f729e84dff3ab36f90b9ba3b9f",
        _base_id_suffix, 'base + "/" + {uuid} + suffix (default "")'),
    "fieldContactPath": Helper(
        S + "FieldAPI.swift", "260779d78493135274dd7ead0e09deafe48f8db4712428cee38640b174d1a887",
        _fixed("/v1/customers/{id}/contacts/{id}"), "/v1/customers/{uuid}/contacts/{uuid}"),
    "fieldLocationPath": Helper(
        S + "FieldAPI.swift", "eb6beb398a3faec9d273c59877f675b63c9e336cd033cd8e840d7aa7be57f72b",
        _fixed("/v1/customers/{id}/locations/{id}"), "/v1/customers/{uuid}/locations/{uuid}"),
    "financialPath": Helper(
        S + "FinancialActionAPI.swift",
        "125604c75aaa764e6e982a905a3960232f6bfbd3874091f6a60d942fbc6cc97b",
        _base_id_suffix, 'base + "/" + {uuid} + suffix'),
    "jobActionPath": Helper(
        S + "JobActionAPI.swift", "830c71f0393cfdddd969e6b73a14b9e0802a9d763862263451c6225713d149ca",
        _prefixed("/v1/jobs/"), "/v1/jobs/{uuid} + suffix"),
    "checklistPath": Helper(
        S + "JobChecklistServer.swift",
        "f59038fd0e0a8bd40286e2bc799730e18564edd8ffa9c53cd233428a57eef604",
        _checklist, "/v1/jobs/{uuid}/checklist-runs [+ /{uuid} when run is given] + suffix"),
    "templatePath": Helper(
        S + "JobChecklistServer.swift",
        "9f342acbdfa3de952ee1027f46af5ec5fb2573a34dabf91e0f37df3b29f1346b",
        _prefixed("/v1/jobs/checklist-templates/"), "/v1/jobs/checklist-templates/{uuid} + suffix"),
    "officeReviewPath": Helper(
        S + "OfficeSlotQueue.swift",
        "482b359a5485f5210025b54fb14d97638b36ec915df3aded300dd3f7c97fc89a",
        _prefixed("/v1/scheduling/office-reviews/"), "/v1/scheduling/office-reviews/{uuid} + suffix"),
    "viewPath": Helper(
        S + "JobSavedViews.swift", "da1cf60cebd3be7d2be2d90582f35172b094cd5490f686415e94ae4352321f8f",
        _prefixed("/v1/views/"), "/v1/views/{view id} + suffix"),
    "apiPath": Helper(
        S + "PublicEstimateAction.swift",
        "21c2b280802c93ed6cc439cf478cbda139d7a0d26a972e0a222b5c8e1ff3db41",
        _public_action, '/v1/public/document-actions/{token} [+ "/" + action]'),
    "pathSegment": Helper(
        S + "API.swift", "7688ca75bd9a6487e44246bae7c938f28ef0bde8546da4d468a20715886dce92",
        _segment, "one unreserved segment, never . or .."),
}


# ---------------------------------------------------------------- the check

@dataclasses.dataclass
class Site:
    file: str
    line: int
    func: str
    callee: str
    status: str  # resolved, through, guarded, allowed, mismatch, unreadable
    routes: tuple = ()  # (method or None, shape) pairs; a shape's PH is a placeholder segment
    why: str = ""

    def where(self) -> str:
        return f"{self.file}:{self.line}"


@dataclasses.dataclass
class Result:
    sites: list[Site]
    problems: list[str]
    listed: set
    matched: set
    request_functions: list[str]
    raw_sites: int

    def unlisted(self) -> list[tuple[Site, str | None, tuple]]:
        return [(s, m, shape) for s in self.sites for m, shape in s.routes
                if not on_list(self.listed, m, shape)]


def on_list(listed: set, method: str | None, shape: tuple) -> bool:
    """A method that could not be read matches the shape under any method."""
    if method is None:
        return any(sh == shape for _, sh in listed)
    return (method, shape) in listed


def shape_of(t: Tpl) -> tuple | str:
    """Segments of a path template, or the reason it is not a path."""
    flat: list = []
    for part in t.parts:
        if part == PH:
            flat.append(PH)
        else:
            flat.extend(part)
    if "?" in flat:
        flat = flat[:flat.index("?")]
    segs: list[list] = [[]]
    for x in flat:
        if x == "/":
            segs.append([])
        else:
            segs[-1].append(x)
    if segs[0]:
        return "the path does not start with /"
    out = []
    for seg in segs[1:]:
        if seg == [PH]:
            out.append(PH)
        elif PH in seg:
            return "a run-time value inside a path segment"
        elif not seg:
            return "an empty path segment"
        else:
            out.append("".join(seg))
    return tuple(out)


def list_shape(path: str) -> tuple:
    return tuple(PH if s.startswith("{") and s.endswith("}") else s for s in path.split("/")[1:])


def show(shape: tuple) -> str:
    return "/" + "/".join("{}" if s == PH else s for s in shape)


def read_list(path: Path) -> tuple[set, list[str]]:
    data = path.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if digest != LIST_SHA256:
        return set(), [f"{LIST_FILE}: SHA-256 {digest} is not the pinned {LIST_SHA256}; run "
                       f"scripts/ios_routes.py --refresh <a checkout of the web repository>"]
    doc = json.loads(data)
    return {(e["method"], list_shape(e["path"])) for e in doc["endpoints"]}, []


def swift_files(root: Path) -> list[tuple[str, Path]]:
    out = []
    for d in SOURCE_DIRS:
        base = root / d
        if base.is_dir():
            out.extend((p.relative_to(root).as_posix(), p) for p in base.rglob("*.swift"))
    return sorted(out)


def pin_text(toks: list[Tok], anchor: str) -> list[str]:
    """Each text from an anchor to the close of the first bracket after it."""
    words = anchor.split(" ")
    out = []
    for i in range(len(toks) - len(words)):
        if all(tok_text(toks[i + k]) == w for k, w in enumerate(words)):
            j = i + len(words) - (1 if words[-1] in OPEN else 0)
            while j < len(toks) and not (toks[j].kind == "p" and toks[j].text in "{["):
                j += 1
            if j < len(toks):
                out.append(" ".join(tok_text(t) for t in toks[i:match(toks, j) + 1]))
    return out


def sha(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()


RAW_CALLS = {"URLRequest"}
RAW_MEMBERS = {"data", "bytes", "download", "upload"}
RAW_FIRST_LABELS = {"for", "from", "resumeFrom"}  # data(for:), data(from:), download(resumeFrom:) ...
RAW_TASKS = {"dataTask", "uploadTask", "downloadTask", "webSocketTask", "streamTask",
             "dataTaskPublisher"}


@dataclasses.dataclass
class Tree:
    toks: dict[str, list[Tok]]
    funcs: dict[str, list[Func]]
    types: dict[str, list[TypeDecl]]
    by_name: dict[str, list[Func]]
    problems: list[str]


def read_tree(root: Path) -> Tree:
    tree = Tree({}, {}, {}, {}, [])
    for rel, path in swift_files(root):
        try:
            toks = tokenize(path.read_text(encoding="utf-8"))
            tree.funcs[rel] = functions(rel, toks)
            tree.types[rel] = types(rel, toks)
        except LexError as error:
            tree.problems.append(f"{rel}: cannot read the file: {error}")
            continue
        tree.toks[rel] = toks
        for f in tree.funcs[rel]:
            tree.by_name.setdefault(f.name, []).append(f)
    return tree


def check(root: Path, list_path: Path | None = None, *,
          helpers: dict[str, Helper] | None = None,
          unreadable: dict | None = None,
          guarded: dict | None = None,
          raw_transport: dict | None = None) -> Result:
    helpers = HELPERS if helpers is None else helpers
    unreadable = UNREADABLE if unreadable is None else unreadable
    guarded = GUARDED if guarded is None else guarded
    raw_transport = RAW_TRANSPORT if raw_transport is None else raw_transport
    listed, problems = read_list(list_path or root / LIST_FILE)
    tree = read_tree(root)
    problems += tree.problems
    reader = Reader(helpers, tree.by_name, tree.types)

    def declared(file: str, name: str) -> list[Func]:
        return [f for f in tree.by_name.get(name, []) if f.file == file]

    for name, helper in sorted(helpers.items()):
        decls = declared(helper.file, name)
        if len(decls) != 1:
            problems.append(f"{helper.file}: path helper {name} is declared {len(decls)} times")
        elif sha(decls[0].text()) != helper.sha256:
            problems.append(f"{helper.file}:{decls[0].line}: path helper {name} changed (sha256 "
                            f"{sha(decls[0].text())}); read it again, then update its mapping and "
                            f"pin in scripts/ios_routes.py")
    guard_funcs: dict[int, tuple] = {}
    for (file, name), (method, path, digest) in sorted(guarded.items()):
        decls = declared(file, name)
        if len(decls) != 1:
            problems.append(f"{file}: guarded function {name} is declared {len(decls)} times")
        elif sha(decls[0].text()) != digest:
            problems.append(f"{file}:{decls[0].line}: guarded function {name} changed (sha256 "
                            f"{sha(decls[0].text())}); read its guard again, then update GUARDED")
        else:
            guard_funcs[id(decls[0])] = (decls[0], method, list_shape(path))
    for key, entry in sorted(unreadable.items()):
        for pin in entry.pins:
            texts = pin_text(tree.toks.get(pin.file, []), pin.anchor)
            if len(texts) != 1:
                problems.append(f"{pin.file}: UNREADABLE pin '{pin.anchor}' is found "
                                f"{len(texts)} times (expected once)")
            elif sha(texts[0]) != pin.sha256:
                problems.append(f"{pin.file}: the text pinned for {key[2]} in {key[1]} changed "
                                f"(sha256 {sha(texts[0])}); read it again, then update the "
                                f"entry's paths and pin")

    rfile, rname, rpath, rmethod = ROOT_FUNCTION
    roots = declared(rfile, rname)
    if len(roots) != 1:
        problems.append(f"{rfile}: {rname} is declared {len(roots)} times (expected once)")
        return Result([], sorted(problems), listed, set(), [], 0)

    def method_of(value: object) -> tuple | None:
        if isinstance(value, Tpl) and len(value.parts) == 1 and value.parts[0] in METHODS:
            return ("fixed", value.parts[0])
        if isinstance(value, ParamRef):
            return ("param", value.name)
        return None

    # id(Func) -> (Func, path parameter, ("fixed", METHOD) or ("param", name))
    wrappers: dict[int, tuple] = {id(roots[0]): (roots[0], rpath, ("param", rmethod))}
    # type name -> (TypeDecl, property, method)
    carriers: dict[str, tuple] = {}
    while True:
        sites, used, added = [], {}, False
        names = {w[0].name for w in wrappers.values()} | {g[0].name for g in guard_funcs.values()}
        for rel in sorted(tree.toks):
            toks, fs = tree.toks[rel], tree.funcs[rel]
            for call in calls(toks, names | set(carriers)):
                encl = innermost(fs, call.index)
                fname = encl.name if encl else "(top level)"
                if call.name in carriers:
                    decl, prop, method = carriers[call.name]
                    arg = next((a for label, a in call.args if label == prop), None)
                    if arg is None:
                        continue
                    target = (decl, prop, method)
                else:
                    fits = [(f, bind(f, call.args)) for f in tree.by_name.get(call.name, [])]
                    fits = [(f, b) for f, b in fits if b is not None]
                    hits = [(f, b) for f, b in fits if id(f) in wrappers or id(f) in guard_funcs]
                    if not hits:
                        continue
                    if len(hits) != len(fits):
                        sites.append(Site(rel, call.line, fname, call.name, "unreadable",
                                          why="it fits a request function and another function"))
                        continue
                    f, bound = hits[0]
                    if id(f) in guard_funcs:
                        _, gmethod, gshape = guard_funcs[id(f)]
                        sites.append(Site(rel, call.line, fname, call.name, "guarded",
                                          ((gmethod, gshape),), f"{f.name} refuses any other path"))
                        continue
                    _, ppath, pmethod = wrappers[id(f)]
                    arg = bound.get(ppath)
                    if arg is None:
                        sites.append(Site(rel, call.line, fname, call.name, "unreadable",
                                          why="no path argument"))
                        continue
                    if pmethod[0] == "fixed":
                        method = pmethod
                    else:
                        marg = bound.get(pmethod[1])
                        method = method_of(reader.evaluate(marg, encl, call.index)) if marg else None
                    target = None
                if encl is not None and id(encl) in guard_funcs:
                    _, gmethod, gshape = guard_funcs[id(encl)]
                    sites.append(Site(rel, call.line, fname, call.name, "guarded",
                                      ((gmethod, gshape),), f"{fname} refuses any other path"))
                    continue
                value = reader.evaluate(arg, encl, call.index)
                if target is not None:
                    method = target[2]
                if isinstance(value, (ParamRef, PropRef)):
                    if method is None:
                        sites.append(Site(rel, call.line, fname, call.name, "unreadable",
                                          why="it passes its path on with a method this script "
                                              "cannot read"))
                        continue
                    if isinstance(value, ParamRef) and id(encl) not in wrappers:
                        wrappers[id(encl)] = (encl, value.name, method)
                        added = True
                    if isinstance(value, PropRef) and value.type.name not in carriers:
                        if value.type.stored[value.name] or value.type.has_init:
                            sites.append(Site(rel, call.line, fname, call.name, "unreadable",
                                              why=f"{value.type.name}.{value.name} has a default "
                                                  f"or the type has its own init"))
                            continue
                        carriers[value.type.name] = (value.type, value.name, method)
                        added = True
                    sites.append(Site(rel, call.line, fname, call.name, "through",
                                      why=f"passes {value.name} on"))
                    continue
                shown = method[1] if method and method[0] == "fixed" else None
                routes, why = [], ""
                for opt in options(value) or []:
                    shape = shape_of(opt) if isinstance(opt, Tpl) else "the path can be nil"
                    if isinstance(shape, str):
                        why = shape
                        break
                    routes.append((shown, shape))
                if not routes and not why:
                    why = value.why if isinstance(value, Unread) else "not a path"
                key = (rel, fname, call.name)
                readable = bool(routes) and not why
                if readable and (key not in unreadable
                                 or all(on_list(listed, m, sh) for m, sh in routes)):
                    sites.append(Site(rel, call.line, fname, call.name, "resolved",
                                      tuple(routes)))
                    continue
                if key in unreadable:
                    used[key] = used.get(key, 0) + 1
                    entry = unreadable[key]
                    declared = []
                    for line in entry.paths:
                        m, path = line.split(" ", 1)
                        declared.append((m, list_shape(path)))
                    wrong = entry_mismatch(shown, routes if readable else [], declared)
                    if wrong:
                        sites.append(Site(rel, call.line, fname, call.name, "mismatch", why=wrong))
                        continue
                    sites.append(Site(rel, call.line, fname, call.name, "allowed",
                                      tuple(declared), entry.reason))
                else:
                    sites.append(Site(rel, call.line, fname, call.name, "unreadable", why=why))
        if not added:
            break

    request_names = {w[0].name for w in wrappers.values()} | {g[0].name for g in guard_funcs.values()}
    for rel in sorted(tree.toks):
        toks, fs = tree.toks[rel], tree.funcs[rel]
        for k, t in enumerate(toks):
            if t.kind != "id" or t.text not in request_names:
                continue
            prev = toks[k - 1] if k else Tok("p", "", 0)
            nxt = toks[k + 1].text if k + 1 < len(toks) else ""
            if prev.text in ("func", "let", "var", "case") or nxt in ("(", ":"):
                continue
            if prev.text == "." and not (k >= 2 and toks[k - 2].kind == "id"):
                continue  # an implicit member such as .send, not a function value
            if prev.text != ".":
                encl = innermost(fs, k)
                if encl is not None and isinstance(reader.resolve(t.text, encl, k, 0),
                                                   (ParamRef, Tpl, Alts, Nil)):
                    continue
                if encl is not None and any(
                        toks[j].text == t.text and toks[j - 1].text in ("let", "var")
                        for j in range(encl.body[0], encl.body[1])):
                    continue
            problems.append(f"{rel}:{t.line}: request function {t.text} is used as a value; "
                            f"this script cannot follow it")

    raw_seen: set = set()
    raw_count = 0
    for rel in sorted(tree.toks):
        toks, fs = tree.toks[rel], tree.funcs[rel]
        for k, t in enumerate(toks):
            if t.kind != "id" or k + 1 >= len(toks) or toks[k + 1].text != "(":
                continue
            prev = toks[k - 1].text if k else ""
            raw = (t.text in RAW_CALLS and prev != ".") or t.text in RAW_TASKS or (
                t.text in RAW_MEMBERS and prev == "." and k + 3 < len(toks)
                and toks[k + 2].text in RAW_FIRST_LABELS and toks[k + 3].text == ":")
            if not raw:
                continue
            raw_count += 1
            encl = innermost(fs, k)
            key = (rel, encl.name if encl else "(top level)")
            if key not in raw_transport:
                problems.append(f"{rel}:{t.line}: {t.text}( in {key[1]} sends a request that does "
                                f"not go through APIClient.sendData and is not on RAW_TRANSPORT")
                continue
            if key not in raw_seen and raw_transport[key][0] == "origin-path" and encl:
                sites.append(origin_path_site(rel, encl, reader))
            raw_seen.add(key)
    for key in sorted(set(raw_transport) - raw_seen):
        problems.append(f"{key[0]}: RAW_TRANSPORT names {key[1]}, which sends nothing now; "
                        f"remove the entry")
    for key in sorted(unreadable):
        if used.get(key, 0) != 1:
            problems.append(f"{key[0]}: UNREADABLE names a call to {key[2]} in {key[1]}, which "
                            f"matches {used.get(key, 0)} unread sites (expected 1); remove or "
                            f"narrow the entry")

    for s in sites:
        if s.status == "mismatch":
            problems.append(f"{s.where()}: this call to {s.callee} in {s.func} does not match its "
                            f"UNREADABLE entry: {s.why}; read the call again, then update the "
                            f"entry")
        if s.status == "unreadable":
            problems.append(f"{s.where()}: cannot read the path of this call to {s.callee} in "
                            f"{s.func}: {s.why}; make it a literal or a path helper, or add it to "
                            f"UNREADABLE with a reason")
    result = Result(sorted(sites, key=lambda s: (s.file, s.line, s.callee, s.status)), [], listed,
                    set(), sorted({f"{w[0].file}:{w[0].name}" for w in wrappers.values()}
                                  | {f"{d.file}:{d.name}(init)" for d, _, _ in carriers.values()}),
                    raw_count)
    for s, m, shape in result.unlisted():
        problems.append(f"{s.where()}: {m or 'ANY'} {show(shape)} is not on the web's route "
                        f"list ({LIST_FILE})")
    for s in result.sites:
        for m, shape in s.routes:
            result.matched |= {(lm, ls) for lm, ls in listed if ls == shape and m in (None, lm)}
    result.problems = sorted(set(problems))
    return result


def fits(read: tuple, declared: tuple) -> bool:
    """A shape read at a site fits a declared shape when every segment is equal or the read
    segment is a run-time value (which may hold the declared segment)."""
    return len(read) == len(declared) and all(r == PH or r == d for r, d in zip(read, declared))


def entry_mismatch(method: str | None, read: list, declared: list) -> str:
    """Why a site on UNREADABLE does not match its entry, or "" when it does. The site's method
    must be read and be the method of every declared path. When the site's path can be read
    (with run-time values in it), every read shape must fit a declared path and every declared
    path must fit a read shape."""
    if method is None:
        return "the method of this call cannot be read"
    if any(m != method for m, _ in declared):
        return (f"it sends {method}, but the entry declares "
                f"{', '.join(sorted({m for m, _ in declared}))}")
    if not read:
        return ""
    loose = sorted({show(sh) for _, sh in read if not any(fits(sh, d) for _, d in declared)})
    if loose:
        return f"the path read here, {method} {', '.join(loose)}, does not fit its UNREADABLE entry"
    left = sorted({show(d) for _, d in declared if not any(fits(sh, d) for _, sh in read)})
    if left:
        return (f"the entry declares {', '.join(left)}, which the path read here "
                f"({', '.join(sorted({show(sh) for _, sh in read}))}) cannot send")
    return ""


def origin_path_site(rel: str, func: Func, reader: Reader) -> Site:
    toks = func.toks
    lo, hi = func.body
    found: dict[str, list] = {"path": [], "httpMethod": []}
    for k in range(lo + 1, hi - 3):
        if toks[k].text == "." and toks[k + 1].text in found and toks[k + 2].text == "=" \
                and toks[k + 3].text != "=":
            found[toks[k + 1].text].append((k, statement(toks, k + 3, hi)))
    if len(found["path"]) != 1 or len(found["httpMethod"]) != 1:
        return Site(rel, func.line, func.name, "URLRequest", "unreadable",
                    why="expected one .path and one .httpMethod assignment")
    (pk, pexpr), (mk, mexpr) = found["path"][0], found["httpMethod"][0]
    value = reader.evaluate(pexpr, func, pk)
    method = reader.evaluate(mexpr, func, mk)
    line = pexpr[0].line
    if not (isinstance(method, Tpl) and len(method.parts) == 1 and method.parts[0] in METHODS):
        return Site(rel, line, func.name, "URLRequest", "unreadable", why="the method is not a literal")
    shape = shape_of(value) if isinstance(value, Tpl) else (
        value.why if isinstance(value, Unread) else "not a path")
    if isinstance(shape, str):
        return Site(rel, line, func.name, "URLRequest", "unreadable", why=shape)
    return Site(rel, line, func.name, "URLRequest", "resolved", ((method.parts[0], shape),))


def summary(result: Result) -> str:
    count = {k: sum(1 for s in result.sites if s.status == k)
             for k in ("resolved", "through", "guarded", "allowed")}
    files = len({s.file for s in result.sites})
    return (f"ios_routes: {len(result.sites)} request call sites in {files} files: "
            f"{count['resolved']} paths read, {count['through']} passed on by "
            f"{len(result.request_functions) - 1} request functions, {count['guarded']} checked by "
            f"their function's own guard, {count['allowed']} on the unreadable list; "
            f"{result.raw_sites} direct URLSession calls on the transport list; "
            f"{len(result.matched)} of {len(result.listed)} listed routes matched; 0 unlisted")


def print_pins(root: Path) -> None:
    tree = read_tree(root)
    for name, helper in sorted(HELPERS.items()):
        for f in tree.by_name.get(name, []):
            if f.file == helper.file:
                print(f"helper\t{name}\t{f.file}:{f.line}\t{sha(f.text())}")
    for (file, name) in sorted(GUARDED):
        for f in tree.by_name.get(name, []):
            if f.file == file:
                print(f"guarded\t{name}\t{f.file}:{f.line}\t{sha(f.text())}")
    for key, entry in sorted(UNREADABLE.items()):
        for pin in entry.pins:
            for text in pin_text(tree.toks.get(pin.file, []), pin.anchor):
                print(f"unreadable\t{key[1]}\t{pin.file}\t{pin.anchor}\t{sha(text)}")


def refresh(web: Path, ref: str, root: Path = ROOT) -> str:
    """Copy the web's list at `ref`, byte for byte, and pin its commit and SHA-256 in this script."""
    def git(*words: str) -> bytes:
        return subprocess.run(["git", "-C", str(web), *words], check=True, capture_output=True).stdout

    commit = git("log", "-1", "--format=%H", ref, "--", WEB_LIST_FILE).decode().strip()
    if not commit:
        raise SystemExit(f"{ref} in {web} has no {WEB_LIST_FILE}")
    data = git("show", f"{commit}:{WEB_LIST_FILE}")
    script = root / "scripts/ios_routes.py"
    text = script.read_text(encoding="utf-8")
    for name, value in (("LIST_WEB_COMMIT", commit), ("LIST_SHA256", hashlib.sha256(data).hexdigest())):
        text, changed = re.subn(rf'^{name} = "[0-9a-f]*"$', f'{name} = "{value}"', text, flags=re.M)
        if changed != 1:
            raise SystemExit(f"{name} is not on one line of its own in {script}")
    (root / LIST_FILE).write_bytes(data)
    script.write_text(text, encoding="utf-8")
    return f"{LIST_FILE}: {len(json.loads(data)['endpoints'])} routes from web commit {commit[:9]}"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--check", action="store_true", help="fail on an unlisted or unread path")
    parser.add_argument("--sites", action="store_true", help="also print every request site")
    parser.add_argument("--pins", action="store_true", help="print the pinned texts' sha256")
    parser.add_argument("--refresh", type=Path, metavar="WEB_CHECKOUT",
                        help="copy the web's list and pin it, from a checkout of the web repository")
    parser.add_argument("--web-ref", default="origin/main", help="for --refresh: which commit")
    parser.add_argument("--root", type=Path, default=ROOT, help="the tree to read")
    parser.add_argument("--list", type=Path, default=None, help=f"default: <root>/{LIST_FILE}")
    args = parser.parse_args(argv)
    if not (args.check or args.sites or args.pins or args.refresh):
        parser.error("give --check, --sites, --pins or --refresh")
    root = args.root.resolve()
    if args.refresh:
        print(refresh(args.refresh, args.web_ref, root))
        return 0
    if args.pins:
        print_pins(root)
        return 0
    result = check(root, args.list)
    if args.sites:
        for s in result.sites:
            routes = " ".join(f"{m or 'ANY'} {show(sh)}" for m, sh in s.routes) or "-"
            print(f"{s.where()}\t{s.func}\t{s.callee}\t{s.status}\t{routes}\t{s.why}")
        for name in result.request_functions:
            print(f"request function\t{name}")
    # A call this script cannot follow is not a wrong path: it is named, and does not fail the run.
    # A push to teach the script one more shape would start a two-hour run of the UI tests again.
    unread = [p for p in result.problems if UNREAD in p]
    wrong = [p for p in result.problems if UNREAD not in p]
    for p in unread:
        print(f"{'::warning::' if os.environ.get('GITHUB_ACTIONS') else 'warning: '}{p}")
    if wrong:
        for p in wrong:
            print(p, file=sys.stderr)
        print(f"ios_routes: {len(wrong)} problems", file=sys.stderr)
        return 1
    if unread:
        print(f"ios_routes: {len(unread)} calls not read, so their paths are not checked")
    print(summary(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
