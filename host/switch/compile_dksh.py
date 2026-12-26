#!/usr/bin/env python3
"""Convert existing SPIR-V shader arrays to DKSH for the experimental Switch host.

Build-time only: no shader compiler or ROM assets are needed on the console.
The generated lookup table is exact-byte matched by native_gpu_bridge.h.
"""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile


def array(name, data):
    lines = [f"static const unsigned char {name}[] = {{"]
    for i in range(0, len(data), 16):
        lines.append("    " + ", ".join(f"0x{x:02x}" for x in data[i:i+16]) + ",")
    return "\n".join(lines + ["};"])


def run():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("source", type=Path, help="shader header with *_spirv byte arrays")
    p.add_argument("output", type=Path, help="native_dksh_table.h")
    p.add_argument("--spirv-cross", default="spirv-cross")
    p.add_argument("--uam", default="uam")
    args = p.parse_args()
    text = args.source.read_text()
    matches = re.findall(r"static\s+const\s+unsigned\s+char\s+(\w+_(?:vs|fs))_spirv\s*\[\s*(\d*)\s*\]\s*=\s*\{([^}]+)\}\s*;", text)
    if not matches:
        raise SystemExit("No SPIR-V arrays found")
    parts = ["/* Generated from existing shader blobs; do not edit. */", "#pragma once"]
    table = []
    with tempfile.TemporaryDirectory(prefix="switch-dksh-") as tmp:
        work = Path(tmp)
        for name, count, body in matches:
            source = bytes(int(x, 16) for x in re.findall(r"0x([0-9a-fA-F]{2})\b", body))
            if len(source) < 20 or len(source) % 4 or source[:4] != bytes.fromhex("03022307") or (count and len(source) != int(count)):
                raise SystemExit(f"Invalid SPIR-V: {name}")
            stage = "vert" if name.endswith("_vs") else "frag"
            enum = "VERTEX" if stage == "vert" else "FRAGMENT"
            entry = "vs_main" if stage == "vert" else "fs_main"
            spv, glsl, dksh = (work / (name + ext) for ext in (".spv", ".glsl", ".dksh"))
            spv.write_bytes(source)
            subprocess.run([args.spirv_cross, str(spv), "--entry", entry, "--stage", stage,
                            "--version", "450", "--no-es", "--combined-samplers-inherit-bindings",
                            "--output", str(glsl)], check=True)
            subprocess.run([args.uam, "-s", stage, "-o", str(dksh), str(glsl)], check=True)
            compiled = dksh.read_bytes()
            if not compiled:
                raise SystemExit(f"Empty DKSH: {name}")
            parts += [array(name + "_source", source), array(name + "_native", compiled)]
            table.append(f"    {{{name}_source, sizeof {name}_source, SDL_GPU_SHADERSTAGE_{enum}, {name}_native, sizeof {name}_native}},")
            print(f"{name}: {len(source)} SPIR-V -> {len(compiled)} DKSH bytes", flush=True)
    parts += ["static const SwitchShaderVariant switch_shader_variants[] = {", *table, "};"]
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text("\n".join(parts) + "\n")
    print(f"Compiled {len(table)} shader stages to {args.output}")


if __name__ == "__main__":
    run()
