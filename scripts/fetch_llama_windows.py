#!/usr/bin/env python3
"""Fetches llama.cpp for the Windows app into vendor/llama/win-x64, from the same release tag as
the Mac's llama.xcframework (Providers/OpInferenceLlama/Package.swift):

  include/  llama.h and the ggml headers, from the release's llama.xcframework (the headers are
            the same on every platform)
  bin/      llama.dll, ggml.dll, ggml-base.dll, the CPU backends (one per instruction set; ggml
            picks the best at run time), the Vulkan GPU backend and libomp.dll, from the release's
            win-vulkan-x64 build
  lib/      llama.def, ggml.def, ggml-base.def written from the DLLs' export tables, and on
            Windows the import libraries (.lib) the Swift linker needs, made from them
  licenses/ llama.cpp (MIT) and LLVM OpenMP (Apache-2.0 WITH LLVM-exception)

Both downloads are checked against pinned SHA-256 digests. Usage: fetch_llama_windows.py [--defs-only]
(--defs-only skips making .lib files, for checking the script off Windows)."""
import hashlib, io, os, shutil, struct, subprocess, sys, urllib.request, zipfile

RELEASE = "b13024"  # keep in step with llamaRelease in Providers/OpInferenceLlama/Package.swift
BASE = f"https://github.com/ggml-org/llama.cpp/releases/download/{RELEASE}"
XCFRAMEWORK = (f"llama-{RELEASE}-xcframework.zip", "4f1e4db8a592047b1d10dfcc1b3ad696830f579daf9a2253252fe806fb7ad243")
WINDOWS = (f"llama-{RELEASE}-bin-win-vulkan-x64.zip", "7eca536aa65ffae82f83f9a5880ba1d72366c239e43fb3a99be3938e3adf591f")
HEADERS = ["llama.h", "ggml.h", "ggml-alloc.h", "ggml-backend.h", "ggml-cpu.h", "ggml-opt.h", "gguf.h"]
IMPORT_LIBS = ["llama", "ggml", "ggml-base"]
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
OUT = os.path.join(ROOT, "vendor", "llama", "win-x64")


def shipped(name):
    """The DLLs the app needs: not the command-line tools, server, RPC or multimodal libraries."""
    return name in ("llama.dll", "ggml.dll", "ggml-base.dll", "ggml-vulkan.dll", "libomp.dll") or (
        name.startswith("ggml-cpu-") and name.endswith(".dll"))


def download(name, sha):
    data = urllib.request.urlopen(f"{BASE}/{name}", timeout=600).read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != sha:
        sys.exit(f"{name}: sha256 {digest} differs from the pinned {sha}")
    return zipfile.ZipFile(io.BytesIO(data))


class PE:
    """Just enough of the PE format to list a DLL's exports and imports."""

    def __init__(self, data):
        self.b = data
        pe = struct.unpack_from("<I", data, 0x3C)[0]
        if data[pe:pe + 4] != b"PE\0\0":
            raise ValueError("not a PE file")
        self.machine, self.nsections = struct.unpack_from("<HH", data, pe + 4)
        opt_size = struct.unpack_from("<H", data, pe + 20)[0]
        opt = pe + 24
        magic = struct.unpack_from("<H", data, opt)[0]
        self.dirs = opt + (112 if magic == 0x20B else 96)
        self.sections = []
        for i in range(self.nsections):
            s = opt + opt_size + 40 * i
            vsize, va, rawsize, raw = struct.unpack_from("<IIII", data, s + 8)
            self.sections.append((va, max(vsize, rawsize), raw))

    def offset(self, rva):
        for va, size, raw in self.sections:
            if va <= rva < va + size:
                return rva - va + raw
        raise ValueError(f"rva {rva:#x} outside sections")

    def cstr(self, rva):
        o = self.offset(rva)
        return self.b[o:self.b.index(b"\0", o)].decode("ascii")

    def directory(self, index):
        return struct.unpack_from("<II", self.b, self.dirs + 8 * index)

    def exports(self):
        rva, _ = self.directory(0)
        if rva == 0:
            return []
        o = self.offset(rva)
        count, names = struct.unpack_from("<II", self.b, o + 24)[0], struct.unpack_from("<I", self.b, o + 32)[0]
        return [self.cstr(struct.unpack_from("<I", self.b, self.offset(names) + 4 * i)[0]) for i in range(count)]

    def imports(self):
        rva, _ = self.directory(1)
        out = []
        o = self.offset(rva) if rva else -1
        while o >= 0:
            name = struct.unpack_from("<I", self.b, o + 12)[0]
            if name == 0:
                break
            out.append(self.cstr(name))
            o += 20
        return out


