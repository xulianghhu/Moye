"""Independent Python caller of the release C ABI, shared with the benchmark."""

import ctypes
import json
import os
import sys
from contextlib import contextmanager
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FONTS = Path(os.environ.get("MOYE_FONTS_DIR", ROOT / "resources" / "fonts")).resolve()


class BridgeError(RuntimeError):
    def __init__(self, code, message):
        self.code = code
        super().__init__(f"{code}: {message}")


class Bridge:
    def __init__(self):
        name = {"darwin": "libmoye_bridge.dylib", "win32": "moye_bridge.dll"}.get(
            sys.platform, "libmoye_bridge.so"
        )
        self.path = Path(os.environ.get(
            "MOYE_BRIDGE_LIB", ROOT / "engine" / "target" / "release" / name
        )).resolve(strict=True)
        lib = self.lib = ctypes.CDLL(str(self.path))
        lib.moye_abi_version.argtypes = []
        lib.moye_abi_version.restype = ctypes.c_uint32
        version = lib.moye_abi_version()
        if version != 1:
            raise RuntimeError(f"{self.path}: expected ABI 1, got {version}")
        lib.moye_request.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        # c_char_p as the return type would lose the pointer owned by Rust.
        lib.moye_request.restype = ctypes.c_void_p
        lib.moye_free.argtypes = [ctypes.c_void_p]
        lib.moye_free.restype = None

    def raw(self, data, length=None):
        size = 0 if data is None else len(data)
        if length is None:
            length = size
        if not 0 <= length <= size:
            raise ValueError("length exceeds borrowed buffer")
        response = self.lib.moye_request(data, length)
        if not response:
            raise RuntimeError("moye_request returned NULL")
        try:
            reply = json.loads(ctypes.string_at(response).decode("utf-8"))
        finally:
            self.lib.moye_free(response)
        if reply["ok"] is False and "result" not in reply:
            error = reply["error"]
            if all(isinstance(error[k], str) and error[k] for k in ("code", "message")):
                raise BridgeError(error["code"], error["message"])
        if reply["ok"] is True and "error" not in reply and isinstance(reply["result"], dict):
            return reply["result"]
        raise ValueError(f"Invalid ABI response: {reply!r}")

    def request(self, op, **fields):
        data = json.dumps({"op": op, **fields}, ensure_ascii=False, allow_nan=False)
        return self.raw(data.encode("utf-8"))

    def export(self, session, path, **fields):
        result = self.request("export", session=session, format=path.suffix[1:],
                              path=str(path), fonts_dir=str(FONTS), **fields)
        if (Path(result["path"]).resolve() != path.resolve() or not path.is_file() or not path.stat().st_size
                or type(result["pages"]) is not int or result["pages"] <= 0
                or not isinstance(result["warnings"], list)):
            raise ValueError(f"Invalid export result: {result!r}")
        return result

    @contextmanager
    def session(self, op="open", **fields):
        opened = self.request(op, **fields)
        session = opened["session"]
        if type(session) is not int or session < 0:
            raise ValueError(f"Invalid session: {session!r}")
        try:
            yield opened
        finally:
            if self.request("close", session=session) != {}:
                raise ValueError("Expected an empty close result")