def make_import_lib(def_path, lib_path):
    """llvm-lib or llvm-dlltool (Swift and LLVM toolchains), else lib.exe from Visual Studio."""
    tools = [
        ["llvm-lib", f"/def:{def_path}", "/machine:x64", f"/out:{lib_path}"],
        ["llvm-dlltool", "-m", "i386:x86-64", "-d", def_path, "-l", lib_path],
        ["lib", f"/def:{def_path}", "/machine:x64", f"/out:{lib_path}"],
    ]
    for cmd in tools:
        if shutil.which(cmd[0]):
            subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)
            return cmd[0]
    sys.exit("No tool to make import libraries: install LLVM (llvm-lib) or run from a Visual Studio developer shell (lib.exe)")


def main():
    defs_only = "--defs-only" in sys.argv
    shutil.rmtree(OUT, ignore_errors=True)
    for sub in ("include", "bin", "lib", "licenses"):
        os.makedirs(os.path.join(OUT, sub))

    xc = download(*XCFRAMEWORK)
    prefix = "build-apple/llama.xcframework/macos-arm64_x86_64/llama.framework/Versions/A/Headers/"
    for header in HEADERS:
        with open(os.path.join(OUT, "include", header), "wb") as f:
            f.write(xc.read(prefix + header))

    win = download(*WINDOWS)
    for name in win.namelist():
        base = os.path.basename(name)
        if shipped(base):
            with open(os.path.join(OUT, "bin", base), "wb") as f:
                f.write(win.read(name))
        elif base == "LICENSE-LLVM-OpenMP":
            with open(os.path.join(OUT, "licenses", base), "wb") as f:
                f.write(win.read(name))
    if not os.path.exists(os.path.join(OUT, "bin", "llama.dll")):
        sys.exit("llama.dll missing from the Windows build")

    tool = None
    for lib in IMPORT_LIBS:
        pe = PE(open(os.path.join(OUT, "bin", lib + ".dll"), "rb").read())
        if pe.machine != 0x8664:
            sys.exit(f"{lib}.dll is not x64 (machine {pe.machine:#x})")
        def_path = os.path.join(OUT, "lib", lib + ".def")
        with open(def_path, "w") as f:
            f.write(f"LIBRARY {lib}.dll\nEXPORTS\n" + "".join(f"    {name}\n" for name in pe.exports()))
        if not defs_only:
            tool = make_import_lib(def_path, os.path.join(OUT, "lib", lib + ".lib"))

    # Every DLL a shipped DLL imports is shipped, or is part of Windows or the Visual C++ runtime
    # (shipped by build.ps1), or is the Vulkan loader that GPU drivers install.
    present = {n.lower() for n in os.listdir(os.path.join(OUT, "bin"))}
    system = ("kernel32.dll", "advapi32.dll", "user32.dll", "ws2_32.dll", "shell32.dll", "ole32.dll", "bcrypt.dll",
              "vulkan-1.dll", "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll", "dbghelp.dll", "psapi.dll")
    for name in sorted(present):
        for dep in PE(open(os.path.join(OUT, "bin", name), "rb").read()).imports():
            d = dep.lower()
            if d not in present and d not in system and not d.startswith("api-ms-win-"):
                sys.exit(f"{name} imports {dep}, which is neither shipped nor part of Windows")

    with open(os.path.join(OUT, "licenses", "LICENSE-llama.cpp"), "w") as f:
        f.write(LLAMA_LICENSE)
    with open(os.path.join(OUT, "VERSION"), "w") as f:
        f.write(f"llama.cpp {RELEASE}\n")
    made = f", import libraries made with {tool}" if tool else " (definition files only)"
    print(f"llama.cpp {RELEASE} for Windows x64 in {os.path.relpath(OUT, ROOT)}: {len(present)} DLLs{made}")


LLAMA_LICENSE = """MIT License

Copyright (c) 2023-2026 The ggml authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
"""

if __name__ == "__main__":
    main()
